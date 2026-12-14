--[[
   V-453 (gate v453_fix, default ON since 2026-09-11 after the batch153 fix/control cells; kill switch
   mods.aoc.v453_fix=false; blue contract 2026-09-11, G-914): stock GetPrimaryTarget
   (ai/actions/combat/get_primary_target_action.lua) defers its first think output by one game
   loop (:18-24) and installs the target-changed listener after that first update (:21-23).
   _update_think_output (:27-50) checks _is_thinking only at entry (:30); its clear (:34-41)
   calls ai:clear_think_output() FIRST and resets _ready afterwards (:36-37), and that clear can
   synchronously stop this action (the ai drops the frame, stop_thinking runs, _is_thinking is
   false). The same callback then still writes _ready and think output into the stopped ai
   (:48-49), and the deferred start still installs a listener after that write (:21) -- output
   against a stopped ai, and a listener nobody stops. A restart on the same instance sees the old
   clear reset the new start's _ready.

   Fix: replicas of start_thinking (:14-25), _update_think_output (:27-50) and stop_thinking
   (:52-62) on the live class, MPGate.latched() first (shipped bodies in multiplayer), with
   exactly these ownership additions:
     - every start owns a private epoch bound to its exact ai/entity/args; a new start retires
       the previous epoch, stop retires it BEFORE any handle is destroyed;
     - callbacks check the epoch at entry, after the reentrant clear and after the initial
       update/set before the listener is built; _ready is reset BEFORE the reentrant clear, so
       an old epoch's clear never touches a later epoch's ready/output;
     - a new native handle (timer, listener) is held locally until the epoch is confirmed still
       current; otherwise exactly that handle is retired, never adopted into the instance;
     - stop clears only the field it owns; a failed native destroy keeps that handle in a
       bounded module retry ledger and is logged once -- no false release, no replay, no
       mutation of a later epoch.
   The one-game-loop initial delay, the target/visibility test, the shipped run/abort (:64-69),
   the clear_think_output semantics and the listener event are unchanged. Epochs are transient;
   nothing new is saved.

   One bounded `V453 DELIVERED #1` receipt the first time a stale callback would have written
   into a stopped or replaced epoch (the shipped body wrote); cell provenance (the global flag or
   an instance the harness marked _aoc_v453_cell) goes to cell_suppressed.
]]

local MPGate = require 'lib.mp_gate'

local V453 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v453'))
local _installed = false
local _c = {
   starts = 0, updates = 0, stops = 0, outputs = 0, clears = 0,
   stale_timer = 0, stale_after_clear = 0, stale_after_update = 0, stale_listener = 0,
   retired_handles = 0, release_failures = 0, suppressed = 0, cell_suppressed = 0,
   delivered = 0, delegated_mp = 0,
}
V453.counters = _c
V453._cell_active = false
-- Handles whose native destroy threw: kept for a bounded owned retry, never claimed released.
local _debt = {}
V453._debt = _debt

local SRC = 'get_primary_target_action'

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- Cell provenance: the global flag (offline test) or an instance the harness marked _aoc_v453_cell.
local function _suppressed(kind, self)
   if V453._cell_active or (self and self._aoc_v453_cell == true) then
      _c.cell_suppressed = _c.cell_suppressed + 1
   else
      _c.suppressed = _c.suppressed + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V453 DELIVERED #1 a stale primary-target callback (%s) was kept away from a stopped or replaced ai (the shipped body wrote into it)', tostring(kind))
      end
   end
end

-- Destroys a handle the instance no longer owns. A throwing destroy keeps the handle as debt.
local function _release(handle, kind)
   if not handle then
      return true
   end
   local ok, err = pcall(function() handle:destroy() end)
   if ok then
      return true
   end
   _debt[handle] = { kind = kind, err = tostring(err) }
   _c.release_failures = _c.release_failures + 1
   if _c.release_failures == 1 then
      log:always('V453 native %s destroy failed once (kept as owned debt, callback inert): %s', tostring(kind), tostring(err))
   end
   return false
end

local function _live(self, epoch)
   return epoch.active and self._aoc_v453_epoch == epoch
end

