--[[
   V-533 (G-913 design; gate mods.aoc.v533_fix, default ON since 0.96 after its 2026-11-01 cells; kill switch =false):
   a finite Task's TaskAction stops thinking when the task has no free slot (task.lua:259-286 answers false)
   and the composed _start_stop_thinking (v160_wins.lua:101-143 under v172_fix.lua:236-249) destroys the
   action's work_availability_changed listener with it (v160_wins.lua:138-141). When the slot frees again
   (task.lua:347-356 fires work_availability_changed asynchronously) nothing wakes the waiting action until its
   parent happens to stop and restart it.

   Fix: after the composed _start_stop_thinking RETURNS (so a native child->parent stop/destroy inside it is
   respected), an action that should think, is not thinking, has no armed V-172 delayed start, is not destroyed
   and belongs to a started task gets ONE private waiter on its task's work_availability_changed. The waiter only
   re-enters the action's own _start_stop_thinking; the original decides. It is retired as soon as the action
   thinks again, stops thinking, is destroyed, or the session latches multiplayer. The original listener
   lifecycle, Task counts, leases and the V-128/V-160/V-172/V-300 bodies are untouched; no timer, no poll.

   Ownership: each waiter is a record with its own ticket held in the action's own slot; a callback whose record
   is no longer the action's current one does nothing. The record is published (pending) BEFORE the native
   listen: a delivery during listen only marks it dirty and is replayed once the returned handle is owned; a
   listen that throws leaves an inert UNCERTAIN owner and the instance is never registered again (no blind
   re-registration); a handle returned after its record was retired is released at once. A release that throws
   is kept in a module ledger (never recorded as released) and retried on later passes. MPGate.latched() is the
   first branch of every wrapper; a remote enable retires every live waiter.

   One bounded `V533 DELIVERED #1` the first time a waiter woke an action that then started thinking (cell
   traffic never books it).
]]

local V533 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v533'))
local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local KEY = '_aoc_v533_waiter'
local POISON = '_aoc_v533_uncertain'
local STARTED = 'started'   -- task.lua:1

local _installed = false
local _ticket = 0
local _live = {}    -- rec -> action, every waiter that is pending/live
local _debt = {}    -- handles whose release threw
local _c = { armed = 0, retired = 0, woke = 0, woke_started = 0, stale = 0, dirty_replays = 0, armed_skips = 0, no_state_skips = 0,
             listen_faults = 0, obsolete_returns = 0, release_faults = 0, debt_retries = 0, debt_released = 0,
             mp_retired = 0, delivered = 0, cell_woke_started = 0, err = 0 }
V533.counters = _c
V533._cell_active = false
-- Seam: the event bus (real by default; the offline cell injects a fake one).
V533._deps = {
   listen = function(task, event, fn) return radiant.events.listen(task, event, fn) end,
   latched = function() return MPGate.latched() end,
}

