--[[
   V-1481 A worker choosing a restock errand makes no new closure per choice (kill switch v1481_fix, default on; server;
   MPGate first; ACE only; live switch). Codex G-1391 (research/steady_server_sweep_20261129/economy.md A).

   ACE's RestockDirector:take_errand_to_consider (restock_director.lua:141-189) builds `consider_errand` (:146-165), a
   closure over the entity, its place and the running best id/score, every time a worker asks, also when no errand
   comes of it (7 305 and 14 331 asks in two control runs, most of them without an errand). The replica below is :141-189
   line for line with that closure turned into one function made once: it takes the same values as arguments and gives
   the running best id/score back. The order of the errands (pairs over self._errands), the lease test, the validity
   check, its pruning of failed errands while the walk goes on, the reach test, the rating, the strict `>` and the lease
   it writes are the shipped ones. Only while the live method is ACE's pinned body; anything else keeps the original.
]]

local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1481'))
local _installed = false
local _c = { calls = 0, mp = 0, live_off = 0 }
V.counters = _c

local CLASS = 'stonehearth_ace.services.server.inventory.restock_director'; V.PIN_23B = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 150, 199, '58e37fd3:1984' }; V._stamp = false
V.PIN = { 'stonehearth_ace/services/server/inventory/restock_director.lua', 141, 189, '4f2681cd:1850' }   -- ACE 0.9.6.22b-0.9.6.23

-- :146-165 as a function: the closure's upvalues are arguments, the running best pair comes back. ACE 0.9.6.23b (150-199) adds one line first, the last-consider stamp: V._stamp
local function _consider(self, entity, entity_location, now, errand_id, errand, best_errand_id, best_score)
   local is_leased = errand.executor and errand.executor ~= entity and (not errand.lease_expiry or errand.lease_expiry > now())
   if not is_leased then
      -- Must check validity first, since if the item is no longer in the world, the errand will never match and will hang around forever.
      if self:_is_errand_valid(errand_id, errand) then
         -- Errands can become invalid if topology or items have changed since they were created, so prune them while we are here.
         if self:_are_reachable(errand.main_item, entity) then
            -- The entity can reach the item, and therefore also the storage. This errand is valid for this executor.
            local score = self:_rate_errand_for_entity_location(errand, entity_location)
            if not best_errand_id or score > best_score then
               best_errand_id = errand_id
               best_score = score
            end
         end
      else
         self:_on_errand_failed(errand_id)
      end
   end
   return best_errand_id, best_score
end

-- :141-189 without the closure
function V._replica(self, entity, maybe_errand_id)
   if V._stamp then self._last_consider_time = stonehearth.calendar:get_elapsed_time() end; local now = radiant.gamestate.now
   local lease_ms = stonehearth.constants.inventory.restock_director.ERRAND_CONSIDER_LEASE_DURATION_MS
   local entity_location = radiant.entities.get_world_location(entity)

   local best_errand_id, best_score
   if maybe_errand_id then
      -- Asking for a specific errand.
      local errand = self._errands[maybe_errand_id]
      if not errand then
         return nil
      end
      best_errand_id, best_score = _consider(self, entity, entity_location, now, maybe_errand_id, errand, best_errand_id, best_score)
   else
      -- Asking us to choose the errand.
      for errand_id, errand in pairs(self._errands) do
         best_errand_id, best_score = _consider(self, entity, entity_location, now, errand_id, errand, best_errand_id, best_score)
      end
   end

   if best_errand_id then
      local errand = self._errands[best_errand_id]
      errand.executor = entity
      errand.lease_expiry = now() + lease_ms
      return best_errand_id, errand, best_score
   else
      return nil
   end
end

function V._wrap(orig)
   return function(self, entity, maybe_errand_id, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, entity, maybe_errand_id, ...)
      end
      if not LiveSwitch.on('v1481_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, entity, maybe_errand_id, ...)
      end
      _c.calls = _c.calls + 1
      return V._replica(self, entity, maybe_errand_id)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'RestockDirector missing')
   assert(rawget(C, '_aoc_v1481_installed') == nil, 'already patched')
   local orig = C.take_errand_to_consider
   local TIG = require('patches.thought_icon_guard'); local ok, why = TIG._matches(orig, pin); V._stamp = false; if not ok and pin == V.PIN then ok, why = TIG._matches(orig, V.PIN_23B); V._stamp = ok == true end
   assert(ok, 'take_errand_to_consider is not the pinned ACE body: ' .. tostring(why))
   local L = stonehearth.constants.inventory.restock_director.ERRAND_CONSIDER_LEASE_DURATION_MS
   assert(type(L) == 'number', 'ERRAND_CONSIDER_LEASE_DURATION_MS missing')
   rawset(C, '_aoc_v1481_installed', true)
   C.take_errand_to_consider = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1481_fix', true) == false then
      log:always('PATCH v1481_fix SKIPPED (kill switch mods.aoc.v1481_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V._install(radiant.mods.require(CLASS))
   end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1481', _c) end)
      LiveSwitch.register('v1481_fix', true)
   end
   log:always('PATCH v1481_fix %s', ok and 'INSTALLED (a restock errand is chosen without a new closure per ask)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a7957a7c
