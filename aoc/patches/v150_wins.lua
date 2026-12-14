--[[
   Server state-churn fixes for revealed regions and swimming records.

   Empty reveal deltas do not dirty an unchanged datastore. Destroyed swimming
   entities are removed from persistent state after original cleanup.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v150'))

local V150 = {}

local RF = require 'lib.runtime_fault'
local _installed = false

-- Counters record avoided work without claiming a timing gain.
local _c = {
   u3_polls = 0,        -- total reveal_region calls
   u3_skipped = 0,      -- calls with no new region data
   u2c_cleaned = 0,     -- stale swimming_state entries removed
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- =========================================================================
-- Skip empty terrain revelations in the stock service.
-- =========================================================================
local function _u3_static_scenario_poll()
   local Service = radiant.mods.require('stonehearth.services.server.static_scenario.static_scenario_service')
   assert(type(Service.reveal_region) == 'function', 'reveal_region missing')
   assert(type(Service._bound_region_by_terrain) == 'function', '_bound_region_by_terrain missing')
   assert(rawget(Service, '_sperf_old_reveal_region') == nil, 'already patched')

   Service._sperf_old_reveal_region = Service.reveal_region
   Service.reveal_region = function(self, world_space_region, activation_filter)
      _c.u3_polls = _c.u3_polls + 1

      -- Use stock validation and fall back on any missing or invalid state.
      local ok, unrevealed_empty = pcall(function()
         local biome = self._biome
         if not biome or not self._sv or not self._sv._revealed_region then
            return false
         end
         local bounded = self:_bound_region_by_terrain(world_space_region)
         local new_region = biome:region_to_feature_space(bounded)
         local unrevealed = new_region - self._sv._revealed_region
         return unrevealed:empty()
      end)

      if ok and unrevealed_empty == true then
         -- An empty delta cannot change the published region or rectangle count.
         _c.u3_skipped = _c.u3_skipped + 1
         return
      end
      if not ok then
         RF.once('v150.u3_preflight', unrevealed_empty)
      end

      return self:_sperf_old_reveal_region(world_space_region, activation_filter)
   end
end

-- =========================================================================
-- Remove dead entries from the stock service's persisted table.
-- =========================================================================
local function _u2c_swimming_state_cleanup()
   local Service = radiant.mods.require('stonehearth.services.server.swimming.swimming_service')
   assert(type(Service._destroy_entity_trace) == 'function', '_destroy_entity_trace missing')
   assert(rawget(Service, '_sperf_old__destroy_entity_trace') == nil, 'already patched')

   Service._sperf_old__destroy_entity_trace = Service._destroy_entity_trace
   Service._destroy_entity_trace = function(self, id)
      self:_sperf_old__destroy_entity_trace(id)
      -- Stock leaves false entries and skips cleanup for destroyed entities.
      local state = self._sv and self._sv.swimming_state
      if state and state[id] ~= nil then
         state[id] = nil
         _c.u2c_cleaned = _c.u2c_cleaned + 1
         -- Saved state persists without a remoting-only dirty mark.
      end
   end
end

-- =========================================================================

-- Counter reporting is benchmark-only; wrapper counters remain cheap in normal play.
local function _benchmark_armed()
   local sp = rawget(_G, 'aoc')
   local bench = sp and sp.benchmark
   return bench ~= nil and type(bench.is_armed) == 'function' and bench.is_armed() == true
end

local function _start_counter_reporting()
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v150 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         log:always('V150COUNTERS %s u3_polls=%d u3_skipped=%d u2c_cleaned=%d',
            finished and 'FINAL' or 'SUMMARY', _c.u3_polls, _c.u3_skipped, _c.u2c_cleaned)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function V150.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   _fix('u3_static_scenario_poll', _u3_static_scenario_poll)
   _fix('u2c_swimming_state_cleanup', _u2c_swimming_state_cleanup)
   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V150
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ab012987
