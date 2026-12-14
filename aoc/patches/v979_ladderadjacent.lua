--[[
   V-979 A distant unfinished mining ladder no longer aborts the miner's continuation (gate v979_fix, default on since
   its fix/control cells c322/c323 2026-11-11; kill switch mods.aoc.v979_fix=false; server, MPGate first; ACE only).

   When no block is reachable from the current spot, ACE's DigAdjacent:_move_to_next_available_block
   (ace_dig_adjacent_action.lua:101-158) takes the zone's closest unfinished ladder by distance alone
   (ace_mining_zone_component.lua get_closest_ladder_handle) and executes stonehearth:build_ladder_adjacent at once. That
   action aborts when the worker stands next to neither the ladder's base nor its top (build_ladder_adjacent_action.lua
   :44-58, "Not adjacent to ladder"), so the path search to the next block (:135-158) is never reached and the dig ends.

   Fix: the same body (pinned) asks the run body's own adjacency test first (location adjacent to or at the base or the
   top) and builds the ladder only then; otherwise it goes on to the ordinary path search. Ladder building, its tasks,
   block choice and reservations are ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V979 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v979'))
local _installed = false
local _c = { calls = 0, ladder_built = 0, far_skipped = 0, mp = 0, faults = 0, delivered = 0 }
V979.counters = _c
V979._cell_active = false

local CLASS = 'stonehearth.ai.actions.mining.dig_adjacent_action'
local PIN = { 'stonehearth_ace/monkey_patches/ace_dig_adjacent_action.lua', 101, 158, 'a4e623b8:1897' }

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- build_ladder_adjacent_action.lua:41-58: the worker must stand next to (or at) the ladder's base or top
function V979._adjacent(builder, location)
   local ladder = builder:get_ladder()
   if not ladder then return false end
   local lc = ladder:add_component('stonehearth:ladder')
   local base, top = lc:get_base(), lc:get_top()
   if base and (location:is_adjacent_to(base) or location == base) then return true end
   if top and (location:is_adjacent_to(top) or location == top) then return true end
   return false
end

-- ace_dig_adjacent_action.lua:101-158; only the ladder step asks the adjacency test first
function V979._move_to_next_available_block(self, ai, entity, mining_zone, current_adjacent_location, harvest_range)
   if not mining_zone:is_valid() then
      return nil, nil
   end

   local worker_location = radiant.entities.get_world_grid_location(entity)
   if not worker_location then --  The entity is not in world (e.g. suspended)
      return nil, nil
   end
   local next_block, next_adjacent_location, reserved_region_for_block

   next_block, reserved_region_for_block = stonehearth.mining:get_block_to_mine(current_adjacent_location, mining_zone)
   if self:_is_eligible_block(next_block, worker_location) then
      next_adjacent_location = current_adjacent_location
      self:_reserve_blocks(reserved_region_for_block, mining_zone)
      return next_block, next_adjacent_location
   end

   local mining_zone_component = mining_zone:get_component('stonehearth:mining_zone')
   local ladder_handle = mining_zone_component:get_closest_ladder_handle(worker_location)
   local builder = ladder_handle and ladder_handle:get_builder()
   if builder then
      local ok, near = pcall(V979._adjacent, builder, worker_location)
      if not ok then _c.faults = _c.faults + 1; near = true end   -- unknown shape: ACE's own step decides
      if near then
         _c.ladder_built = _c.ladder_built + 1
         local proxy = builder:get_ladder_proxy()
         ai:execute('stonehearth:build_ladder_adjacent', {
            ladder_builder_entity = proxy
         })
      else
         _c.far_skipped = _c.far_skipped + 1
         if not V979._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V979 DELIVERED #1 a miner passed a distant unfinished ladder and looked for the next block') end)
         end
      end
   end

   local path = entity:get_component('stonehearth:pathfinder'):find_path_to_entity_sync('find another block to mine',
      mining_zone, 8)

   if not path then
      return nil, nil
   end

   next_adjacent_location = path:get_finish_point()
   next_block, reserved_region_for_block = stonehearth.mining:get_block_to_mine(next_adjacent_location, mining_zone)
   if not next_block then
      return nil, nil
   end

   self:_reserve_blocks(reserved_region_for_block, mining_zone)

   ai:execute('stonehearth:follow_path', {
      path = path,
      stop_distance = harvest_range
   })

   return next_block, next_adjacent_location
end

function V979._install(D)
   assert(type(D) == 'table' and D.does == 'stonehearth:mining:dig_adjacent', 'DigAdjacent missing')
   assert(rawget(D, '_aoc_v979') == nil, 'already patched')
   local orig = rawget(D, '_move_to_next_available_block')
   local ok, why = _matches(orig, PIN)
   assert(ok, '_move_to_next_available_block is not the pinned ACE body: ' .. tostring(why))
   assert(type(D._is_eligible_block) == 'function' and type(D._reserve_blocks) == 'function', 'DigAdjacent helpers missing')
   D._aoc_v979 = true
   D._move_to_next_available_block = function(self, ai, entity, mining_zone, current_adjacent_location, harvest_range)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, mining_zone, current_adjacent_location, harvest_range)
      end
      _c.calls = _c.calls + 1
      return V979._move_to_next_available_block(self, ai, entity, mining_zone, current_adjacent_location, harvest_range)
   end
end

function V979.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v979_fix', true) == false then
      log:always('PATCH v979_fix SKIPPED (kill switch mods.aoc.v979_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V979._install(radiant.mods.require(CLASS))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v979', _c) end) end
   log:always('PATCH v979_fix %s', ok and 'INSTALLED (a distant unfinished ladder no longer aborts the miner\'s next block)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V979
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6caf1930
