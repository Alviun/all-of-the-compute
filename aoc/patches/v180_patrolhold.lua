--[[
   V-180 patrol branch (gate v180_patrol_fix, default OFF since CR-227; mods.aoc.v180_patrol_fix=true enables; server, first branch
   MPGate.latched()). A soldier no longer runs off to catch up with its patrol leader while an enemy is on it.

   Cause (CR-224). ACE's ChasePatrolParty (stonehearth_ace/ai/actions/chase_patrol_party_action.lua:26-59, priority 1.0
   inside work) makes a party member that stands farther than its formation offset + 4 blocks from the patrol leader
   drop what it carries and chase the leader. It checks neither the member's own fight nor enemies near it, so it takes
   over in every gap of the combat activity (before aggro, during a cooldown) and walks the soldier out of melee:
   Alviun's report "går normalt bort mitt i närstrid".

   Fix. A wrapper on the live class's _rethink, reached through the compound action factory's _base_action
   (stonehearth/services/server/ai/compound_action_factory.lua:39). While the member has a primary target in the world
   (stonehearth:combat_state) or an aggro entry in the world within HOLD_RADIUS blocks, it gives no think output and
   asks again every RECHECK of game time and whenever its primary target changes; with no such enemy the original
   runs unchanged. The aggro table is read only where it already exists (radiant.entities.get_target_table would
   create the component). The recheck timer and listener belong to the thinking instance: the wrapped stop_thinking
   and every pass that runs the original destroy them first.
]]

local MPGate = require 'lib.mp_gate'

local V180P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v180p'))
local _installed = false
local _c = { rethinks = 0, held = 0, held_primary = 0, held_aggro = 0, released = 0, delegated = 0, mp = 0, rechecks = 0,
             cleanups = 0, faults = 0, delivered = 0 }
V180P.counters = _c
V180P._cell_active = false

local HOLD_RADIUS = 16
local RECHECK = '5m'
local PINS = {
   _rethink = { file = 'ai/actions/chase_patrol_party_action.lua', from = 26, to = 59 },
   stop_thinking = { file = 'ai/actions/chase_patrol_party_action.lua', from = 61, to = 63 },
}
V180P.HOLD_RADIUS = HOLD_RADIUS

local function _in_world(e)
   return e ~= nil and e:is_valid() and radiant.entities.exists_in_world(e)
end

-- the enemy that keeps a member at its fight, or nil
function V180P.engaged(entity)
   local cs = entity:get_component('stonehearth:combat_state')
   local pt = cs and cs:get_primary_target()
   if _in_world(pt) then
      return pt, 'primary'
   end
   local ttc = entity:get_component('stonehearth:target_tables')
   local tables = ttc and ttc._sv and ttc._sv.target_tables
   local aggro = tables and tables.aggro
   if aggro then
      for _, entry in pairs(aggro:get_entries() or {}) do
         local e = entry and entry.entity
         if _in_world(e) and radiant.entities.distance_between(entity, e) <= HOLD_RADIUS then
            return e, 'aggro'
         end
      end
   end
   return nil
end

local function _drop_hold(self)
   local h = rawget(self, '_aoc_v180_hold')
   if h then
      self._aoc_v180_hold = nil
      _c.cleanups = _c.cleanups + 1
      if h.timer then pcall(function() h.timer:destroy() end) end
      if h.listener then pcall(function() h.listener:destroy() end) end
   end
end
V180P._drop_hold = _drop_hold

function V180P._wrap_rethink(orig)
   local wrapped
   wrapped = function(self, ai, entity, party_component)
      _c.rethinks = _c.rethinks + 1
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, party_component)
      end
      local ok, enemy, why = pcall(V180P.engaged, entity)
      if not ok then
         _c.faults = _c.faults + 1
         enemy = nil
      end
      if not enemy then
         if rawget(self, '_aoc_v180_hold') then
            _c.released = _c.released + 1
         end
         _drop_hold(self)
         _c.delegated = _c.delegated + 1
         return orig(self, ai, entity, party_component)
      end
      _c.held = _c.held + 1
      if why == 'primary' then _c.held_primary = _c.held_primary + 1 else _c.held_aggro = _c.held_aggro + 1 end
      if _c.delivered == 0 and not V180P._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V180P DELIVERED #1 a soldier with an enemy on it did not leave to chase its patrol leader') end)
      end
      ai:set_debug_progress('v180: holding the patrol chase while an enemy is on this member')
      -- one recheck timer and one target listener per thinking instance; a pass while held only renews the timer
      local h = rawget(self, '_aoc_v180_hold')
      if not h then
         h = {}
         self._aoc_v180_hold = h
         h.listener = radiant.events.listen(entity, 'stonehearth:combat:primary_target_changed', function()
               if rawget(self, '_aoc_v180_hold') == h then
                  _c.rechecks = _c.rechecks + 1
                  wrapped(self, ai, entity, party_component)
               end
            end)
      end
      if h.timer then pcall(function() h.timer:destroy() end) end
      h.timer = stonehearth.calendar:set_timer('v180 patrol hold', RECHECK, function()
            if rawget(self, '_aoc_v180_hold') == h then
               h.timer = nil
               _c.rechecks = _c.rechecks + 1
               wrapped(self, ai, entity, party_component)
            end
         end)
   end
   return wrapped
end

function V180P._wrap_stop_thinking(orig)
   return function(self, ai, entity, args)
      _drop_hold(self)
      return orig(self, ai, entity, args)
   end
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #pin.file
   return src:sub(-#pin.file) == pin.file and (cut <= 0 or src:sub(cut, cut) == '/')
      and d.linedefined == pin.from and d.lastlinedefined == pin.to
end

local function _install()
   local F = radiant.mods.require('stonehearth_ace.ai.actions.chase_patrol_party_action')
   assert(type(F) == 'table', 'chase_patrol_party_action missing')
   local C = rawget(F, '_base_action')
   assert(type(C) == 'table', 'compound action without _base_action')
   assert(rawget(C, '_aoc_v180p') == nil, 'already patched')
   local r, s = rawget(C, '_rethink'), rawget(C, 'stop_thinking')
   assert(_pinned(r, PINS._rethink), '_rethink is not the pinned ACE body')
   assert(_pinned(s, PINS.stop_thinking), 'stop_thinking is not the pinned ACE body')
   rawset(C, '_aoc_v180p', { _rethink = r, stop_thinking = s })
   rawset(C, '_rethink', V180P._wrap_rethink(r))
   rawset(C, 'stop_thinking', V180P._wrap_stop_thinking(s))
end

function V180P.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- Parked CR-227: no valid fix/control pair yet (c65 control's goblin died; c66 at 60000 hp both legs left by fleeing).
   if radiant.util.get_config('v180_patrol_fix', false) ~= true then
      log:always('PATCH v180_patrol_fix SKIPPED (default off: parked; mods.aoc.v180_patrol_fix=true enables)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v180_patrol_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v180p', _c) end)
   log:always('PATCH v180_patrol_fix INSTALLED (a soldier with an enemy on it does not leave to chase its patrol leader)')
end

return V180P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7d36def8
