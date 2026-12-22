-- Server fixes for road bonuses, fuel reservations and AI resource cleanup.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v570'))

local V570 = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local _installed = false
local _c = {
   v069_gated = 0,
   v069_scheduled = 0,
   v124_normalized = 0,
   v144_missing = 0,
   v144_queried = 0,
   v145_cleaned = 0,
}

local ROAD_URI = 'stonehearth:build:prototypes:road'
local STRUCTURE_URI = 'stonehearth:build2:entities:structure'

local function _patch_town_bonus(class_path, marker)
   local TB = radiant.mods.require(class_path)
   assert(type(TB) == 'table', class_path .. ' is missing')
   assert(type(TB.activate) == 'function', 'activate is missing')
   assert(type(TB._process_entity_if_its_a_road) == 'function',
      '_process_entity_if_its_a_road is missing')
   assert(rawget(TB, marker) == nil, 'already patched')
   -- Only replace the ACE implementation.
   assert(type(debug) == 'table' and type(debug.getinfo) == 'function',
      'debug.getinfo otillganglig -- bodyguard omojlig')
   local gi = debug.getinfo(TB.activate, 'S')
   assert(string.find(tostring(gi.source), 'town_bonus', 1, true) ~= nil,
      'activate has an unexpected implementation: ' .. tostring(gi.source))
   TB[marker] = true

   TB.activate = function(self)
      -- Preserve the delayed road check but skip unrelated entities.
      self._sperf_road_listener = radiant.events.listen(radiant, 'radiant:entity:post_create', function(e)
         local entity = e.entity
         if not entity or not entity:is_valid() then
            return
         end
         local uri = entity:get_uri()
         if uri ~= ROAD_URI and uri ~= STRUCTURE_URI then
            _c.v069_gated = _c.v069_gated + 1
            return
         end
         _c.v069_scheduled = _c.v069_scheduled + 1
         radiant.on_game_loop_once('sperf road detector', function()
            -- The entity may be destroyed before the next game loop.
            if entity:is_valid() then
               self:_process_entity_if_its_a_road(entity)
            end
         end)
      end)
   end

   -- Keep the global listener owned by the controller.
   local dname = 'destroy'
   if type(rawget(TB, 'destroy')) ~= 'function'
         and type(TB.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = TB[dname]
   TB[dname] = function(self, ...)
      if self._sperf_road_listener then
         pcall(function() self._sperf_road_listener:destroy() end)
         self._sperf_road_listener = nil
      end
      if type(old_destroy) == 'function' then
         return old_destroy(self, ...)
      end
   end
end

local function _v069()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v570_wins'), require('lib.ace_version').why('v570_wins'))
   _patch_town_bonus('stonehearth_ace.data.town_bonuses.cunning_town_bonus', '_sperf_v069c')
   _patch_town_bonus('stonehearth_ace.data.town_bonuses.balance_town_bonus', '_sperf_v069b')
end

local function _v124()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v570_wins'), require('lib.ace_version').why('v570_wins'))
   local CC = radiant.mods.require('stonehearth_ace.components.consumer.consumer_component')
   assert(type(CC) == 'table', 'ConsumerComponent is missing')
   assert(type(CC.unreserve_fuel) == 'function', 'unreserve_fuel is missing')
   assert(rawget(CC, '_sperf_v124') == nil, 'already patched')
   CC._sperf_v124 = true

   local old = CC.unreserve_fuel
   CC.unreserve_fuel = function(self, user, ...)
      if user ~= nil and type(user) ~= 'number' then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok, id = pcall(function() return user:get_id() end)
         if ok and type(id) == 'number' then
            _c.v124_normalized = _c.v124_normalized + 1
            return old(self, id, ...)
         end
      end
      return old(self, user, ...)
   end
end

-- Avoid creating a LeaseComponent for a read-only availability check.
local function _v144()
   local constants = require 'stonehearth.constants'
   local LEASE_NAME = constants.ai.RESERVATION_LEASE_NAME
   assert(type(LEASE_NAME) == 'string', 'RESERVATION_LEASE_NAME is missing')
   local AS = radiant.mods.require('stonehearth.services.server.ai.ai_service')
   assert(type(AS) == 'table' and type(AS.can_acquire_ai_lease) == 'function',
      'AiService is missing')
   assert(rawget(AS, '_sperf_v144') == nil, 'already patched')
   -- Only replace the stock implementation.
   assert(type(debug) == 'table' and type(debug.getinfo) == 'function',
      'debug.getinfo otillganglig')
   local gi = debug.getinfo(AS.can_acquire_ai_lease, 'S')
   assert(string.find(tostring(gi.source), 'ai_service', 1, true) ~= nil,
      'frammande kropp: ' .. tostring(gi.source))
   assert(gi.linedefined == 235, 'unexpected linedefined=' .. tostring(gi.linedefined))
   AS._sperf_v144 = true

   AS.can_acquire_ai_lease = function(self, target, owner, faction)
      if target and target:is_valid() then
         local lease = target:get_component('stonehearth:lease')
         if not lease then
            -- Preserve stock's faction validation before the fast return.
            if not faction then
               -- Exact stock fallback semantics (`or` treats false as absent).
               local allied = owner or target
               local resolved = radiant.entities.get_player_id(allied)
               if resolved == nil then
                  error(string.format('entity %s cannot acquire lease: no player id!', allied))
               end
            end
            _c.v144_missing = _c.v144_missing + 1
            return true
         end
         _c.v144_queried = _c.v144_queried + 1
         return lease:can_acquire(LEASE_NAME, owner, faction)
      end
   end
end

-- Release active food searches before observer teardown.
local function _v145()
   local FAO = require 'stonehearth.ai.observers.food_available_observer'
   assert(type(FAO) == 'table', 'FoodAvailableObserver is missing')
   local dname = 'destroy'
   if type(rawget(FAO, 'destroy')) ~= 'function'
         and type(FAO.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = FAO[dname]
   assert(type(old_destroy) == 'function', 'destroy and __user_destroy are both missing')
   assert(rawget(FAO, '_sperf_v145') == nil, 'already patched')
   FAO._sperf_v145 = true

   FAO[dname] = function(self, ...)
      if self._ground_if then
         pcall(function() self._ground_if:destroy() end)
         self._ground_if = nil
         _c.v145_cleaned = _c.v145_cleaned + 1
      end
      if self._storage_if then
         pcall(function() self._storage_if:destroy() end)
         self._storage_if = nil
         _c.v145_cleaned = _c.v145_cleaned + 1
      end
      return old_destroy(self, ...)
   end
end

function V570.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   local any = false
   for name, fn in pairs({ v069_roadbonus_gate = _v069, v124_fuel_unreserve_fix = _v124, v144_lease_query_fix = _v144, v145_foodobserver_teardown = _v145 }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   if not any then
      return
   end

   -- Fixes remain active, but their summary is diagnostic-only.
   if not require('lib.telemetry_gate').enabled() then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v570 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V570 %s v069_gated=%d v069_scheduled=%d v124_normalized=%d v144_missing=%d v144_queried=%d v145_cleaned=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.v069_gated, _c.v069_scheduled, _c.v124_normalized,
            _c.v144_missing, _c.v144_queried, _c.v145_cleaned)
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

return V570
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 79b8ad14
