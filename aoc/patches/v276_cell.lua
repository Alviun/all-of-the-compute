--[[
   V-276 host cell (gate v276_cell, default OFF; throwaway worlds only).
   Drives the frozen host verdict of VERIFIED V-276: the same real
   FindTargetObserver, target set and origin before every arm; teleport the
   observer's entity 1/2/3/5/6 blocks from the origin and count the
   rescore (_update_all_target_scores) and check (_check_for_target) calls
   the move causes. Pre-registered outcomes (rescore per arm):
      fix     1:0 2:0 3:0 5:1 6:1
      control 1:0 2:0 3:1 5:1 6:1   (stock: sqrt(5) ~ 2.24-block band)

   Fixture: the footman stands on a 2-high rock plateau it cannot leave
   (no ladder, no path down), a leashed goblin stands on the ground 12
   blocks east inside the footman's sight radius; the footman is
   aggressive with the goblin seeded into its aggro table, so the observer
   holds a current target while no melee contact, damage, assault or path
   can occur. Every read returns the digest the verdict compares between
   legs (target ids, healths, assault count, task, locations).

   Counting wrappers are read-only, pcall-guarded and sit OUTSIDE the fix
   wrapper (installed after V276Fix), so a band skip counts as a move with
   zero rescore. Nothing here is reachable in normal play (drive_rpc off,
   never in a player batch).
]]

local CELL = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v276cell'))
local _installed = false
local _by_entity = {}
local _fx = { footman = nil, goblin = nil, origin = nil, region = nil }
CELL.state = _fx

-- Pre-registered rescore outcome per leg and arm (pure).
local EXPECTED = {
   fix     = { [1] = 0, [2] = 0, [3] = 0, [5] = 1, [6] = 1 },
   control = { [1] = 0, [2] = 0, [3] = 1, [5] = 1, [6] = 1 },
}
EXPECTED.masteroff = EXPECTED.control
CELL.EXPECTED = EXPECTED

function CELL.expected(leg, blocks)
   local t = EXPECTED[leg]
   return t and t[blocks] or nil
end

function CELL.judge(leg, blocks, rescore, moves)
   local want = CELL.expected(leg, blocks)
   if want == nil then return 'UNREGISTERED' end
   if moves ~= 1 then return 'INVALID' end   -- exactly one grid move per arm, else the arm is not isolated
   return (rescore == want) and 'PASS' or 'FAIL'
end

local function _rec(id)
   local r = _by_entity[id]
   if not r then
      r = { moves = 0, rescore = 0, check = 0, inst = nil }
      _by_entity[id] = r
   end
   return r
end

-- Read-only counting wrapper; the original is always called with the
-- original arguments and its return values pass through.
function CELL.wrap(FTO, name, field)
   local old = FTO[name]
   assert(type(old) == 'function', name .. ' missing')
   FTO[name] = function(self, ...)
      pcall(function()
         local e = self._entity
         if e and e.get_id then
            local r = _rec(e:get_id())
            r[field] = r[field] + 1
            r.inst = self
         end
      end)
      return old(self, ...)
   end
   return old
end

function CELL.counters(id)
   local r = _by_entity[id]
   if not r then return { moves = 0, rescore = 0, check = 0 } end
   return { moves = r.moves, rescore = r.rescore, check = r.check }
end

function CELL.zero(id)
   local r = _rec(id)
   r.moves, r.rescore, r.check = 0, 0, 0
end

-- Combat output per attacker id for the convergence arm (G-769): begin_assault
-- calls and battery damage. Read-only, pcall-guarded, outside every fix
-- (V-381's begin_assault wrapper included; a transparent tail call keeps this
-- frame out of its caller window).
local _combat = { assaults = {}, batteries = {}, damage = {} }
CELL.combat = _combat

