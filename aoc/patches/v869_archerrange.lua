--[[
   V-869 (gate v869_fix, default on; kill switch mods.aoc.v869_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29:
   "idag skjuter dem alltid precis så det är innanför sin range ... om dem flyttar sig bara lite så måste archern flytta
   sig 1 block för att kunna skjuta igen").
   A ranged attacker that cannot shoot moves in one of two ways, and both stop on the first block where the target is in
   range and in sight, exactly at the edge of the range, so one step of the target starts a new move:
     reposition (attack_ranged_move_to_targetable_location, priority 0.3, the usual one): ACE's MoveToTargetableLocation
       (ai/actions/combat/move_to_targetable_location_action.lua) walks stonehearth:goto_location to a point in range
       with a callback built at :89 that follow_path (ACE's run, monkey_patches/ace_follow_path_action.lua:18-174,
       :139-153) asks on every grid step;
     chase (attack_ranged_path_to_target, priority 0.2, the fallback): ACE's chase until targetable
       (ai/actions/combat/chase_entity_until_targetable_action.lua) runs stonehearth:chase_entity with
       grid_location_changed_cb = is_entity_targetable.
   Fix: for those two callbacks and a ranged main weapon (weapon data with a range of at least MIN_RANGE) the walk stops
   once the target is also inside range minus a margin (MARGIN_SHARE of the range, at most MARGIN_MAX blocks), measured
   with ACE's own elevation-adjusted location_in_range; the reposition measures to the attacker's primary target, the
   target its attack was planned for. The walk gets a copy of its arguments with that callback, and it still ends where
   it would have ended at the latest (its destination, or the chased target). Melee weapons, other walks, a foreign
   callback and MP keep the arguments they were given. The chase is wrapped outside R-584's run (which reads the callback
   from its arguments), so no run body is replaced here.
]]

local MPGate = require 'lib.mp_gate'

local V869 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v869'))
local _installed = false
local _c = { chases = 0, repositions = 0, margined = 0, held = 0, mp = 0, faults = 0, delivered = 0 }
V869.counters = _c
V869.MIN_RANGE = 6          -- below this a weapon counts as melee reach
V869.MARGIN_SHARE = 0.15    -- of the weapon range
V869.MARGIN_MAX = 3         -- blocks

local CHASE_SRC = 'ai/actions/combat/chase_entity_until_targetable_action'
local SEEK_SRC = 'ai/actions/combat/move_to_targetable_location_action'
local SEEK_CB_LINE = 89
V869.FOLLOW_PIN = { 'ace_follow_path_action', 18, 174 }

-- V-600 through the game's require (package.loaded is never filled in the game); made once so a walk step allocates no
-- closure; not a tail call (env.lua resolves a relative require from the calling frame)
function V869._require_v600()
   local m = require('patches.v600_rangedheight')
   return m
end

V869._deps = {
   weapon = function(e) return stonehearth.combat:get_main_weapon(e) end,
   weapon_data = function(w) return radiant.entities.get_entity_data(w, 'stonehearth:combat:weapon_data') end,
   range = function(e, w) return stonehearth.combat:get_weapon_range(e, w) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   -- the rule the attack itself is decided by: V-600's corrected elevation predicate while it is active (G-1333: an archer
   -- 16 blocks above was "out" of its inner range under the shipped guard although it could shoot), else ACE's
   in_range = function(a, t, r)
      local okv, V600 = pcall(V869._require_v600)
      if okv and type(V600) == 'table' and type(V600.active) == 'function' and V600.active() and r > 0 then
         return V600._ranged_in_range(a, t, r)
      end
      return stonehearth.combat:location_in_range(a, t, r)
   end,
   primary = function(e) return stonehearth.combat:get_primary_target(e) end,
}

local function _src(cb)
   if type(cb) ~= 'function' then return nil end
   local d = debug.getinfo(cb, 'S')
   return tostring(d.source):gsub('\\', '/'), d.linedefined
end

local function _is_targetable_cb(cb)
   local s = _src(cb)
   return s ~= nil and s:find(CHASE_SRC, 1, true) ~= nil
end
V869._is_targetable_cb = _is_targetable_cb

local function _is_seek_cb(cb)
   local s, line = _src(cb)
   return s ~= nil and line == SEEK_CB_LINE and s:find(SEEK_SRC, 1, true) ~= nil
end
V869._is_seek_cb = _is_seek_cb

-- the inner range the walk closes to, or nil for a weapon that is not ranged
function V869._inner_range(entity)
   local deps = V869._deps
   local w = deps.weapon(entity)
   local data = w and w:is_valid() and deps.weapon_data(w)
   if not (data and data.range) then return nil end
   local r = deps.range(entity, w)
   if type(r) ~= 'number' or r < V869.MIN_RANGE then return nil end
   return r - math.min(V869.MARGIN_MAX, r * V869.MARGIN_SHARE)
end

