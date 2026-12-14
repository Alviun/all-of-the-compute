--[[
   V-868/V-869 chase measurement on demand (route aoc:drive_v1868 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Alviun 2026-10-29: archers stop exactly at the edge of their range, so a target
   that steps back one block makes them move again; long chases walk the straight line instead of the road.
     setup  park every other player_1 citizen, promote one to arg.job (archer or footman), aggressive stance, a goblin
            (the game's own goblins NPC player) with a large health pool at arg.dist blocks east that holds still (a
            top action of its own), aggro set; arg.mud lays a slow field (movement_modifier_shape -0.5, the bramble
            value; roads are +0.2) across the straight line, arg.mud blocks wide, from 8 blocks after the attacker to
            8 blocks before the goblin
     step   the goblin one block farther from the attacker, on the ground
     state  the attacker's chases (ChaseEntity runs) and repositions (follow_path runs with a stop callback), ranged
            attack runs and shots, batteries and damage on the goblin, the distance, first hit and first arrival within
            2.5 blocks (sim ms after setup), the largest sideways offset from the start line, stance, leash, primary
            target, aggro, in range and sight, assaulting, status, V-868/V-869 counters
     teardown  restore the observers, destroy the goblin and the field, release the parked citizens
   Observers, measurement only: pass-throughs on the live ChaseEntity.run, FollowPathAction.run and AttackRanged
   run/_shoot counting the attacker's calls (they wrap whatever is installed, so both legs count the same way), a
   battery listener on the goblin and a 100 ms sampler.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local GOBLIN = 'stonehearth:monsters:goblins:goblin'
local JOBS = { archer = 'stonehearth:jobs:archer', footman = 'stonehearth:jobs:footman' }

local Hold = radiant.class()
Hold.name = 'aoc v1868 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args) ai:set_think_output() end
function Hold:run(ai, entity, args) ai:suspend('aoc v1868 cell hold') end

local Stand = radiant.class()
Stand.name = 'aoc v1868 target stands'
Stand.does = 'stonehearth:top'
Stand.args = {}
Stand.priority = 100
function Stand:start_thinking(ai, entity, args) ai:set_think_output() end
function Stand:run(ai, entity, args) ai:suspend('aoc v1868 target stands') end

local fx = nil
local function _loc(e) return e and e:is_valid() and radiant.entities.get_world_grid_location(e) or nil end
local function _dist()
   local a, g = _loc(fx.actor), _loc(fx.goblin)
   if not (a and g) then return -1 end
   return math.sqrt((a.x - g.x) ^ 2 + (a.z - g.z) ^ 2)
end

local function _is(entity)
   return fx and entity and entity:is_valid() and entity:get_id() == fx.actor_id
end

local function _sample()
   if not (fx and fx.actor and fx.actor:is_valid()) then return end
   local a = _loc(fx.actor)
   if a then
      local dz = math.abs(a.z - fx.start.z)
      if dz > fx.maxdz then fx.maxdz = dz end
   end
   if fx.t_near < 0 and _dist() >= 0 and _dist() <= 2.5 then fx.t_near = radiant.gamestate.now() - fx.t0 end
   if fx.t_hit < 0 and fx.goblin:is_valid() then
      local hp = radiant.entities.get_health(fx.goblin)
      if hp and hp < fx.hp0 then fx.t_hit = radiant.gamestate.now() - fx.t0 end
   end
end

local function _field(a, d, width)
   local e = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   radiant.terrain.place_entity_at_exact_location(e, Point3(a.x, a.y, a.z))
   local half = math.floor(width / 2)
   local r = Region3()
   r:add_cube(Cube3(Point3(8, -3, -half), Point3(d - 8, 5, half + 1)))
   local mms = e:add_component('movement_modifier_shape')
   mms:set_region(_radiant.sim.alloc_region3())
   mms:get_region():modify(function(cursor) cursor:copy_region(r) end)
   mms:set_modifier(-0.5)
   mms:set_nav_preference_modifier(-0.5)
   return e
end

function CELL.setup(arg)
   assert(not fx, 'already set up')
   local job_uri = assert(JOBS[tostring(arg and arg.job or 'archer')], 'unknown job')
   fx = { parked = {}, chases = 0, follows = 0, follows_cb = 0, maxdz = 0, t_hit = -1, t_near = -1, attacks = 0, shots = 0,
          batteries = 0, damage = 0 }
   local out = { ok_n = 1 }
   local cits = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   fx.actor = assert(cits[1], 'no citizen')
   fx.actor_id = fx.actor:get_id()
   local job = fx.actor:get_component('stonehearth:job')
   if job:get_job_uri() ~= job_uri then job:promote_to(job_uri, { skip_visual_effects = true }) end
   for i = 2, #cits do
      local aic = cits[i]:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.parked[#fx.parked + 1] = cits[i] end
   end
   pcall(function() stonehearth.combat:set_stance(fx.actor, 'aggressive') end)
   local C = radiant.mods.require('stonehearth.ai.actions.chase_entity_action')
   local F = radiant.mods.require('stonehearth.ai.actions.follow_path_action')
   fx.C, fx.run0 = C, rawget(C, 'run')
   fx.F, fx.follow0 = F, rawget(F, 'run')
   rawset(C, 'run', function(self, ai, entity, args, ...)
      if _is(entity) then fx.chases = fx.chases + 1 end
      return fx.run0(self, ai, entity, args, ...)
   end)
   rawset(F, 'run', function(self, ai, entity, args, ...)
      if _is(entity) then
         fx.follows = fx.follows + 1
         if args and args.grid_location_changed_cb then fx.follows_cb = fx.follows_cb + 1 end
      end
      return fx.follow0(self, ai, entity, args, ...)
   end)
   -- the ranged attack itself: runs (the shot animation starts) and shots (the projectile leaves)
   local R = radiant.mods.require('stonehearth.ai.actions.combat.attack_ranged_action')
   fx.R, fx.attack0, fx.shoot0 = R, rawget(R, 'run'), rawget(R, '_shoot')
   rawset(R, 'run', function(self, ai, entity, args, ...)
      if _is(entity) then fx.attacks = fx.attacks + 1 end
      return fx.attack0(self, ai, entity, args, ...)
   end)
   rawset(R, '_shoot', function(self, attacker, ...)
      if _is(attacker) then fx.shots = fx.shots + 1 end
      return fx.shoot0(self, attacker, ...)
   end)
   if not stonehearth.population:get_population('goblins') then
      stonehearth.player:add_player('goblins', 'stonehearth:kingdoms:goblin', { is_npc = true })
   end
   local a = _loc(fx.actor)
   fx.start = a
   local d = tonumber(arg and arg.dist) or 45
   fx.dir = { x = 1, z = 0 }
   local mud = tonumber(arg and arg.mud) or 0
   if mud > 0 then fx.mud = _field(a, d, mud) end
   fx.goblin = radiant.entities.create_entity(GOBLIN, { owner = 'goblins' })
   radiant.terrain.place_entity(fx.goblin, radiant.terrain.get_point_on_terrain(Point3(a.x + d, a.y, a.z)))
   pcall(function()
      radiant.entities.set_attribute(fx.goblin, 'max_health', 30000)
      radiant.entities.set_health(fx.goblin, 30000)
   end)
   fx.goblin:get_component('stonehearth:ai'):add_custom_action(Stand)
   fx.hp0 = radiant.entities.get_health(fx.goblin) or 0
   fx.battery = radiant.events.listen(fx.goblin, 'stonehearth:combat:battery', function(context)
      fx.batteries = fx.batteries + 1
      fx.damage = fx.damage + (tonumber(context and context.damage) or 0)
   end)
   pcall(function() radiant.entities.get_target_table(fx.actor, 'aggro'):set_value(fx.goblin, 10) end)
   fx.t0 = radiant.gamestate.now()
   fx.timer = radiant.set_realtime_interval('aoc v1868 sampler', 100, function() pcall(_sample) end)
   local w = stonehearth.combat:get_main_weapon(fx.actor)
   local wd = w and radiant.entities.get_entity_data(w, 'stonehearth:combat:weapon_data') or {}
   out.range = (wd.range and stonehearth.combat:get_weapon_range(fx.actor, w)) or wd.reach or -1
   pcall(function() out.ranged_actions = #(stonehearth.combat:get_combat_actions(fx.actor, 'stonehearth:combat:ranged_attacks') or {}) end)
   out.dist = _dist()
   out.job = tostring(job:get_job_uri())
   out.mud = fx.mud and 1 or 0
   out.start = string.format('%d,%d,%d', a.x, a.y, a.z)
   return out
end

function CELL.step()
   assert(fx, 'not set up')
   local g = _loc(fx.goblin)
   local p = radiant.terrain.get_point_on_terrain(Point3(g.x + fx.dir.x, g.y, g.z + fx.dir.z))
   radiant.terrain.place_entity_at_exact_location(fx.goblin, p)
   return { ok_n = 1, dist = _dist() }
end

function CELL.state()
   assert(fx, 'not set up')
   local out = { ok_n = 1, chases = fx.chases, follows = fx.follows, follows_cb = fx.follows_cb, dist = _dist(),
                 goblin_hp = radiant.entities.get_health(fx.goblin) or -1, t_hit = fx.t_hit, t_near = fx.t_near, maxdz = fx.maxdz,
                 attacks = fx.attacks, shots = fx.shots, batteries = fx.batteries, damage = fx.damage,
                 elapsed = radiant.gamestate.now() - fx.t0 }
   pcall(function()
      local ai = fx.actor:get_component('stonehearth:ai')
      out.status = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or ''
   end)
   pcall(function()
      out.stance = tostring(stonehearth.combat:get_stance(fx.actor))
      out.leash = stonehearth.combat:has_leash(fx.actor) and 1 or 0
      local p = stonehearth.combat:get_primary_target(fx.actor)
      out.primary = p and (p == fx.goblin and 'goblin' or tostring(p)) or 'none'
      out.aggro = tostring(radiant.entities.get_target_table(fx.actor, 'aggro'):get_value(fx.goblin))
      local w = stonehearth.combat:get_main_weapon(fx.actor)
      out.inr = (w and stonehearth.combat:in_range_and_has_line_of_sight(fx.actor, fx.goblin, w)) and 1 or 0
      out.assaulting = stonehearth.combat:get_assaulting(fx.actor) and 1 or 0
   end)
   pcall(function()
      local V9 = require 'patches.v869_archerrange'
      out.v869 = string.format('chases=%d repositions=%d margined=%d held=%d', V9.counters.chases, V9.counters.repositions,
         V9.counters.margined, V9.counters.held)
   end)
   pcall(function()
      local V8 = require 'patches.v868_chaseroads'
      out.v868 = string.format('far_entity=%d far_location=%d stale=%d near=%d', V8.counters.far_entity, V8.counters.far_location,
         V8.counters.stale, V8.counters.near)
   end)
   return out
end

function CELL.teardown()
   if not fx then return { ok_n = 1, torn = 0 } end
   local out = { ok_n = 1, torn = 1, released = 0 }
   pcall(function() if fx.timer then fx.timer:destroy() end end)
   pcall(function() if fx.battery then fx.battery:destroy() end end)
   pcall(function() rawset(fx.C, 'run', fx.run0) end)
   pcall(function() rawset(fx.F, 'run', fx.follow0) end)
   pcall(function() rawset(fx.R, 'run', fx.attack0); rawset(fx.R, '_shoot', fx.shoot0) end)
   pcall(function() radiant.entities.destroy_entity(fx.goblin) end)
   pcall(function() if fx.mud then radiant.entities.destroy_entity(fx.mud) end end)
   for _, c in ipairs(fx.parked) do
      pcall(function() c:get_component('stonehearth:ai'):remove_custom_action(Hold); out.released = out.released + 1 end)
   end
   fx = nil
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ setup = CELL.setup, step = CELL.step, state = CELL.state, teardown = CELL.teardown })[tostring(cmd)]
   assert(f, 'v1868_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5058cd29