local function _count_combat(CS)
   local old_ba = CS.begin_assault
   assert(type(old_ba) == 'function', 'begin_assault missing')
   CS.begin_assault = function(self, context, ...)
      pcall(function()
         local a = type(context) == 'table' and context.attacker or nil
         if a and a.get_id then
            local id = a:get_id()
            _combat.assaults[id] = (_combat.assaults[id] or 0) + 1
         end
      end)
      return old_ba(self, context, ...)
   end
   local old_bt = CS.battery
   assert(type(old_bt) == 'function', 'battery missing')
   CS.battery = function(self, context, ...)
      pcall(function()
         local a = type(context) == 'table' and context.attacker or nil
         if a and a.get_id then
            local id = a:get_id()
            _combat.batteries[id] = (_combat.batteries[id] or 0) + 1
            _combat.damage[id] = (_combat.damage[id] or 0) + (tonumber(context.damage) or 0)
         end
      end)
      return old_bt(self, context, ...)
   end
end

local function _install_wrappers()
   local FTO = radiant.mods.require('stonehearth.ai.observers.find_target_observer')
   assert(type(FTO) == 'table', 'FindTargetObserver missing')
   assert(rawget(FTO, '_sperf_v276cell') == nil, 'already wrapped')
   FTO._sperf_v276cell = true
   CELL.wrap(FTO, '_update_all_target_scores', 'rescore')
   CELL.wrap(FTO, '_check_for_target', 'check')
   CELL.wrap(FTO, '_on_grid_location_changed', 'moves')
   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   assert(type(CS) == 'table', 'CombatService missing')
   _count_combat(CS)
end

-- Pure: the normalized convergence digest (booleans only; entity ids, hp
-- values, damage rolls and counts differ between boots, their relations do
-- not). raw: moves, rescore, assaults (footman), damage (footman -> goblin),
-- hp/hp0 (footman), thp/thp0 (goblin), cur_target, primary, gid, dist, alive,
-- stance.
function CELL.normalize(raw)
   local function n(v) return tonumber(v) or 0 end
   return {
      moved = n(raw.moves) >= 1,
      engaged = n(raw.assaults) >= 1,
      target_damaged = raw.thp ~= nil and raw.thp0 ~= nil and n(raw.thp) < n(raw.thp0) and n(raw.damage) > 0,
      footman_alive = raw.alive == true and n(raw.hp) > 0,
      locked = raw.gid ~= nil and raw.cur_target == raw.gid and raw.primary == raw.gid,
      adjacent = raw.dist ~= nil and n(raw.dist) <= 2,
      rescore_le_moves = n(raw.rescore) <= n(raw.moves),
      stance = tostring(raw.stance),
   }
end

-- Pure: the arm carried path AND combat output (else the parity is vacuous).
function CELL.converge_verdict(norm)
   if type(norm) ~= 'table' then return 'EMPTY' end
   return (norm.moved and norm.engaged and norm.target_damaged and norm.locked) and 'CARRIED' or 'EMPTY'
end