local function _release(h)
   local ok, err = pcall(function() h:destroy() end)
   if not ok then
      _c.release_faults = _c.release_faults + 1
      _debt[#_debt + 1] = h
      RF.once('v533.release', err)
   end
   return ok
end

local function _retry_debt()
   if #_debt == 0 then return end
   local keep = {}
   for _, h in ipairs(_debt) do
      _c.debt_retries = _c.debt_retries + 1
      local ok = pcall(function() h:destroy() end)
      if ok then _c.debt_released = _c.debt_released + 1 else keep[#keep + 1] = h end
   end
   _debt = keep
end

local function _retire(self, rec)
   if rawget(self, KEY) == rec then rawset(self, KEY, nil) end
   _live[rec] = nil
   rec.state = 'retired'
   _c.retired = _c.retired + 1
   local h = rec.handle
   rec.handle = nil
   if h then _release(h) end
end

local function _waiting(self)
   if not self._should_think or self._thinking then return false end
   if rawget(self, '_sperf_armed') or rawget(self, '_sperf_destroyed') then return false end
   local task = self._task
   if not task or not self._execution_frame then return false end
   return rawget(task, '_state') == STARTED
end

function V533._wake(self, rec)
   if rec.state == 'pending' then
      rec.dirty = true   -- delivered while listen ran: replayed once the handle is owned
      return
   end
   if rec.state ~= 'live' or rawget(self, KEY) ~= rec then
      _c.stale = _c.stale + 1
      return
   end
   if V533._deps.latched() then return end
   if rawget(self, '_sperf_armed') then
      _c.armed_skips = _c.armed_skips + 1   -- V-172's delayed start owns the next decision
      return
   end
   if rawget(self, '_sperf_destroyed') or V533._no_state(self) then return end   -- V-1117, at the end of this file
   _c.woke = _c.woke + 1
   self:_start_stop_thinking()
   if self._thinking then
      if V533._cell_active then
         _c.cell_woke_started = _c.cell_woke_started + 1
      else
         _c.woke_started = _c.woke_started + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            local tid = ''
            pcall(function() tid = tostring(self._task:get_id()) end)
            log:always('V533 DELIVERED #1 a finite task freed a slot and its waiting action resumed thinking without a parent restart (task %s)', tid)
         end
      end
   end
end

local function _arm(self)
   _ticket = _ticket + 1
   local rec = { ticket = _ticket, state = 'pending', dirty = false, handle = nil }
   rawset(self, KEY, rec)
   _live[rec] = self
   local task = self._task
   local ok, h = pcall(function()
      return V533._deps.listen(task, 'work_availability_changed', function()
         return V533._wake(self, rec)
      end)
   end)
   if not ok then
      -- The listen may have registered before it threw: keep this record as an inert UNCERTAIN owner and never
      -- register this instance again; the original error stays visible.
      rec.state = 'uncertain'
      rawset(self, POISON, true)
      _c.listen_faults = _c.listen_faults + 1
      RF.once('v533.listen', h)
      return
   end
   if rawget(self, KEY) ~= rec or rec.state ~= 'pending' then
      -- Retired while listen ran (a re-entrant stop/destroy): the returned handle is obsolete.
      _c.obsolete_returns = _c.obsolete_returns + 1
      if h then _release(h) end
      return
   end
   rec.handle = h
   rec.state = 'live'
   _c.armed = _c.armed + 1
   if rec.dirty then
      rec.dirty = false
      _c.dirty_replays = _c.dirty_replays + 1
      V533._wake(self, rec)
   end
end

local function _reconcile(self)
   _retry_debt()
   local rec = rawget(self, KEY)
   if _waiting(self) then
      if not rec and not rawget(self, POISON) then _arm(self) end
   elseif rec and rec.state ~= 'uncertain' then
      _retire(self, rec)
   elseif rec then
      -- an UNCERTAIN owner leaves with the waiting state; the instance stays poisoned
      rawset(self, KEY, nil)
      _live[rec] = nil
   end
end
V533._reconcile = _reconcile

function V533.retire_all(reason)
   local n = 0
   for rec, action in pairs(_live) do
      n = n + 1
      if rec.state == 'uncertain' then
         _live[rec] = nil
         if rawget(action, KEY) == rec then rawset(action, KEY, nil) end
      else
         _retire(action, rec)
      end
   end
   _c.mp_retired = _c.mp_retired + n
   return n
end

-- Installs the three wrappers on a TaskAction class whose current bodies are already the composed ones.
-- `dname` is the destroy slot ('__user_destroy' under unclasslib, else 'destroy').
function V533._install_on(TA, dname)
   assert(rawget(TA, '_aoc_v533') == nil, 'already patched')
   local prev_sst = TA._start_stop_thinking
   local prev_destroy = TA[dname]
   assert(type(prev_sst) == 'function' and type(prev_destroy) == 'function', 'bodies missing')
   TA._aoc_v533 = true
   TA._start_stop_thinking = function(self, ...)
      if V533._deps.latched() then return prev_sst(self, ...) end
      local ret = prev_sst(self, ...)
      local ok, err = pcall(_reconcile, self)
      if not ok then
         _c.err = _c.err + 1
         RF.once('v533.reconcile', err)
      end
      return ret
   end
   TA[dname] = function(self, ...)
      if not V533._deps.latched() then
         local rec = rawget(self, KEY)
         if rec then
            -- the release never blocks the original teardown; a failure stays in the debt ledger
            local ok, err = pcall(function()
               if rec.state == 'uncertain' then
                  rawset(self, KEY, nil); _live[rec] = nil
               else
                  _retire(self, rec)
               end
            end)
            if not ok then
               _c.err = _c.err + 1
               RF.once('v533.destroy', err)
            end
         end
      end
      return prev_destroy(self, ...)
   end
end

local function _src_has(fn, needle)
   local d = debug.getinfo(fn, 'S')
   return d and type(d.source) == 'string' and d.source:gsub('\\', '/'):find(needle, 1, true) ~= nil
end

local function _install()
   local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
   assert(type(TA) == 'table' and type(Task) == 'table', 'TaskAction/Task missing')
   assert(type(Task.__action_can_start_thinking) == 'function', '__action_can_start_thinking missing')
   -- Composition preflight (G-913): V-160's replica is in place and V-172's wrapper is the current outermost
   -- _start_stop_thinking and destroy body; any other owner (AI2 shadow, a foreign wrapper) keeps stock.
   assert(rawget(TA, '_sperf_old__start_stop_thinking') ~= nil, 'V-160 replica not installed')
   assert(rawget(TA, '_sperf_v172') == true, 'V-172 not installed')
   assert(_src_has(TA._start_stop_thinking, 'aoc/patches/v172_fix.lua'), 'unknown _start_stop_thinking owner')
   local dname = (type(rawget(TA, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
   assert(_src_has(TA[dname], 'aoc/patches/v172_fix.lua'), 'unknown destroy owner')
   assert(rawget(TA, '_sperf_ai2') == nil, 'AI2 shadow owns TaskAction')
   V533._install_on(TA, dname)
end

function V533.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v533_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v533_fix', true) == false then
      log:always('PATCH v533_fix SKIPPED (kill switch mods.aoc.v533_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v533_fix %s', ok and 'INSTALLED (finite-task availability waiter after the composed _start_stop_thinking; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() MPGate.subscribe('v533', function() V533.retire_all('mp') end) end)
      pcall(function() require('lib.perf_counters').register('v533', _c) end)
   end
end

-- V-1117: the composed _start_stop_thinking hands self._ai.CURRENT to the frame's start_thinking, and the engine
-- stops with "start_thinking called with no entity_state" when it is nil (0.96.8 player report, a rescue task). The
-- state exists only inside the parent's own thinking pass; without it the wake does nothing, the waiter stays and
-- that pass decides. Kept at the end of the file: V-698 and V-1110 pin the wrapper above by its line numbers.
function V533._no_state(self)
   local ok, state = pcall(function() return self._ai.CURRENT end)
   if ok and state ~= nil then return false end
   _c.no_state_skips = _c.no_state_skips + 1
   return true
end

return V533
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dadb8348
