--[[
   V-1057 A finished flight clears only its own panic (kill switch v1057_fix=false; server, MPGate first).

   The panic dispatcher (panic_dispatcher.lua:14-28) takes the threat the watcher found, flees from it and ends with
   stonehearth:combat:stop_panicking, whose run writes set_panicking_from(entity, nil) (stop_panicking_action.lua:7-9)
   whatever the entity is panicking from by then. When another attacker hits during the flight, CombatPanicObserver
   stores that attacker as the new panic (combat_panic_observer.lua:53-80); the dispatcher's abort filter lets a
   change to a valid threat pass (:8-11), the flight from the first attacker runs to its end, and its closing step
   wipes the newer panic. The citizen stops fleeing next to the attacker that just hit it, until the avoid observer
   picks a threat again or the next hit lands.

   Fix: the watcher's think output is remembered per entity (the threat this plan flees from), and the closing step
   leaves the panic alone when the entity is by then panicking from another valid entity. The dispatcher ends as
   before, the watcher finds the newer threat at its next thought and that plan clears it. Same threat, no threat,
   an invalid threat or no remembered plan: stock's clear.
]]

local MPGate = require 'lib.mp_gate'

local V1057 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1057'))
local _installed = false
local _c = { plans = 0, cleared = 0, kept = 0, mp = 0, faults = 0, delivered = 0 }
V1057.counters = _c
V1057._cell_active = false

local WATCHER = 'stonehearth.ai.actions.combat.panic_watcher_action'
local STOP = 'stonehearth.ai.actions.combat.stop_panicking_action'
local PIN_WATCH = { 'ai/actions/combat/panic_watcher_action', 55, 61 }   -- _set_panicking
local PIN_STOP = { 'ai/actions/combat/stop_panicking_action', 7, 9 }     -- run

-- entity id -> id of the threat its current plan flees from; an entry lives from the watcher's output to the closing
-- step (an aborted plan's entry is replaced by the next output). Emptied if it ever grows past MAX.
local _plan, _plan_n = {}, 0
local MAX = 2048
V1057._plan = function() return _plan end

local function _remember(entity, threat)
   local id, tid = entity:get_id(), threat:get_id()
   if _plan[id] == nil then
      if _plan_n >= MAX then _plan, _plan_n = {}, 0 end
      _plan_n = _plan_n + 1
   end
   _plan[id] = tid
   _c.plans = _c.plans + 1
end

-- true when the entity panics from a valid entity other than the one its finished plan fled from
local function _newer_panic(entity)
   local id = entity:get_id()
   local planned = _plan[id]
   if planned == nil then return false end
   _plan[id] = nil
   _plan_n = _plan_n - 1
   local cur = stonehearth.combat:get_panicking_from(entity)
   return cur ~= nil and cur:is_valid() and cur:get_id() ~= planned
end

function V1057._wrap_watch(orig)
   return function(self, threat, ...)
      if not MPGate.latched() then
         local ok = pcall(_remember, self._entity, threat)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return orig(self, threat, ...)
   end
end

function V1057._wrap_stop(orig)
   return function(self, ai, entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, ...)
      end
      local ok, keep = pcall(_newer_panic, entity)
      if not ok then
         _c.faults = _c.faults + 1
      elseif keep then
         _c.kept = _c.kept + 1
         if not V1057._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1057 DELIVERED #1 a finished flight left a newer panic in place (stock clears it)') end)
         end
         return
      end
      _c.cleared = _c.cleared + 1
      return orig(self, ai, entity, ...)
   end
end

local function _pinned(fn, pin, what)
   assert(type(fn) == 'function', what .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(pin[1], 1, true) and d.linedefined == pin[2] and d.lastlinedefined == pin[3],
      what .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

function V1057._install(W, S)
   assert(type(W) == 'table' and type(S) == 'table', 'panic actions missing')
   assert(rawget(W, '_aoc_v1057') == nil and rawget(S, '_aoc_v1057') == nil, 'already patched')
   local set, run = rawget(W, '_set_panicking'), rawget(S, 'run')
   _pinned(set, PIN_WATCH, 'PanicWatcher._set_panicking')
   _pinned(run, PIN_STOP, 'StopPanicking.run')
   W._aoc_v1057, S._aoc_v1057 = true, true
   W._set_panicking = V1057._wrap_watch(set)
   S.run = V1057._wrap_stop(run)
end

function V1057.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1057_fix', true) == false then
      log:always('PATCH v1057_fix SKIPPED (kill switch mods.aoc.v1057_fix=false)')
      return
   end
   local ok, err = pcall(function() V1057._install(radiant.mods.require(WATCHER), radiant.mods.require(STOP)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1057', _c) end) end
   log:always('PATCH v1057_fix %s', ok and 'INSTALLED (a finished flight clears the panic only when it is still its own; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1057
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6bf8a69
