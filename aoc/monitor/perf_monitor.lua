--[[
   Performance monitor for the server and client Lua VMs.

   It samples each game loop and periodically writes a structured PERFMON line:

      PERFMON ctx=server t=123.4 heap_mb=87.2 frame_avg_ms=51.3 frame_max_ms=210
              long50=12 long100=3 loops=300 speed=1.02 jit=true

   Fields:
     t             real seconds since monitor start
     heap_mb       Lua heap (collectgarbage 'count' / 1024) at report time
     frame_avg_ms  mean real ms between game loops over the report window
     frame_max_ms  worst single gap in the window
     long50/100    loops in the window whose gap exceeded 50 / 100 ms
     loops         loop count in the window (sanity/denominator)
     speed         game-time seconds advanced per real second (server only;
                   0 = paused). Omitted on the client.
     jit           whether LuaJIT is the running VM

   The per-loop path avoids tables, closures, and string construction.

   Config (user_settings.json / stonehearth.json):
     mods.aoc.monitor_enabled     (default true)
     mods.aoc.monitor_interval_s  (default 15, min 5)
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('monitor'))

local PerfMonitor = {}

-- Module-local state keeps one monitor instance per VM.
local _ctx = 'unknown'
local _enabled = false
local _interval_s = 15
local _listener = nil

local _t0 = 0             -- monitor start (real seconds)
local _last_loop_r = nil  -- realtime of previous loop
local _win_start = 0      -- start of current report window
local _frame_sum = 0
local _frame_max = 0
-- The nominal server tick is about 51 ms; use >60 ms for actual stalls.
local _long60 = 0
local _long100 = 0
local _loops = 0

-- Optional per-stall diagnostics. Official benchmark series keep this off.
local _diag = false

-- Game-speed estimate for the server VM.
local _gs_now = nil
local _anchor_r = 0
local _anchor_g = 0
local _speed = 0

local _is_jit = rawget(_G, 'jit') ~= nil

local function _report(r)
   local heap_mb = collectgarbage('count') / 1024
   local avg = _loops > 0 and (_frame_sum / _loops) or 0

   if _gs_now then
      log:always(
         'PERFMON ctx=%s t=%.1f heap_mb=%.1f frame_avg_ms=%.1f frame_max_ms=%.0f long60=%d long100=%d loops=%d speed=%.2f jit=%s',
         _ctx, r - _t0, heap_mb, avg, _frame_max, _long60, _long100, _loops, _speed, tostring(_is_jit))
   else
      log:always(
         'PERFMON ctx=%s t=%.1f heap_mb=%.1f frame_avg_ms=%.1f frame_max_ms=%.0f long60=%d long100=%d loops=%d jit=%s',
         _ctx, r - _t0, heap_mb, avg, _frame_max, _long60, _long100, _loops, tostring(_is_jit))
   end

   _win_start = r
   _frame_sum = 0
   _frame_max = 0
   _long60 = 0
   _long100 = 0
   _loops = 0
end

local function _on_game_loop()
   local r = radiant.get_realtime()

   if _last_loop_r then
      local dt = (r - _last_loop_r) * 1000
      -- Exclude gaps caused by loading, debugging, or leaving the game window.
      -- The lower loop count still exposes the interruption.
      if dt >= 0 and dt < 30000 then
         _frame_sum = _frame_sum + dt
         _loops = _loops + 1
         if dt > _frame_max then
            _frame_max = dt
         end
         if dt > 60 then
            _long60 = _long60 + 1
            if dt > 100 then
               _long100 = _long100 + 1
            end
            if _diag then
               -- Wall time and t correlate stalls with benchmark lifecycle events.
               log:always('PERFDIAG ctx=%s t=%.1f dur=%.0f', _ctx, r - _t0, dt)
            end
         end
      end
   end
   _last_loop_r = r

   -- Estimate game milliseconds per real second and re-anchor twice a second.
   if _gs_now then
      local dr = r - _anchor_r
      if dr >= 0.5 then
         local g = _gs_now()
         _speed = ((g - _anchor_g) / 1000) / dr
         if _speed < 0 then
            _speed = 0
         end
         _anchor_r = r
         _anchor_g = g
      end
   end

   if (r - _win_start) >= _interval_s then
      _report(r)
   end
end

function PerfMonitor.start(context_label)
   if _enabled then
      return   -- Hot reload must not duplicate the game-loop listener.
   end
   _ctx = context_label or 'unknown'

   if not radiant.util.get_config('monitor_enabled', true) then
      log:always('(%s) perf monitor disabled via config', _ctx)
      return
   end

   _interval_s = radiant.util.get_config('monitor_interval_s', 15)
   if type(_interval_s) ~= 'number' or _interval_s < 5 then
      _interval_s = 15
   end

   _diag = radiant.util.get_config('diag_ticks', false) == true
   if _diag then
      log:always('(%s) PERFDIAG per-long-tick logging enabled for this diagnostic session', _ctx)
   end

   if radiant.gamestate and radiant.gamestate.now then
      _gs_now = radiant.gamestate.now
   end

   local r = radiant.get_realtime()
   _t0 = r
   _win_start = r
   if _gs_now then
      _anchor_r = r
      _anchor_g = _gs_now()
   end

   _listener = radiant.on_game_loop('aoc monitor', _on_game_loop)
   _enabled = true

   log:always('(%s) perf monitor started: interval=%ds jit=%s', _ctx, _interval_s, tostring(_is_jit))
end

function PerfMonitor.is_enabled()
   return _enabled
end

-- Debug console helper: aoc.monitor.snapshot()
function PerfMonitor.snapshot()
   return {
      ctx = _ctx,
      enabled = _enabled,
      heap_mb = collectgarbage('count') / 1024,
      speed = _speed,
      jit = _is_jit,
   }
end

return PerfMonitor
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ef19f2d3
