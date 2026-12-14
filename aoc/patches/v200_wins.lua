--[[
   Server fixes for public-storage scans and healer-observer teardown.

   A cached non-full storage is only a witness; misses fall back to the complete
   stock scan. Observer cleanup uses the real IDs and destroys every retained
   listener before ownership is released.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v200'))

local V200 = {}

local _installed = false
-- Measure fallback scan work separately from fast-path validation.
local _c = {
   w1_fast = 0,        -- cache answers using one is_full call
   w1_scan = 0,        -- fallback scan after a miss or when every storage is full
   w1_scan_isfull = 0, -- is_full calls inside fallback scans
   w2_freed = 0,       -- entity traces released during healer teardown
}

local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _fix(name, body)
   local ok, err = TXN.run(name, body)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- =========================================================================
-- Fail-open witness cache for a known non-full public storage.
-- V-302 flagship adoption: every mutation goes through the
-- transaction, with a fault point after each mutation index.
-- =========================================================================
local function _w1_body(t)
   local Inventory = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   t:preflight(function()
      assert(type(Inventory._check_public_storage_space) == 'function', '_check_public_storage_space missing')
      assert(type(Inventory._set_public_storage_is_full) == 'function', '_set_public_storage_is_full missing')
      assert(type(Inventory.get_all_public_storage) == 'function', 'get_all_public_storage missing')
      assert(rawget(Inventory, '_sperf_old__check_public_storage_space') == nil, 'already patched')
   end)

   t:mut(Inventory, '_sperf_old__check_public_storage_space', Inventory._check_public_storage_space)
   t:fault('after_old')

   t:mut(Inventory, '_check_public_storage_space', function(self)
      local map = self:get_all_public_storage()

      -- Fast path: a known non-full storage is still registered.
      local cached_id = rawget(self, '_sperf_free_storage_id')
      if cached_id ~= nil and map ~= nil then
         local storage = map[cached_id]
         if storage ~= nil and storage:is_valid() then
            local sc = storage:get_component('stonehearth:storage')
            if sc ~= nil and not sc:is_full() then
               _c.w1_fast = _c.w1_fast + 1
               -- At least one registered shared storage has space.
               self:_set_public_storage_is_full(false)
               return
            end
         end
      end

      -- Stock scan from inventory.lua:445-457, retaining a successful witness.
      _c.w1_scan = _c.w1_scan + 1
      local full = true
      local free_id = nil
      if map ~= nil then
         for id, storage in pairs(map) do
            local sc = storage:get_component('stonehearth:storage')
            _c.w1_scan_isfull = _c.w1_scan_isfull + 1
            if not sc:is_full() then
               full = false
               free_id = id
               break
            end
         end
      end
      rawset(self, '_sperf_free_storage_id', free_id)
      self:_set_public_storage_is_full(full)
   end)
   t:fault('after_method')
end

REG.add{
   name = 'v200_w1',
   body = _w1_body,
   faults = { 'after_old', 'after_method' },
   is_stock = function()
      local Inventory = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      return rawget(Inventory, '_sperf_old__check_public_storage_space') == nil
   end,
   is_installed = function()
      local Inventory = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      return rawget(Inventory, '_sperf_old__check_public_storage_space') ~= nil
   end,
}

-- =========================================================================
-- Repair healer-observer teardown: iterate trace values, retain the work-order
-- listener, and destroy ACE's medic listener on demotion or controller teardown.
-- =========================================================================
local function _w2_body(t)
   local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
   -- unclasslib may expose destroy as __user_destroy on class() objects.
   local destroy_name = 'destroy'
   if type(rawget(Obs, 'destroy')) ~= 'function' and type(Obs.__user_destroy) == 'function' then
      destroy_name = '__user_destroy'
   end
   t:preflight(function()
      assert(type(Obs._remove_all_entities_traces) == 'function', '_remove_all_entities_traces missing')
      assert(type(Obs._remove_entity_traces) == 'function', '_remove_entity_traces missing')
      assert(type(Obs._initialize_running) == 'function', '_initialize_running missing')
      assert(type(Obs._check_for_target) == 'function', '_check_for_target missing')
      assert(type(Obs[destroy_name]) == 'function', 'destroy/__user_destroy missing')
      assert(rawget(Obs, '_sperf_old__remove_all_entities_traces') == nil, 'already patched')
   end)

   -- Iterate stored entity IDs, not ipairs indices.
   t:mut(Obs, '_sperf_old__remove_all_entities_traces', Obs._remove_all_entities_traces)
   t:fault('after_old1')
   t:mut(Obs, '_remove_all_entities_traces', function(self)
      local traces = rawget(self, '_entity_traces')
      if type(traces) ~= 'table' then
         return
      end
      local trace_ids = {}
      for id in pairs(traces) do
         table.insert(trace_ids, id)
      end
      for _, id in ipairs(trace_ids) do   -- The only change from :111 is using the value.
         _c.w2_freed = _c.w2_freed + 1
         self:_remove_entity_traces(id)
      end
   end)
   t:fault('after_m1')

   -- Replica of the stock body with the listener handle retained.
   -- V-302 flagship point: the original is now SAVED (the old form
   -- replaced it without keeping a reference, so rollback was
   -- impossible by construction).
   t:mut(Obs, '_sperf_old__initialize_running', Obs._initialize_running)
   t:mut(Obs, '_initialize_running', function(self)
      local set_running_from_work_order = function()
         local work_order = self._sv._entity:get('stonehearth:work_order')
         if work_order and not work_order:is_work_order_enabled('job') then
            self._running = false
         else
            self._running = true
            if self._entity then
               self:_check_for_target()
            end
         end
      end

      set_running_from_work_order()
      if self._sperf_work_order_listener then
         self._sperf_work_order_listener:destroy()
      end
      self._sperf_work_order_listener = radiant.events.listen(
         self._sv._entity, 'stonehearth:work_order:status_changed', function(e)
            set_running_from_work_order()
         end)
   end)
   t:fault('after_m2')

   -- Release added listeners before the original teardown (the
   -- destroy_name was resolved before preflight).
   local old_destroy = Obs[destroy_name]
   t:mut(Obs, destroy_name, function(self, ...)
      if self._sperf_work_order_listener then
         self._sperf_work_order_listener:destroy()
         self._sperf_work_order_listener = nil
      end
      if self._medic_capabilities_changed_listener then
         self._medic_capabilities_changed_listener:destroy()
         self._medic_capabilities_changed_listener = nil
      end
      return old_destroy(self, ...)
   end)
   t:fault('after_destroy')
end

REG.add{
   name = 'v200_w2',
   body = _w2_body,
   faults = { 'after_old1', 'after_m1', 'after_m2', 'after_destroy' },
   is_stock = function()
      local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
      return rawget(Obs, '_sperf_old__remove_all_entities_traces') == nil
   end,
   is_installed = function()
      local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
      return rawget(Obs, '_sperf_old__remove_all_entities_traces') ~= nil
         and rawget(Obs, '_sperf_old__initialize_running') ~= nil
   end,
}

local function _benchmark_armed()
   local sp = rawget(_G, 'aoc')
   local bench = sp and sp.benchmark
   return bench ~= nil and type(bench.is_armed) == 'function' and bench.is_armed() == true
end

local function _start_counter_reporting()
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v200 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         -- V-087 window contract: a COUNTERS line may carry only
         -- monotonic counters (the official gate fails closed on any
         -- negative delta). The old scan_len ratio is derivable as
         -- w1_scan_isfull / w1_scan and was killing official runs.
         log:always('V200COUNTERS %s w1_fast=%d w1_scan=%d w1_scan_isfull=%d w2_freed=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.w1_fast, _c.w1_scan, _c.w1_scan_isfull, _c.w2_freed)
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

function V200.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true
   -- Kill switch added with the V-302 flagship adoption (the module
   -- predates the rule); default ON preserves delivered behavior.
   if radiant.util.get_config('v200_fix', true) ~= true then
      log:always('PATCH v200_fix SKIPPED (disabled via config)')
      return
   end

   _fix('w1_public_storage_space_cache', _w1_body)
   _fix('w2_healable_observer_trace_cleanup', _w2_body)
   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V200
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ac0a1240
