--[[
   V-559 The item placer tests building envelopes at the spot it is asked about (gate v559_fix, default on since its
   fix/control cells; kill switch mods.aoc.v559_fix=false; client-local).

   The location selector runs the placer's filter for a new point before it moves its cursor there
   (entity_or_location_selector.lua:221-224, :273-333), and ACE's envelope check builds its region from
   selector:get_cursor_entity() (ace_item_placer.lua:297-306) -- the previous spot and turn -- while the designation
   and AI checks beside it use the turned test entity translated to the new spot (:280, :315). The first spot outside
   an envelope after the cursor left one was refused for one mouse move, and a click there was refused (c101). V-939's
   post-filter reads the same cursor region.

   Fix: while the live filter runs, that one region -- this placer's region_shape on this selector's cursor -- is built
   like its neighbours: radiant.entities.local_to_world(region_shape, placement_test_entity):translated(brick), the
   shape V-936's worker test places too. The redirect exists only for the duration of the call, matches the two
   arguments by identity and passes every other call through; every other check and answer is ACE's.
]]

local V559 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v559'))
local _installed = false
local _c = { calls = 0, fresh = 0, stale_spot = 0, foreign_ltw = 0, faults = 0, delivered = 0 }
V559.counters = _c

local CLASS = 'stonehearth.services.client.build_editor.item_placer'
-- stonehearth_ace 0.9.6.22
local ACE_PIN = { 'stonehearth_ace/monkey_patches/ace_item_placer.lua', 176, 363, 'b3ac12b5:7673' }
-- the client's radiant.entities is client_entities.lua (c106: the server module's span refused the install)
local LTW_PIN = { 'radiant/modules/client_entities.lua', 257, 259 }

local _ltw            -- the stock radiant.entities.local_to_world
local _frames = {}    -- open filter calls: { placer, cursor, result }

local function _where(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _redirect(pt, e, ...)
   if select('#', ...) == 0 and pt ~= nil and e ~= nil then
      for i = #_frames, 1, -1 do
         local f = _frames[i]
         if rawequal(pt, f.placer.region_shape) and rawequal(e, f.cursor) then
            local test, brick = f.placer.placement_test_entity, f.result.brick
            if test and test:is_valid() and brick then
               local spot = brick:to_int()
               _c.fresh = _c.fresh + 1
               local at = radiant.entities.get_world_grid_location(e)
               if not at or at.x ~= spot.x or at.y ~= spot.y or at.z ~= spot.z then
                  _c.stale_spot = _c.stale_spot + 1
                  if _c.delivered == 0 then
                     _c.delivered = 1
                     log:always('V559 DELIVERED #1 the envelope check tested the spot under the mouse, not the cursor\'s previous spot')
                  end
               end
               return _ltw(pt, test):translated(spot)
            end
            break
         end
      end
   end
   return _ltw(pt, e, ...)
end
V559._redirect = _redirect

local function _wrap(IP, live)
   local function filter(self, result, selector, ...)
      local cursor = self.region_shape and type(result) == 'table' and type(selector) == 'table'
         and type(selector.get_cursor_entity) == 'function' and selector:get_cursor_entity()
      if not cursor then return live(self, result, selector, ...) end
      local E = radiant.entities
      local outer = #_frames == 0
      if outer and not rawequal(E.local_to_world, _ltw) then
         -- someone else holds the slot: leave the call as shipped
         _c.foreign_ltw = _c.foreign_ltw + 1
         return live(self, result, selector, ...)
      end
      _c.calls = _c.calls + 1
      _frames[#_frames + 1] = { placer = self, cursor = cursor, result = result }
      if outer then E.local_to_world = _redirect end
      local ok, r = pcall(live, self, result, selector, ...)
      _frames[#_frames] = nil
      if #_frames == 0 and rawequal(E.local_to_world, _redirect) then E.local_to_world = _ltw end
      if not ok then
         _c.faults = _c.faults + 1
         error(r, 0)
      end
      return r
   end
   IP._location_filter = filter
   IP._aoc_v559 = true
   IP._aoc_v559_old = live
end

-- The live filter must be ACE's pinned body or V-939's post-filter over it.
function V559._admit(IP)
   assert(type(IP) == 'table', 'ItemPlacer missing')
   assert(rawget(IP, '_aoc_v559') == nil, 'already patched')
   assert(rawget(IP, '_sperf_v283') == nil, 'v283_census owns _location_filter')
   local live = IP._location_filter
   assert(type(live) == 'function', '_location_filter missing')
   local inner = live
   if rawget(IP, '_aoc_v939') then
      local src = _where(live)
      assert(src:sub(-#'patches/v939_stackedplace.lua') == 'patches/v939_stackedplace.lua', 'V-939 marker without its wrapper: ' .. src)
      inner = rawget(IP, '_aoc_v939_old')
      assert(type(inner) == 'function', 'V-939 wrapper without its original')
   end
   local src, a, b = _where(inner)
   local h = require('patches.thought_icon_guard').body_hash(inner)
   assert(src:sub(-#ACE_PIN[1]) == ACE_PIN[1] and a == ACE_PIN[2] and b == ACE_PIN[3] and h == ACE_PIN[4],
      '_location_filter is not the pinned ACE body: ' .. src .. ':' .. tostring(a) .. '-' .. tostring(b) .. ' ' .. tostring(h))
   local ltw = radiant.entities.local_to_world
   assert(type(ltw) == 'function', 'radiant.entities.local_to_world missing')
   local src, a, b = _where(ltw)
   assert(src:sub(-#LTW_PIN[1]) == LTW_PIN[1] and a == LTW_PIN[2] and b == LTW_PIN[3],
      'radiant.entities.local_to_world replaced: ' .. src .. ':' .. tostring(a))
   return live, ltw
end

function V559.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v559_fix', true) == false then
      log:always('PATCH v559_fix SKIPPED (kill switch mods.aoc.v559_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      local IP = radiant.mods.require(CLASS)
      local live, ltw = V559._admit(IP)
      _ltw = ltw
      _wrap(IP, live)
   end)
   log:always('PATCH v559_fix %s', ok and 'INSTALLED (the item placer tests building envelopes at the spot under the mouse)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V559
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 79a11040
