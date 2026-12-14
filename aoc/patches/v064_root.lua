--[[
   V-064 root package: wilderness-signal lifecycle and correctness fixes.
   ACE bodies read line by line 2026-08-16; every claim below carries fil:rad.

   z50 reset-reconcile: _reset only drains listeners in its region-less
       branch (wilderness_signal_component.lua:119-134); repeated
       set_region(A)->set_region(B) leaves A-entity listeners alive.
       Sweep listeners without a value entry after every reset.
   z51 restore-prune: only wilderness_component.lua:57 ever fires the
       value-changed event, so a saved ZERO entry for an entity WITHOUT
       that component can never change and contributes nothing; its only
       effect is blocking a later re-add (0 is truthy at :146-151) and
       holding a dead listener via the z43 rebuild. Prune such entries
       before z43 recreates listeners (install order makes this wrapper
       outermost, so the prune runs first). Aggregate untouched: zeros.
   z52 mobile re-add: the enter path (wilderness_component.lua:76-84 ->
       add_entity) is silently refused by a stored zero, so an animal
       wandering INTO a trapping ground never counts until it has left
       once. Recompute the region-scaled value instead of refusing.
   z53 event-scaling census (+ gated rescale): the event path stores the
       RAW component value - :137's "value = value or ..." short-circuits
       the region intersect that only wilderness_util.lua:49-58 applies -
       so an out-of-region carrier injects its full value into a foreign
       signal aggregate. Census counts live mismatches; the rescale ships
       default OFF pending external review.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v064'))

local V064 = {}

local _installed = false
local RF = require 'lib.runtime_fault'
local _c = {
   z50_resets_swept = 0,       -- resets that dropped at least one listener
   z50_stale_listeners = 0,    -- listeners removed by the sweep
   z51_pruned_zero_entries = 0,
   z51_kept_entries = 0,
   z52_readds_recomputed = 0,  -- blocked re-adds that got a fresh value
   z52_readds_changed = 0,     -- re-adds where the value actually moved
   z53_events = 0,             -- event-path updates observed
   z53_scaling_mismatch = 0,   -- raw event value differed from scaled
   z53_rescaled = 0,           -- gated fix applied the scaled value
   z54_point_gated = 0,        -- Regionless additions outside the region become zero.
   z55_false_pruned = 0,       -- False outside entries pruned during restore.
   v064_err = 0,               -- must remain zero
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _get_class_and_util()
   local WSC = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
   assert(type(WSC) == 'table', 'WildernessSignalComponent class is missing')
   local wu = radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util')
   assert(type(wu) == 'table' and type(wu.get_value_from_entity) == 'function', 'wilderness_util is missing')
   return WSC, wu
end

-- =========================================================================
-- z50: drop listeners whose value entry vanished in a reset.
-- =========================================================================
local function _z50_reset_reconcile()
   local enabled = radiant.util.get_config('v064_reset_reconcile', true)
   if enabled ~= true then
      error('disabled via config v064_reset_reconcile')
   end
   local WSC = _get_class_and_util()
   assert(type(WSC._reset) == 'function', '_reset is missing')
   assert(type(WSC._remove_wild_listener) == 'function', '_remove_wild_listener is missing')
   assert(rawget(WSC, '_sperf_z50') == nil, 'already patched')
   WSC._sperf_z50 = true

   local old_reset = WSC._reset
   WSC._reset = function(self, ...)
      local ret = old_reset(self, ...)
      local ok, zerr = pcall(function()
         local vals = self._sv and self._sv._wilderness_values
         local listeners = self._wild_listeners
         if type(vals) ~= 'table' or type(listeners) ~= 'table' then
            return
         end
         local swept = false
         -- Clearing the CURRENT key during pairs() is legal in Lua 5.1.
         for entity_id in pairs(listeners) do
            if vals[entity_id] == nil then
               self:_remove_wild_listener(entity_id)
               _c.z50_stale_listeners = _c.z50_stale_listeners + 1
               swept = true
            end
         end
         if swept then
            _c.z50_resets_swept = _c.z50_resets_swept + 1
         end
      end)
      if not ok then
         _c.v064_err = _c.v064_err + 1
         RF.once('v064.z50_sweep', zerr)
      end
      return ret
   end
end

local function _z54_point_gate()
   local enabled = radiant.util.get_config('v064_point_gate', true)
   if enabled ~= true then
      error('disabled via config v064_point_gate')
   end
   local WSC, wu = _get_class_and_util()
   assert(type(WSC._set_entity_value) == 'function', '_set_entity_value is missing')
   assert(type(wu._get_region) == 'function', '_get_region is missing')
   assert(rawget(WSC, '_sperf_z54') == nil, 'already patched')
   WSC._sperf_z54 = true

   local old_set = WSC._set_entity_value
   WSC._set_entity_value = function(self, entity, value)
      local gated = false
      local ok, gerr = pcall(function()
         if value ~= nil then
            return
         end
         local region = self._sv and self._sv.signal_region
         if not region then
            return
         end
         if wu._get_region(entity) then
            return   -- Region-backed entities use the stock overlap calculation.
         end
         local loc = radiant.entities.get_world_grid_location(entity)
         if loc and region:contains(loc) then
            return
         end
         gated = true
      end)
      if not ok then
         _c.v064_err = _c.v064_err + 1
         gated = false
         RF.once('v064.z54_gate', gerr)
      end
      if gated then
         _c.z54_point_gated = _c.z54_point_gated + 1
         local ret = old_set(self, entity, 0)
         return ret
      end
      local ret = old_set(self, entity, value)
      return ret
   end
end

local function _z51_restore_prune()
   local enabled = radiant.util.get_config('v064_restore_prune', true)
   if enabled ~= true then
      error('disabled via config v064_restore_prune')
   end
   local WSC, wu = _get_class_and_util()
   assert(type(WSC.post_activate) == 'function', 'post_activate is missing')
   assert(type(wu.default_catalog_fn) == 'function', 'default_catalog_fn is missing')
   assert(type(wu._get_region) == 'function', '_get_region is missing')
   assert(rawget(WSC, '_sperf_z51') == nil, 'already patched')
   WSC._sperf_z51 = true

   local function _is_relevant(entity)
      if entity:get_component('stonehearth:build2:structure') then
         return true
      end
      if entity:get_component('stonehearth_ace:wilderness') then
         return true
      end
      local cd = wu.default_catalog_fn(entity:get_uri())
      return (cd and (cd.player_id == 'animals' or cd.category == 'plants')) == true
   end

   local old_pa = WSC.post_activate
   WSC.post_activate = function(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, perr = pcall(function()
         if self._is_create then
            return   -- create path builds fresh state via _reset.
         end
         local vals = self._sv and self._sv._wilderness_values
         if type(vals) ~= 'table' then
            return
         end
         local pruned = 0
         local false_pruned = 0
         local region = self._sv.signal_region
         for entity_id, value in pairs(vals) do
            local keep = true
            if value == 0 then
               local ent = radiant.entities.get_entity(entity_id)
               if not ent or not ent:is_valid() then
                  keep = false   -- dead zero: z43 would only do 0-math on it.
               else
                  keep = _is_relevant(ent)   -- Structural relevance guard.
               end
            elseif region then
               local ent = radiant.entities.get_entity(entity_id)
               if ent and ent:is_valid() and not wu._get_region(ent) then
                  local loc = radiant.entities.get_world_grid_location(ent)
                  if not loc or not region:contains(loc) then
                     vals[entity_id] = nil
                     self._sv.wilderness_value = (self._sv.wilderness_value or 0) - value
                     false_pruned = false_pruned + 1
                     keep = nil
                  end
               end
            end
            if keep == true then
               _c.z51_kept_entries = _c.z51_kept_entries + 1
            elseif keep == false then
               vals[entity_id] = nil
               pruned = pruned + 1
            end
         end
         if pruned > 0 then
            _c.z51_pruned_zero_entries = _c.z51_pruned_zero_entries + pruned
         end
         if false_pruned > 0 then
            _c.z55_false_pruned = _c.z55_false_pruned + false_pruned
         end
         if pruned > 0 or false_pruned > 0 then
            self.__saved_variables:mark_changed()
            if false_pruned > 0 then
               self:_trigger_changed_event()
            end
         end
      end)
      if not ok then
         _c.v064_err = _c.v064_err + 1
         RF.once('v064.z55_prune', perr)
      end
      local ret = old_pa(self, ...)
      return ret
   end
end

-- =========================================================================
-- z52: recompute instead of refusing when the enter path hits a stored
-- entry. Same aggregate math as update_entity_wilderness_value:87-99.
-- =========================================================================
local function _z52_mobile_readd()
   local enabled = radiant.util.get_config('v064_mobile_readd', true)
   if enabled ~= true then
      error('disabled via config v064_mobile_readd')
   end
   local WSC, wu = _get_class_and_util()
   assert(type(WSC.add_entity) == 'function', 'add_entity is missing')
   assert(type(WSC._create_wild_listener) == 'function', '_create_wild_listener is missing')
   assert(rawget(WSC, '_sperf_z52') == nil, 'already patched')
   WSC._sperf_z52 = true

   local old_add = WSC.add_entity
   WSC.add_entity = function(self, entity, ...)
      local handled = false
      local ok, aerr = pcall(function()
         if not entity or not entity:is_valid() then
            return
         end
         local vals = self._sv and self._sv._wilderness_values
         if type(vals) ~= 'table' then
            return
         end
         local entity_id = entity:get_id()
         local prev = vals[entity_id]
         if prev == nil then
            return   -- fresh add: original path computes and stores.
         end
         handled = true
         _c.z52_readds_recomputed = _c.z52_readds_recomputed + 1
         local value = wu.get_value_from_entity(entity, self._sv.signal_region)
         if value ~= 0 and not wu._get_region(entity) then
            local loc = radiant.entities.get_world_grid_location(entity)
            if not loc or not self._sv.signal_region:contains(loc) then
               value = 0
            end
         end
         if value ~= prev then
            vals[entity_id] = value
            self._sv.wilderness_value = (self._sv.wilderness_value or 0) - prev + value
            self:_create_wild_listener(entity_id, entity)
            self.__saved_variables:mark_changed()
            self:_trigger_changed_event()
            _c.z52_readds_changed = _c.z52_readds_changed + 1
         end
      end)
      if not ok then
         _c.v064_err = _c.v064_err + 1
         handled = false
         RF.once('v064.z52_readd', aerr)
      end
      if not handled then
         local ret = old_add(self, entity, ...)
         return ret
      end
   end
end

-- =========================================================================
-- z53: census of raw-vs-scaled event values; rescale only behind config.
-- =========================================================================
local function _z53_event_scaling()
   local WSC, wu = _get_class_and_util()
   assert(type(WSC.update_entity_wilderness_value) == 'function', 'update_entity_wilderness_value is missing')
   assert(rawget(WSC, '_sperf_z53') == nil, 'already patched')
   WSC._sperf_z53 = true
   local rescale = radiant.util.get_config('v064_event_scaling', false)

   local old_update = WSC.update_entity_wilderness_value
   WSC.update_entity_wilderness_value = function(self, entity, value)
      local ok, uerr = pcall(function()
         if value == nil or not entity or not entity:is_valid() then
            return
         end
         _c.z53_events = _c.z53_events + 1
         local region = self._sv and self._sv.signal_region
         if not region then
            return
         end
         local scaled = wu.get_value_from_entity(entity, region)
         if scaled ~= value then
            _c.z53_scaling_mismatch = _c.z53_scaling_mismatch + 1
            if rescale == true then
               value = scaled
               _c.z53_rescaled = _c.z53_rescaled + 1
            end
         end
      end)
      if not ok then
         _c.v064_err = _c.v064_err + 1
         RF.once('v064.z53_update', uerr)
      end
      local ret = old_update(self, entity, value)
      return ret
   end
end

-- Read-only export for the automated cell fixture (v064_fixture.lua).
V064.counters = _c

function V064.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   if not rawget(_G, 'stonehearth_ace') then
      log:always('v064 root package skipped entirely (ACE not present)')
      return
   end

   log:always('v064 root package installing (%s)', tostring(ctx))
   _fix('z50_reset_reconcile', _z50_reset_reconcile)
   _fix('z51_restore_prune', _z51_restore_prune)
   _fix('z52_mobile_readd', _z52_mobile_readd)
   local z53_fix = radiant.util.get_config('v064_event_scaling', false) == true
   if z53_fix or require('lib.telemetry_gate').enabled() then
      _fix('z53_event_scaling', _z53_event_scaling)
   else
      log:always('PATCH z53_event_scaling SKIPPED (quiet mode)')
   end
   _fix('z54_point_gate', _z54_point_gate)

   -- V301-EXEMPT: Failures are reported through the owning result channel.
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v064', _c)
   end)
end

return V064
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8675de33
