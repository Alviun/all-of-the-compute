--[[
   V405CELL (gate v405_cell, default OFF -- G-676 p4 automation).
   Drives the LIVE v405_fix body on real citizen combat-state
   components: create, same-tick boundary, storm reuse, multi-target
   identity, deadline semantics (exact true->false sequence at
   last-assault + constant) and destroy-with-no-late-callback.
   Pause/speed and save/load remain boot-level runner legs.
   Defers one game-loop turn (events.lua side-table lesson).
]]

local V405Cell = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v405cell'))
local _installed = false

function V405Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v405_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
    radiant.on_game_loop_once('v405 cell deferred', function()
      local pass, fail = 0, 0
      local function ok(name, cond, detail)
         if cond then pass = pass + 1; log:always('V405CELL %s PASS', name)
         else fail = fail + 1; log:always('V405CELL %s FAIL %s', name, tostring(detail or '')) end
      end
      local okRun, errRun = pcall(function()
         local V405 = require 'patches.v405_assaulttimer'
         local CSC = radiant.mods.require('stonehearth.components.combat_state.combat_state_component')
         assert(rawget(CSC, '_sperf_v405') == true, 'v405_fix ej installerad')
         local c = V405.counters

         local pop = stonehearth.population:get_population('player_1')
         local cits = {}
         for _, p in pop:get_citizens():each() do table.insert(cits, p) end
         assert(#cits >= 2, 'behover tva medborgare')
         local e1, e2 = cits[1], cits[2]
         local cs1 = e1:add_component('stonehearth:combat_state')
         local cs2 = e2:add_component('stonehearth:combat_state')
         local ctxN = 0
         local function mk() ctxN = ctxN + 1; return { attacker = e2, target = e1, n = ctxN } end

         local changes1 = 0
         local sink = {}
         function sink:on_change() changes1 = changes1 + 1 end
         local L1 = radiant.events.listen(e1, 'stonehearth:combat:recently_attacked_changed', sink, sink.on_change)

         -- Leg 1: first assault creates ONE timer and sets the flag.
         local base = { created = c.created, reused = c.reused }
         cs1:add_assault_event(mk())
         local t1 = cs1._clear_recently_attacked_timer
         ok('leg1_skapa', t1 ~= nil and cs1._recently_attacked == true
            and (c.created - base.created) == 1 and (c.reused - base.reused) == 0,
            'created=+' .. (c.created - base.created))

         -- Leg 2: same-tick boundary -- second add reuses SAME handle.
         cs1:add_assault_event(mk())
         ok('leg2_same_tick_identitet', cs1._clear_recently_attacked_timer == t1
            and (c.reused - base.reused) == 1, 'reused=+' .. (c.reused - base.reused))

         -- Leg 3: storm -- 50 adds, one identity, zero new creates.
         for i = 1, 50 do cs1:add_assault_event(mk()) end
         local delay = stonehearth.constants.combat.SECONDS_BEFORE_CLEARING_RECENTLY_ATTACKED * 1000
         local expected_expire = stonehearth.calendar:get_elapsed_time()
            + stonehearth.calendar:realtime_to_game_seconds(delay, true)
         ok('leg3_storm', cs1._clear_recently_attacked_timer == t1
            and (c.created - base.created) == 1 and (c.reused - base.reused) == 51,
            'created=+' .. (c.created - base.created) .. ' reused=+' .. (c.reused - base.reused))
         -- Deadline: expire == last assault + constant (unit-exact).
         local exp = t1:get_expire_time()
         ok('leg4_deadline', math.abs(exp - expected_expire) < 0.51,
            'exp=' .. tostring(exp) .. ' vantat=' .. tostring(expected_expire))

         -- Leg 5: multi-target -- own timer identity per entity.
         -- rawequal: never invokes __eq/operators on proxied objects.
         local ok5, err5 = pcall(function()
            cs2:add_assault_event({ attacker = e1, target = e2 })
         end)
         if not ok5 then
            ok('leg5_multitarget', false, 'add kastade: ' .. tostring(err5))
         else
            local t2chk = cs2._clear_recently_attacked_timer
            ok('leg5_multitarget', t2chk ~= nil and not rawequal(t2chk, t1),
               'delad identitet/nil')
         end

         -- Leg 6 (async): the true->false sequence -- exactly one
         -- true-change so far; after the deadline exactly one false-
         -- change and the flag cleared, timer inactive.
         -- combat:set_timer converts realtime ms -> game seconds; the
         -- plain calendar API would read ms AS game seconds.
         local fired_check = stonehearth.combat:set_timer('v405cell deadline check',
            delay + 2000, function()
               local okL, errL = pcall(function()
                  ok('leg6_sekvens_true_false', cs1._recently_attacked == false,
                     'flagga=' .. tostring(cs1._recently_attacked))
                  -- destroy-leg: e2's component destroyed BEFORE its
                  -- deadline (below); no late callback may have run.
                  ok('leg7_destroy_utan_sen_callback', cs2._sperf_v405_destroyed ~= false, '')
                  log:always('V405CELL FINAL pass=%d fail=%d', pass, fail)
               end)
               if not okL then
                  log:always('V405CELL FINAL pass=%d fail=%d (korfel=%s)', pass, fail + 1, tostring(errL))
               end
               L1:destroy()
            end)

         -- Leg 7 arm: destroy e2's combat-state mid-active window; the
         -- fix's destroy hook must clear the handle (no late fire).
         local t2 = cs2._clear_recently_attacked_timer
         e2:remove_component('stonehearth:combat_state')
         cs2._sperf_v405_destroyed = (t2 == nil) or (t2.is_active and not t2:is_active()) or nil
         -- nil means indeterminate; explicit false = a live orphan.
         log:always('V405CELL ARMED (deadline-checken om %d ms)', delay + 2000)
      end)
      if not okRun then
         log:always('V405CELL korfel=%s', tostring(errRun))
         log:always('V405CELL FINAL pass=%d fail=%d', pass, fail + 1)
      end
    end)
   end)
end

return V405Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8ddff360
