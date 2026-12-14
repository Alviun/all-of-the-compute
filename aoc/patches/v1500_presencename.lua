--[[
   V-1500 a town rename reaches the other players' list after a load (gate v1500_fix, default on; kill switch
   mods.aoc.v1500_fix=false; server, with and without ACE).

   The game's presence component, made new at every start, subscribes to stonehearth:town:name_changed only inside its
   camp_placed callback (components/presence/presence_component.lua:23-34, the subscription at :28-33). A loaded game
   whose towns already have their camps places no camp, so no subscription exists: a renamed town keeps its old name
   in the other players' multiplayer list for the rest of the session.

   Fix: one name subscription of AOC's own for the session. Its callback finds the presence service's component at
   that moment (a save can also hold older presence components that the game still activates: two-player boot
   2026-12-08) and writes the name and serial the way the game's own callback does, only while the game's own
   subscription is absent (_town_name_listener) and only when they differ from what the list holds. No class slot is
   replaced and nothing is saved.
]]

local MPG = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1500'))
local _installed = false
local _c = { events = 0, writes = 0, unbooked = 0, same = 0, game_has_own = 0, no_component = 0, delegated_mp = 0, cell_writes = 0,
             delivered = 0 }
V.counters = _c
V._cell_active = false

local SRC = 'stonehearth/components/presence/presence_component.lua'
V.PINS = {
   activate = { 'PresenceComponent', 'activate', { SRC }, 14, 41, 'f736b862:1929' },
   update_presence_for_player = { 'PresenceComponent', 'update_presence_for_player', { SRC }, 67, 79, '948bf53d:556' },
   get_presence_data = { 'PresenceComponent', 'get_presence_data', { SRC }, 81, 87, '6af93105:331' },
}
local EVENT = 'stonehearth:town:name_changed'

-- The component the presence service writes to (stock presence_service.lua:22-25).
function V._live()
   local service = stonehearth.presence
   local entity = service and service._sv and service._sv._presence_entity
   if entity == nil or not entity:is_valid() then return nil end
   return entity:get_component('stonehearth:presence')
end

function V._on_name(e)
   if MPG.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return
   end
   _c.events = _c.events + 1
   local component = V._live()
   if component == nil then
      _c.no_component = _c.no_component + 1
      return
   end
   if component._town_name_listener ~= nil then
      _c.game_has_own = _c.game_has_own + 1   -- a camp was placed this session: the game's subscription writes
      return
   end
   local shown = component:get_presence_data(e.player_id, 'town_name')
   if shown == e.town_name and component:get_presence_data(e.player_id, 'town_serial_number') == e.town_serial_number then
      _c.same = _c.same + 1   -- the list already shows this name
      return
   end
   component:update_presence_for_player(e.player_id, { town_name = e.town_name, town_serial_number = e.town_serial_number })
   -- a rename is a name a player gave (Town:set_town_name's set_by_player) to a town the list already shows; the
   -- names towns report at a load (population_faction.lua:140, :394) are written like the game's would be, not booked
   local town = stonehearth.town:get_town(e.player_id)
   if shown == nil or not (town and town:get_town_name_set() == true) then
      _c.unbooked = _c.unbooked + 1
      return
   end
   if V._cell_active then
      _c.cell_writes = _c.cell_writes + 1
      return
   end
   _c.writes = _c.writes + 1
   if _c.delivered == 0 and component._sv.is_multiplayer then
      _c.delivered = 1
      log:always('V1500 DELIVERED #1 a town rename reached the players list in a session without a new camp')
   end
end

function V._install(C, matches)
   if type(C) ~= 'table' then error('PresenceComponent missing', 0) end
   if V._handle ~= nil then error('already installed', 0) end
   for slot, pin in pairs(V.PINS) do
      local ok, got = matches(rawget(C, slot), pin)
      if not ok then error(pin[1] .. '.' .. pin[2] .. ' is not the pinned body: ' .. tostring(got), 0) end
   end
   V._handle = radiant.events.listen(stonehearth.town, EVENT, function(e) V._on_name(e) end)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1500_fix', true) == false then
      log:always('PATCH v1500_fix SKIPPED (kill switch mods.aoc.v1500_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.presence.presence_component'), require('patches.v098_lazy_matmap').matches)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1500', _c) end) end
   log:always('PATCH v1500_fix %s', ok and 'INSTALLED (a town rename reaches the players list without a camp placed this session)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bc3a7f50