-- Convergence arm (G-769): the same fixture, but the footman walks and fights
-- for real. It is lifted out of the trench onto the surface `blocks` from the
-- goblin (between the trench and the goblin), its walking speed restored;
-- the aggressive AI then paths to the goblin and melee starts (the goblin is
-- hostile by nature and leashed, so it fights back where it stands).
function CELL.converge(blocks)
   blocks = tonumber(blocks) or 5
   assert(_fx.footman and _fx.footman:is_valid() and _fx.goblin and _fx.goblin:is_valid() and _fx.origin, 'fixture not set up')
   local f, g = _fx.footman, _fx.goblin
   if _fx.speed_modifier then _fx.speed_modifier:destroy(); _fx.speed_modifier = nil end
   local gl = radiant.entities.get_world_grid_location(g)
   local dir = (gl.x >= _fx.origin.x) and -1 or 1
   local sp = radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(gl.x + dir * blocks, gl.y, gl.z))   -- _P3 is defined below
   radiant.terrain.place_entity_at_exact_location(f, sp)
   local r = _by_entity[f:get_id()]
   if r and r.inst then r.inst._last_entity_location = radiant.entities.get_world_location(f) end
   CELL.zero(f:get_id())
   _combat.assaults[f:get_id()], _combat.batteries[f:get_id()], _combat.damage[f:get_id()] = 0, 0, 0
   _fx.conv = { blocks = blocks, start = tostring(radiant.entities.get_world_grid_location(f)),
                hp0 = radiant.entities.get_health(f), thp0 = radiant.entities.get_health(g) }
   -- R333: combat units panic when the attacker's menace exceeds their courage
   -- (combat_panic_observer.lua:69-74); the footman fled the 2000-hp goblin
   -- after one assault (moved, engaged, never adjacent, no damage). A goblin
   -- with menace 0 keeps the fight on; identical in both legs.
   radiant.entities.set_attribute(g, 'menace', 0)
   -- R334: 48 batteries / 960 damage left the goblin at 2000/2000 hp and it
   -- never struck back: ACE's anti-exploit rule buffs a leashed NPC that is hit
   -- from outside its leash (ace_combat_service.lua:37-64, "Stop exploiting!").
   -- The leash exists only to hold the goblin still for the frozen teleport
   -- matrix; the convergence arm drops it and freezes the goblin's walking
   -- instead (the same speed clamp the footman had), so the fight is real:
   -- the footman closes in, hits land, the goblin answers where it stands.
   pcall(function() stonehearth.combat:clear_leash(g) end)
   pcall(function() g:remove_component('stonehearth:leash') end)
   pcall(function() radiant.entities.remove_buff(g, 'stonehearth_ace:buffs:retreating') end)
   _fx.goblin_speed_modifier = g:get_component('stonehearth:attributes'):modify_attribute('speed', { max = 0 })
   stonehearth.combat:set_stance(f, 'aggressive')
   radiant.entities.get_target_table(f, 'aggro'):set_value(g, 10)
   local speed = radiant.entities.get_attribute(f, 'speed')
   assert((tonumber(speed) or 0) > 0, 'speed not restored: ' .. tostring(speed))
   log:always('V276CELL CONVERGE blocks=%d start=%s goblin=%s speed=%s hp0=%s thp0=%s', blocks, _fx.conv.start, tostring(gl), tostring(speed), tostring(_fx.conv.hp0), tostring(_fx.conv.thp0))
   return { ok = true, blocks = blocks, start = _fx.conv.start, goblin_at = tostring(gl), speed = speed }
end

function CELL.converge_read()
   assert(_fx.conv, 'converge not started')
   local f, g = _fx.footman, _fx.goblin
   local fid = f:get_id()
   local c = CELL.counters(fid)
   local r = _by_entity[fid]
   local inst = r and r.inst or nil
   local function id(e) return (e and e.is_valid and e:is_valid()) and e:get_id() or nil end
   local gid = id(g)
   local fl = f:is_valid() and radiant.entities.get_world_grid_location(f) or nil
   local gl = gid and radiant.entities.get_world_grid_location(g) or nil
   local raw = {
      blocks = _fx.conv.blocks, start = _fx.conv.start,
      moves = c.moves, rescore = c.rescore, check = c.check,
      assaults = _combat.assaults[fid] or 0, batteries = _combat.batteries[fid] or 0, damage = _combat.damage[fid] or 0,
      goblin_assaults = gid and (_combat.assaults[gid] or 0) or 0,
      hp = f:is_valid() and radiant.entities.get_health(f) or 0, hp0 = _fx.conv.hp0,
      thp = gid and radiant.entities.get_health(g) or nil, thp0 = _fx.conv.thp0,
      cur_target = inst and id(inst._current_target) or nil, primary = id(stonehearth.combat:get_primary_target(f)), gid = gid,
      dist = (fl and gl) and math.max(math.abs(fl.x - gl.x), math.abs(fl.z - gl.z)) or nil,
      alive = f:is_valid(), stance = stonehearth.combat:get_stance(f),
      loc = tostring(fl), goblin_at = tostring(gl),
   }
   local norm = CELL.normalize(raw)
   local verdict = CELL.converge_verdict(norm)
   log:always('V276CELL CONVERGE READ verdict=%s moves=%d rescore=%d check=%d assaults=%d damage=%d hp=%s/%s thp=%s/%s dist=%s target=%s primary=%s gid=%s',
      verdict, raw.moves, raw.rescore, raw.check, raw.assaults, raw.damage, tostring(raw.hp), tostring(raw.hp0), tostring(raw.thp), tostring(raw.thp0), tostring(raw.dist), tostring(raw.cur_target), tostring(raw.primary), tostring(raw.gid))
   return { ok = true, verdict = verdict, raw = raw, norm = norm }
