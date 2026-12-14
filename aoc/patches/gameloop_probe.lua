--[[
   Game loop probe (gate gameloop_probe, default off; server; read-only, no product change). The engine's game loop
   triggers "radiant:gameloop:start" and "radiant:gameloop:end" through the script host (stonehearthd FUN_18076ac00;
   research/LUAJIT_GC64_AND_BACKGROUND_2026-11-12.md). This checks whether Lua listeners receive them and, if so, how
   long the work between them takes per tick: the share of real time the server thread spends inside the loop
   (simulation, Lua game loop and jobs) and the rest (garbage collection steps and sleep). The ordinary Lua
   "radiant:gameloop" event is timed too, to place it inside the window. Every WINDOW_S of real time one row:
     GAMELOOPPROBE ticks starts ends lua_loops busy_ms window_ms busy_pct period_ms max_busy_ms lua_ms speed game_s
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('gameloop_probe'))

local GLP = {}
local WINDOW_S = 10
local _installed = false

local function now_us()
   return _host:get_realtime_us()
end

local function _install()
   local c = { starts = 0, ends = 0, lua_loops = 0, busy_us = 0, max_busy_us = 0, lua_us = 0, period_us = 0, periods = 0 }
   local t_start, last_start, t_lua = nil, nil, nil
   local window_t0 = now_us()
   local game_t0 = 0
   pcall(function() game_t0 = stonehearth.calendar:get_elapsed_time() end)
   radiant.events.listen(radiant, 'radiant:gameloop:start', function()
      local t = now_us()
      c.starts = c.starts + 1
      if last_start then
         c.period_us = c.period_us + (t - last_start)
         c.periods = c.periods + 1
      end
      last_start, t_start = t, t
   end)
   radiant.events.listen(radiant, 'radiant:gameloop', function()
      c.lua_loops = c.lua_loops + 1
      t_lua = now_us()
   end)
   radiant.events.listen(radiant, 'radiant:gameloop:end', function()
      local t = now_us()
      c.ends = c.ends + 1
      if t_start then
         local busy = t - t_start
         c.busy_us = c.busy_us + busy
         if busy > c.max_busy_us then c.max_busy_us = busy end
         t_start = nil
      end
      if t_lua then
         c.lua_us = c.lua_us + (t - t_lua)
         t_lua = nil
      end
   end)
   radiant.set_realtime_interval('aoc gameloop probe', WINDOW_S * 1000, function()
      local t = now_us()
      local window = t - window_t0
      local speed, game = -1, 0
      pcall(function() speed = stonehearth.game_speed:get_game_speed() end)
      pcall(function() game = stonehearth.calendar:get_elapsed_time() - game_t0 end)
      log:always('GAMELOOPPROBE ticks=%d starts=%d ends=%d lua_loops=%d busy_ms=%.1f window_ms=%.1f busy_pct=%.1f period_ms=%.2f max_busy_ms=%.2f lua_to_end_ms=%.1f speed=%s game_s=%.0f',
         math.min(c.starts, c.ends), c.starts, c.ends, c.lua_loops, c.busy_us / 1000, window / 1000,
         window > 0 and 100 * c.busy_us / window or 0, c.periods > 0 and c.period_us / c.periods / 1000 or 0,
         c.max_busy_us / 1000, c.lua_us / 1000, tostring(speed), game)
      c.starts, c.ends, c.lua_loops, c.busy_us, c.max_busy_us, c.lua_us, c.period_us, c.periods = 0, 0, 0, 0, 0, 0, 0, 0
      window_t0 = t
      pcall(function() game_t0 = stonehearth.calendar:get_elapsed_time() end)
   end)
end

function GLP.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('gameloop_probe', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH gameloop_probe %s', ok and 'INSTALLED (read-only: radiant:gameloop:start/end timing)' or ('SKIPPED err=' .. tostring(err)))
end

return GLP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2dfd02fa