-- true when the target is in range but not yet inside the inner range: keep walking
local function _hold(entity, target)
   local ok, keep_going = pcall(function()
      if not (target and target:is_valid()) then return false end
      local inner = V869._inner_range(entity)
      if not inner then return false end
      local a, t = V869._deps.location(entity), V869._deps.location(target)
      if not (a and t) then return false end
      return not V869._deps.in_range(a, t, inner)
   end)
   if not ok then
      _c.faults = _c.faults + 1
      return false
   end
   if keep_going then
      _c.held = _c.held + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V869 DELIVERED #1 a ranged attacker kept closing past the edge of its range before it stopped') end)
      end
   end
   return keep_going
end

-- stops where the original stops, and only once the target is also inside the inner range
function V869._margin_cb(cb)
   return function(entity, target)
      local stop = cb(entity, target)
      if not stop then return stop end
      if _hold(entity, target) then return false end
      return stop
   end
end

-- the reposition callback takes no arguments; the attacker and its primary target are bound here
function V869._seek_margin_cb(cb, entity)
   return function(...)
      local stop = cb(...)
      if not stop then return stop end
      local ok, target = pcall(V869._deps.primary, entity)
      if not ok then
         _c.faults = _c.faults + 1
         return stop
      end
      if _hold(entity, target) then return false end
      return stop
   end
end

local function _copy_with(args, cb, keys)
   local copy = {}
   for k, v in pairs(args) do copy[k] = v end
   for _, k in ipairs(keys) do
      if copy[k] ~= args[k] then return nil end
   end
   copy.grid_location_changed_cb = cb
   return copy
end

function V869._wrap(orig)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args, ...)
      end
      local cb = args and args.grid_location_changed_cb
      if not _is_targetable_cb(cb) then return orig(self, ai, entity, args, ...) end
      _c.chases = _c.chases + 1
      local ok, inner = pcall(V869._inner_range, entity)
      if not (ok and inner) then return orig(self, ai, entity, args, ...) end
      local copy = _copy_with(args, V869._margin_cb(cb), { 'target', 'stop_distance' })
      if not copy then
         _c.faults = _c.faults + 1
         return orig(self, ai, entity, args, ...)
      end
      _c.margined = _c.margined + 1
      return orig(self, ai, entity, copy, ...)
   end
end

function V869._wrap_follow(orig)
   return function(self, ai, entity, args, ...)
      local cb = args and args.grid_location_changed_cb
      if cb == nil then return orig(self, ai, entity, args, ...) end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args, ...)
      end
      if not _is_seek_cb(cb) then return orig(self, ai, entity, args, ...) end
      _c.repositions = _c.repositions + 1
      local ok, inner = pcall(V869._inner_range, entity)
      if not (ok and inner) then return orig(self, ai, entity, args, ...) end
      local copy = _copy_with(args, V869._seek_margin_cb(cb, entity), { 'path', 'stop_distance' })
      if not copy then
         _c.faults = _c.faults + 1
         return orig(self, ai, entity, args, ...)
      end
      _c.margined = _c.margined + 1
      return orig(self, ai, entity, copy, ...)
   end
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.chase_entity_action')
   local F = radiant.mods.require('stonehearth.ai.actions.follow_path_action')
   assert(type(C) == 'table', 'ChaseEntity missing')
   assert(type(F) == 'table', 'FollowPathAction missing')
   assert(rawget(C, '_aoc_v869') == nil and rawget(F, '_aoc_v869') == nil, 'already patched')
   local run = rawget(C, 'run')
   assert(type(run) == 'function', 'ChaseEntity.run missing')
   local follow = rawget(F, 'run')
   assert(type(follow) == 'function', 'FollowPathAction.run missing')
   -- V-1236 installs first and replaces ACE's run with its pinned copy; then the ACE body it certified is checked here
   local ace = follow
   if rawget(F, '_aoc_v1236') == true and rawequal(follow, rawget(F, '_aoc_v1236_run')) then ace = rawget(F, '_aoc_v1236_ace_run') end
   local d = debug.getinfo(ace, 'S')
   local pin = V869.FOLLOW_PIN
   assert(_basename(d.short_src) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3],
      'FollowPathAction.run is not ACE\'s body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(stonehearth.combat.location_in_range) == 'function', 'ACE location_in_range missing')
   assert(type(stonehearth.combat.get_primary_target) == 'function', 'get_primary_target missing')
   rawset(C, '_aoc_v869', true)
   rawset(F, '_aoc_v869', true)
   rawset(C, 'run', V869._wrap(run))
   rawset(F, 'run', V869._wrap_follow(follow))
end

function V869.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v869_fix', true) == false then
      log:always('PATCH v869_fix SKIPPED (kill switch mods.aoc.v869_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v869_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v869', _c) end)
   log:always('PATCH v869_fix INSTALLED (ranged attackers close %d%% (at most %d blocks) into their range before a reposition or chase stops; MP keeps stock)',
      math.floor(V869.MARGIN_SHARE * 100 + 0.5), V869.MARGIN_MAX)
end

return V869
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71e0b760
