--[[
   V-687 (blue P8; G-1015 BUILD/TEST pre-GO for the two parts before impact; default on since G-1019's default-GO
   after the fix/control cells, kill switch v687_fix=false; SP-only via lib.mp_gate):
   stock AttackRanged:_create_projectile (attack_ranged_action.lua:190-203) creates AND places the projectile, then
   calls start(); ACE's ProjectileComponent:start (ace_projectile_component.lua:15-57, written onto the base class)
   computes the first vector through _get_vector_to_target (:118), which adds the target offset to the target mob's
   world location. A valid target without a world location (not in the world) makes that `nil + Point3` throw inside
   start(), so ACE's AttackRanged:_shoot (ace_attack_ranged_action.lua:128-191) aborts after the projectile was placed
   but before begin_assault: the placed projectile is left behind for the session. The same throw repeats in the
   flight game loop when the target loses its world location before impact.

   Fix, before impact only, and only for a target whose mob read back no world location (G-1018: a getter that throws
   or a missing mob is no proof of absence, so those keep the stock path and its behaviour unchanged):
   1. _shoot wrapper: a valid target without a world location fires nothing -- no entity, no assault (the same form
      as ACE's own invalid-target return). Otherwise the original runs inside the owned window below.
   2. pinned replica of stock _create_projectile: inside that window, a target that became invalid or lost its world
      location during create/place gets its projectile destroyed and an owned sentinel error, which the _shoot
      wrapper catches -- an owned safe abort, no swallowed foreign error. Outside the window, stock behaviour.
   3. pinned replica of ACE's ProjectileComponent:start: the flight loop's invalid-target branch also takes a valid
      target without a world location while NOT impacted (destroy trace + entity; the projectile's pre_destroy
      listener in _shoot ends the assault). After impact nothing changes: pending impact, fade and effect cleanup
      keep their order.
   MPGate.latched() is the first branch of all three bodies -> the captured originals. No cooldown refund, no RNG.

   Receipt: one bounded `V687 DELIVERED #1` the first time a real (non-cell) abort happened. Under V687._cell_active
   the aborts book cell_events.

   V-1338 (kill switch v1338_fix, default on; row v1338_projectile): in the start replica's flight loop the length
   and the speed step are computed only while the projectile has not hit. After the hit neither is used: the
   target's place and facing are still read by _get_vector_to_target and followed, and the hit tick itself computes
   both. One bounded `V1338 DELIVERED #1 projectile` outside a cell.

   V-1408 (kill switch v1408_fix, default on; row v1408_projectile): after the hit ACE keeps the projectile's game-loop
   trace while its effect fades and re-reads the target every tick (_get_vector_to_target, ace_projectile_component.lua
   :118-122); a target still valid but no longer in the world made `nil + offset` throw there (Ottoman's town bench
   2026-11-27, leg1_on.log:5306). In the start replica's flight loop, after the hit and only for a target whose mob read
   back no world location (the same proof as before impact), the projectile keeps last tick's target place (offset
   included) and facing and the vector kept at impact, which is all ACE's function returns after the hit. One hit, one
   assault end and the removal stay as they were; a target that moves on keeps being followed.

   V-1535 (kill switch v1535_fix, default on, independent of v687_fix; row v1535_siege): siege weapons shoot from a
   timer (stock siege_attack_ranged_action.lua:112-117) through ACE's SiegeAttackRanged:_shoot
   (ace_siege_attack_ranged_action.lua:6-65), which checks only is_valid(); the stock _create_projectile (:185-198)
   places the projectile and start() throws `nil + Point3` in _get_vector_to_target for a target that left the world
   while the timer ran (Ottoman MP cell 2026-12-07, run1.log:9846), leaving the placed projectile and no assault. A
   valid target whose mob read back no world location (the same proof as above) gets no shot: no projectile, no
   assault, as ACE's own invalid-target return. MPGate.latched() first -> ACE's _shoot. One bounded `V1535 DELIVERED #1`.
]]

