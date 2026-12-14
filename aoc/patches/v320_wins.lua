--[[
   Read-only wilderness-signal relevance census.

   The census classifies every entity/signal pair while always executing the
   original method. Zero-valued wilderness components remain potentially
   relevant because their value can change later.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v320'))

local V320 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   z12_values_set = 0,      -- _set_entity_value calls that create retained entries
   z12_structural_zero = 0, -- entities the gate would skip
   z12_kept = 0,            -- entities the gate would retain
   z12_pets_saved = 0,      -- zero-valued component carriers retained for recovery
   z12_predicate_err = 0,   -- must remain zero
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _z12_wilderness_census()
   local WSC = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
   assert(type(WSC) == 'table', 'WildernessSignalComponent class is missing')
   assert(type(WSC._set_entity_value) == 'function', '_set_entity_value is missing')
   assert(rawget(WSC, '_sperf_z12') == nil, 'already patched')

   local wu = radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util')
   assert(type(wu) == 'table', 'wilderness_util is missing')
   assert(type(wu.default_catalog_fn) == 'function', 'default_catalog_fn is missing')
   WSC._sperf_z12 = true

   -- Match ACE has_wilderness_value (:75-91) without testing the current value.
   -- True means the entity can contribute later and must remain eligible.
   local function _can_ever_contribute(entity)
      if entity:get_component('stonehearth:build2:structure') then
         return true, false
      end
      local comp = entity:get_component('stonehearth_ace:wilderness')
      if comp then
         -- Keep wilderness components even at zero so converted pets can recover.
         local v = comp.get_wilderness_value and comp:get_wilderness_value()
                     or (comp.get_data and comp:get_data() and comp:get_data().wilderness_value)
         return true, (v == 0)
      end
      local cd = wu.default_catalog_fn(entity:get_uri())
      if cd and (cd.player_id == 'animals' or cd.category == 'plants') then
         return true, false
      end
      return false, false
   end

   local old_set = WSC._set_entity_value
   WSC._set_entity_value = function(self, entity, value)
      _c.z12_values_set = _c.z12_values_set + 1
      local ok, keep, is_zero_pet = pcall(_can_ever_contribute, entity)
      if not ok then
         RF.once('v320.z12_predicate', keep)
      end
      if ok then
         if keep then
            _c.z12_kept = _c.z12_kept + 1
            if is_zero_pet then
               _c.z12_pets_saved = _c.z12_pets_saved + 1
            end
         else
            _c.z12_structural_zero = _c.z12_structural_zero + 1
         end
      else
         _c.z12_predicate_err = _c.z12_predicate_err + 1
      end
      -- Census only: always run the original implementation unchanged.
      return old_set(self, entity, value)
   end

   log:always('z12 census armed (shadow mode; behavior unchanged)')
end

function V320.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.32.0 bundle installing (%s)', tostring(ctx))
   -- ACE-only; vanilla has neither this component nor trapping grounds.
   -- This census runs only during diagnostics.
   if not require('lib.telemetry_gate').enabled() then
      log:always('PATCH z12_wilderness_census SKIPPED (disabled via config telemetry_enabled)')
   elseif rawget(_G, 'stonehearth_ace') then
      _fix('z12_wilderness_census', _z12_wilderness_census)
   else
      log:always('PATCH z12_wilderness_census SKIPPED (ACE not present)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v320', _c)
   end)
end

return V320
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bdb99d87
