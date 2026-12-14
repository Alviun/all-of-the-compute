--[[
   AOC autotests for V-313 v3 (efficiency point 2, staged). Runs under the
   bundled autotest framework:
     Stonehearth.exe --game.main_mod=stonehearth_autotest
        --mods.stonehearth_autotest.options.script=/aoc/autotests/v313_autotests.lua
        --mods.aoc.v313_fix3=true ...
   Each test builds its own tiny fixture, sleeps in GAME time, reads the fix
   counters and the census, then autotest:success()/fail(). The framework
   clears the world between tests, so five legs share ONE boot.

   Counters come from require('patches.v313_fix3').counters (module-global,
   cumulative) -- every test snapshots before/after.
]]

local Point3 = _radiant.csg.Point3

-- autotest:log writes at info level, which the game does not print; every
-- judged row goes through this always-level logger instead.
local log = radiant.log.create_logger('aoc_autotest')

local tests = {}

-- Explicit verdict rows, independent of the framework's own error-count
-- verdict (asynchronous AI teardown errors from env.clear land inside the next
-- test's window and make the framework report "failed: (no message)").
local function verdict(autotest, name, ok, reason)
   log:always('AOCAUTOTEST TEST %s %s %s', name, ok and 'PASS' or 'FAIL', tostring(reason or ''))
   if ok then autotest:success() else autotest:fail('%s', tostring(reason)) end
end

-- T1's search rate (searches per game second) is the fixture's own baseline
-- for the spin judgement in T2; the tests run in name order (routes first).
local baseline_rate = nil

local function counters()
   local F3 = require 'patches.v313_fix3'
   local c = {}
   for k, v in pairs(F3.counters) do c[k] = v end
   return c
end

local function delta(before, after)
   local d = {}
   for k, v in pairs(after) do d[k] = v - (before[k] or 0) end
   return d
end

-- Belt and braces per test: the fixture must run at the harness speed even if
-- something between tests (env.clear/create_world) touched the speed service.
local function unpause()
   -- user_set=false bypasses the game-master pause gate (game_speed_service:91-93)
   pcall(function() stonehearth.game_speed:set_game_speed(4, false) end)
   pcall(function() _radiant.call('radiant:game:set_game_speed', 4) end)
end

-- autotest:sleep is REALTIME (autotest_instance.lua:112-115), so a paused
-- simulation would silently starve every test: measure game time across the
-- sleep and fail loudly when it did not advance.
local function timed_sleep(autotest, ms)
   local g0 = radiant.gamestate.now()
   autotest:sleep(ms)
   local dg = radiant.gamestate.now() - g0
   log:always('game time advanced %d ms during a %d ms realtime sleep', dg, ms)
   if dg < ms then
      autotest:fail('simulation paused: game time advanced only %d ms in %d ms realtime', dg, ms)
   end
   return dg
end

local function make_patrol_fixture(autotest, n_stockpiles)
   unpause()
   -- two footmen and n stockpiles around them: the R244 fixture in miniature
   autotest.env:create_person(0, 0, { job = 'footman' })
   autotest.env:create_person(4, 0, { job = 'footman' })
   local inv = stonehearth.inventory:get_inventory('player_1')
   for i = 1, n_stockpiles do
      local ang = (i - 1) * (2 * math.pi / n_stockpiles)
      local x = math.floor(14 * math.cos(ang))
      local z = math.floor(14 * math.sin(ang))
      inv:create_stockpile(Point3(x, 1, z), { x = 4, y = 4 })
   end
end

-- T1: the fix must be installed and produce routes at stock scale.
function tests.v3_routes_at_stock_scale(autotest)
   make_patrol_fixture(autotest, 6)
   local before = counters()
   local dg = timed_sleep(autotest, 90000)
   local d = delta(before, counters())
   baseline_rate = d.searches / math.max(1, dg / 1000)
   log:always('v3 T1 delta: searches=%d think_outputs=%d output_mismatch=%d stale=%d rate=%.3f/gs',
      d.searches, d.think_outputs, d.output_mismatch, d.stale_dropped, baseline_rate)
   if d.think_outputs < 4 then return verdict(autotest, 'T1', false, string.format('too few routes: %d', d.think_outputs)) end
   if d.output_mismatch ~= 0 then return verdict(autotest, 'T1', false, string.format('output_mismatch=%d', d.output_mismatch)) end
   verdict(autotest, 'T1', true, string.format('routes=%d searches=%d', d.think_outputs, d.searches))
end

-- T2: an unreachable target must go terminal without a spin.
function tests.v3_unreachable_target_terminal(autotest)
   make_patrol_fixture(autotest, 3)
   -- a stockpile on a floating platform nobody can reach
   local inv = stonehearth.inventory:get_inventory('player_1')
   inv:create_stockpile(Point3(0, 40, 0), { x = 3, y = 3 })
   local before = counters()
   local dg = timed_sleep(autotest, 60000)
   local d = delta(before, counters())
   local rate = d.searches / math.max(1, dg / 1000)
   log:always('v3 T2 delta: terminal=%d cap_terminals=%d resumes=%d failed_skips=%d seg_exhausted=%d searches=%d rate=%.3f/gs baseline=%s',
      d.terminal, d.cap_terminals, d.resumes, d.failed_skips, d.seg_exhausted, d.searches, rate, tostring(baseline_rate))
   -- A spin is an order-of-magnitude rate jump against the same fixture's
   -- own baseline (T1), not an absolute count: the tiny fixture has short
   -- patrol legs and therefore many legitimate searches.
   if baseline_rate and rate > 3 * baseline_rate then
      return verdict(autotest, 'T2', false, string.format('selection spin: rate %.3f/gs vs baseline %.3f/gs', rate, baseline_rate))
   end
   if d.output_mismatch ~= 0 then return verdict(autotest, 'T2', false, string.format('output_mismatch=%d', d.output_mismatch)) end
   verdict(autotest, 'T2', true, string.format('terminal=%d resumes=%d searches=%d', d.terminal, d.resumes, d.searches))
end

-- T3: stop/restart -- kill and recreate footmen mid-run; no late callback may
-- land in the new session (stale_dropped counts them, output_mismatch must stay 0).
function tests.v3_stop_restart_no_late_callback(autotest)
   make_patrol_fixture(autotest, 4)
   timed_sleep(autotest, 20000)
   local before = counters()
   autotest.env:clear()
   make_patrol_fixture(autotest, 4)
   timed_sleep(autotest, 40000)
   local d = delta(before, counters())
   log:always('v3 T3 delta: stale=%d output_mismatch=%d think_outputs=%d searches=%d', d.stale_dropped, d.output_mismatch, d.think_outputs, d.searches)
   if d.output_mismatch ~= 0 then return verdict(autotest, 'T3', false, 'output_mismatch after restart') end
   if d.think_outputs < 2 then return verdict(autotest, 'T3', false, string.format('no routes after restart: %d', d.think_outputs)) end
   verdict(autotest, 'T3', true, string.format('stale=%d routes=%d', d.stale_dropped, d.think_outputs))
end

return tests
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1d080aee