end

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end

local function _find_citizen(player_id, job_uri)
   local Cube3 = _radiant.csg.Cube3
   local cube = Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   local fallback = nil
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id then
         local job = e:get_component('stonehearth:job')
         if job then
            if job:get_job_uri() == job_uri then return e end
            fallback = fallback or e
         end
      end
   end
   return fallback
end

-- Builds the fixture. spec: { dx = 40, dz = 40, dist = 12 } offsets from the
-- footman's current grid location.
function CELL.setup(spec)
   spec = spec or {}
   local dx, dz, dist = tonumber(spec.dx) or 40, tonumber(spec.dz) or 40, tonumber(spec.dist) or 12
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local footman = _find_citizen('player_1', 'stonehearth:jobs:footman')
   assert(footman, 'no citizen found')
   local anchor = radiant.entities.get_world_grid_location(footman)
   local base = radiant.terrain.get_point_on_terrain(_P3(anchor.x + dx, anchor.y, anchor.z + dz))
   -- A 2-high plateau did not confine the footman (R329 fix leg: it dropped
   -- off and walked toward the goblin, 29 moves before the first arm). A
   -- trench does: 1 block wide (z), 3 deep, 14 long (x base-2 .. base+11),
   -- dug out of the natural terrain; nothing climbs 3 blocks without a ladder
   -- and combat units do not build ladders. Arms teleport along the trench.
   local region = Region3()
   region:add_cube(Cube3(_P3(base.x - 2, base.y - 3, base.z), _P3(base.x + 12, base.y, base.z + 1)))
   radiant.terrain.subtract_region(region)
   _fx.region = region
   _fx.fill_tag = radiant.terrain.get_block_tag_at(_P3(base.x, base.y - 4, base.z)) or radiant.terrain.get_block_tag_from_kind('rock')
   -- Exact placement on the trench floor: place_entity's standable-point search
   -- walked the footman 13 blocks along the trench in R329 and dropped it next
   -- to the goblin (melee, footman died, every arm invalid).
   radiant.terrain.place_entity_at_exact_location(footman, _P3(base.x, base.y - 3, base.z))
   _fx.origin = radiant.entities.get_world_grid_location(footman)
   assert(_fx.origin.x == base.x and _fx.origin.z == base.z and _fx.origin.y <= base.y - 2,
      'footman not at the trench origin: ' .. tostring(_fx.origin) .. ' base=' .. tostring(base))

   if not stonehearth.population:get_population('goblins') then
      stonehearth.player:add_player('goblins', 'stonehearth:kingdoms:goblin', { is_npc = true })
   end
   local g = radiant.entities.create_entity('stonehearth:monsters:goblins:goblin', { owner = 'goblins' })
   pcall(radiant.entities.equip_item, g, 'stonehearth:weapons:jagged_cleaver')
   pcall(function()
      radiant.entities.set_attribute(g, 'max_health', 2000)
      radiant.entities.set_health(g, 2000)
   end)
   -- Goblin on the natural surface 20 blocks east of the origin (the trench
   -- ends at base.x+11): inside the 64-block sight sphere, unreachable both
   -- ways (3-block walls). Exact placement, then a hard separation check.
   -- The village terrain is 128x128 around the origin; a point beyond it is
   -- not placeable (R330 control leg: the goblin landed on the footman). Go
   -- east when that stays inside the map, otherwise west.
   local span = math.max(20, dist)
   local gx = (base.x + span <= 56) and (base.x + span) or (base.x - span)
   assert(math.abs(gx) <= 60, 'goblin x outside the village terrain: ' .. tostring(gx))
   local gp = radiant.terrain.get_point_on_terrain(_P3(gx, base.y, base.z))
   radiant.terrain.place_entity_at_exact_location(g, gp)
   local gl = radiant.entities.get_world_grid_location(g)
   -- Separated = far along x and outside the trench region; the surface may
   -- sit lower than the trench floor 20 blocks away (R335: goblin y=6, floor
   -- y=7 on a sloping map), so a height comparison is not the right test.
   local in_trench = false
   pcall(function() in_trench = _fx.region:contains(gl) end)
   assert(gl and math.abs(gl.x - _fx.origin.x) >= 15 and not in_trench,
      'goblin not separated from the footman: goblin=' .. tostring(gl) .. ' footman=' .. tostring(_fx.origin))
   pcall(function()
      stonehearth.combat:set_leash(g, gp, 1)
      g:add_component('stonehearth:leash'):create_leash(gp, 1, 1)
   end)
   stonehearth.combat:set_stance(footman, 'aggressive')
   radiant.entities.get_target_table(footman, 'aggro'):set_value(g, 10)
   -- Freeze the footman's own walking (the pattern Stonehearth's combat
   -- autotests use, combat_commands_autotests.lua:242): from here on only the
   -- arm teleports change its grid location, so moves == 1 per arm.
   -- `speed` is a DERIVED attribute on hearthlings (set_attribute throws
   -- "cannot set value for derived attribute"), so clamp it through a
   -- modifier exactly like the shepherding buff does (max = 0).
   _fx.speed_before = radiant.entities.get_attribute(footman, 'speed')
   _fx.speed_modifier = footman:get_component('stonehearth:attributes'):modify_attribute('speed', { max = 0 })
   assert(radiant.entities.get_attribute(footman, 'speed') == 0, 'speed clamp failed: ' .. tostring(radiant.entities.get_attribute(footman, 'speed')))
   _fx.footman, _fx.goblin = footman, g
   CELL.zero(footman:get_id())
   log:always('V276CELL SETUP footman=%d goblin=%d origin=%s goblin_at=%s fill_tag=%s', footman:get_id(), g:get_id(), tostring(_fx.origin), tostring(gp), tostring(_fx.fill_tag))
   return { ok = true, footman = footman:get_id(), goblin = g:get_id(), origin = tostring(_fx.origin), goblin_at = tostring(gp) }
