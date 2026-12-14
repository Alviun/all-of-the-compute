--[[
   O(1) active-action counts for task availability queries.

   The counter is seeded lazily and updated with the exact table mutations.
   Periodic full scans verify synchronization and are counted as real work.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v300'))

local V300 = {}

local _installed = false
local _c = {
   z7_calls = 0,               -- _get_active_action_count queries
   z7_seeds = 0,               -- lazy initial scans
   z7_scan_entries_saved = 0,     -- entries actually skipped
   z7_verify_entries_scanned = 0, -- entries read by verification scans
   z7_verifies = 0,
   z7_desync = 0,                 -- must remain zero
   z7_n3_skipped = 0,             -- lazy log formatting preserved from the prior wrapper
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- task.lua:1-4
local STARTED = 'started'
local COMPLETED = 'completed'
local DESTROYED = 'destroyed'

local VERIFY_EVERY = 128

local function _brute(self)
   local n = 0
   for _ in pairs(self._running_actions) do
      n = n + 1
   end
   return n
end

local function _z7_task_active_count()
   local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
   assert(type(Task) == 'table', 'Task class is missing')
   assert(type(Task._get_active_action_count) == 'function', '_get_active_action_count is missing')
   assert(type(Task.__action_stopped) == 'function', '__action_stopped is missing')
   assert(type(Task.__action_try_start) == 'function', '__action_try_start is missing')
   assert(type(Task._is_work_available) == 'function', '_is_work_available is missing')
   assert(type(Task._is_work_finished) == 'function', '_is_work_finished is missing')
   assert(type(Task._log_state) == 'function', '_log_state is missing')
   assert(type(Task._fire_cbs) == 'function', '_fire_cbs is missing')
   assert(type(Task._set_state) == 'function', '_set_state is missing')
   assert(type(Task._destroy) == 'function', '_destroy is missing')
   -- The earlier wrapper must be installed first so this replaces the expected body.
   assert(rawget(Task, '_sperf_old___action_try_start') ~= nil,
      'v160/n3 must patch __action_try_start first')
   assert(rawget(Task, '_sperf_z7') == nil, 'already patched')
   Task._sperf_z7 = true

   -- Lazily seeded O(1) counter.
   Task._get_active_action_count = function(self)
      _c.z7_calls = _c.z7_calls + 1
      local c = rawget(self, '_sperf_ac')
      if c == nil then
         c = _brute(self)
         rawset(self, '_sperf_ac', c)
         _c.z7_seeds = _c.z7_seeds + 1
         return c
      end
      -- Verification scans are real work and must not be counted as saved entries.
      if (_c.z7_calls % VERIFY_EVERY) == 0 then
         _c.z7_verifies = _c.z7_verifies + 1
         _c.z7_verify_entries_scanned = _c.z7_verify_entries_scanned + c
         local truth = _brute(self)
         if truth ~= c then
            _c.z7_desync = _c.z7_desync + 1
            log:always('Z7 DESYNC cached=%d truth=%d; correcting and continuing', c, truth)
            rawset(self, '_sperf_ac', truth)
            return truth
         end
         return c
      end
      -- Only this branch avoids scanning the table.
      _c.z7_scan_entries_saved = _c.z7_scan_entries_saved + c
      return c
   end

   -- Add path: preserve the existing __action_try_start wrapper.
   Task.__action_try_start = function(self, action, worker)
      local entity = action:get_entity()

      if self._log:is_enabled(radiant.log.DETAIL) then
         self:_log_state(string.format('entering __action_try_start (entity:%s)', tostring(entity)))
      else
         _c.z7_n3_skipped = _c.z7_n3_skipped + 1
      end

      if self._state ~= STARTED then
         self._log:detail('task is not currently running.  cannot start! (state:%s)', self._state)
         return false
      end

      if not self._task_group:contains_worker(entity) then
         self._log:detail('task worker %s is already removed.  cannot start!', entity)
         return false
      end

      if not self:_is_work_available() then
         self:_log_state('cannot start.  no work available.')
         return false
      end

      if not next(self._running_actions) then
         self._log:set_entity(entity)
      else
         self._log:set_entity(nil)
      end

      -- Update the counter on the same line as the table mutation.
      if self._running_actions[action] == nil then
         local c = rawget(self, '_sperf_ac')
         if c ~= nil then
            rawset(self, '_sperf_ac', c + 1)
         end
      end
      self._running_actions[action] = true

      if not self:_is_work_available() then
         radiant.events.trigger_async(self, 'work_availability_changed')
      end

      self:_log_state('exiting __action_try_start')
      return true
   end

   -- Remove path: preserve vanilla __action_stopped (:347-371).
   Task.__action_stopped = function(self, action, worker)
      self:_log_state('entering __action_stopped')

      local was_work_available = self:_is_work_available()

      -- Mutate the counter with the table between the two count queries.
      if self._running_actions[action] ~= nil then
         local c = rawget(self, '_sperf_ac')
         if c ~= nil and c > 0 then
            rawset(self, '_sperf_ac', c - 1)
         end
      end
      self._running_actions[action] = nil

      if self._state ~= DESTROYED then
         if not was_work_available and self:_is_work_available() then
            radiant.events.trigger_async(self, 'work_availability_changed')
         end

         if self:_is_work_finished() then
            self._log:debug('task reached max number of completions (%d).  stopping and completing!', self._times)
            self:_set_state(COMPLETED)
            self:_fire_cbs(COMPLETED, self._notify_completed_cbs)
            self._log:debug('destroying self after completion!')
            self:_destroy()
         elseif self._state == STARTED then
            self:_fire_cbs(STARTED, self._notify_interrupted_cbs)
         end
      end

      self:_log_state('exiting __action_stopped')
   end
end

function V300.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.30.0 bundle installing (%s)', tostring(ctx))
   _fix('z7_task_active_count', _z7_task_active_count)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v300', _c)
   end)
end

return V300
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7840a416
