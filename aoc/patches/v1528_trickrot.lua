--[[
   V-1528 Candledark's trick passes over food that has no decay stages (gate v1528_fix, default on; kill switch
   mods.aoc.v1528_fix=false; server, with ACE; MPGate first).

   ACE's Candledark «tricked» encounter (script_encounters/candledark/tricked_script.lua:124-137) makes the town's food
   of a material decay a stage through the food decay service's debug_decay_to_next_stage
   (food_decay_service.lua:311-329), which walks the item's decay_stages (:320). The game's rotten foods
   (rotten_jerky, rotten_basket and the others) carry food decay data with only initial_decay and no stages, so
   pairs(nil) stops the trick part-way (diagnostics cf048ba9: 6 errors at 4 installs to 0.98.8).

   Fix: a wrapper on the live service instance's debug_decay_to_next_stage (ACE's file overrides the game's): an item
   whose food decay data has no decay_stages does not decay a stage (false, as for an item the service does not
   track); every other item runs ACE's body. MP runs ACE's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1528'))
local _installed = false
local _c = { calls = 0, no_stages = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'FoodDecayService', 'debug_decay_to_next_stage', { 'stonehearth_ace/services/server/food_decay/food_decay_service.lua' }, 311, 329, '1bb54e2b:885' }

function V._make(old, get_entity_data)
   return function(self, entity, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, entity, ...)
      end
      _c.calls = _c.calls + 1
      local tuning = entity and entity:is_valid() and get_entity_data(entity, 'stonehearth:food_decay') or nil
      if tuning ~= nil and type(tuning.decay_stages) ~= 'table' then
         _c.no_stages = _c.no_stages + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1528 DELIVERED #1 food without decay stages was passed over by a forced decay step')
         end
         return false
      end
      return old(self, entity, ...)
   end
end

function V._install(svc, matches, get_entity_data)
   if type(svc) ~= 'table' then error('food decay service missing', 0) end
   if rawget(svc, '_aoc_v1528') ~= nil then error('already patched', 0) end
   local fn = svc.debug_decay_to_next_stage
   local ok, got = matches(fn, V.PIN)
   if not ok then error('debug_decay_to_next_stage is not ACE\'s pinned body: ' .. tostring(got), 0) end
   if type(get_entity_data) ~= 'function' then error('radiant.entities.get_entity_data missing', 0) end
   rawset(svc, '_aoc_v1528', true)
   rawset(svc, 'debug_decay_to_next_stage', V._make(fn, get_entity_data))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1528_fix', true) == false then
      log:always('PATCH v1528_fix SKIPPED (kill switch mods.aoc.v1528_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(rawget(_G, 'stonehearth') and stonehearth.food_decay, require('patches.v098_lazy_matmap').matches,
         function(e, key) return radiant.entities.get_entity_data(e, key, false) end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1528', _c) end) end
   log:always('PATCH v1528_fix %s', ok and 'INSTALLED (a forced decay step passes over food without decay stages; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d5a4a8ee
