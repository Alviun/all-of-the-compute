--[[
   AOC_AUTOTEST_RUNNER (gate aoc_autotest_script, default OFF -- efficiency
   program point 2). Drives the game's bundled autotest_framework from inside
   AOC so one microworld boot runs MANY tests: the framework clears the world
   between tests (env.clear/create_world) and the run thread ends the process.

   stonehearth_autotest resolves scripts only from its own tests/index.json,
   so an AOC script cannot be launched through it; this runner reproduces its
   small server shell (stonehearth_autotest_server.lua:57-115) for one script:

     --mods.aoc.aoc_autotest_script=/aoc/autotests/v313_autotests.lua
     --mods.aoc.aoc_autotest_world=/aoc/autotests/patrol_world.lua   (optional)
     --mods.aoc.aoc_autotest_exit=false                              (keep game)
     --mods.aoc.aoc_autotest_function=<name or glob>                 (optional)

   Requires the Debug mods autotest_framework (global `autotest_framework`)
   to be enabled; otherwise a loud SKIP. Default game speed 4 like the stock
   runner. Never default-on; the FINAL row carries the framework's exit code.
]]

local Runner = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('aoc_autotest'))
local _installed = false

local function _start(script, world_script, fn_name, exit_on_complete)
   local fw = rawget(_G, 'autotest_framework')
   if type(fw) ~= 'table' or type(fw.run_script) ~= 'function' or type(fw.env) ~= 'table' then
      log:always('AOCAUTOTEST SKIPPED (autotest_framework global missing -- enable the Debug mod)')
      return
   end
   local ok, err = pcall(function()
      -- Idempotent for an existing player_1 (player_service.lua:39-44 guards
      -- add_player on the town); registers the entity trackers env.clear needs.
      fw.env.set_world_generator_script(world_script)
      fw.set_continue_on_failure(true)
      fw.set_finish_cb(function(code, message)
         log:always('AOCAUTOTEST FINAL code=%d message=%s', tonumber(code) or -1, tostring(message or ''))
         Runner._clear_arm('final')
         if exit_on_complete then
            radiant.exit(tonumber(code) or 1)
         end
      end)
      -- Belt and braces, both source-backed and harmless when redundant: the
      -- stock autotest runner starts the simulation itself on client_joined
      -- (stonehearth_autotest_server.lua:59), and GameSpeedService:
      -- set_game_speed refuses a USER speed change while the game master holds
      -- a pause request (game_speed_service.lua:91-93), so the harness speed is
      -- set with user_set=false. In a healthy microworld the game already runs
      -- here (boot 8 first world: game_now=4400, ticking).
      pcall(function() _radiant.sim.start_game() end)
      pcall(function() stonehearth.game_speed:set_game_speed(4, false) end)
      pcall(function() _radiant.call('radiant:game:set_game_speed', 4) end)
      local cur, dm = '?', '?'
      pcall(function()
         local gs = stonehearth.game_speed
         cur = tostring(gs._sv and gs._sv.curr_speed)
         dm = tostring(rawget(gs, '_dm_pause_requests'))
      end)
      log:always('AOCAUTOTEST START script=%s world=%s fn=%s speed_state curr=%s dm_pause=%s game_now=%s',
         script, world_script, tostring(fn_name), cur, dm, tostring(radiant.gamestate.now()))
      fw.run_script(script, fn_name)
   end)
   if not ok then
      log:always('AOCAUTOTEST SKIPPED err=%s', tostring(err))
   end
end

-- G-710: the global arm hook (aoc.autotest_arm, invoked by the UI probe's
-- report_counters RPC) is cleared on START, on the readiness TIMEOUT and on
-- FINAL, so no later RPC can re-enter a finished or abandoned run. Idempotent.
function Runner._clear_arm(reason)
   local sp = rawget(_G, 'aoc')
   if type(sp) == 'table' and rawget(sp, 'autotest_arm') ~= nil then
      sp.autotest_arm = nil
      log:always('AOCAUTOTEST ARM CLEARED reason=%s', tostring(reason))
   end
end

function Runner.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local script = radiant.util.get_config('aoc_autotest_script', '')
   if type(script) ~= 'string' or script == '' then
      return
   end
   local world_script = radiant.util.get_config('aoc_autotest_world', '/aoc/autotests/patrol_world.lua')
   local fn_name = radiant.util.get_config('aoc_autotest_function', '')
   if fn_name == '' or fn_name == '*' then fn_name = nil end
   local exit_on_complete = radiant.util.get_config('aoc_autotest_exit', true) ~= false
   -- Arming. A new_game/client_joined listener registered at AOC install time
   -- never fired (autotest boots 1-2, 2026-09-02), so readiness is polled: the
   -- player_1 town exists a few seconds after install in a healthy microworld
   -- (boot 8: START 8 s after INSTALLED). Speed 4 like the stock runner,
   -- through the service and the native call (benchmark.lua:207-213 form).
   pcall(function() stonehearth.game_speed:set_game_speed(4, false) end)
   pcall(function() _radiant.call('radiant:game:set_game_speed', 4) end)
   -- Realtime timers tick only while the game loop runs; RPC call handlers run
   -- regardless. The UI probe's periodic report_counters call is therefore a
   -- loop-independent second trigger: perf_call_handler invokes
   -- aoc.autotest_arm once per report and the first call after the town exists
   -- starts the run. Whichever fires first wins; the other is a no-op.
   local started = false
   local function try_arm(source)
      if started then return end
      local ready = false
      pcall(function()
         ready = stonehearth.town ~= nil and stonehearth.town:get_town('player_1') ~= nil
      end)
      if not ready then return end
      started = true
      log:always('AOCAUTOTEST ARM source=%s', tostring(source))
      Runner._clear_arm('start')
      _start(script, world_script, fn_name, exit_on_complete)
   end
   local sp = rawget(_G, 'aoc')
   if type(sp) == 'table' then
      sp.autotest_arm = function() try_arm('rpc') end
   end
   -- Loop-driven fallback for worlds whose loop already runs.
   local polls = 0
   local handle
   handle = radiant.set_realtime_interval('aoc autotest arm', 2000, function()
      polls = polls + 1
      try_arm('poll')
      if (started or polls >= 60) and handle then
         handle:destroy()
         if not started then
            log:always('AOCAUTOTEST SKIPPED (no player_1 town within 120 s)')
            Runner._clear_arm('timeout')
         end
      end
   end)
   log:always('PATCH aoc_autotest_runner INSTALLED (script=%s; arms on the first UI report after player_1 town exists)', script)
end

return Runner
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9d33be55
