--[[
   Seven small server savings, each a pinned replica of one game or ACE function that does the same work with fewer
   steps (each default on with its own kill switch mods.aoc.<key>=false; server; MP runs the original via
   lib.mp_gate; Alviun 2026-11-23: "gör 10 prestanda-ID:n lösta"). Every form was bound against the real bodies in
   CR-346 (tools/tests/underlag) and is checked again in tools/tests/v1021_wins.test.lua on the shipped functions.

     V-1021  v1021_fix  ACE FishTrapComponent:_recalc_effective_water_volume (fish_trap_component.lua 437-464) asked
             the trapping service for a copy of the water's whole trap map and only read it. While the service's
             getter is ACE's, the live map is read (the scan runs no Lua that can write the registry).
     V-1027  v1027_fix  ACE RestockDirector:_on_storage_removed (restock_director.lua 507-527) scanned every filter
             bucket for the removed storage; _storage_filters names its bucket (one-bucket invariant, bound writers).
     V-1079  v1079_fix  HarvestRenewableResourceAdjacent:start (harvest_renewable_resource_adjacent.lua 19-26) read
             the node's status text twice. One read while the component's getter is the stock field read.
     V-1084  v1084_fix  TargetTable:set_value (target_table.lua 98-119) marked the saved state changed also when an
             existing entry kept exactly the same value (the healer observer re-scores healthy targets to 0).
     V-1088  v1088_fix  ACE BuildingMonitor:_update_material_status (ace_building_monitor.lua 3-27) built the whole
             map of remaining material amounts to learn whether one is missing. With ACE's getter in place each
             amount is computed where it is tested and the loop stops at the first missing material.
     V-1090  v1090_fix  ACE PeriodicInteractionComponent:_check_modes_for_valid_job_levels
             (periodic_interaction_component.lua 576-596) walked every mode at every job level event; the modes
             naming each job are listed once and an event visits only its job's modes.
     V-1091  v1091_fix  PlayerJobsController:get_worker_crafter_fighter_counts (player_jobs_controller.lua 111-130)
             built the whole member-count map and read it once per job; the alias's own entry is read directly.

   A function that is not its pinned body keeps the game's own (SKIPPED with the reason). One bounded DELIVERED row
   per fix the first time its shorter path is taken outside a cell.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1021'))
local _installed = false
local _c = {}
V.counters = _c
V._cell_active = false
V.orig = {}

V.PINS = {
   fish_recalc = { 'stonehearth_ace/components/fish_trap/fish_trap_component.lua', 437, 464, '6071e0b3:1257' }, fish_recalc_23b = { 'stonehearth_ace/components/fish_trap/fish_trap_component.lua', 440, 467, '01c7c82a:1257' },
   fish_getter = { 'stonehearth_ace/monkey_patches/ace_trapping_service.lua', 210, 215, 'bcb2b633:287' },
   storage_removed = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 507, 527, '7496d388:827' }, storage_removed_23b = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 524, 544, '6a9bcf10:827' },
   storage_added = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 438, 505, '14a5e60d:2705' }, storage_added_23b = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 452, 522, '36756329:2705' },
   harvest_start = { 'stonehearth/ai/actions/harvest_renewable_resource_adjacent.lua', 19, 26, '8e42fc4d:590' },
   harvest_text = { 'stonehearth/components/renewable_resource_node/renewable_resource_node_component.lua', 74, 76, 'b1956110:133' },
   target_set = { 'stonehearth/components/target_tables/target_table.lua', 98, 119, 'b08e3078:871' },
   monitor_status = { 'stonehearth_ace/monkey_patches/ace_building_monitor.lua', 3, 27, '560889ab:1456' },
   building_cost = { 'stonehearth_ace/monkey_patches/ace_building.lua', 123, 149, 'a8d00380:939' },
   job_modes = { 'stonehearth_ace/components/periodic_interaction/periodic_interaction_component.lua', 576, 596, 'f964418f:898' },
   job_counts = { 'stonehearth/services/server/job/player_jobs_controller.lua', 111, 130, 'bb1b1844:882' },
   job_member_counts = { 'stonehearth/services/server/job/player_jobs_controller.lua', 101, 109, '05df2dbc:439' },
   info_has_members = { 'stonehearth/services/server/job/job_info_controller.lua', 384, 386, '9574c95f:182' },
   info_num_members = { 'stonehearth/services/server/job/job_info_controller.lua', 388, 390, '2f8bde4d:123' },
   info_alias = { 'stonehearth/services/server/job/job_info_controller.lua', 400, 402, 'b4ef18bf:117' },
}