end

local function _inst()
   assert(_fx.footman and _fx.footman:is_valid(), 'fixture not set up')
   local r = _by_entity[_fx.footman:get_id()]
   assert(r and r.inst, 'observer instance not captured yet (no rescore/check/move seen)')
   return r.inst
end

-- Puts the footman back on the origin and re-seeds the observer's last
-- scored location with it, so every arm starts from the same state.
function CELL.reset()
   local inst = _inst()
   radiant.terrain.place_entity(_fx.footman, _P3(_fx.origin.x, _fx.origin.y, _fx.origin.z))
   inst._last_entity_location = radiant.entities.get_world_location(_fx.footman)
   log:always('V276CELL RESET origin=%s last=%s target=%s', tostring(_fx.origin), tostring(inst._last_entity_location), tostring(inst._current_target))
   return { ok = true, loc = tostring(radiant.entities.get_world_grid_location(_fx.footman)), target = tostring(inst._current_target) }
end

function CELL.move(blocks)
   blocks = tonumber(blocks) or 0
   assert(_fx.footman and _fx.origin, 'fixture not set up')
   radiant.terrain.place_entity(_fx.footman, _P3(_fx.origin.x + blocks, _fx.origin.y, _fx.origin.z))
   log:always('V276CELL MOVE blocks=%d to=%s', blocks, tostring(radiant.entities.get_world_grid_location(_fx.footman)))
   return { ok = true, blocks = blocks, loc = tostring(radiant.entities.get_world_grid_location(_fx.footman)) }
