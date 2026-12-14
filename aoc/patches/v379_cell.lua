--[[
   V-379 real-carrier cell on demand (route aoc:drive_v379 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). G-932's next gate: a REAL siege breaker in assault/defend -- the entity-bound
   combat query must give no new siege think/path while the breaker is in combat, with an idle control and 0 errors.
   Carrier: the world's own hostile NPC player 'goblins' (stonehearth:data:npc_index) gets ONE real ogre door breaker
   through the game's own spawn path (game_master_lib.create_citizens with stonehearth:monster_tuning:ogres:door_breaker,
   whose equipment carries the door-breaker abilities that inject ACE's basic_run_to_siege_object); a player_1-owned
   ACE wooden door (stonehearth:siege_object entity data) stands near the village. The breaker fights the village's
   own citizens and, when idle, runs to the door. A record-only OBSERVER around the ACE base action's start_thinking
   (the fix's replica in the fix leg, the shipped body in the control leg) counts every think, whether the entity was
   assaulting/defending at that moment, and whether the body under test published a think output (siege pursued).
   Nothing here decides the gate: the product's counters (v379 thinks/gated/passed) and its one receipt are the fix
   oracle; the observer's in-combat outputs are the shipped positive control.
     carrier_setup   npc player + door + breaker + observer
     carrier_state   observer + product counters + breaker/door facts (alive, health, assaulting/defending now)
     carrier_cleanup breaker and door destroyed, observer restored, npc player removed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v379_cell'))
local Point3 = _radiant.csg.Point3

-- The world's own NPC player from stonehearth:data:npc_index (kingdom goblin, hostile to strangers) and its
-- mountain_ogre role: a real stonehearth:monsters:ogres:ogre whose attributes are all basic. A citizen of player_1's
-- kingdom cannot take the door-breaker tuning (ACE/stock humans derive max_health and speed; set_attribute asserts
-- at attributes_component.lua:318 -- batch196). No player is created or removed by this cell.
local NPC = 'goblins'
local ROLE = 'mountain_ogre'
local DOOR_URI = 'stonehearth:portals:wooden_door'
local TUNING = 'stonehearth:monster_tuning:ogres:door_breaker'

local fx = {}
local obs = { thinks = 0, in_combat_thinks = 0, in_combat_outputs = 0, idle_outputs = 0, assaulting_seen = 0, defending_seen = 0, observer_err = 0 }

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _counters(out)
   local V = require 'patches.v379_siegegate'
   local c = type(V) == 'table' and V.counters or nil
   out.v379_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v379_' .. k] = v end end
   for k, v in pairs(obs) do out['obs_' .. k] = v end
end

local function _rts()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.siege.basic_run_to_siege_object')
   assert(type(factory) == 'table', 'ACE run_to_siege factory missing')
   local RTS = rawget(factory, '_base_action')
   assert(type(RTS) == 'table' and type(RTS.start_thinking) == 'function', 'ACE run_to_siege base action missing')
   return RTS
end

-- Record-only observer: the body under test runs unchanged (its errors propagate as they would); only the entity's
-- combat state at the think and whether a think output was published are counted.
local function _install_observer()
   assert(fx.orig_think == nil, 'observer already installed')
   local RTS = _rts()
   local orig = RTS.start_thinking
   fx.RTS = RTS
   fx.orig_think = orig
   fx.patched_n = rawget(RTS, '_sperf_v379') and 1 or 0
   RTS.start_thinking = function(self, ai, entity, args)
      obs.thinks = obs.thinks + 1
      local okc, a, d = pcall(function() return stonehearth.combat:get_assaulting(entity), stonehearth.combat:get_defending(entity) end)
      if not okc then obs.observer_err = obs.observer_err + 1; a, d = false, false end
      if a then obs.assaulting_seen = obs.assaulting_seen + 1 end
      if d then obs.defending_seen = obs.defending_seen + 1 end
      local in_combat = (a or d) and true or false
      if in_combat then obs.in_combat_thinks = obs.in_combat_thinks + 1 end
      local outputs = 0
      local proxy = setmetatable({}, { __index = function(_, k)
         if k == 'set_think_output' then
            return function(_, o) outputs = outputs + 1; return ai:set_think_output(o) end
         end
         local v = ai[k]
         if type(v) == 'function' then return function(_, ...) return v(ai, ...) end end
         return v
      end })
      local r = orig(self, proxy, entity, args)
      if outputs > 0 then
         if in_combat then obs.in_combat_outputs = obs.in_combat_outputs + 1 else obs.idle_outputs = obs.idle_outputs + 1 end
      end
      return r
   end
end

local function _restore_observer(out)
   if fx.RTS and fx.orig_think then
      fx.RTS.start_thinking = fx.orig_think
      out.observer_restored_n = (fx.RTS.start_thinking == fx.orig_think) and 1 or 0
   else
      out.observer_restored_n = 1
   end
   fx.RTS = nil
   fx.orig_think = nil
end

local function _mob_facts(out)
   local m = fx.mob
   out.mob_valid_n = (m and m:is_valid()) and 1 or 0
   if out.mob_valid_n == 1 then
      out.mob_id = m:get_id()
      out.mob_hp = radiant.entities.get_health(m) or -1
      local okc, a, d = pcall(function() return stonehearth.combat:get_assaulting(m), stonehearth.combat:get_defending(m) end)
      out.mob_assaulting_n = (okc and a) and 1 or 0
      out.mob_defending_n = (okc and d) and 1 or 0
      local loc = radiant.entities.get_world_grid_location(m)
      out.mob_pos = loc and tostring(loc) or 'nil'
      local okp, pid = pcall(function() return radiant.entities.get_player_id(m) end)
      out.mob_player = okp and tostring(pid) or '?'
      local okh, hostile = pcall(function() return stonehearth.player:are_entities_hostile(m, fx.door) end)
      out.mob_door_hostile_n = (okh and hostile) and 1 or 0
   end
   local dr = fx.door
   out.door_valid_n = (dr and dr:is_valid()) and 1 or 0
   if out.door_valid_n == 1 then
      out.door_id = dr:get_id()
      out.door_hp = radiant.entities.get_health(dr) or -1
      out.door_siege_n = radiant.entities.get_entity_data(dr, 'stonehearth:siege_object') and 1 or 0
   end
end

function CELL.carrier_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.mob == nil, 'carrier already armed; carrier_cleanup first')
      out.hostile_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      assert(out.hostile_n == 1, NPC .. ' is not hostile to player_1')
      local pop = stonehearth.population:get_population(NPC)
      assert(pop, 'no ' .. NPC .. ' population')
      fx.pop = pop
      local o = _origin()
      local door_at = _ground(o, tonumber(arg and arg.door_dx) or 8, tonumber(arg and arg.door_dz) or 6)
      local mob_at = _ground(o, tonumber(arg and arg.mob_dx) or 18, tonumber(arg and arg.mob_dz) or 14)
      -- the player_1 door: a siege object the breaker's filter accepts (hostile owner, siege_object data, health)
      local door = radiant.entities.create_entity(DOOR_URI, { owner = 'player_1' })
      fx.door = door
      radiant.terrain.place_entity(door, door_at)
      assert(radiant.entities.get_entity_data(door, 'stonehearth:siege_object'), 'the door carries no stonehearth:siege_object data (ACE destructable mixin missing?)')
      -- the breaker through the game's own spawn path (tuning: job, weapon and the door-breaker abilities)
      local gml = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
      local mobs = gml.create_citizens(pop, { from_population = { role = ROLE, gender = 'male', min = 1, max = 1 }, tuning = TUNING }, mob_at, nil)
      assert(type(mobs) == 'table' and mobs[1] and mobs[1]:is_valid(), 'no breaker created')
      fx.mob = mobs[1]
      if not radiant.entities.get_world_grid_location(fx.mob) then radiant.terrain.place_entity(fx.mob, mob_at) end
      -- The tuning's stock door_breaker_abilities inject the STOCK siege actions; ACE's basic_run_to_siege_object
      -- (the class the fix patches and this cell observes) is injected only by ACE's own abilities piece, the
      -- 'basic_siege' equipment of ACE's undead tunings (batch196/196b: thinks=0 without it). Equip it here.
      local ACE_ABILITIES = 'stonehearth_ace:abilities:basic_door_breaker_abilities'
      local ec = fx.mob:add_component('stonehearth:equipment')
      local okq, errq = pcall(function() ec:equip_item(ACE_ABILITIES) end)
      out.ace_abilities_n = okq and 1 or 0
      out.ace_abilities_err = okq and '' or tostring(errq)
      -- the abilities pieces must carry the siege actions: scan the equipped items, prefer ACE's piece
      local uris, abilities = {}, nil
      for slot, item in pairs((ec and ec:get_all_items()) or {}) do
         local u = item and item:is_valid() and tostring(item:get_uri()) or ''
         uris[#uris + 1] = tostring(slot) .. '=' .. u
         if u:find('basic_door_breaker', 1, true) then abilities = u elseif u:find('door_breaker', 1, true) and not abilities then abilities = u end
      end
      out.equipped = table.concat(uris, ',')
      out.abilities_uri = abilities or ''
      out.abilities_n = abilities and 1 or 0
      _install_observer()
      out.observer_n = 1
      out.rts_patched_n = fx.patched_n
      _mob_facts(out)
      _counters(out)
      out.door_at = tostring(door_at)
      out.mob_at = tostring(mob_at)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      log:always('V379CELL real carrier: breaker %d (%s) vs player_1 door %d at %s', fx.mob:get_id(), out.abilities_uri, door:get_id(), tostring(door_at))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _mob_facts(out)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_cleanup(arg)
   local out = { ok_n = 0, destroyed = 0 }
   pcall(function()
      _restore_observer(out)
      for _, k in ipairs({ 'mob', 'door' }) do
         local e = fx[k]
         if e and e:is_valid() then
            pcall(radiant.entities.destroy_entity, e)
            if not e:is_valid() then out.destroyed = out.destroyed + 1 end
         end
      end
      -- the world's own npc player and its other citizens are never touched; only the breaker and the door go
      out.breaker_gone_n = (fx.mob == nil or not fx.mob:is_valid()) and 1 or 0
      out.npc_player_kept_n = stonehearth.population:get_population(NPC) ~= nil and 1 or 0
   end)
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v379_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 414c00c1