local function _pin(fn, name, what)
   local ok, why = TIG._matches(fn, V.PINS[name]); if not ok and V.PINS[name .. '_23b'] then ok = TIG._matches(fn, V.PINS[name .. '_23b']) end  -- ACE 0.9.6.23b: same text, moved
   assert(ok, what .. ' is not the pinned body: ' .. tostring(why))
   return fn
end

local RECEIPTS = {
   v1021_fix = 'V1021 DELIVERED #1 a fish trap recalculation read the live trap map without a copy',
   v1027_fix = 'V1027 DELIVERED #1 a removed storage left its own filter bucket without a scan of every bucket',
   v1079_fix = 'V1079 DELIVERED #1 a harvest read its status text once',
   v1084_fix = 'V1084 DELIVERED #1 a target kept its value and its table was not marked changed',
   v1088_fix = 'V1088 DELIVERED #1 a missing-material check ran without building the remaining-cost map',
   v1090_fix = 'V1090 DELIVERED #1 a job level event visited only the modes that name the job',
   v1091_fix = 'V1091 DELIVERED #1 job counts read without building the member-count map',
}
local _delivered = {}
local function _receipt(key)
   if _delivered[key] or V._cell_active then return end
   _delivered[key] = true
   pcall(function() log:always('%s', RECEIPTS[key]) end)
end
local function _count(name)
   _c[name] = (_c[name] or 0) + 1
end

-- ---- V-1021: fish_trap_component.lua 437-464; only the marked read differs ----------------------------------------
function V._fish_recalc(orig, getter)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      if self._sv.water_region then
         local volume = self._sv.water_region:get_area()

         -- determine how many traps have their region intersect with this one
         -- V-1021: the scan below runs no Lua that can write the registry, so the live map equals the getter's copy
         local traps
         local svc = stonehearth.trapping
         if rawequal(svc.get_fish_traps_in_water, getter) then
            local trap_data = svc._fish_traps and svc._fish_traps[self._sv.water_entity:get_id()]
            traps = trap_data and trap_data.traps
            _count('v1021_live')
            _receipt('v1021_fix')
         else
            traps = stonehearth.trapping:get_fish_traps_in_water(self._sv.water_entity:get_id())
            _count('v1021_copy')
         end
         local num_intersect = 1   -- of course there should always be at least 1: this one!
         local entity_id = self._entity:get_id()

         for id, trap in pairs(traps) do
            if id ~= entity_id and not trap:get_component('stonehearth:ghost_form') then
               local region = trap:get_component('stonehearth_ace:fish_trap'):get_water_region()
               if region and region:intersects_region(self._sv.water_region) then
                  num_intersect = num_intersect + 1
               end
            end
         end

         self._effective_water_volume = volume / num_intersect
         self._conflicting_traps = num_intersect - 1
      else
         self._effective_water_volume = 0
         self._conflicting_traps = 0
      end

      self:_ensure_trap_timer()
      self:_update_description()
   end
end

-- ---- V-1027: restock_director.lua 507-527; the bucket named by the storage's key instead of every bucket ----------
function V._storage_removed(orig)
   return function(self, storage_id)
      if MPGate.latched() then
         return orig(self, storage_id)
      end
      local own_key = self._storage_filters[storage_id]
      if own_key then
         self._storage_filters[storage_id] = nil
         -- V-1027: a storage is filed in exactly the bucket of its key (bound writers), so only that bucket is looked at
         local filter_key, entry = own_key, self._storages_by_filter[own_key]
         _count('v1027_removed')
         _receipt('v1027_fix')
         if entry then
            if entry.storages[storage_id] or entry.high_quality_storages[storage_id] then
               entry.storages[storage_id] = nil
               entry.high_quality_storages[storage_id] = nil
               entry.fullness_listeners[storage_id]:destroy()
               entry.fullness_listeners[storage_id] = nil
               if not next(entry.storages) and not next(entry.high_quality_storages) then
                  self._storages_by_filter[filter_key] = nil
               end
            end
         end
      end
      -- Some old errands may be invalid now, but for simplicity, let them fail on their own for now.

      if not next(self._storages_by_filter) then
         self:_ensure_stopped()
      end
   end