end

function CELL.read()
   assert(_fx.footman and _fx.footman:is_valid(), 'fixture not set up')
   local f, g = _fx.footman, _fx.goblin
   local c = CELL.counters(f:get_id())
   local r = _by_entity[f:get_id()]
   local inst = r and r.inst or nil
   local function id(e) return (e and e.is_valid and e:is_valid()) and e:get_id() or nil end
   local assaults = 0
   pcall(function() local ev = stonehearth.combat:get_assault_events(f); for _ in pairs(ev or {}) do assaults = assaults + 1 end end)
   local skipped_band, fix_calls = nil, nil
   pcall(function() local V = require 'patches.v276_recalc'; skipped_band = V.counters.skipped_band; fix_calls = V.counters.calls end)
   local d = {
      moves = c.moves, rescore = c.rescore, check = c.check,
      cur_target = inst and id(inst._current_target) or nil,
      primary = id(stonehearth.combat:get_primary_target(f)),
      task = inst and (inst._task ~= nil) or false,
      hp = radiant.entities.get_health(f), thp = g and g:is_valid() and radiant.entities.get_health(g) or nil,
      assaults = assaults, stance = stonehearth.combat:get_stance(f),
      loc = tostring(radiant.entities.get_world_grid_location(f)),
      last = inst and tostring(inst._last_entity_location) or nil,
      skipped_band = skipped_band, fix_calls = fix_calls,
   }
   log:always('V276CELL READ moves=%d rescore=%d check=%d target=%s primary=%s task=%s hp=%s thp=%s assaults=%d loc=%s last=%s skipped_band=%s',
      d.moves, d.rescore, d.check, tostring(d.cur_target), tostring(d.primary), tostring(d.task), tostring(d.hp), tostring(d.thp), d.assaults, d.loc, tostring(d.last), tostring(d.skipped_band))
   return d
end

function CELL.teardown()
   pcall(function() if _fx.goblin_speed_modifier then _fx.goblin_speed_modifier:destroy(); _fx.goblin_speed_modifier = nil end end)
   pcall(function() if _fx.goblin and _fx.goblin:is_valid() then radiant.entities.kill_entity(_fx.goblin) end end)
   -- Refill the trench with the surrounding block tag (throwaway world; the
   -- footman is lifted out first so it is not entombed).
   pcall(function()
      if _fx.footman and _fx.footman:is_valid() and _fx.origin then
         if _fx.speed_modifier then _fx.speed_modifier:destroy(); _fx.speed_modifier = nil end
         radiant.terrain.place_entity(_fx.footman, _P3(_fx.origin.x, _fx.origin.y + 3, _fx.origin.z - 2))
      end
      if _fx.region and _fx.fill_tag then
         local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
         local b = _fx.region:get_bounds()
         local fill = Region3()
         fill:add_cube(Cube3(b.min, b.max, _fx.fill_tag))
         radiant.terrain.add_region(fill)
      end
   end)
   log:always('V276CELL TEARDOWN')
   return { ok = true }
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v276_cell', false) ~= true then
      return
   end
   local ok, err = pcall(_install_wrappers)
   log:always('V276CELL %s%s', ok and 'INSTALLED (count wrappers on rescore/check/move)' or 'SKIPPED', ok and '' or (' err=' .. tostring(err)))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 103589d9
