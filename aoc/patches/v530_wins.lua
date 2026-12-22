--[[
   ACE correctness fixes for buff removal and restock logging.

   Buff cleanup completes only the known nil-JSON tail and rethrows unrelated
   errors unchanged. The restock replica removes eager disabled-log arguments
   while preserving decisions, ordering, and enabled output.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v530'))

local V530 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _z45_remove_buff_guard()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, _aoc_pin_name), require('lib.ace_version').why(_aoc_pin_name))
   local BuffsComponent = require 'stonehearth.components.buffs.buffs_component'
   assert(type(BuffsComponent.remove_buff) == 'function', 'remove_buff missing')

   local old_remove = BuffsComponent.remove_buff
   BuffsComponent.remove_buff = function(self, uri, remove_all_stacks, ignore_wound_check, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      -- Log the recognized error and propagate all others unchanged.
      local ok, err = pcall(old_remove, self, uri, remove_all_stacks, ignore_wound_check, ...)
      if ok then
         return
      end
      local errS = tostring(err)
      -- Resume from the correct tail depending on whether mark_changed ran.
      local at491 = errS:find('ace_buffs_component.lua:491', 1, true)
      local at500 = errS:find('ace_buffs_component.lua:500', 1, true)
      if at491 or at500 then
         log:always('z45: completed remove_buff cleanup for %s (JSON missing; ACE line %s)',
            tostring(uri), at491 and '491' or '500')
         local okR, rErr = pcall(function()
            if at491 then
               self.__saved_variables:mark_changed()
            end
            radiant.events.trigger_async(self._entity, 'stonehearth:buff_removed', {
               uri = uri,
               category = nil,
            })
            if uri == 'stonehearth:buffs:sleeping' then
               stonehearth.ai:reconsider_entity(self._entity, 'woke up')
            end
         end)
         if not okR then
            RF.once('v530.z45_resume', rErr)
         end
         return
      end
      -- Rethrow unrelated errors without changing their contract.
      error(errS, 0)
   end
end

-- ACE RestockDirector replica without two eager O(n) debug arguments. Install
-- before the call counter so the active replica remains measured.
local function _z46_restock_log_strip()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, _aoc_pin_name), require('lib.ace_version').why(_aoc_pin_name))
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector is missing')
   assert(type(RD._get_next_restockable_item) == 'function', '_get_next_restockable_item is missing')
   assert(type(RD._eval_item_for_restocking) == 'function', '_eval_item_for_restocking is missing')
   assert(type(RD._rate_item) == 'function', '_rate_item is missing')
   assert(rawget(RD, '_sperf_z40') == nil, 'z46 must be installed before z40')
   assert(rawget(RD, '_sperf_z46') == nil, 'already patched')
   RD._sperf_z46 = true

   -- Preserve the ACE restock_director.lua:611-694 body.
   -- Only the debug calls at :673 and :680 are omitted.
   RD._get_next_restockable_item = function(self)
      local primary_item, hq_item_for_lq, lq_item_for_hq
      local requeuable_items = {}
      local temp_failed = {}
      while self._restockable_high_quality_items_queue:get_size() > 0 do
         local _, item = self._restockable_high_quality_items_queue:top()
         self._restockable_high_quality_items_queue:pop()

         local best_storage, filter_fn = self:_eval_item_for_restocking(item, true, requeuable_items)
         if best_storage then
            primary_item = { item, best_storage, filter_fn }
            break
         end

         if not hq_item_for_lq then
            best_storage, filter_fn = self:_eval_item_for_restocking(item, false, temp_failed)
            if best_storage then
               hq_item_for_lq = { item, best_storage, filter_fn }
            end
         end
      end

      if not primary_item then
         while self._restockable_items_queue:get_size() > 0 do
            local _, item = self._restockable_items_queue:top()
            self._restockable_items_queue:pop()

            local best_storage, filter_fn = self:_eval_item_for_restocking(item, true, requeuable_items)
            if best_storage then
               primary_item = { item, best_storage, filter_fn }
               break
            end

            if not lq_item_for_hq then
               best_storage, filter_fn = self:_eval_item_for_restocking(item, false, temp_failed)
               if best_storage then
                  lq_item_for_hq = { item, best_storage, filter_fn }
               end
            end
         end
      end

      if not primary_item then
         if hq_item_for_lq then
            primary_item = hq_item_for_lq
            local id = hq_item_for_lq[1]:get_id()
            requeuable_items[id] = nil
            temp_failed[id] = nil
         elseif lq_item_for_hq then
            primary_item = lq_item_for_hq
            local id = lq_item_for_hq[1]:get_id()
            requeuable_items[id] = nil
            temp_failed[id] = nil
         end
      end

      for id, item in pairs(temp_failed) do
         self._reconsidering_items[id] = nil
         self._failed_items[id] = item
         requeuable_items[id] = nil
      end

      for id, item in pairs(requeuable_items) do
         local rating = self:_rate_item(item)
         if self._item_quality_cache[id] then
            self._reconsider_high_quality_items_queue:push(rating, item)
         else
            self._reconsider_items_queue:push(rating, item)
         end
         self._reconsidering_items[id] = item
      end

      if primary_item then
         return unpack(primary_item)
      end
   end
end