end

-- ---- V-1079: harvest_renewable_resource_adjacent.lua 19-26; one read of the status text ---------------------------
function V._harvest_start(orig, text_getter)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         return orig(self, ai, entity, args)
      end
      local renewable_resource_component = args.resource:get_component('stonehearth:renewable_resource_node')
      -- a getter that is not the stock field read may answer differently the second time: the original asks twice
      if renewable_resource_component and renewable_resource_component.get_harvest_status_text ~= text_getter then
         _count('v1079_passed')
         return orig(self, ai, entity, args)
      end
      local status_text_key = 'stonehearth:ai.actions.status_text.harvest_resource'
      if renewable_resource_component then
         local custom_key = renewable_resource_component:get_harvest_status_text()   -- V-1079: one read
         if custom_key then
            status_text_key = custom_key
         end
         _count('v1079_once')
         _receipt('v1079_fix')
      end
      ai:set_status_text_key(status_text_key, { target = args.resource })
   end
end

-- ---- V-1084: target_table.lua 98-119; an unchanged value does not mark the saved state ----------------------------
function V._target_set(orig)
   return function(self, target, value)
      if MPGate.latched() then
         return orig(self, target, value)
      end
      if not target or not target:is_valid() then
         return
      end

      local id = target:get_id()
      local entry = self._sv.targets[id]
      -- V-1084: an existing entry that keeps exactly the same value leaves the saved state unchanged. The flag stays
      -- set from the first write until that call's own mark, so an error between write and mark forces the next mark.
      local unchanged = entry ~= nil and entry.value == value and not self._aoc_tt_unpublished
      if not unchanged then
         self._aoc_tt_unpublished = true
      end
      if not entry then
         entry = {
            entity = target,
            value = 0
         }
         self._sv.targets[id] = entry
      end
      entry.value = value

      self:_trace_target(id, target)

      self._log:spam('value for %s is now %.2f', target, entry.value)
      if not unchanged or self._aoc_tt_unpublished then
         self.__saved_variables:mark_changed()
         self._aoc_tt_unpublished = nil
         _count('v1084_marked')
      else
         _count('v1084_kept')
         _receipt('v1084_fix')
      end
      radiant.events.trigger_async(self, 'stonehearth:target_table_changed', { 'modify', id, target })
   end
end

-- ---- V-1088: ace_building_monitor.lua 3-27; the remaining map is not built while ACE's getter is in place ----------
function V._monitor_status(orig, cost_getter)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      local building = self._entity:get('stonehearth:build2:building')
      -- V-1088: with ACE's getter in place only "is a positive remaining material missing" is needed, so each amount is
      -- computed where it is tested (same subtraction order, same > 0 test) and the remaining map is never built
      local projected = building.get_remaining_resource_cost == cost_getter
      local remaining_costs, _
      if not projected then
         remaining_costs, _ = building:get_remaining_resource_cost()
      end

      local basic_inventory_tracker = self._inventory:get_item_tracker('stonehearth:resource_material_tracker')
      if basic_inventory_tracker == nil then
         -- no resource tracker yet (diagnostics 2026-11-28): ACE's body threw here, before the effect was touched;
         -- the update ends with the same state and without the error, and the next one runs as usual
         _count('v1088_no_tracker')
         return
      end
      local player_color = stonehearth.presence:get_color_integer(self._player_id)

      local missing_resources = false
      if not building:completed() then
         if projected then
            _count('v1088_projected')
            _receipt('v1088_fix')
            local registered_all = building._registered_materials_to_be_banked
            for mat, cost in pairs(building._sv.resource_cost) do
               local amount = cost
               local registered = registered_all and registered_all[mat]
               if registered then
                  for _, reg_amt in pairs(registered) do
                     amount = amount - reg_amt
                  end
               end
               if amount > 0 and not building:has_banked_resource(mat) and not basic_inventory_tracker:get_tracking_data():contains(mat) then
                  missing_resources = true
                  break
               end
            end
         else
            _count('v1088_map')
            for mat, count in pairs(remaining_costs) do
               -- we only care about a missing resource if we don't have any of it banked already (this matches vanilla experience)
               if not building:has_banked_resource(mat) and not basic_inventory_tracker:get_tracking_data():contains(mat) then
                  missing_resources = true
                  break
               end
            end
         end
      end

      if missing_resources and not self._out_of_resources_effect then
         self._out_of_resources_effect = radiant.effects.run_effect(self._entity, 'stonehearth:effects:attention_effect', nil, nil, { playerColor = player_color })
      elseif not missing_resources and self._out_of_resources_effect then
         self._out_of_resources_effect:stop()
         self._out_of_resources_effect = nil
      end
   end