local MPGate = require 'lib.mp_gate'

local V687 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v687'))
local _installed = false
local _c = { shots = 0, preshot_skips = 0, create_aborts = 0, flight_aborts = 0, delegated_mp = 0, cell_events = 0, delivered = 0,
             v1338_after_hit = 0, v1338_delivered = 0, v1408_kept = 0, v1408_delivered = 0,
             siege_shots = 0, siege_skips = 0, siege_delegated_mp = 0, v1535_delivered = 0 }
local _v1338 = false   -- read at install (v1338_fix)
local _v1408 = false   -- read at install (v1408_fix)
V687.counters = _c
V687._cell_active = false

local AR_PATH = 'stonehearth.ai.actions.combat.attack_ranged_action'
local PC_PATH = 'stonehearth.components.projectile.projectile_component'
local PINS = {
   shoot = { 'ace_attack_ranged_action.lua', 128, 191, '7dd9dbd2:3350' },
   create = { 'attack_ranged_action.lua', 190, 203, '6704d069:935' },
   start = { 'ace_projectile_component.lua', 15, 57, '4129f2e3:1845' },
   vector = { 'ace_projectile_component.lua', 118, 133, '77b51a9b:758' },
   siege = { 'ace_siege_attack_ranged_action.lua', 6, 65, '0641b2d4:3240' },
}
local SA_PATH = 'stonehearth.ai.actions.combat.siege_attack_ranged_action'
V687.PINS = PINS

local SENTINEL = setmetatable({}, { __tostring = function() return 'v687 owned create abort' end })
V687.SENTINEL = SENTINEL

function V687.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V687.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. tostring(p[4]))
end

-- Where the target is, read without adding a mob the way ACE's add_component('mob') would. Only 'absent' -- a mob
-- whose world location read succeeded and returned nil -- may abort. 'nomob' (no mob component) and 'unknown' (a
-- getter that threw) keep the stock path: the fix has no proof there, so the original runs and behaves as it does.
local function _get_mob(target)
   return target:get_component('mob')
end
local function _get_loc(mob)
   return mob:get_world_location()
end
local function _where(target)
   local ok, mob = pcall(_get_mob, target)
   if not ok then return 'unknown' end
   if mob == nil then return 'nomob' end
   local ok2, loc = pcall(_get_loc, mob)
   if not ok2 then return 'unknown' end
   return loc == nil and 'absent' or 'placed'
end
V687._where = _where

local function _book(kind, what)
   if kind == 'preshot' then _c.preshot_skips = _c.preshot_skips + 1
   elseif kind == 'create' then _c.create_aborts = _c.create_aborts + 1
   else _c.flight_aborts = _c.flight_aborts + 1 end
   if V687._cell_active then
      _c.cell_events = _c.cell_events + 1
      return
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V687 DELIVERED #1 %s: %s', kind, what)
   end
end

