--[[
   Vanilla server optimizations for happiness and restock actions.

   NOTE (2026-08-23): the restock target's live _find_path_to_item IS
   ACE's mixed-in body (ace_put_another_restockable_item_into_backpack_
   action.lua:70-218) -- the old "unmodified by ACE" claim was stale.
   The f52 wrap composes on top and delegates, so ordering is
   preserved; v280_census verifies the ACE base through the stored
   _sperf_old__find_path_to_item chain. Wrappers preserve output
   ordering and fail open when expected methods are unavailable.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v090'))

local V090 = {}

local _installed = false

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- V-1006 (kill switch v1006_fix=false, read at install): ACE's body ends at once without a backpack or with a full
-- one (ace_put_another_restockable_item_into_backpack_action.lua:71-81), and the fill sequence runs it up to seven
-- times per errand, so those calls go straight to it instead of first looking for an eligible candidate. early =
-- calls handed over so; terminal_prepass = the same calls counted while the switch is off.
V090.f52 = { early_on = true, early = 0, terminal_prepass = 0 }
local _f52 = V090.f52

-- Skip synchronous pathfinder runs that have no destination.
local function _f52_backpack_pathfinder_cap()
   local PutAnother = require 'stonehearth.ai.actions.put_another_restockable_item_into_backpack_action'
   assert(type(PutAnother._find_path_to_item) == 'function', '_find_path_to_item missing')
   assert(rawget(PutAnother, '_sperf_old__find_path_to_item') == nil, 'already patched')

   local exists = radiant.entities.exists

   PutAnother._sperf_old__find_path_to_item = PutAnother._find_path_to_item
   PutAnother._find_path_to_item = function(self, ai, entity, args)
      local backpack = ai.CURRENT.storage
      if not backpack or backpack.full then
         if _f52.early_on then
            _f52.early = _f52.early + 1
            return self:_sperf_old__find_path_to_item(ai, entity, args)
         end
         _f52.terminal_prepass = _f52.terminal_prepass + 1
      end
      -- Mirror ok_to_pickup (put_another...:167-177). If every candidate is
      -- rejected, the search has no destination and can return with a nil path.
      local ai_service = stonehearth.ai
      local self_reserved = ai.CURRENT.self_reserved
      local any = false
      for _, entry in ipairs(args.candidates) do
         local item = entry.entity or entry
         if exists(item)
               and not self_reserved[item:get_id()]
               and ai_service:can_acquire_ai_lease(item, entity, args.owner_player_id) then
            any = true
            break
         end
      end
      if not any then
         ai:set_debug_progress('no eligible candidates (sperf f52)')
         return
      end
      return self:_sperf_old__find_path_to_item(ai, entity, args)
   end
end

-- Stagger each citizen's first mood update by a deterministic entity-based
-- offset. The normal period is restored immediately, preserving later cadence
-- while avoiding a permanently synchronized timer cohort.
local function _dephase_jitter(entity, period)
   local id = entity and entity.get_id and entity:get_id() or 0
   return (id * 7919) % period
end

local function _e5b_happiness_dephase()
   local HappinessComponent = require 'stonehearth.components.happiness.happiness_component'
   assert(type(HappinessComponent._start_quick_update_timer) == 'function', '_start_quick_update_timer missing')
   assert(type(HappinessComponent._start_full_update_timer) == 'function', '_start_full_update_timer missing')
   assert(rawget(HappinessComponent, '_sperf_old__start_full_update_timer') == nil, 'already patched')

   HappinessComponent._sperf_old__start_quick_update_timer = HappinessComponent._start_quick_update_timer
   HappinessComponent._start_quick_update_timer = function(self)
      if self._quick_update_period and not rawget(self, '_sperf_quick_jittered') then
         rawset(self, '_sperf_quick_jittered', true)
         local orig = self._quick_update_period
         self._quick_update_period = orig + _dephase_jitter(self._entity, orig)
         self:_sperf_old__start_quick_update_timer()
         self._quick_update_period = orig
         return
      end
      return self:_sperf_old__start_quick_update_timer()
   end

   HappinessComponent._sperf_old__start_full_update_timer = HappinessComponent._start_full_update_timer
   HappinessComponent._start_full_update_timer = function(self)
      if self._full_update_period and not rawget(self, '_sperf_full_jittered') then
         rawset(self, '_sperf_full_jittered', true)
         local orig = self._full_update_period
         self._full_update_period = orig + _dephase_jitter(self._entity, orig)
         self:_sperf_old__start_full_update_timer()
         self._full_update_period = orig
         return
      end
      return self:_sperf_old__start_full_update_timer()
   end
end

-- Track happiness dirty state per entity through read-through proxies.
local function _e5_happiness_dirty_flags()
   local HappinessComponent = require 'stonehearth.components.happiness.happiness_component'
   assert(type(HappinessComponent.get_category_data) == 'function', 'get_category_data missing')
   assert(rawget(HappinessComponent, '_sperf_old_get_category_data') == nil, 'already patched')

   HappinessComponent._sperf_old_get_category_data = HappinessComponent.get_category_data
   HappinessComponent.get_category_data = function(self, category_name)
      local proxies = rawget(self, '_sperf_category_proxies')
      if not proxies then
         proxies = {}
         rawset(self, '_sperf_category_proxies', proxies)
      end
      local proxy = proxies[category_name]
      if proxy then
         return proxy
      end
      local shared = self:_sperf_old_get_category_data(category_name)
      if not shared then
         return shared   -- invalid category: preserve the original nil
      end
      proxy = setmetatable({}, { __index = shared })
      proxies[category_name] = proxy
      return proxy
   end
end

function V090.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('v0.9.0 bundle installing (%s)', tostring(ctx))
   _fix('f52_backpack_pathfinder_cap', _f52_backpack_pathfinder_cap)
   if radiant.util.get_config('v1006_fix', true) == false then
      _f52.early_on = false
      log:always('PATCH v1006_fix SKIPPED (kill switch mods.aoc.v1006_fix=false)')
   else
      log:always('PATCH v1006_fix INSTALLED (a restock pickup step without a backpack or with a full one goes straight to ACE\'s own early answer; no candidate is looked up first)')
   end
   pcall(function() require('lib.perf_counters').register('v1006', _f52) end)
   -- disable_e5 provides an A/B control for the happiness dirty-flag bundle.
   if radiant.util.get_config('disable_e5', false) == true then
      log:always('PATCH e5_happiness_dirty_flags SKIPPED (disabled via config for diagnostics)')
   else
      _fix('e5_happiness_dirty_flags', _e5_happiness_dirty_flags)
      -- The dephasing helper is only valid with the dirty-flag patch.
      _fix('e5b_happiness_dephase', _e5b_happiness_dephase)
   end
end

return V090
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fef19255
