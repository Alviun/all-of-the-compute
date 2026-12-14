--[[
   Building-update coalescing and deadline-preserving timer reuse.

   Gameplay events still fire immediately. Expensive derived state is flushed
   once per game loop, and timers retain the original deadline rather than
   restarting on every progress event.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v170'))

local V170 = {}

local _installed = false

-- Keep avoided timer destruction separate from timers that were rearmed.
local _c = { x1_coalesced = 0, x2_timer_kept = 0, x2_timer_rearmed = 0, x3_coalesced = 0 }

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- =========================================================================
-- Coalesce building cost and score recomputation.
-- =========================================================================
local function _x1_building_cost_coalesce()
   local Building = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(Building._on_structure_changed) == 'function', '_on_structure_changed missing')
   assert(type(Building.get_all_structures) == 'function', 'get_all_structures missing')
   assert(type(Building._calculate_remaining_resource_cost) == 'function', '_calculate_remaining_resource_cost missing')
   assert(rawget(Building, '_sperf_old__on_structure_changed') == nil, 'already patched')

   Building._sperf_old__on_structure_changed = Building._on_structure_changed
   Building._on_structure_changed = function(self, bid)
      local dirty = rawget(self, '_sperf_dirty_bids')
      if not dirty then
         dirty = {}
         rawset(self, '_sperf_dirty_bids', dirty)
      end
      if dirty[bid] then
         _c.x1_coalesced = _c.x1_coalesced + 1
      end
      dirty[bid] = true

      -- Always preserve the stock state update at building.lua:250.
      -- Downstream progress is driven by this event.
      radiant.events.trigger_async(self._entity, 'stonehearth:build2:costs_changed')

      if not rawget(self, '_sperf_flush_scheduled') then
         rawset(self, '_sperf_flush_scheduled', true)
         radiant.on_game_loop_once('sperf x1 building cost flush', function()
            rawset(self, '_sperf_flush_scheduled', nil)
            local d = rawget(self, '_sperf_dirty_bids')
            rawset(self, '_sperf_dirty_bids', nil)
            if not d then
               return
            end
            local entity = self._entity
            if not entity or not entity:is_valid() then
               return
            end
            local structures = self:get_all_structures()
            local touched = false
            for dirty_bid in pairs(d) do
               local s = structures[dirty_bid]
               if s then
                  self._sv._remaining_resource_costs[dirty_bid] =
                     s:get('stonehearth:build2:structure'):get_remaining_resources()
                  touched = true
               end
            end
            if touched then
               self:_calculate_remaining_resource_cost()
            end
            self.__saved_variables:mark_changed()
         end)
      end
   end
end

local function _x3_structure_score_coalesce()
   local Structure = radiant.mods.require('stonehearth.components.building2.structure')
   assert(type(Structure._update_score) == 'function', '_update_score missing')
   assert(rawget(Structure, '_sperf_old__update_score') == nil, 'already patched')

   Structure._sperf_old__update_score = Structure._update_score
   Structure._update_score = function(self)
      if rawget(self, '_sperf_score_scheduled') then
         _c.x3_coalesced = _c.x3_coalesced + 1
         return   -- One flush per game loop preserves the final value.
      end
      rawset(self, '_sperf_score_scheduled', true)
      radiant.on_game_loop_once('sperf x3 structure score flush', function()
         rawset(self, '_sperf_score_scheduled', nil)
         local entity = self._entity
         if entity and entity:is_valid() then
            self:_sperf_old__update_score()
         end
      end)
   end
end

-- =========================================================================
-- Reuse the building watchdog timer across bursts.
-- =========================================================================
local function _x2_building_monitor_timer()
   local Monitor = radiant.mods.require('stonehearth.components.building2.building_monitor')
   assert(type(Monitor._sleep_connected_monitor) == 'function', '_sleep_connected_monitor missing')
   assert(type(Monitor._on_building_progress_slow) == 'function', '_on_building_progress_slow missing')
   assert(rawget(Monitor, '_sperf_old__sleep_connected_monitor') == nil, 'already patched')

   local function _arm(self, ms_left)
      local handle
      handle = radiant.gamestate.set_timer(
         'building connection monitor', math.max(1, ms_left), function()
            radiant.on_game_loop_once('sperf x2 watchdog judge', function()
               if self._connection_timer ~= handle then
                  return
               end
               local deadline = rawget(self, '_sperf_deadline')
               local now = radiant.gamestate.now()
               if deadline and now < deadline then
                  self._connection_timer = nil
                  _c.x2_timer_rearmed = _c.x2_timer_rearmed + 1
                  _arm(self, deadline - now)
                  return
               end
               self._connection_timer = nil
               self:_on_building_progress_slow()
            end)
         end)
      self._connection_timer = handle
   end

   Monitor._sperf_old__sleep_connected_monitor = Monitor._sleep_connected_monitor
   Monitor._sleep_connected_monitor = function(self, timeout)
      rawset(self, '_sperf_deadline', radiant.gamestate.now() + timeout)
      if self._connection_timer then
         _c.x2_timer_kept = _c.x2_timer_kept + 1
         return
      end
      _arm(self, timeout)
   end
   V170._x2_arm_for_cell = _arm
end

-- =========================================================================

-- Counter reporting is benchmark-only.
local function _benchmark_armed()
   local sp = rawget(_G, 'aoc')
   local bench = sp and sp.benchmark
   return bench ~= nil and type(bench.is_armed) == 'function' and bench.is_armed() == true
end

local function _start_counter_reporting()
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v170 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         log:always('V170COUNTERS %s x1_coalesced=%d x2_timer_kept=%d x2_timer_rearmed=%d x3_coalesced=%d',
            finished and 'FINAL' or 'SUMMARY', _c.x1_coalesced, _c.x2_timer_kept,
            _c.x2_timer_rearmed, _c.x3_coalesced)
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

function V170.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   _fix('x1_building_cost_coalesce', _x1_building_cost_coalesce)
   _fix('x2_building_monitor_timer', _x2_building_monitor_timer)
   _fix('x3_structure_score_coalesce', _x3_structure_score_coalesce)
   -- Removed experiments remain uninstalled.
   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V170
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d5ef0957