function V687._wrap(AR, PC)
   assert(rawget(AR, '_aoc_v687') == nil and rawget(PC, '_aoc_v687') == nil, 'already patched')
   local old_shoot = rawget(AR, '_shoot')
   local old_create = rawget(AR, '_create_projectile')
   local old_start = rawget(PC, 'start')
   V687.orig = { shoot = old_shoot, create = old_create, start = old_start }
   AR._aoc_v687 = true
   PC._aoc_v687 = true

   AR._shoot = function(self, attacker, target, weapon_data)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_shoot(self, attacker, target, weapon_data)
      end
      _c.shots = _c.shots + 1
      if target and target:is_valid() and _where(target) == 'absent' then
         _book('preshot', 'a ranged shot at a target without a world location was not fired (no projectile, no assault)')
         return
      end
      self._aoc_v687_window = true
      local res = { pcall(old_shoot, self, attacker, target, weapon_data) }
      self._aoc_v687_window = nil
      if not res[1] then
         if res[2] == SENTINEL then
            _book('create', 'the target left the world while the projectile was created; the projectile was destroyed before start, no assault')
            return
         end
         error(res[2], 0)
      end
      return unpack(res, 2, table.maxn(res))
   end

   -- stock attack_ranged_action.lua:190-203; only the check before start() is added, and only inside the window
   AR._create_projectile = function(self, attacker, target, projectile_speed, projectile_uri)
      if MPGate.latched() or not rawget(self, '_aoc_v687_window') then
         return old_create(self, attacker, target, projectile_speed, projectile_uri)
      end
      projectile_uri = projectile_uri or 'stonehearth:weapons:arrow' -- default projectile is an arrow
      local projectile = radiant.entities.create_entity(projectile_uri, { owner = attacker })
      local projectile_component = projectile:add_component('stonehearth:projectile')
      projectile_component:set_speed(projectile_speed)
      projectile_component:set_target_offset(self._target_offset)
      projectile_component:set_target(target)

      local projectile_origin = self:_get_world_location(self._attacker_offset, attacker)
      radiant.terrain.place_entity_at_exact_location(projectile, projectile_origin)

      if not target:is_valid() or _where(target) == 'absent' then
         radiant.entities.destroy_entity(projectile)
         error(SENTINEL, 0)
      end
      projectile_component:start()
      return projectile
   end

   -- ACE ace_projectile_component.lua:15-57; one added branch in the flight loop, before impact only
   PC.start = function(self)
      if MPGate.latched() then
         return old_start(self)
      end
      if self._gameloop_trace then
         return
      end

      local vector = self:_get_vector_to_target()
      self:_face_direction(vector)
      self:_load_json_options()

      self._gameloop_trace = radiant.on_game_loop('projectile movement', function()
            if not self._target:is_valid() and not self._impacted then
               self:_destroy_gameloop_trace()
               radiant.entities.destroy_entity(self._entity)
               return
            end
            -- V-687: a valid target whose mob read back no world location (not a getter error, not a missing mob)
            -- before impact takes the invalid-target branch
            if not self._impacted and _where(self._target) == 'absent' then
               _book('flight', 'a projectile whose target left the world before impact was removed with its assault')
               self:_destroy_gameloop_trace()
               radiant.entities.destroy_entity(self._entity)
               return
            end

            local vector
            if _v1408 and self._impacted and self._vector ~= nil and _where(self._target) == 'absent' then
               -- V-1408: the target left the world after the hit: last tick's place and facing, the vector kept at impact
               vector = _radiant.csg.Point3(self._vector)
               _c.v1408_kept = _c.v1408_kept + 1
               if _c.v1408_delivered == 0 and not V687._cell_active then
                  _c.v1408_delivered = 1
                  pcall(function() log:always('V1408 DELIVERED #1 projectile: a projectile whose target left the world after the hit kept its last place instead of an error') end)
               end
            else
               vector = self:_get_vector_to_target()
            end
            local distance, move_distance
            if _v1338 and self._impacted then
               -- V-1338: after the hit the length and the speed step are not used
               _c.v1338_after_hit = _c.v1338_after_hit + 1
               if _c.v1338_delivered == 0 and not V687._cell_active then
                  _c.v1338_delivered = 1
                  pcall(function() log:always('V1338 DELIVERED #1 projectile: a projectile following its target after the hit skipped the unused length and speed step') end)
               end
            else
               distance = vector:length()
               move_distance = self:_get_distance_per_gameloop(self._speed)
            end

            -- projectile moves speed units every gameloop
            if not self._impacted and distance <= move_distance then
               self:_trigger_impact()
            end

            if self._impacted then
               -- if it's already impacted, just move it along with the target
               local rotated_vector = radiant.math.rotate_about_y_axis(vector, self._target_facing - self._impact_facing)

               self._mob:move_to(self._target_location)
               self:_face_direction(rotated_vector)
            else
               vector:normalize()
               vector:scale(move_distance)

               local projectile_location = self._mob:get_world_location()
               local new_projectile_location = projectile_location + vector

               self._mob:move_to(new_projectile_location)
               self:_face_direction(vector)
            end
         end)
   end
