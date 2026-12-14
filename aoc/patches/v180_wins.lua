--[[
   Correct TaskFeeder cleanup when a worker leaves its task group.

   The stock listener uses a non-existent event name. Bind the existing method
   directly to worker_removed so its instance/payload calling convention and
   normal destroy cleanup remain intact.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v180'))

local V180 = {}

local _installed = false
local _c = { n6_unfed = 0, n6_feeders = 0, n6_feeders_fixed = 0 }

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _n6_task_feeder_event_typo()
   local TaskFeeder = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
   assert(type(TaskFeeder._start_feeding) == 'function', '_start_feeding missing')
   assert(type(TaskFeeder._unfeed) == 'function', '_unfeed missing')
   assert(rawget(TaskFeeder, '_sperf_old__start_feeding') == nil, 'already patched')

   -- Count through the method wrapper rather than replacing the listener.
   -- Bind the method directly so the event API owns the argument convention.
   -- A method wrapper preserves the caller's argument signature.
   assert(rawget(TaskFeeder, '_sperf_old__unfeed') == nil, 'unfeed already patched')
   TaskFeeder._sperf_old__unfeed = TaskFeeder._unfeed
   TaskFeeder._unfeed = function(self, worker, ...)
      _c.n6_unfed = _c.n6_unfed + 1
      return self:_sperf_old__unfeed(worker, ...)
   end

   TaskFeeder._sperf_old__start_feeding = TaskFeeder._start_feeding
   TaskFeeder._start_feeding = function(self)
      self:_sperf_old__start_feeding()
      _c.n6_feeders = _c.n6_feeders + 1

      -- Replace the listener on the misspelled event while keeping the same
      -- field so the stock stop and destroy paths still release it.
      if self._worker_removed_listener then
         self._worker_removed_listener:destroy()
         self._worker_removed_listener = nil
      end
      -- Register the unbound method exactly like stock. Instance listeners call
      -- fn(instance, ...), so a one-argument closure receives the wrong object.
      self._worker_removed_listener = radiant.events.listen(
         self._task_group, 'worker_removed', self, self._unfeed)
      _c.n6_feeders_fixed = _c.n6_feeders_fixed + 1
   end
end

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
   interval = radiant.set_realtime_interval('sperf v180 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         log:always('V180COUNTERS %s n6_unfed=%d n6_feeders=%d n6_relistened=%d',
            finished and 'FINAL' or 'SUMMARY', _c.n6_unfed, _c.n6_feeders, _c.n6_feeders_fixed)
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

function V180.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   _fix('n6_task_feeder_event_typo', _n6_task_feeder_event_typo)
   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V180
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3a7dc4ca
