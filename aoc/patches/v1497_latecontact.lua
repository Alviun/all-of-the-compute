--[[
   V-1497 a town founded after a hostile camp or raid was armed still gets its contact warning (gate v1497_fix,
   default on; kill switch mods.aoc.v1497_fix=false; server, with ACE).

   A camp with a combat bulletin (stock create_camp_encounter.lua:531-547) and a mission that waits to be sighted
   (ACE's mission.lua:95-120, copied into the five mission role classes by radiant.mixin) subscribe to the combat or
   threat event of every human population that exists at that moment, and post the warning to every town when one of
   those populations meets the camp or party. A town founded later in the same session (a player who joins and makes
   a new town: stock player_service.lua:39-82) is not subscribed, so when its hearthlings alone meet the camp there
   is a fight and no town gets the warning. A load subscribes everybody again.

   Fix: wrappers on the two arming functions remember each armed encounter (weak keys, nothing saved). When a new
   human town is registered (radiant:player_kingdom_changed) every encounter that is still waiting gets one more
   subscription, for that town's population, in the encounter's own listener table: the same event and callback as
   the game's, released by the game's own cleanup. A mission gets it only when every human player is hostile to its
   party (the game arms none further once one is not). A town that already has a subscription gets no second one.
]]

local MPG = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1497'))
local _installed = false
local _c = { armed_camp = 0, armed_mission = 0, new_towns = 0, added_camp = 0, added_mission = 0, not_hostile = 0,
             faults = 0, delegated_mp = 0, cell_added = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local _waiting = setmetatable({}, { __mode = 'k' })   -- armed encounter -> 'camp' | 'mission'
V._waiting = _waiting

local CAMP_SRC = 'services/server/game_master/controllers/encounters/create_camp_encounter.lua'
local MISSION_SRC = 'services/server/game_master/controllers/missions/mission.lua'
local BASE = 'stonehearth.services.server.game_master.controllers.'
V.ROLES = { 'pillage_mission', 'raid_crops_mission', 'raid_stockpiles_mission', 'spawn_enemies_mission', 'wander_mission' }
V.PINS = {
   camp = {
      _create_combat_listeners = { 'CreateCamp', '_create_combat_listeners', { CAMP_SRC }, 531, 547, '2a076612:961' },
      _destroy_combat_listeners = { 'CreateCamp', '_destroy_combat_listeners', { CAMP_SRC }, 524, 529, '6b07fdcf:338' },
   },
   mission = {
      _listen_for_sighted = { 'Mission', '_listen_for_sighted', { MISSION_SRC }, 95, 120, '9ff44b22:1350' },
      _destroy_sighted_listeners = { 'Mission', '_destroy_sighted_listeners', { MISSION_SRC }, 87, 93, '2c8c4cb1:339' },
   },
}
local ARM = { camp = '_create_combat_listeners', mission = '_listen_for_sighted' }
local COMBAT, THREAT = 'stonehearth:population:engaged_in_combat', 'stonehearth:population:new_threat'

-- One more subscription for a new town on an encounter that is still waiting. True when one was added.
function V._add(inst, kind, player_id, population)
   local sv = inst._sv
   if kind == 'camp' then
      local t = rawget(inst, '_combat_listeners')
      if type(t) ~= 'table' then _waiting[inst] = nil; return false end   -- no longer armed
      if sv.combat_bulletins or t[player_id] ~= nil then return false end
      t[player_id] = radiant.events.listen(population, COMBAT, inst, inst._on_player_combat)
      return true
   end
   local t = rawget(inst, '_sighted_listeners')
   if type(t) ~= 'table' then _waiting[inst] = nil; return false end
   if sv.sighted_bulletins or t[player_id] ~= nil then return false end
   local npc = sv.ctx and sv.ctx.npc_player_id
   if not npc then return false end
   for other in pairs(stonehearth.player:get_non_npc_players()) do
      if not stonehearth.player:are_player_ids_hostile(npc, other) then
         _c.not_hostile = _c.not_hostile + 1
         return false
      end
   end
   local event = (sv.info and sv.info.combat_bulletin) and COMBAT or THREAT
   t[player_id] = radiant.events.listen(population, event, inst, inst._on_player_new_threat)
   return true
end

function V._on_new_town(e)
   if MPG.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return
   end
   local player_id = type(e) == 'table' and e.player_id or nil
   if type(player_id) ~= 'string' or stonehearth.player:get_non_npc_players()[player_id] == nil then return end
   local population = stonehearth.population:get_population(player_id)
   if not population then return end
   _c.new_towns = _c.new_towns + 1
   local added = 0
   for inst, kind in pairs(_waiting) do
      local ok, did = pcall(V._add, inst, kind, player_id, population)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults == 1 then log:error('V1497 a waiting %s was left as it is: %s', tostring(kind), tostring(did)) end
      elseif did then
         added = added + 1
         if kind == 'camp' then _c.added_camp = _c.added_camp + 1 else _c.added_mission = _c.added_mission + 1 end
      end
   end
   if added > 0 then
      if V._cell_active then
         _c.cell_added = _c.cell_added + added
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V1497 DELIVERED #1 a new town was added to %d waiting camp or raid warning(s)', added)
      end
   end
end

function V._make(old, kind)
   return function(self, ...)
      if MPG.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      local r = { old(self, ...) }
      _waiting[self] = kind
      if kind == 'camp' then _c.armed_camp = _c.armed_camp + 1 else _c.armed_mission = _c.armed_mission + 1 end
      return unpack(r, 1, table.maxn(r))
   end
end

-- targets: { { class, 'camp' | 'mission', label }, ... }
function V._install(targets, matches)
   for _, t in ipairs(targets) do
      local C, kind, label = t[1], t[2], t[3]
      if type(C) ~= 'table' then error(label .. ' class missing', 0) end
      if rawget(C, '_aoc_v1497') ~= nil then error(label .. ' already patched', 0) end
      for slot, pin in pairs(V.PINS[kind]) do
         local ok, got = matches(rawget(C, slot), pin)
         if not ok then error(label .. '.' .. slot .. ' is not the pinned body: ' .. tostring(got), 0) end
      end
   end
   for _, t in ipairs(targets) do
      local C, kind = t[1], t[2]
      rawset(C, '_aoc_v1497', true)
      rawset(C, ARM[kind], V._make(rawget(C, ARM[kind]), kind))
   end
   V._listener = radiant.events.listen(_radiant, 'radiant:player_kingdom_changed', function(e) V._on_new_town(e) end)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1497_fix', true) == false then
      log:always('PATCH v1497_fix SKIPPED (kill switch mods.aoc.v1497_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1497_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function()
      local targets = { { radiant.mods.require(BASE .. 'encounters.create_camp_encounter'), 'camp', 'CreateCamp' } }
      for _, role in ipairs(V.ROLES) do
         targets[#targets + 1] = { radiant.mods.require(BASE .. 'missions.' .. role), 'mission', role }
      end
      V._install(targets, require('patches.v098_lazy_matmap').matches)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1497', _c) end) end
   log:always('PATCH v1497_fix %s', ok and 'INSTALLED (a town founded after a camp or raid was armed is added to its contact warning)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 16b864de
