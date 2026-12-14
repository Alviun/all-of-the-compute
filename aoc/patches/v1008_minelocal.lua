--[[
   V-1008 (gate v1008_fix, default on; kill switch false; server, ACE only): a mining candidate's reservation stays in
   zone-local coordinates through the local conflict test and is translated to world only when it is taken.

   ACE's MiningService:get_block_to_mine (ace_mining_service.lua:97-166) asks get_reserved_region_for_block (:171-195)
   for each candidate's reservation; that builds it zone-locally, translates it to world, and the caller at once makes
   a translated(-location) copy to test it against the zone-local reservations. The replica asks a private copy of the
   helper (the same body without its final translate, which also returns the zone origin it read): when that origin is
   the caller's, the local region is tested directly and translated to world only when accepted, the same translate
   the public helper does; otherwise the original world translate and translated(-location) copy run on its result.
   Region3 is the integer region, so a translate and its inverse give the same point set. The public helper, ACE's
   inverted unsupported branch (V-575), the search order and the nearest choice are unchanged. Offline on ACE's real
   bodies (tools/tests/v1008_minelocal.test.lua). Both bodies pinned (from the whole file, as the game loads it); a
   replaced public helper, multiplayer or V-574 (which owns get_block_to_mine when on) keeps ACE's code.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1008'))

local _installed = false
local _c = { calls = 0, passed = 0, local_hits = 0, moved = 0 }
V.counters = _c

V.PIN_MINE = { 'stonehearth_ace/monkey_patches/ace_mining_service.lua', 113, 182, '544034f9:2244' }
V.PIN_RESERVE = { 'stonehearth_ace/monkey_patches/ace_mining_service.lua', 187, 211, 'd5b7e1b6:1102' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- The game VM has no debug.getupvalue, so the pinned bodies' upvalues are not read: ACE's file takes Point3, Cube3
-- and Region3 from _radiant.csg at load and logs under the 'mining' category, and the replica does the same (its debug
-- rows, written only when the caller asks with log_debug, carry AOC's module name).
V._deps.csg = function() return _radiant.csg end
V._deps.logger = function() return require('lib.quiet_log').wrap(radiant.log.create_logger('mining')) end

-- ACE's get_reserved_region_for_block (:171-195) without its final translate; returns the region and the origin read
function V.local_reservation(Cube3, Region3, Point3)
   return function(self, block, from, mining_zone)
      local location = radiant.entities.get_world_grid_location(mining_zone)
      local mining_zone_component = mining_zone:add_component('stonehearth:mining_zone')
      local zone_region = mining_zone_component:get_region():get()
      local block = block - location

      local cube = Cube3(block, block + Point3.one)
      cube.min.y = zone_region:get_bounds().min.y

      local proposed_region = Region3(cube)
      local reserved_region = zone_region:intersect_region(proposed_region)

      local unsupported_region = mining_zone_component:get_unsupported()
      if not unsupported_region then
         reserved_region:subtract_region(unsupported_region)
         reserved_region:add_point(block)
      end

      return reserved_region, location
   end
end

-- ACE's get_block_to_mine (:97-166); only the candidate's reservation test differs (marked V-1008)
function V.wrap(orig, reserve_orig, local_reservation, mlog)
   return function(self, from, mining_zone, log_debug)
      if MPGate.latched() or self.get_reserved_region_for_block ~= reserve_orig then
         if not MPGate.latched() then _c.passed = _c.passed + 1 end
         return orig(self, from, mining_zone, log_debug)
      end
      _c.calls = _c.calls + 1
      local location = radiant.entities.get_world_grid_location(mining_zone)
      local destination_component = mining_zone:add_component('destination')
      local destination_region = destination_component:get_region():get()
      local reserved_region = destination_component:get_reserved():get()

      local reachable_region = self:get_reachable_region(from - location)
      local eligible_region = reachable_region - reserved_region
      local eligible_destination_region = eligible_region:intersect_region(destination_region)
      local block = nil

      while not eligible_destination_region:empty() do
         local distance
         local closest

         for cube in eligible_destination_region:each_cube() do
            local point = cube:get_closest_point(from)
            local dist = point:distance_to(from)
            if not distance or dist < distance then
               closest = point
               distance = dist
            end
         end

         block = closest + location
         if log_debug then
            mlog:debug('considering mining block %s from %s distance...', block, distance)
         end

         assert(block.x ~= from.x or block.z ~= from.z or block.y >= from.y)

         local poi_adjacent = self:get_adjacent_for_destination_block(block)
         if poi_adjacent:contains(from) then
            if log_debug then
               mlog:debug('poi_adjacent %s contains %s!', poi_adjacent:get_bounds(), from)
            end
            -- V-1008: keep the candidate local through the local conflict test; translate it to world only when accepted
            local local_region, used = local_reservation(self, block, from, mining_zone)
            if used == location then
               _c.local_hits = _c.local_hits + 1
               if not local_region:intersects_region(reserved_region) then
                  local_region:translate(location)
                  return block, local_region
               end
            else
               _c.moved = _c.moved + 1
               local_region:translate(used)
               if not local_region:translated(-location):intersects_region(reserved_region) then
                  return block, local_region
               end
            end
         end

         eligible_destination_region:subtract_point(closest)
      end

      return nil, nil
   end
end

-- M: the live mining service class (ACE's methods on it)
function V.install_on(M)
   assert(type(M) == 'table' and rawget(M, '_aoc_v1008') == nil, 'class missing or already patched')
   local orig, reserve = M.get_block_to_mine, M.get_reserved_region_for_block
   local ok, why = _pinned(orig, V.PIN_MINE)
   assert(ok, 'get_block_to_mine is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(reserve, V.PIN_RESERVE)
   assert(ok, 'get_reserved_region_for_block is not the pinned ACE body: ' .. tostring(why))
   local mlog = V._deps.logger()
   local csg = V._deps.csg()
   local Cube3, Region3, Point3 = csg and csg.Cube3, csg and csg.Region3, csg and csg.Point3
   assert(mlog and Cube3 and Region3 and Point3, 'csg types or the mining logger missing')
   rawset(M, '_aoc_v1008', true)
   M.get_block_to_mine = V.wrap(orig, reserve, V.local_reservation(Cube3, Region3, Point3), mlog)
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1008_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1008_fix', true) == false then
      log:always('PATCH v1008_fix SKIPPED (kill switch mods.aoc.v1008_fix=false)')
      return
   end
   if radiant.util.get_config('v574_fix', false) == true then
      log:always('PATCH v1008_fix SKIPPED (V-574 owns get_block_to_mine: mods.aoc.v574_fix=true)')
      return
   end
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth.services.server.mining.mining_service'))
   end)
   if ok then
      log:always('PATCH v1008_fix INSTALLED (a mining candidate is tested zone-locally and translated to world only when taken)')
   else
      log:always('PATCH v1008_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1008', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7341412b