-- Replica of _update_think_output (:27-50) bound to one epoch.
function V453._update(self, epoch)
   local ai, entity = epoch.ai, epoch.entity
   -- The clear_think_output has problems below for unknown reasons
   -- Just set think output once and let run abort
   if not self._is_thinking or not _live(self, epoch) then
      return
   end
   _c.updates = _c.updates + 1

   if self._ready then
      -- reset BEFORE the reentrant clear: a stop or restart inside it must not be undone
      self._ready = false
      _c.clears = _c.clears + 1
      ai:clear_think_output()
      if not _live(self, epoch) then
         _c.stale_after_clear = _c.stale_after_clear + 1
         _suppressed('after clear', self)
         return
      end
   end

   local target = stonehearth.combat:get_primary_target(entity)
   if not radiant.entities.can_see(entity, target) then
      return
   end
   if not _live(self, epoch) then
      _c.stale_after_clear = _c.stale_after_clear + 1
      _suppressed('after visibility', self)
      return
   end

   self._ready = true
   _c.outputs = _c.outputs + 1
   ai:set_think_output({ target = target })
end

-- Replica of start_thinking (:14-25) with the epoch.
function V453._start_thinking(self, ai, entity, args)
   local previous = self._aoc_v453_epoch
   if previous then
      previous.active = false
   end
   local epoch = { active = true, ai = ai, entity = entity, args = args }
   self._aoc_v453_epoch = epoch
   _c.starts = _c.starts + 1
   self._ready = false
   self._is_thinking = true

   local timer = radiant.on_game_loop_once('GetPrimaryTarget start_thinking', function()
      if not _live(self, epoch) then
         _c.stale_timer = _c.stale_timer + 1
         _suppressed('timer', self)
         return
      end
      V453._update(self, epoch)
      if not _live(self, epoch) then
         -- the initial update/set stopped or replaced this epoch: no listener for it
         _c.stale_after_update = _c.stale_after_update + 1
         _suppressed('after initial update', self)
         return
      end
      local listener = radiant.events.listen(entity, 'stonehearth:combat:primary_target_changed', function()
         if not _live(self, epoch) then
            _c.stale_listener = _c.stale_listener + 1
            _suppressed('listener', self)
            return
         end
         V453._update(self, epoch)
      end)
      if not _live(self, epoch) then
         -- retired while registering: exactly this handle goes, the instance keeps nothing of it
         _c.retired_handles = _c.retired_handles + 1
         _release(listener, 'listener')
         return
      end
      self._target_changed_trace = listener
   end)
   if _live(self, epoch) then
      self._delay_start_timer = timer
   else
      _c.retired_handles = _c.retired_handles + 1
      _release(timer, 'timer')
   end
end

-- Replica of stop_thinking (:52-62): the epoch is retired before any handle is destroyed.
function V453._stop_thinking(self, ai, entity, args)
   _c.stops = _c.stops + 1
   local epoch = self._aoc_v453_epoch
   if epoch then
      epoch.active = false
   end
   self._is_thinking = false
   if self._delay_start_timer then
      local h = self._delay_start_timer
      self._delay_start_timer = nil
      _release(h, 'timer')
   end
   if self._target_changed_trace then
      local h = self._target_changed_trace
      self._target_changed_trace = nil
      _release(h, 'listener')
   end
end

-- Wraps the three bodies on the live class; exposed for the offline test.
function V453._wrap(C)
   assert(type(C) == 'table', 'GetPrimaryTarget missing')
   assert(rawget(C, '_aoc_v453') == nil, 'already patched')
   local old_start = _pin(C.start_thinking, 'start_thinking', 14, 25)
   local old_update = _pin(C._update_think_output, '_update_think_output', 27, 50)
   local old_stop = _pin(C.stop_thinking, 'stop_thinking', 52, 62)
   _pin(C.run, 'run', 64, 69)
   C._aoc_v453 = true
   C.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_start(self, ai, entity, args)
      end
      return V453._start_thinking(self, ai, entity, args)
   end
   C._update_think_output = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_update(self, ai, entity, args)
      end
      local epoch = self._aoc_v453_epoch
      if not epoch then
         return old_update(self, ai, entity, args)   -- an instance started by the shipped body (late latch)
      end
      return V453._update(self, epoch)
   end
   C.stop_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_stop(self, ai, entity, args)
      end
      return V453._stop_thinking(self, ai, entity, args)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.combat.get_primary_target_action')
   V453._wrap(C)
end

function V453.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v453_fix', true) ~= true then
      log:always('PATCH v453_fix SKIPPED (kill switch mods.aoc.v453_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v453_fix %s', ok and 'INSTALLED (primary-target think output bound to its start epoch: no write or listener after a stop or restart; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v453', _c) end)
   end
end

return V453
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 73b525a9