-- Capture the otherwise discarded global population listener during the
-- synchronous activate call and release it through the composed destroy path.
-- V-302 adoption (current manifest z47): the destroy-name assert at
-- the old :209 followed the sentinel and activate mutations; it now
-- runs in PREFLIGHT, and every slot is written via t:mut.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'
local RH = require 'lib.retired_handles'

-- V-770 (v770_fix): detach the captured handles first (a re-entrant activate keeps its new ones), release each through
-- lib.retired_handles (a destroy that throws is kept for retry) and log only confirmed releases.
V530.v770 = false
function V530._z47_release(self)
   local hs = rawget(self, '_sperf_v030_handles')
   if type(hs) ~= 'table' then return 0, 0 end
   self._sperf_v030_handles = nil
   local done = 0
   for i = 1, #hs do
      if RH.release(hs[i], 'z47.population') then done = done + 1 end
   end
   log:always('z47: removed %d of %d global entity_destroyed listeners during population teardown%s', done, #hs,
      done < #hs and (' (' .. (#hs - done) .. ' kept for retry)') or '')
   return done, #hs - done
end
-- the body before V-770 (v770_fix=false)
function V530._z47_release_stock(self)
   local hs = rawget(self, '_sperf_v030_handles')
   if type(hs) == 'table' then
      for i = 1, #hs do
         pcall(function() hs[i]:destroy() end)
      end
      self._sperf_v030_handles = nil
      log:always('z47: removed %d global entity_destroyed listeners during population teardown', #hs)
   end
end

local function _z47_body(t)
   local PopulationFaction = radiant.mods.require('stonehearth.services.server.population.population_faction')
   local dname = 'destroy'
   if type(rawget(PopulationFaction, 'destroy')) ~= 'function'
         and type(PopulationFaction.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   t:preflight(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      assert(info and require('lib.ace_version').known(info.version, 'z47_population_global_listener'), require('lib.ace_version').why('z47_population_global_listener'))
      assert(type(PopulationFaction) == 'table', 'PopulationFaction class is missing')
      assert(type(PopulationFaction.activate) == 'function', 'activate is missing')
      assert(type(PopulationFaction._ace_old_activate) == 'function', 'ACE wrapper chain is missing')
      assert(rawget(PopulationFaction, '_sperf_z47') == nil, 'already patched')
      assert(type(PopulationFaction[dname]) == 'function', 'destroy and __user_destroy are both missing')
   end)
   t:mut(PopulationFaction, '_sperf_z47', true)

   local old_activate = PopulationFaction.activate
   t:mut(PopulationFaction, 'activate', function(self, ...)
      local old_listen = radiant.events.listen
      local captured = {}
      radiant.events.listen = function(obj, event, ...)
         local h = old_listen(obj, event, ...)
         local pop = rawget(_G, 'stonehearth') and stonehearth.population
         if pop and obj == pop
               and event == 'stonehearth:population:entity_destroyed' then
            captured[#captured + 1] = h
         end
         return h
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      -- CT.call keeps where a failing activate raised its error (lib/carry_trace.lua)
      local rets = require('lib.carry_trace').call(old_activate, self, ...)
      radiant.events.listen = old_listen
      if #captured > 0 then
         self._sperf_v030_handles = captured
      end
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2, rets.n)
   end)

   local old_destroy = PopulationFaction[dname]
   t:mut(PopulationFaction, dname, function(self, ...)
      if V530.v770 then
         V530._z47_release(self)
      else
         V530._z47_release_stock(self)
      end
      return old_destroy(self, ...)
   end)
   t:fault('after_z47')
end

local _z47_ddname = 'destroy'
pcall(function()
   local PF = radiant.mods.require('stonehearth.services.server.population.population_faction')
   if type(rawget(PF, 'destroy')) ~= 'function' and type(PF.__user_destroy) == 'function' then
      _z47_ddname = '__user_destroy'
   end
end)
local _z47_is_stock, _z47_is_installed, _z47_mutant = REG.slot_probes({
   { path = 'stonehearth.services.server.population.population_faction',
     sentinels = { '_sperf_z47' },
     methods = { 'activate', _z47_ddname },
     -- v310._z9 (default-on) wraps the same destroy slot; its sentinel
     -- explains a non-stock slot in matrix boots.
     allow_owner_sentinels = { '_sperf_z9' } },
}, 'v530_z47')
REG.add{
   name = 'v530_z47',
   body = _z47_body,
   faults = { 'after_z47' },
   is_stock = _z47_is_stock,
   is_installed = _z47_is_installed,
   mutant = _z47_mutant,
}

function V530.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   _fix('z45_remove_buff_guard', _z45_remove_buff_guard)
   _fix('z46_restock_log_strip', _z46_restock_log_strip)
   do
      local okZ47, errZ47 = false, 'matrisen ager installen (v302_matrix pa)'
      if REG.owner_installs_enabled() then okZ47, errZ47 = TXN.run('v530_z47', _z47_body) end
      if okZ47 then
         V530.v770 = radiant.util.get_config('v770_fix', true) ~= false
         log:always('PATCH z47_population_global_listener INSTALLED')
         log:always('PATCH v770_z47 %s', V530.v770 and 'INSTALLED (population: a listener whose destroy threw is kept for retry)'
            or 'SKIPPED (kill switch mods.aoc.v770_fix=false)')
      else
         log:always('PATCH z47_population_global_listener SKIPPED err=%s', tostring(errZ47))
      end
   end
end

return V530
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 646802e6
