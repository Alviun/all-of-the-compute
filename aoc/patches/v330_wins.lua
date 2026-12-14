--[[
   Wilderness relevance gating and controller cleanup.

   The optional gate skips only structurally irrelevant entities. Empty median
   keys, delayed score timers, and private crafting task groups are released
   according to their original ownership order.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v330'))

local V330 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   z13_gate_on = 0,          -- 1 while the gate is active
   z13_gated_out = 0,        -- entities denied a retained entry and listener
   z13_passed = 0,           -- entities passed to the original method
   z14_medians_removed = 0,  -- stale medians removed
   z15_timers_freed = 0,
   z17_taskgroups_freed = 0,
   z17_failed = 0,           -- must remain zero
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
-- Skip structurally irrelevant wilderness-signal entities before they create
-- saved zero entries and listeners. Zero-valued wilderness components remain eligible.
-- =========================================================================
local function _z13_wilderness_gate()
   -- Enabled for locked vanilla+ACE; config can disable it for runtime mixin mods.
   -- Preserve the config caller frame.
   -- Default off until the compatibility matrix is complete.
   local enabled = radiant.util.get_config('z13_wilderness_gate', false)
   if enabled ~= true then
      log:always('z13 gate disabled by config; census remains in shadow mode')
      return
   end

   local WSC = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
   assert(type(WSC) == 'table', 'WildernessSignalComponent class is missing')
   assert(type(WSC._add_entity) == 'function', '_add_entity is missing')
   assert(rawget(WSC, '_sperf_z13') == nil, 'already patched')

   local wu = radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util')
   assert(type(wu) == 'table' and type(wu.default_catalog_fn) == 'function', 'wilderness_util is missing')
   WSC._sperf_z13 = true

   -- Keep this predicate identical to the census implementation.
   local function _can_ever_contribute(entity)
      if entity:get_component('stonehearth:build2:structure') then
         return true
      end
      if entity:get_component('stonehearth_ace:wilderness') then
         return true   -- Keep the carrier regardless of its current value.
      end
      local cd = wu.default_catalog_fn(entity:get_uri())
      return (cd and (cd.player_id == 'animals' or cd.category == 'plants')) == true
   end

   local old_add_entity = WSC._add_entity
   WSC._add_entity = function(self, entity_id, entity)
      local ok, keep = pcall(_can_ever_contribute, entity)
      if not ok then
         RF.once('v330.z13_predicate', keep)
      end
      if ok and not keep then
         _c.z13_gated_out = _c.z13_gated_out + 1
         -- Preserve the return contract: a gated zero-value entity would not
         -- change the aggregate, so return false (:186-191).
         return false
      end
      -- Predicate errors fall back to the original path.
      _c.z13_passed = _c.z13_passed + 1
      return old_add_entity(self, entity_id, entity)
   end

   _c.z13_gate_on = 1
   log:always('z13 wilderness gate enabled; ineligible entities receive no entry or listener')
end

-- =========================================================================
-- Remove a median key when its final contributor disappears. Native string-map
-- methods are exposed through userdata indexing, not rawget.
-- =========================================================================
-- V-1024: the i-th smallest value of a 1..5 histogram (h5 is what remains)
local function _hist_nth(i, h1, h2, h3, h4)
   if i <= h1 then return 1 end
   i = i - h1
   if i <= h2 then return 2 end
   i = i - h2
   if i <= h3 then return 3 end
   i = i - h3
   if i <= h4 then return 4 end
   return 5
end

local function _z14_median_removal()
   local PSD = radiant.mods.require('stonehearth.services.server.score.player_score_data')
   assert(type(PSD) == 'table', 'PlayerScoreData class is missing')
   assert(type(PSD._update_median) == 'function', '_update_median is missing')
   assert(rawget(PSD, '_sperf_z14') == nil, 'already patched')
   PSD._sperf_z14 = true

   PSD._update_median = function(self, entity, category_name, reason)
      -- Preserve :124-138.
      local pop = stonehearth.population:get_population(entity)
      if not pop then
         return
      end
      local citizens = pop:get_citizens()
      -- V-1024: the integers 1..5 are counted; another number turns the counts into the array; anything else rescans
      local h1, h2, h3, h4, h5, hn = 0, 0, 0, 0, 0, 0
      local array, exotic = nil, false
      for id, citizen in citizens:each() do
         local contrib = self._contributing_entities[id]
         local category = contrib and contrib[category_name]
         local value = category and category[reason]
         if value then
            if value == 1 and not array then h1 = h1 + 1
            elseif value == 2 and not array then h2 = h2 + 1
            elseif value == 3 and not array then h3 = h3 + 1
            elseif value == 4 and not array then h4 = h4 + 1
            elseif value == 5 and not array then h5 = h5 + 1
            elseif type(value) == 'number' and value == value then
               if not array then
                  array = {}
                  for v, k in ipairs({ h1, h2, h3, h4, h5 }) do
                     for _ = 1, k do array[#array + 1] = v end
                  end
               end
               table.insert(array, value)
            else
               exotic = true
               break
            end
            hn = hn + 1
         end
      end
      if exotic then
         array = {}
         for id, citizen in citizens:each() do
            local contrib = self._contributing_entities[id]
            local category = contrib and contrib[category_name]
            local value = category and category[reason]
            if value then
               table.insert(array, value)
            end
         end
         hn = #array
      end
      -- Preserve :140-153 and add the empty-set branch.
      if hn > 0 then
         local median_value = 1
         if array then
            table.sort(array)
            local count = #array
            if math.fmod(count, 2) == 0 then
               median_value = (array[count/2] + array[(count/2)+1] ) / 2
            else
               median_value = array[math.ceil(count/2)]
            end
         else
            local count = hn
            if math.fmod(count, 2) == 0 then
               median_value = (_hist_nth(count/2, h1, h2, h3, h4) + _hist_nth((count/2)+1, h1, h2, h3, h4) ) / 2
            else
               median_value = _hist_nth(math.ceil(count/2), h1, h2, h3, h4)
            end
         end
         self._sv.median:add(category_name, median_value)
      else
         -- Remove the stale key idempotently when the contributor set is empty.
         if self._sv.median:contains(category_name) then
            self._sv.median:remove(category_name)
            _c.z14_medians_removed = _c.z14_medians_removed + 1
         end
      end
   end
end

-- =========================================================================
-- Extend the existing PlayerScoreData teardown wrapper to destroy its delayed
-- mark_changed timer before the controller is retired.
-- V-302 adoption (current manifest z15): the destroy-name resolution
-- and its assert now run in PREFLIGHT before the sentinel mutation
-- (the flagged throw point previously followed it), and every slot is
-- written via t:mut. Preflight keeps the z6 dependency: the wrapped
-- destroy is v290_z6's wrapper, so the registry must install v290_z6
-- earlier in the same VM (registration order guarantees it).
-- =========================================================================
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _z15_body(t)
   local PSD = radiant.mods.require('stonehearth.services.server.score.player_score_data')
   -- A prior wrapper may expose destroy under either supported name.
   local dname = 'destroy'
   if type(rawget(PSD, 'destroy')) ~= 'function' and type(PSD.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   t:preflight(function()
      assert(rawget(PSD, '_sperf_z6') == true, 'z6 (v290) must be installed first')
      assert(rawget(PSD, '_sperf_z15') == nil, 'already patched')
      assert(type(PSD[dname]) == 'function', 'no destroy method is available to wrap')
   end)
   t:mut(PSD, '_sperf_z15', true)

   local old_destroy = PSD[dname]
   t:mut(PSD, dname, function(self, ...)
      local tm = rawget(self, '_score_update_timer')
      if tm then
         local ok = pcall(function() tm:destroy() end)
         if ok then
            rawset(self, '_score_update_timer', nil)
            _c.z15_timers_freed = _c.z15_timers_freed + 1
         end
      end
      return old_destroy(self, ...)
   end)
   t:fault('after_z15')
end

local _z15_ddname = 'destroy'
pcall(function()
   local PSD = radiant.mods.require('stonehearth.services.server.score.player_score_data')
   if type(rawget(PSD, 'destroy')) ~= 'function' and type(PSD.__user_destroy) == 'function' then
      _z15_ddname = '__user_destroy'
   end
end)
local _z15_is_stock, _z15_is_installed, _z15_mutant = REG.slot_probes({
   { path = 'stonehearth.services.server.score.player_score_data',
     sentinels = { '_sperf_z15' },
     methods = { _z15_ddname },
     -- Stacked on z6: with z6 live the destroy slot legitimately
     -- differs from the freeze snapshot; z6's sentinel explains it.
     allow_owner_sentinels = { '_sperf_z6' } },
}, 'v330_z15')
REG.add{
   name = 'v330_z15',
   body = _z15_body,
   faults = { 'after_z15' },
   is_stock = _z15_is_stock,
   is_installed = _z15_is_installed,
   mutant = _z15_mutant,
}

-- =========================================================================
-- Destroy the private crafting TaskGroup after orchestrator cleanup succeeds.
-- Count only successful teardown.
-- =========================================================================
local function _z17_orchestrator_taskgroup()
   local CIO = radiant.mods.require('stonehearth.services.server.town.orchestrators.craft_items_orchestrator')
   assert(type(CIO) == 'table', 'CraftItemsOrchestrator class is missing')
   assert(rawget(CIO, '_sperf_z17') == nil, 'already patched')

   local dname = 'destroy'
   if type(rawget(CIO, 'destroy')) ~= 'function' and type(CIO.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = CIO[dname]
   assert(type(old_destroy) == 'function', 'destroy and __user_destroy are both missing')
   CIO._sperf_z17 = true

   CIO[dname] = function(self, ...)
      -- Destroy the group last because original cleanup can still access its tasks.
      local ret = old_destroy(self, ...)
      local tg = rawget(self, '_task_group')
      if tg then
         local ok = pcall(function() tg:destroy() end)
         if ok then
            rawset(self, '_task_group', nil)
            _c.z17_taskgroups_freed = _c.z17_taskgroups_freed + 1
         else
            _c.z17_failed = _c.z17_failed + 1
            log:always('Z17 TaskGroup destroy failed; retaining the handle')
         end
      end
      return ret
   end
end

function V330.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.33.0 bundle installing (%s)', tostring(ctx))
   if rawget(_G, 'stonehearth_ace') then
      _fix('z13_wilderness_gate', _z13_wilderness_gate)
   else
      log:always('PATCH z13_wilderness_gate SKIPPED (ACE not present)')
   end
   _fix('z14_median_removal', _z14_median_removal)
   do
      local okZ15, errZ15 = false, 'matrisen ager installen (v302_matrix pa)'
      if REG.owner_installs_enabled() then okZ15, errZ15 = TXN.run('v330_z15', _z15_body) end
      if okZ15 then
         log:always('PATCH z15_score_timer_residual INSTALLED')
      else
         log:always('PATCH z15_score_timer_residual SKIPPED err=%s', tostring(errZ15))
      end
   end
   _fix('z17_orchestrator_taskgroup', _z17_orchestrator_taskgroup)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v330', _c)
   end)
end

return V330
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37207ece
