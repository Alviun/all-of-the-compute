-- Diagnostic for TaskGroup task creation and destruction rates.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('k5probe'))

local K5Probe = {}

local _created = 0
local _destroyed = 0

function K5Probe.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Preserve the config caller frame.
   local enabled = radiant.util.get_config('k5_probe', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(function()
      local TaskGroup = radiant.mods.require('stonehearth.services.server.tasks.task_group')
      assert(type(TaskGroup._create_task) == 'function', '_create_task missing')
      assert(type(TaskGroup._on_task_destroyed) == 'function', '_on_task_destroyed missing')
      assert(rawget(TaskGroup, '_sperf_probe_old__create_task') == nil, 'already probed')

      TaskGroup._sperf_probe_old__create_task = TaskGroup._create_task
      TaskGroup._create_task = function(self, ...)
         _created = _created + 1
         return self:_sperf_probe_old__create_task(...)
      end

      TaskGroup._sperf_probe_old__on_task_destroyed = TaskGroup._on_task_destroyed
      TaskGroup._on_task_destroyed = function(self, ...)
         _destroyed = _destroyed + 1
         return self:_sperf_probe_old__on_task_destroyed(...)
      end
   end)
   if not ok then
      log:always('K5PROBE SKIPPED err=%s', tostring(err))
      return
   end

   local function _summary(tag, t0)
      local dt = math.max(1, radiant.get_realtime() - t0)
      log:always('K5PROBE %s created=%d destroyed=%d live=%d elapsed_s=%d rate_per_s=%.2f',
         tag, _created, _destroyed, _created - _destroyed, dt, _created / dt)
   end

   -- Report cumulative totals every 60 seconds and once at benchmark end.
   local t0 = radiant.get_realtime()
   local _w0 = nil   -- benchmark-window baseline
   local ticks = 0
   local done_reported = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf k5probe summary', 5000, function()
      if done_reported then
         return
      end
      ticks = ticks + 1
      if ticks % 12 == 0 then
         _summary('SUMMARY', t0)
      end
      local sp = rawget(_G, 'aoc')
      -- Snapshot counters at benchmark start.
      if not _w0 and sp and sp.benchmark_window_t0 then
         _w0 = { created = _created, destroyed = _destroyed, t = radiant.get_realtime() }
      end
      if sp and sp.benchmark_done then
         done_reported = true
         _summary('FINAL', t0)
         if _w0 then
            local dt = math.max(1, radiant.get_realtime() - _w0.t)
            local dc = _created - _w0.created
            log:always('K5PROBE FINAL_WINDOW created=%d destroyed=%d elapsed_s=%d rate_per_s=%.2f',
               dc, _destroyed - _w0.destroyed, dt, dc / dt)
         end
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   log:always('K5PROBE INSTALLED')
end

return K5Probe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fa457678