end

-- ---- V-1090: periodic_interaction_component.lua 576-596; an event visits only its job's modes ----------------------
function V._job_modes(orig)
   return function(self, job_uri, level)
      if MPGate.latched() then
         return orig(self, job_uri, level)
      end
      local has_changed = false

      -- V-1090: nothing writes the modes after load, so the modes naming each job are listed once (in the modes table's
      -- iteration order) and an event visits only its job's modes; requirements, levels and ui_data stay live reads
      local modes = self._json.modes
      local by_job = self._aoc_modes_by_job
      if not by_job or self._aoc_modes_by_job_src ~= modes then
         by_job = {}
         for mode, data in pairs(modes) do
            local job = data.requirements and data.requirements.job
            if job then
               local list = by_job[job]
               if not list then
                  list = {}
                  by_job[job] = list
               end
               list[#list + 1] = mode
            end
         end
         self._aoc_modes_by_job, self._aoc_modes_by_job_src = by_job, modes
      end
      _count('v1090_events')
      _receipt('v1090_fix')
      local list = by_job[job_uri]
      for i = 1, list and #list or 0 do
         local mode = list[i]
         local data = modes[mode]
         if data.requirements and data.requirements.job then
            if job_uri == data.requirements.job then
               local had_eligible_job = self._sv.ui_data[mode].has_eligible_job
               local has_eligible_job = level >= (data.requirements.level or 1)

               if has_eligible_job ~= had_eligible_job then
                  has_changed = true
                  self._sv.ui_data[mode].has_eligible_job = has_eligible_job
               end
            end
         end
      end

      if has_changed then
         self.__saved_variables:mark_changed()
      end
   end
end

-- ---- V-1091: player_jobs_controller.lua 111-130; the alias's own entry instead of the whole count map --------------
local CRAFTER_ROLE = 'crafter'
local COMBAT_ROLE = 'combat'
function V._job_counts(orig, member_counts_fn)
   return function(self)
      -- a replaced get_job_member_counts may count differently: the original asks it
      if MPGate.latched() or self.get_job_member_counts ~= member_counts_fn then
         return orig(self)
      end
      local worker_count = 0
      local crafter_count = 0
      local fighter_count = 0
      local jobs = self._sv.jobs
      _count('v1091_calls')
      _receipt('v1091_fix')
      for job_name, job_info in pairs(jobs) do
         if job_info:has_members() then
            local roles = job_info:get_roles()
            -- V-1091: the alias's own entry, admitted exactly as get_job_member_counts admits it, without building the map
            local source = jobs[job_info:get_alias()]
            local count = (source and source:has_members() and source:get_num_members()) or 0
            if roles[CRAFTER_ROLE] then
               crafter_count = crafter_count + count
            elseif roles[COMBAT_ROLE] then
               fighter_count = fighter_count + count
            else
               worker_count = worker_count + count
            end
         end
      end
      return crafter_count, fighter_count, worker_count
   end
end

-- key, what the row says, and the install on the live classes (raises with the reason when a body is not pinned)
V.FIXES = {
   { key = 'v1021_fix', what = 'a fish trap recalculation reads the live trap map instead of a copy', ace = true, install = function()
        local F = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
        local T = radiant.mods.require('stonehearth.services.server.trapping.trapping_service')
        local getter = _pin(T.get_fish_traps_in_water, 'fish_getter', 'TrappingService.get_fish_traps_in_water')
        local orig = _pin(rawget(F, '_recalc_effective_water_volume'), 'fish_recalc', 'FishTrapComponent._recalc_effective_water_volume')
        V.orig.v1021_fix = orig
        F._recalc_effective_water_volume = V._fish_recalc(orig, getter)
     end },
   { key = 'v1027_fix', what = 'a removed storage is taken out of its own filter bucket only', ace = true, install = function()
        local R = radiant.mods.require('stonehearth_ace.services.server.inventory.restock_director')
        _pin(rawget(R, '_on_storage_added'), 'storage_added', 'RestockDirector._on_storage_added')
        local orig = _pin(rawget(R, '_on_storage_removed'), 'storage_removed', 'RestockDirector._on_storage_removed')
        V.orig.v1027_fix = orig
        R._on_storage_removed = V._storage_removed(orig)
     end },
   { key = 'v1079_fix', what = 'a renewable harvest reads its status text once', install = function()
        local A = radiant.mods.require('stonehearth.ai.actions.harvest_renewable_resource_adjacent')
        local C = radiant.mods.require('stonehearth.components.renewable_resource_node.renewable_resource_node_component')
        local getter = _pin(C.get_harvest_status_text, 'harvest_text', 'RenewableResourceNodeComponent.get_harvest_status_text')
        local orig = _pin(rawget(A, 'start'), 'harvest_start', 'HarvestRenewableResourceAdjacent.start')
        V.orig.v1079_fix = orig
        A.start = V._harvest_start(orig, getter)
     end },
   { key = 'v1084_fix', what = 'a target table is not marked changed when a target keeps its value', install = function()
        local TT = radiant.mods.require('stonehearth.components.target_tables.target_table')
        local orig = _pin(rawget(TT, 'set_value'), 'target_set', 'TargetTable.set_value')
        V.orig.v1084_fix = orig
        TT.set_value = V._target_set(orig)
     end },
   { key = 'v1088_fix', what = 'the build monitor checks for a missing material without building the remaining-cost map', ace = true, install = function()
        local M = radiant.mods.require('stonehearth.components.building2.building_monitor')
        local B = radiant.mods.require('stonehearth.components.building2.building')
        local getter = _pin(B.get_remaining_resource_cost, 'building_cost', 'Building.get_remaining_resource_cost')
        local orig = _pin(rawget(M, '_update_material_status'), 'monitor_status', 'BuildingMonitor._update_material_status')
        V.orig.v1088_fix = orig
        M._update_material_status = V._monitor_status(orig, getter)
     end },
   { key = 'v1090_fix', what = 'a job level event visits only the periodic modes that name the job', ace = true, install = function()
        local C = radiant.mods.require('stonehearth_ace.components.periodic_interaction.periodic_interaction_component')
        local orig = _pin(rawget(C, '_check_modes_for_valid_job_levels'), 'job_modes', 'PeriodicInteractionComponent._check_modes_for_valid_job_levels')
        V.orig.v1090_fix = orig
        C._check_modes_for_valid_job_levels = V._job_modes(orig)
     end },
   { key = 'v1091_fix', what = 'job counts are read without building the member-count map', install = function()
        local P = radiant.mods.require('stonehearth.services.server.job.player_jobs_controller')
        local J = radiant.mods.require('stonehearth.services.server.job.job_info_controller')
        _pin(J.has_members, 'info_has_members', 'JobInfoController.has_members')
        _pin(J.get_num_members, 'info_num_members', 'JobInfoController.get_num_members')
        _pin(J.get_alias, 'info_alias', 'JobInfoController.get_alias')
        local member_counts = _pin(P.get_job_member_counts, 'job_member_counts', 'PlayerJobsController.get_job_member_counts')
        local orig = _pin(rawget(P, 'get_worker_crafter_fighter_counts'), 'job_counts', 'PlayerJobsController.get_worker_crafter_fighter_counts')
        V.orig.v1091_fix = orig
        P.get_worker_crafter_fighter_counts = V._job_counts(orig, member_counts)
     end },
}

-- The fixes on ACE's own functions are installed only with ACE loaded; without it only the game's own three.
function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   local off = radiant.util.get_config('patches_enabled', true) == false
   for _, f in ipairs(V.FIXES) do
      if off then
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', f.key)
      elseif radiant.util.get_config(f.key, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', f.key, f.key)
      elseif f.ace and ace == false then
         log:always('PATCH %s SKIPPED (ACE is not loaded: nothing to change)', f.key)
      else
         local ok, err = pcall(f.install)
         if ok then
            log:always('PATCH %s INSTALLED (%s; MP runs the original)', f.key, f.what)
         else
            log:always('PATCH %s SKIPPED err=%s', f.key, tostring(err))
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('v1021', _c) end)
end

-- tests only
function V._reset()
   _installed = false
   V.orig = {}
   _delivered = {}
   for k in pairs(_c) do _c[k] = nil end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af9869f4
