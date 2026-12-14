--[[
   V466 HITCH-DAG (N-tier researchverktyg -- G-671 p2). Same-tick
   numeric nested spans for >60 ms frames: inclusive/exclusive/
   covered/residual per span, hard caps (512 spans/tick, 64 hitches/
   run; overflow marks the frame NOT JUDGEABLE), injectable clock for
   the offline cell. DEFAULT OFF everywhere; live use is gated behind
   the contract's own STOPP thresholds (1.0 ms/s, 5 % Lua wall, 2 %
   gamespeed) and is NOT armed by this phase -- this file ships the
   engine plus the offline fake-clock cell (gate v466_cell) only.
   Native observer/coroutine work stays residual by design.
]]

local V466 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v466'))
local _installed = false

local MAX_SPANS_PER_TICK = 512
local MAX_HITCHES = 64
local HITCH_MS = 60

-- Engine ------------------------------------------------------------
-- One engine instance per VM; the cell builds sandbox instances with a
-- fake clock so determinism never depends on real time.
function V466.new_engine(clock_ms)
   local E = {
      clock = clock_ms,
      stack = {},          -- open spans (frames of {name,t0,child})
      spans = {},          -- closed spans this tick
      span_count = 0,
      overflow = false,
      open_leak = 0,       -- spans left open across a tick boundary
      mismatch = 0,        -- end_span with a token that is not the innermost open frame
      hitches = {},        -- recorded hitch frames (<= MAX_HITCHES)
      dropped_hitches = 0,
      tick_t0 = nil,
   }

   function E:begin_tick()
      self.tick_t0 = self.clock()
      self.stack = {}
      self.spans = {}
      self.span_count = 0
      self.overflow = false
   end

   -- Returns an ADMISSION TOKEN (the open frame) or nil when the tick is
   -- over its span cap (G-710). Only an admitted span may be ended: the
   -- caller passes the token back, so an overflowed child's end can never
   -- pop an admitted parent.
   function E:begin_span(name)
      if self.span_count >= MAX_SPANS_PER_TICK then
         self.overflow = true
         return nil
      end
      self.span_count = self.span_count + 1
      local fr = { name = name, t0 = self.clock(), child = 0 }
      table.insert(self.stack, fr)
      return fr
   end

   -- Passthrough: end_span(tok, ...) returns its extra arguments untouched
   -- so `return E:end_span(tok, fn())` preserves multireturn. A nil token
   -- (not admitted) is a pure passthrough; a token that is not the innermost
   -- open frame is counted as a mismatch and pops nothing.
   function E:end_span(tok, ...)
      if tok == nil then
         return ...
      end
      local fr = self.stack[#self.stack]
      if fr ~= tok then
         self.mismatch = self.mismatch + 1
         return ...
      end
      table.remove(self.stack)
      local inclusive = self.clock() - fr.t0
      local exclusive = inclusive - fr.child
      local parent = self.stack[#self.stack]
      if parent then
         parent.child = parent.child + inclusive
      end
      table.insert(self.spans, { name = fr.name,
         inclusive = inclusive, exclusive = exclusive,
         depth = #self.stack + 1 })
      return ...
   end

   -- Unwind on error: drop every open frame deeper than `depth`
   -- without corrupting the accounting of the remaining stack.
   function E:unwind_to(depth)
      while #self.stack > depth do
         table.remove(self.stack)
      end
   end

   function E:end_tick()
      local wall = self.clock() - (self.tick_t0 or self.clock())
      if #self.stack > 0 then
         self.open_leak = self.open_leak + #self.stack
         self.stack = {}
      end
      if wall > HITCH_MS then
         local covered = 0
         for _, s in ipairs(self.spans) do
            if s.depth == 1 then covered = covered + s.inclusive end
         end
         local rec = { wall = wall, covered = covered,
                       residual = wall - covered,
                       judgeable = not self.overflow,
                       spans = self.spans }
         if #self.hitches < MAX_HITCHES then
            table.insert(self.hitches, rec)
         else
            self.dropped_hitches = self.dropped_hitches + 1
         end
         return rec
      end
      return nil
   end

   return E
end

-- Offline fake-clock cell -------------------------------------------
local function _cell()
   local pass, fail = 0, 0
   local function ok(name, cond, detail)
      if cond then pass = pass + 1; log:always('V466CELL %s PASS', name)
      else fail = fail + 1; log:always('V466CELL %s FAIL %s', name, tostring(detail or '')) end
   end

   local now = 0
   local function clock() return now end
   local function mk() local e = V466.new_engine(clock) e:begin_tick() return e end

   -- T1 (contract example): A=7 total with nested B=3 => A excl 4, B 3.
   local e = mk()
   local tA = e:begin_span('A'); now = now + 2
   local tB = e:begin_span('B'); now = now + 3
   e:end_span(tB)
   now = now + 2
   e:end_span(tA)
   now = now + 60   -- push the tick over the hitch threshold
   local rec = e:end_tick()
   local A, B
   for _, s in ipairs(e.spans) do
      if s.name == 'A' then A = s elseif s.name == 'B' then B = s end
   end
   ok('T1_naslade_span', A and B and A.inclusive == 7 and A.exclusive == 4
      and B.inclusive == 3 and B.exclusive == 3,
      A and ('A=' .. A.inclusive .. '/' .. A.exclusive .. ' B=' .. tostring(B and B.inclusive)) or 'saknas')
   ok('T2_hitch_covered_residual', rec ~= nil and rec.wall == 67
      and rec.covered == 7 and rec.residual == 60 and rec.judgeable,
      rec and ('wall=' .. rec.wall .. ' cov=' .. rec.covered) or 'ingen hitch')

   -- T3: siblings sum into the parent exclusively once each.
   e = mk()
   local tP = e:begin_span('P'); now = now + 1
   local t1 = e:begin_span('c1'); now = now + 2; e:end_span(t1)
   local t2 = e:begin_span('c2'); now = now + 3; e:end_span(t2)
   now = now + 1
   e:end_span(tP)
   local P
   for _, s in ipairs(e.spans) do if s.name == 'P' then P = s end end
   ok('T3_syskon', P and P.inclusive == 7 and P.exclusive == 2,
      P and (P.inclusive .. '/' .. P.exclusive) or 'saknas')

   -- T4: recursion -- self-nested spans keep exact exclusive split.
   e = mk()
   local tR1 = e:begin_span('R'); now = now + 1
   local tR2 = e:begin_span('R'); now = now + 2; e:end_span(tR2)
   now = now + 1
   e:end_span(tR1)
   local outer, inner
   for _, s in ipairs(e.spans) do
      if s.name == 'R' and s.depth == 2 then inner = s end
      if s.name == 'R' and s.depth == 1 then outer = s end
   end
   ok('T4_rekursion', inner and outer and inner.exclusive == 2
      and outer.inclusive == 4 and outer.exclusive == 2,
      (outer and outer.inclusive or '?') .. '/' .. (outer and outer.exclusive or '?'))

   -- T5: rethrow -- an error unwinds cleanly; outer accounting intact.
   e = mk()
   local tS = e:begin_span('safe'); now = now + 1
   local depth = #e.stack
   local okp = pcall(function()
      e:begin_span('boom'); now = now + 1
      error('kontrollerat kast')
   end)
   e:unwind_to(depth)
   now = now + 1
   e:end_span(tS)
   local S
   for _, s in ipairs(e.spans) do if s.name == 'safe' then S = s end end
   ok('T5_rethrow_unwind', okp == false and S ~= nil and S.inclusive == 3
      and #e.stack == 0, S and ('incl=' .. S.inclusive) or 'saknas')

   -- T6: multireturn passthrough.
   e = mk()
   local tM = e:begin_span('mr')
   local x, y, z = e:end_span(tM, (function() return 1, nil, 3 end)())
   ok('T6_multireturn', x == 1 and y == nil and z == 3,
      tostring(x) .. ',' .. tostring(y) .. ',' .. tostring(z))

   -- T7: overflow -- span 513 flags the frame NOT judgeable.
   e = mk()
   for i = 1, MAX_SPANS_PER_TICK + 1 do
      local t = e:begin_span('s' .. i); e:end_span(t)
   end
   now = now + 100
   local rec7 = e:end_tick()
   ok('T7_overflow_odomsbar', e.overflow == true and rec7 ~= nil
      and rec7.judgeable == false, 'overflow=' .. tostring(e.overflow))

   -- T11 (G-710): overflow INSIDE an admitted parent -- the overflowed
   -- child's end must not pop the parent; parent accounting stays exact.
   e = mk()
   local tPar = e:begin_span('parent'); now = now + 1
   for i = 1, MAX_SPANS_PER_TICK - 1 do
      local t = e:begin_span('c' .. i); now = now + 0; e:end_span(t)
   end
   local tOver = e:begin_span('overflowed')   -- span 513: not admitted
   now = now + 5
   e:end_span(tOver)                          -- nil token: passthrough, parent still open
   local stack_after_child = #e.stack
   now = now + 1
   e:end_span(tPar)
   local Par
   for _, s in ipairs(e.spans) do if s.name == 'parent' then Par = s end end
   ok('T11_overflow_i_parent', tOver == nil and stack_after_child == 1 and e.overflow == true
      and Par ~= nil and Par.inclusive == 7 and e.mismatch == 0 and #e.stack == 0,
      string.format('tok=%s stack=%d parent=%s mismatch=%d', tostring(tOver), stack_after_child,
         tostring(Par and Par.inclusive), e.mismatch))

   -- T12 (G-710): a foreign token never pops the innermost frame.
   e = mk()
   local tX = e:begin_span('X'); now = now + 1
   local tY = e:begin_span('Y'); now = now + 1
   e:end_span(tX)                             -- X is not innermost: mismatch, nothing popped
   local stack_mid = #e.stack
   e:end_span(tY); e:end_span(tX)
   ok('T12_frammande_token', e.mismatch == 1 and stack_mid == 2 and #e.stack == 0 and #e.spans == 2,
      string.format('mismatch=%d stack_mid=%d spans=%d', e.mismatch, stack_mid, #e.spans))

   -- T8: cross-frame leak -- an open span at tick end is counted and
   -- cleared, never carried into the next tick.
   e = mk()
   e:begin_span('leaky'); now = now + 70
   e:end_tick()
   ok('T8_cross_frame', e.open_leak == 1 and #e.stack == 0, 'leak=' .. e.open_leak)

   -- T9: hitch cap -- hitch 65 is dropped and counted.
   e = mk()
   for i = 1, MAX_HITCHES + 1 do
      e:begin_tick(); now = now + 70; e:end_tick()
   end
   ok('T9_hitchtak', #e.hitches == MAX_HITCHES and e.dropped_hitches == 1,
      #e.hitches .. '/' .. e.dropped_hitches)

   -- T10: engine off (no instance) costs nothing and records nothing:
   -- represented by a fresh engine never begun -- zero state.
   local e10 = V466.new_engine(clock)
   ok('T10_av', #e10.hitches == 0 and e10.span_count == 0, '')

   log:always('V466CELL FINAL pass=%d fail=%d', pass, fail)
end

-- Live arming (gate v466_live, default OFF -- G-671 p2 STOPP-tröskel
-- 1.0 ms/s egen overhead; sjalvdisarm ar obligatorisk). Tick spans via
-- radiant.on_game_loop; event spans via a trigger wrapper WITHOUT
-- pcall (radiant's dispatch keeps its own error policy; an unwound
-- span is caught by the engine's cross-frame accounting at tick end).
local function _live_arm()
   local clock_us = function() return require('lib.clock_us').now_us() end   -- V-1197
   local E = V466.new_engine(function() return clock_us() / 1000.0 end)   -- ms
   V466.live = E

   -- Calibrate the representative ADMITTED path (G-710): whole ticks of
   -- MAX_SPANS_PER_TICK admitted begin/end pairs, divided by the admitted
   -- pairs only. (The old form ran 10 000 pairs of which 9 488 overflowed
   -- and divided by 10 000.) Informational: the disarm gate below uses the
   -- OBSERVED wrapper cost, not this estimate.
   local admitted, t_cal = 0, 0
   for _ = 1, 20 do
      E:begin_tick()
      local t0 = clock_us()
      for _ = 1, MAX_SPANS_PER_TICK do
         local tok = E:begin_span('cal')
         E:end_span(tok)
      end
      t_cal = t_cal + (clock_us() - t0)
      admitted = admitted + MAX_SPANS_PER_TICK
   end
   local per_span_us = t_cal / admitted
   E:begin_tick()

   -- Observed self-overhead: wall time spent inside the wrapper's own
   -- bookkeeping (begin_span, end_span, the clock reads themselves and the
   -- frame allocation), measured around each call. Conservative by
   -- construction: the measuring clock reads are included in the measure.
   -- G-711: this self-meter does not cover loop, retained-frame or reporting
   -- work; the total guarded A/B pair remains the authoritative overhead.
   local overhead_us = 0
   local arm_t0 = clock_us()
   local window_t0 = clock_us()
   local disarmed = false
   local loop_handle = nil
   local old_trigger = radiant.events.trigger
   assert(rawget(radiant.events, '_sperf_v466') == nil, 'already wrapped')
   radiant.events._sperf_v466 = true

   -- G-711: the live arm OWNS its game-loop listener. Teardown restores the
   -- trigger seam and destroys the loop handle exactly once, on self-disarm
   -- and on benchmark completion (idempotent; exposed for the offline test).
   local function teardown(reason)
      if disarmed then return end
      disarmed = true
      radiant.events.trigger = old_trigger
      radiant.events._sperf_v466 = nil
      if loop_handle then
         pcall(function() loop_handle:destroy() end)
         loop_handle = nil
      end
      log:always('V466LIVE TEARDOWN reason=%s', tostring(reason))
   end
   V466._live_teardown = teardown

   -- Steady-state windows (G-710/G-711): the boot-storm cost is reported but
   -- never judged; the 10 s disarm windows start at `BENCH event=start`
   -- (benchmark.lua publishes aoc.benchmark_window_started there, G-409) or,
   -- outside a benchmark, 60 s after arming.
   local state = { windows_armed = false, windows = 0, max_ms_s = 0, sum_ms_s = 0 }
   V466.live_state = state
   local function steady_now()
      local sp = rawget(_G, 'aoc')
      if type(sp) == 'table' and rawget(sp, 'benchmark_window_started') == true then return true end
      if radiant.util.get_config('benchmark', false) ~= true then
         return (clock_us() - arm_t0) / 1e6 >= 60
      end
      return false
   end

   local function timed_end(tok, ...)
      local c = clock_us()
      E:end_span(tok)
      overhead_us = overhead_us + (clock_us() - c)
      return ...
   end
   radiant.events.trigger = function(obj, event, ...)
      if disarmed then
         return old_trigger(obj, event, ...)
      end
      local a = clock_us()
      local tok = E:begin_span(event)
      overhead_us = overhead_us + (clock_us() - a)
      return timed_end(tok, old_trigger(obj, event, ...))
   end

   local function on_loop()
      if disarmed then return end
      E:end_tick()
      E:begin_tick()
      local now_us = clock_us()
      if not state.windows_armed then
         if steady_now() then
            state.windows_armed = true
            local boot_s = (now_us - arm_t0) / 1e6
            log:always('V466LIVE WINDOWS ARMED after %.1fs; bootstorm overhead=%.3f ms/s (reported, not judged)',
               boot_s, (overhead_us / 1000.0) / math.max(boot_s, 0.001))
            window_t0 = now_us
            overhead_us = 0
         end
         return
      end
      -- STOPP: observed steady-state self-overhead above 1.0 ms/s over a 10 s window => disarm.
      local win_s = (now_us - window_t0) / 1e6
      if win_s >= 10 then
         local ms_per_s = (overhead_us / 1000.0) / win_s
         state.windows = state.windows + 1
         state.sum_ms_s = state.sum_ms_s + ms_per_s
         if ms_per_s > state.max_ms_s then state.max_ms_s = ms_per_s end
         if state.windows <= 3 or state.windows % 6 == 0 then
            log:always('V466LIVE WINDOW n=%d overhead=%.3f ms/s', state.windows, ms_per_s)
         end
         if ms_per_s > 1.0 then
            log:always('V466LIVE SJALVDISARM overhead=%.3f ms/s observerad (grans 1.0) window=%d', ms_per_s, state.windows)
            teardown('sjalvdisarm')
            return
         end
         window_t0 = now_us
         overhead_us = 0
      end
   end
   V466._live_on_loop = on_loop
   loop_handle = radiant.on_game_loop('v466 live tick', on_loop)
   log:always('V466LIVE ARMED per_span=%.3fus admitted_cal=%d (span-tak %d/tick, hitch-tak %d; disarm pa observerad steady-state overhead)',
      per_span_us, admitted, MAX_SPANS_PER_TICK, MAX_HITCHES)

   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function()
            local worst = 0
            for _, h in ipairs(E.hitches) do
               if h.wall > worst then worst = h.wall end
            end
            log:always('V466LIVE FINAL hitches=%d dropped=%d open_leaks=%d mismatch=%d worst_wall=%.1fms disarmed=%s windows=%d max_window=%.3f ms/s mean_window=%.3f ms/s',
               #E.hitches, E.dropped_hitches, E.open_leak, E.mismatch, worst, tostring(disarmed),
               state.windows, state.max_ms_s, state.windows > 0 and (state.sum_ms_s / state.windows) or 0)
            for i, h in ipairs(E.hitches) do
               if i > 5 then break end
               local topName, topMs = '-', 0
               for _, s in ipairs(h.spans) do
                  if s.exclusive > topMs then topMs = s.exclusive; topName = s.name end
               end
               log:always('V466LIVE hitch%d wall=%.1f covered=%.1f residual=%.1f top=%s(%.1f) domsbar=%s',
                  i, h.wall, h.covered, h.residual, tostring(topName), topMs, tostring(h.judgeable))
            end
         end)
         -- G-711: completion owns the teardown too (trigger seam + loop handle).
         teardown('complete')
      end)
   end
end

function V466.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v466_cell', false) == true then
      local ok, err = pcall(_cell)
      if not ok then
         log:always('V466CELL korfel=%s', tostring(err))
      end
   end
   if radiant.util.get_config('v466_live', false) == true then
      local okL, errL = pcall(_live_arm)
      log:always('PATCH v466_live %s',
         okL and 'INSTALLED (hitch-DAG live; sjalvdisarm-grind aktiv)'
            or ('SKIPPED err=' .. tostring(errL)))
   end
end

return V466
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90dab701
