--[[
   AI allocation reductions for task callbacks and disabled debug logging.

   Cached closures capture only their owning action instance. Replicas preserve
   task state transitions, and lazy logging retains identical enabled output.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v160'))

local V160 = {}
V160.think_observer = nil   -- optional fn(action, state) called by the cached think-progress callback (AI2 phase A)

local _installed = false

-- Counters track skipped formatting and reused closures.
local _c = { n1_saved = 0, n3_skipped = 0, n4_skipped = 0, v054_avoided = 0 }
-- Stock emits only destroyed, started, and completed task states. The started
-- event occurs before TaskFeeder adds actions, and tasks cannot restart, so the
-- started/stopped listeners are unused by first-party code. Compatibility mods
-- can restore them with `v054_full_listeners=true`.
local _v054_full = false

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- =========================================================================
-- Preserve the full _start_stop_thinking method (task_action.lua:54-122).
-- =========================================================================
local function _n1_task_action_closure_hoist()
   local TaskAction = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   assert(type(TaskAction._start_stop_thinking) == 'function', '_start_stop_thinking missing')
   assert(type(TaskAction.update_utility) == 'function', 'update_utility missing')
   assert(type(TaskAction.update_debug_info) == 'function', 'update_debug_info missing')
   assert(rawget(TaskAction, '_sperf_old__start_stop_thinking') == nil, 'already patched')

   -- The following bodies match the stock branches at :58-90.
   local function _think_cb(self)
      local cb = rawget(self, '_sperf_think_cb')
      if cb then
         _c.n1_saved = _c.n1_saved + 1
         return cb
      end
      cb = function(frame, state, think_output)
         -- Read-only observer seam (AI2 phase A, G-782): the live think-progress
         -- callback is the only place readiness is real. A nil check per
         -- callback; the observer never influences the branches below.
         local obs = V160.think_observer
         if obs then pcall(obs, self, state) end
         if self._thinking then  -- Async callback may happen after we've started.
            if state == 'ready' then
               self._log:debug('received ready notification from injected action; current readiness = %s', self._ready)
               if not self._ready then
                  self:update_utility()
                  self._ready = true
                  self._ai:set_think_output()
                  self:update_debug_info()
               end
            elseif state == 'unready' then
               self._log:debug('received unready notification from injected action; current readiness = %s', self._ready)
               if self._ready then
                  self._ready = false
                  self._ai:clear_think_output()
                  self:update_debug_info()
               end
            elseif state == 'rejected' then
               self._log:debug('received reject notification from injected action.')
               self._ready = false
               self._ai:reject("child rejected")
            else
               assert(false, string.format('unknown state %s in set_think_progress_cb', state))
            end
            self:update_debug_info()
         end
      end
      rawset(self, '_sperf_think_cb', cb)
      return cb
   end

   local function _utility_cb(self)
      local cb = rawget(self, '_sperf_utility_cb')
      if cb then
         _c.n1_saved = _c.n1_saved + 1
         return cb
      end
      cb = function()
         self._log:debug('received utility_changed notification from injected action.')
         self:update_utility()
         self:update_debug_info()
      end
      rawset(self, '_sperf_utility_cb', cb)
      return cb
   end

   TaskAction._sperf_old__start_stop_thinking = TaskAction._start_stop_thinking
   TaskAction._start_stop_thinking = function(self)
      local should_think = self._should_think and self._task:__action_can_start_thinking(self)
      if should_think and not self._thinking and not V160._v1301_no_state(self) then  -- should start_thinking (V-1301: with the parent's state)
         self._log:debug('registering think progress handler.')
         self._execution_frame:set_think_progress_cb(_think_cb(self))   -- N1: cached callback.
         if type(self.priority) == 'table' then
            self._execution_frame:set_utility_changed_cb(_utility_cb(self))   -- N1: cached callback.
            self._ai:set_utility(self.priority[1])  -- By default, assume minimum utility, rather than use potentially stale values.
         end

         self._log:debug('start_thinking')
         self._thinking = true
         self._ready = false

         if _v054_full then
            self._started_listener = radiant.events.listen(self._task, 'started', self, self._start_stop_thinking)
            self._stopped_listener = radiant.events.listen(self._task, 'stopped', self, self._start_stop_thinking)
         else
            _c.v054_avoided = _c.v054_avoided + 2   -- Unused stock listeners omitted.
         end
         self._work_available_listener = radiant.events.listen(self._task, 'work_availability_changed', self, self._start_stop_thinking)

         local think_output = V160._v1301_start(self)   -- V-1301: the frame gets the state as it is now, or is not asked
      elseif not should_think and self._thinking then  -- should stop_thinking
         self._log:debug('stop_thinking')
         self._thinking = false
         self._execution_frame:stop_thinking()
         self:update_debug_info()

         if self._started_listener then
            self._started_listener:destroy()
            self._started_listener = nil
         end
         if self._stopped_listener then
            self._stopped_listener:destroy()
            self._stopped_listener = nil
         end
         if self._work_available_listener then
            self._work_available_listener:destroy()
            self._work_available_listener = nil
         end
      end
   end
end

-- =========================================================================
-- Avoid formatting the debug string unless logging is enabled.
-- =========================================================================
local STARTED = 'started'   -- File-local constant from task.lua:1.

local function _n3_task_try_start_lazy_log()
   local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
   assert(type(Task.__action_try_start) == 'function', '__action_try_start missing')
   assert(type(Task._log_state) == 'function', '_log_state missing')
   assert(type(Task._is_work_available) == 'function', '_is_work_available missing')
   assert(rawget(Task, '_sperf_old___action_try_start') == nil, 'already patched')

   Task._sperf_old___action_try_start = Task.__action_try_start
   Task.__action_try_start = function(self, action, worker)
      local entity = action:get_entity()

      -- Check the log level before constructing the detail string.
      if self._log:is_enabled(radiant.log.DETAIL) then
         self:_log_state(string.format('entering __action_try_start (entity:%s)', tostring(entity)))
      else
         _c.n3_skipped = _c.n3_skipped + 1
      end

      if self._state ~= STARTED then
         self._log:detail('task is not currently running.  cannot start! (state:%s)', self._state)
         return false
      end

      if not self._task_group:contains_worker(entity) then
         self._log:detail('task worker %s is already removed.  cannot start!', entity)
         return false
      end

      -- Reject work that became unavailable after __action_can_start, usually
      -- because another action claimed it first.
      if not self:_is_work_available() then
         self:_log_state('cannot start.  no work available.')
         return false
      end

      if not next(self._running_actions) then
         self._log:set_entity(entity)  -- Attribute logs to the sole runner of this task.
      else
         self._log:set_entity(nil)     -- Multiple workers prevent unambiguous attribution.
      end
      self._running_actions[action] = true

      -- If this worker receives the last available job, notify the others that
      -- no work remains. This may cause them to stop thinking.
      if not self:_is_work_available() then
         radiant.events.trigger_async(self, 'work_availability_changed')
      end

      self:_log_state('exiting __action_try_start')
      return true
   end
end

-- =========================================================================
-- Defer tostring in the two injection log paths.
-- =========================================================================
local function _n4_custom_action_lazy_tostring()
   local AIComponent = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(AIComponent.add_custom_action) == 'function', 'add_custom_action missing')
   assert(type(AIComponent.remove_custom_action) == 'function', 'remove_custom_action missing')
   assert(type(AIComponent._get_key_for_custom_action) == 'function', '_get_key_for_custom_action missing')
   assert(type(AIComponent._add_action_internal) == 'function', '_add_action_internal missing')
   assert(type(AIComponent.remove_action) == 'function', 'remove_action missing')
   assert(rawget(AIComponent, '_sperf_old_add_custom_action') == nil, 'already patched')

   AIComponent._sperf_old_add_custom_action = AIComponent.add_custom_action
   AIComponent.add_custom_action = function(self, action_ctor)
      -- Formatting now occurs after the log-level check.
      self._log:debug('adding action "%s" (%s) to %s', action_ctor.name, action_ctor, self._entity)
      _c.n4_skipped = _c.n4_skipped + 1
      local key = self:_get_key_for_custom_action(action_ctor)
      self:_add_action_internal(key, action_ctor)
   end

   AIComponent._sperf_old_remove_custom_action = AIComponent.remove_custom_action
   AIComponent.remove_custom_action = function(self, action_ctor)
      self._log:debug('removing action "%s" (%s) from %s', action_ctor.name, action_ctor, self._entity)
      _c.n4_skipped = _c.n4_skipped + 1
      self:remove_action(action_ctor)
   end
end

-- =========================================================================

-- Counter reporting is benchmark-only.
local function _benchmark_armed()
   local sp = rawget(_G, 'aoc')
   local bench = sp and sp.benchmark
   return bench ~= nil and type(bench.is_armed) == 'function' and bench.is_armed() == true
end

local function _start_counter_reporting()
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v160 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
            log:always('V160COUNTERS %s n1_saved=%d n3_skipped=%d n4_skipped=%d v054_avoided=%d',
            finished and 'FINAL' or 'SUMMARY', _c.n1_saved, _c.n3_skipped, _c.n4_skipped, _c.v054_avoided)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- =========================================================================
-- V-1301 (kill switch mods.aoc.v1301_fix, default on; MPGate.latched_for first). The replica's start branch hands
-- self._ai.CURRENT to the frame's start_thinking, and the engine stops with "start_thinking called with no
-- entity_state" (execution_frame.cpp:878) when it is nil; every caller outside the parent's think pass (stock's and
-- V-172's deferred start, V-533's wake, the task's work_availability_changed) reaches it here. Without the state the
-- branch is not taken: the action stays not thinking, as before the call, and the parent's next think pass decides.
-- A state that cannot be read is treated as present (the start then runs as before). Kept below the replica: V-698
-- and V-1110 pin it by its lines.
-- =========================================================================
local MPGate = require 'lib.mp_gate'
local _v1301_on = false
local _v1301 = { abstained = 0, delivered = 0, late = 0 }
V160.v1301_counters = _v1301
V160._cell_active = false

local function _v1301_state(self)
   return self._ai.CURRENT
end

function V160._v1301_no_state(self)
   if not _v1301_on or MPGate.latched_for('v1301_fix') then return false end
   local ok, state = pcall(_v1301_state, self)
   if not ok or state ~= nil then return false end
   _v1301.abstained = _v1301.abstained + 1
   if _v1301.delivered == 0 and not V160._cell_active then
      _v1301.delivered = 1
      pcall(function() log:always('V1301 DELIVERED #1 a task action start without its parent\'s entity state was left to the parent\'s next think pass') end)
   end
   return true
end

-- V-1301 addendum (CR-967, Codex G-1531, a 1.0.0.2 player report through V-533's wake): the branch read the parent's
-- state at its start (line 103), but the calls before the frame is asked run the parent's code (set_utility can make it
-- think again), and the state can be gone by then: the engine stopped with "start_thinking called with no
-- entity_state". The frame is asked with the state as it is now; without it, what this call registered is undone
-- (not thinking, not ready, its listeners gone) and the parent's next pass decides, as when it was missing at the start.
function V160._v1301_start(self)
   local state = self._ai.CURRENT
   if state == nil and _v1301_on and not MPGate.latched_for('v1301_fix') then
      self._thinking = false
      self._ready = false
      for _, k in ipairs({ '_started_listener', '_stopped_listener', '_work_available_listener' }) do
         local h = rawget(self, k)
         if h then
            pcall(function() h:destroy() end)
            self[k] = nil
         end
      end
      _v1301.late = _v1301.late + 1
      return nil
   end
   return self._execution_frame:start_thinking(self._args, state)
end

function V160.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   -- Read the compatibility gate once during installation.
   local full = radiant.util.get_config('v054_full_listeners', false)
   _v054_full = (full == true)

   _fix('n1_task_action_closure_hoist', _n1_task_action_closure_hoist)
   _fix('n3_task_try_start_lazy_log', _n3_task_try_start_lazy_log)
   _fix('n4_custom_action_lazy_tostring', _n4_custom_action_lazy_tostring)
   if _benchmark_armed() then
      _start_counter_reporting()
   end

   if radiant.util.get_config('v1301_fix', true) == false then
      log:always('PATCH v1301_fix SKIPPED (kill switch mods.aoc.v1301_fix=false)')
   else
      -- the slot must hold this file's replica (n1 can refuse a slot another module marked)
      local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
      local f = type(TA) == 'table' and rawget(TA, '_start_stop_thinking') or nil
      local d = type(f) == 'function' and debug.getinfo(f, 'S') or nil
      if d and d.linedefined == 101 and tostring(d.source):gsub('\\', '/'):find('aoc/patches/v160_wins.lua', 1, true) then
         _v1301_on = true
         log:always('PATCH v1301_fix INSTALLED (a task action start without its parent\'s entity state is left to the parent\'s next think pass)')
         pcall(function() require('lib.perf_counters').register('v1301', _v1301) end)
      else
         log:always('PATCH v1301_fix SKIPPED err=the task action replica (n1_task_action_closure_hoist) is not installed')
      end
   end
end

return V160
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5cde01c4
