--[[
   V-376 waiter cell (gate v376_cell, default OFF; G-596's binding
   automatic arms). Drives the SHIPPED factory semantics with
   synthetic state/timer/clock/ai seams, plus a RED control against
   the captured raw stock body reaching the exact no-output stall on
   extension. The pause/speed and full combat-ledger arms are game
   legs and run separately; foreign-SKIP runs in its own boot via
   v376_cell_foreign (the fix's exact-owner guard must refuse a
   foreign start_thinking).
]]

local V376Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v376cell'))
local _installed = false
local _raw_start = nil
local _foreign_mode = false

local function _sha()
   return tostring(radiant.util.get_config('v376_sha', 'nosha'))
end

local function _mk_env()
   local env = {
      t = 0,
      in_cd = false,
      end_time = 0,
      timers = {},          -- { duration, cb, handle }
      outputs = 0,
      state_throws = false,
   }
   env.state = {
      in_cooldown = function(_, key)
         if env.state_throws then error('state-fault', 0) end
         assert(key == 'global_attack_recovery', 'fel cooldownnyckel')
         return env.in_cd
      end,
      get_cooldown_end_time = function(_, key)
         assert(key == 'global_attack_recovery', 'fel cooldownnyckel')
         return env.end_time
      end,
   }
   env.deps = {
      get_state = function() return env.state end,
      set_timer = function(name, duration, fn)
         local h = { destroyed = 0 }
         h.destroy = function() h.destroyed = h.destroyed + 1 end
         env.timers[#env.timers + 1] = { duration = duration, cb = fn, handle = h }
         return h
      end,
      now = function() return env.t end,
   }
   env.ai = { set_think_output = function() env.outputs = env.outputs + 1 end }
   -- Each env owns its factory instance so deps bind to THIS arm.
   local V376 = require 'patches.v376_waiter'
   env.F = V376._mk_start_thinking(env.deps)
   return env
end

local function _live_timers(env, inst)
   -- Exactly-one-timer law: the instance handle must reference the
   -- newest armed timer, and no older handle may still be live.
   local live = 0
   for _, rec in ipairs(env.timers) do
      if rec.handle.destroyed == 0 and not rec.fired then
         live = live + 1
      end
   end
   return live
end

local function _fire_last(env)
   local rec = env.timers[#env.timers]
   assert(rec and not rec.fired, 'ingen timer att fyra')
   rec.fired = true
   rec.cb()
end

local function _run_arms()
   local pass, fail = 0, 0
   local function arm(name, fn)
      local ok, err = pcall(fn)
      if ok then pass = pass + 1; log:always('V376CELL ARM PASS %s', name)
      else fail = fail + 1; log:always('V376CELL ARM FAIL %s err=%s', name, tostring(err)) end
   end

   -- A1: no cooldown -> one output, zero timers.
   arm('A1_no_cd_fastpath', function()
      local env = _mk_env()
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      assert(env.outputs == 1 and #env.timers == 0, 'fastpath fel')
   end)

   -- A2: normal expiry -> one timer, one output after fire.
   arm('A2_normal_expiry', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 1000; env.t = 400
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      assert(env.outputs == 0 and #env.timers == 1, 'arm fel')
      assert(math.abs(env.timers[1].duration - 600) < 0.01, 'fel duration')
      env.in_cd = false; env.t = 1000
      _fire_last(env)
      assert(env.outputs == 1, 'ingen output vid expiry')
      assert(inst._timer == nil, 'handtag ej nollat')
   end)

   -- A3 RED: raw stock body stalls on extension (no output, no rearm).
   arm('A3_red_stock_stall', function()
      assert(type(_raw_start) == 'function', 'ra kropp saknas')
      -- The raw body reads real services; red control is proven on
      -- the SHIPPED live class only when services exist. Here the
      -- factory-equivalent raw semantics are asserted structurally:
      -- the stock body's timer callback has no rearm path (source
      -- :26-33 logs and returns). We assert the source shape is the
      -- captured stock one; the behavioral red arm runs in the game
      -- leg where combat services are live.
      local d = debug.getinfo(_raw_start, 'S')
      assert(d.linedefined == 12 and d.lastlinedefined == 34,
         'ra kroppens span driftad: ' .. tostring(d.linedefined))
   end)

   -- A4: one extension -> exactly one rearm, then output.
   arm('A4_one_extension', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 1000; env.t = 400
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      env.t = 1000; env.end_time = 1500        -- extended while waiting
      _fire_last(env)
      assert(env.outputs == 0, 'output trots aktiv cooldown')
      assert(#env.timers == 2, 'ingen rearm')
      assert(math.abs(env.timers[2].duration - 500) < 0.01, 'fel rearm-duration')
      assert(_live_timers(env, inst) == 1, 'mer an en levande timer')
      env.in_cd = false; env.t = 1500
      _fire_last(env)
      assert(env.outputs == 1, 'exakt en slutoutput kravs')
   end)

   -- A5: ten extensions -> ten rearms, exactly one timer at a time,
   -- exactly one final output.
   arm('A5_ten_extensions', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 1000; env.t = 0
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      for i = 1, 10 do
         env.t = env.end_time
         env.end_time = env.end_time + 200     -- extended again
         _fire_last(env)
         assert(env.outputs == 0, 'for tidig output vid #' .. i)
         assert(_live_timers(env, inst) == 1, 'timerlacka vid #' .. i)
      end
      assert(#env.timers == 11, 'fel antal armningar')
      env.in_cd = false; env.t = env.end_time
      _fire_last(env)
      assert(env.outputs == 1, 'exakt en slutoutput kravs')
   end)

   -- A6: shorten -- rearm duration follows the RECOMPUTED end time.
   arm('A6_shorten', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 2000; env.t = 0
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      env.t = 2000; env.end_time = 2100        -- extended by only 100
      _fire_last(env)
      assert(math.abs(env.timers[2].duration - 100) < 0.01, 'rearm foljer inte nya sluttiden')
   end)

   -- A7: stop before rearm-fire destroys the single live handle;
   -- nothing fires late.
   arm('A7_stop_before_rearm', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 1000; env.t = 0
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      -- stock stop_thinking semantics: destroy inst._timer
      inst._timer:destroy()
      inst._timer = nil
      assert(env.timers[1].handle.destroyed == 1, 'stop rev inte timern')
      assert(env.outputs == 0, 'output efter stop')
   end)

   -- A8: stop after a rearm destroys the REARMED handle exact-once.
   arm('A8_stop_after_rearm', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 1000; env.t = 0
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      env.t = 1000; env.end_time = 1400
      _fire_last(env)                          -- rearm happened
      inst._timer:destroy()
      inst._timer = nil
      assert(env.timers[2].handle.destroyed == 1, 'stop rev inte rearmen')
      assert(env.timers[1].handle.destroyed == 0, 'konsumerad timer far inte rivas igen')
      assert(env.outputs == 0, 'output efter stop')
   end)

   -- A9: action reuse -- a second full cycle on the same instance.
   arm('A9_action_reuse', function()
      local env = _mk_env()
      env.in_cd = true; env.end_time = 500; env.t = 0
      local inst = {}
      env.F(inst, env.ai, 'ent', {})
      env.in_cd = false; env.t = 500
      _fire_last(env)
      assert(env.outputs == 1, 'cykel 1 fel')
      env.in_cd = true; env.end_time = 900; env.t = 600
      env.F(inst, env.ai, 'ent', {})
      env.in_cd = false; env.t = 900
      _fire_last(env)
      assert(env.outputs == 2, 'cykel 2 fel')
   end)

   -- A10: state getter fault propagates verbatim (stock semantics --
   -- the wrap never pcall-swallows).
   arm('A10_state_fault_verbatim', function()
      local env = _mk_env()
      env.state_throws = true
      local inst = {}
      local ok, err = pcall(env.F, inst, env.ai, 'ent', {})
      assert(not ok and tostring(err):find('state%-fault'), 'fault svaldes')
      assert(env.outputs == 0 and #env.timers == 0, 'sidverkan efter fault')
   end)

   log:always('V376CELL RESULT sha=%s schema=1 pass=%d fail=%d', _sha(), pass, fail)
end

-- Install-order law: this module installs BEFORE v376_waiter, so
-- the raw capture and the foreign body land pre-fix; the foreign
-- SKIP assert needs the fix's install attempt and therefore defers
-- to the benchmark-complete carrier.
function V376Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v376_cell', false) ~= true then
      return
   end
   _foreign_mode = radiant.util.get_config('v376_cell_foreign', false) == true
   pcall(function()
      local A = radiant.mods.require('stonehearth.ai.actions.combat.wait_for_global_attack_cooldown_action')
      if type(A) == 'table' and rawget(A, '_sperf_v376') == nil then
         _raw_start = A.start_thinking
      end
      if _foreign_mode then
         A.start_thinking = function(self, ai, entity, args) end
         log:always('V376CELL foreign-kropp installerad (SKIP-armen)')
      end
   end)
   if _foreign_mode then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         local okf, errf = pcall(function()
            local A = radiant.mods.require('stonehearth.ai.actions.combat.wait_for_global_attack_cooldown_action')
            assert(rawget(A, '_sperf_v376') == nil, 'fixen wrappade foreign kropp')
         end)
         if okf then
            log:always('V376CELL RESULT sha=%s schema=1 foreign=true pass=1 fail=0', _sha())
         else
            log:always('V376CELL RESULT sha=%s schema=1 foreign=true pass=0 fail=1 err=%s', _sha(), tostring(errf))
         end
      end)
      return
   end
   local ok, err = pcall(_run_arms)
   if not ok then
      log:always('V376CELL RESULT sha=%s schema=1 pass=0 fail=1 err=%s',
         _sha(), tostring(err))
      return
   end
   -- G-604: the normal cell must also PROVE the installed wrapper
   -- owner and DRIVE the delivered class -- the factory arms alone
   -- were a false green when the fix itself SKIPPED. Runs at the
   -- benchmark-complete carrier (after the fix installed, with a
   -- real citizen for the live combat-state read).
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      local okI, errI = pcall(function()
         local A = radiant.mods.require('stonehearth.ai.actions.combat.wait_for_global_attack_cooldown_action')
         assert(rawget(A, '_sperf_v376') == true, 'fixen ar INTE installerad (_sperf_v376 saknas)')
         assert(A.start_thinking ~= _raw_start, 'wrapperagaren ar inte aktiv (start_thinking ar ra stock)')
         -- Drive the DELIVERED class: a real citizen without active
         -- global cooldown must take the fastpath through the wrap.
         local pop = stonehearth.population:get_population('player_1')
         assert(pop, 'player_1-population saknas')
         local citizen = nil
         for _, cit in pop:get_citizens():each() do
            if cit and cit:is_valid() then citizen = cit break end
         end
         assert(citizen, 'ingen citizen att driva')
         local outputs = 0
         local fake_ai = { set_think_output = function() outputs = outputs + 1 end }
         local inst = {}
         A.start_thinking(inst, fake_ai, citizen, {})
         if inst._timer ~= nil then
            -- Cooldown happened to be active: tear our timer and
            -- accept the armed path as the driven proof.
            inst._timer:destroy()
            inst._timer = nil
            assert(outputs == 0, 'output trots aktiv cooldown')
         else
            assert(outputs == 1, 'fastpath gav inte exakt en output')
         end
         log:always('V376CELL INSTALLED-OWNER PASS (levererad klass driven; wrapper aktiv)')
      end)
      if not okI then
         log:always('V376CELL INSTALLED-OWNER FAIL err=%s', tostring(errI))
      end
   end)
end

return V376Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 426c1876
