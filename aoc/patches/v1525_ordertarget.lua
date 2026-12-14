--[[
   V-1525 Cancelling the combat orders on a target no longer stops at a unit sent to a location (gate v1525_fix,
   default on; kill switch mods.aoc.v1525_fix=false; server, with ACE; MPGate first).

   ACE's cancel_order_on_target (ace_combat_server_commands_service.lua:5-26, through combat_call_handler.lua:7) compares
   every individual order's target with the target entity (`command.target == target`, :9). An order to move to,
   attack-move to or hold a location keeps a Point3 as its target (stock _issue_individual_event, :319-327); Point3's
   luabind __eq has no overload for an entity and throws («No matching overload found ... __eq(lua_State*,Point3 const&,
   Point3 const&)»), so the loop stops at the first such order of the player and the orders after it are not cancelled
   (diagnostics d4a6800d: 5 errors at 5 installs to 0.99.1).

   Fix: the class's cancel_order_on_target becomes a replica of the pinned body that differs only at :9: an order's
   target is compared only when it is an entity (radiant.entities.is_entity), so a location order is passed over as it
   could never match; the party loop, its order and the calls are ACE's. MP runs ACE's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1525'))
local _installed = false
local _c = { calls = 0, location_orders_passed = 0, cancelled = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'CombatServerCommandsService', 'cancel_order_on_target', { 'stonehearth_ace/monkey_patches/ace_combat_server_commands_service.lua' }, 5, 26, 'a2333050:1293' }

local function delivered()
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1525 DELIVERED #1 a location order was passed over while cancelling the orders on a target')
   end
end

-- the replica (ace_combat_server_commands_service.lua:5-26); is_entity is radiant.entities.is_entity
function V._make(orig, is_entity)
   return function(self, player_id, target, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, player_id, target, ...)
      end
      _c.calls = _c.calls + 1
      local get_work_player_id = radiant.entities.get_work_player_id

      for id, command in pairs(self._sv.individual_commands) do
         if get_work_player_id(command.entity) == player_id then
            local t = command.target
            if is_entity(t) then
               if t == target then
                  _c.cancelled = _c.cancelled + 1
                  self:_cancel_order_on_entity(command.entity)
               end
            else
               _c.location_orders_passed = _c.location_orders_passed + 1
               delivered()
            end
         end
      end

      local pop = stonehearth.population:get_population(player_id)
      local parties = pop and pop:get_parties()
      if parties then
         for name, party in pairs(parties) do
            if get_work_player_id(party) == player_id then
               local party_marker = self._sv.party_markers[party:get_id()]
               if party_marker and party_marker.ghost == target then
                  self:_cancel_order_on_party(party)
               end
            end
         end
      end
   end
end

function V._install(C, matches, is_entity)
   if type(C) ~= 'table' then error('CombatServerCommandsService missing', 0) end
   if rawget(C, '_aoc_v1525') ~= nil then error('already patched', 0) end
   local fn = rawget(C, 'cancel_order_on_target')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('cancel_order_on_target is not ACE\'s pinned body: ' .. tostring(got), 0) end
   if type(is_entity) ~= 'function' then error('radiant.entities.is_entity missing', 0) end
   C._aoc_v1525 = true
   C.cancel_order_on_target = V._make(fn, is_entity)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1525_fix', true) == false then
      log:always('PATCH v1525_fix SKIPPED (kill switch mods.aoc.v1525_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.combat_server_commands.combat_server_commands_service'),
         require('patches.v098_lazy_matmap').matches, radiant.entities.is_entity)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1525', _c) end) end
   log:always('PATCH v1525_fix %s', ok and 'INSTALLED (cancelling the orders on a target passes over location orders; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9eb5d1ac