end

-- V-1535: ACE's siege _shoot (pinned) behind the same proof of absence as the ranged preshot.
function V687._wrap_siege(SA)
   assert(rawget(SA, '_aoc_v1535') == nil, 'siege already patched')
   local old_shoot = rawget(SA, '_shoot')
   V687.orig_siege = old_shoot
   SA._aoc_v1535 = true
   SA._shoot = function(self, attacker, target, weapon_data)
      if MPGate.latched() then
         _c.siege_delegated_mp = _c.siege_delegated_mp + 1
         return old_shoot(self, attacker, target, weapon_data)
      end
      _c.siege_shots = _c.siege_shots + 1
      if target and target:is_valid() and _where(target) == 'absent' then
         _c.siege_skips = _c.siege_skips + 1
         if V687._cell_active then
            _c.cell_events = _c.cell_events + 1
         elseif _c.v1535_delivered == 0 then
            _c.v1535_delivered = 1
            pcall(function() log:always('V1535 DELIVERED #1 a siege shot at a target without a world location was not fired (no projectile, no assault)') end)
         end
         return
      end
      return old_shoot(self, attacker, target, weapon_data)
   end
end

local function _install_siege()
   local SA = radiant.mods.require(SA_PATH)
   assert(type(SA) == 'table', 'siege attack class missing')
   _pin(rawget(SA, '_shoot'), 'siege')
   V687._wrap_siege(SA)
end

local function _v1535_install()
   if radiant.util.get_config('v1535_fix', true) == false then
      log:always('PATCH v1535_siege SKIPPED (kill switch mods.aoc.v1535_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1535_siege SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install_siege)
   log:always('PATCH v1535_siege %s', ok and 'INSTALLED (a siege shot at a target without a world location fires nothing; MP delegates to ACE)' or ('SKIPPED err=' .. tostring(err)))
end

local function _install()
   local AR = radiant.mods.require(AR_PATH)
   local PC = radiant.mods.require(PC_PATH)
   assert(type(AR) == 'table' and type(PC) == 'table', 'attack/projectile class missing')
   _pin(rawget(AR, '_shoot'), 'shoot')
   _pin(rawget(AR, '_create_projectile'), 'create')
   _pin(rawget(PC, 'start'), 'start')
   _pin(PC._get_vector_to_target, 'vector')
   V687._wrap(AR, PC)
end

function V687.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v687_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1535_siege SKIPPED (patches disabled -- baseline mode)')
      return
   end
   _v1535_install()
   if radiant.util.get_config('v687_fix', true) == false then
      log:always('PATCH v687_fix SKIPPED (kill switch mods.aoc.v687_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v687_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v687_fix %s', ok and 'INSTALLED (ranged shots at or projectiles toward a target without a world location abort before impact with their entity and assault; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v687', _c) end)
      _v1338 = radiant.util.get_config('v1338_fix', true) ~= false
      if _v1338 then
         log:always('PATCH v1338_projectile INSTALLED (a projectile following its target after the hit skips the unused length and speed step)')
      else
         log:always('PATCH v1338_projectile SKIPPED (kill switch mods.aoc.v1338_fix=false)')
      end
      _v1408 = radiant.util.get_config('v1408_fix', true) ~= false
      if _v1408 then
         log:always('PATCH v1408_projectile INSTALLED (a projectile whose target left the world after the hit keeps its last place)')
      else
         log:always('PATCH v1408_projectile SKIPPED (kill switch mods.aoc.v1408_fix=false)')
      end
   end
end

-- test seam: the V-1338 step without an install
function V687._set_v1338(on) _v1338 = on == true end
function V687.v1338_on() return _v1338 end
function V687._set_v1408(on) _v1408 = on == true end
function V687.v1408_on() return _v1408 end

return V687
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4d3884dc
