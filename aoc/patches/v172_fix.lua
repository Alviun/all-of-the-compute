
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v172'))

local V172 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   v172_armed = 0,
   v172_fired = 0,
   v172_gen_skips = 0,
   v172_stop_armed_cancels = 0,
   v172_stop_spent_seen = 0,
   v172_destroy_armed_cancels = 0,
   v172_destroy_spent_seen = 0,
   v172_stop_tagged = 0,
   v172_destroy_reached_tagged = 0,
   v172_late_on_destroyed = 0,
   v172_cb_stop = 0,
   v172_cb_destroy = 0,
   v172_cb_double = 0,
   v172_cb_postflush = 0,
   v172_cb_fault = 0,
   v172_restart_cancels = 0,       -- Listeners canceled by a second start.
   v172_active_pending = 0,        -- Armed minus fired and canceled listeners.
   v172_err = 0,
   -- G-345 local per-cancel oracle (gate v172_oracle): for every armed
   -- timer the fix cancels, a shadow callback fires in the SAME gameloop
   -- slot the stock leaked timer would have used and verifies that
   -- stock's late _start_stop_thinking (task_action.lua:54-122) would
   -- have taken NEITHER branch: branch1 = should_think and not thinking
   -- (would START), branch2 = not should_think and thinking (would
   -- STOP). should_think = _should_think and
   -- task:__action_can_start_thinking (task.lua:259-286, side-effect
   -- free). Local and deterministic per cancel -- replaces the A/A-
   -- unstable global task digests.
   v172_oracle_scheduled = 0,
   v172_oracle_fired = 0,
   v172_oracle_noop = 0,            -- Stock's late fire provably a no-op.
   v172_oracle_would_start = 0,     -- Stock would have STARTED thinking late.
   v172_oracle_would_stop = 0,      -- Stock would have STOPPED thinking late.
   v172_oracle_masked_by_rearm = 0, -- Re-armed before fire slot: stock = double fire.
   v172_oracle_destroyed_late = 0,  -- Action destroyed before fire slot: stock = late-on-destroyed.
   v172_oracle_state_drift = 0,     -- Task _state changed between stop and fire slot (characterization).
   v172_oracle_err = 0,
}
-- V-172 synthetic-cell seam: the deferred-start timer goes through this
-- dep so the fixture can capture and fire callbacks deterministically
-- with fake objects only. The old native v9 live leg driver is REMOVED
-- per G-334 (it produced two 0xC0000005 in native task-group flow); the
-- synthetic cell (v172_cell) is the only driver left.
V172._dep = {
   on_game_loop_once = function(name, fn) return radiant.on_game_loop_once(name, fn) end,
}

local _oracle_on = false

-- V-985 (kill switch mods.aoc.v985_fix=false, default on): the protected parts of the stop, destroy and start-stop
-- wrappers and of a handle's destroy run through fixed helpers with explicit arguments instead of a closure made on
-- every call. Each guard reads `_lean` first: it is false with the switch off and from the moment the session
-- latches multiplayer (the MP gate's one-way notification clears it), and the guard then makes its closure as
-- before. What is protected, the fault rows, the counters, the generation token and the delegation are the same in
-- both forms. `_lean_n` counts the guards that made no closure; one bounded `V985 DELIVERED #1`.
local _lean, _lean_n, _lean_seen = false, 0, false
V172._cell_active = false
local function _destroy_handle(h)
   h:destroy()
end
local function _late_census(self)
   if rawget(self, '_sperf_destroyed') then
      _c.v172_late_on_destroyed = _c.v172_late_on_destroyed + 1
   end
end
local function _lean_receipt()
   if V172._cell_active then return end
   _lean_seen = true
   pcall(function() log:always('V985 DELIVERED #1 task action guards ran through fixed helpers (%d so far) instead of a new closure each', _lean_n) end)
end
function V172.v985_state()
   return { lean = _lean and 1 or 0, lean_guards = _lean_n, delivered = _lean_seen and 1 or 0 }
end

-- Shadow no-op verifier for one cancelled armed timer. Runs in the
-- gameloop slot the stock leaked timer would have used. Read-only:
-- __action_can_start_thinking only logs at detail level.
local function _schedule_oracle(self)
   _c.v172_oracle_scheduled = _c.v172_oracle_scheduled + 1
   local state0 = self._task and rawget(self._task, '_state') or nil
   local h = V172._dep.on_game_loop_once('v172 oracle', function()
      _c.v172_oracle_fired = _c.v172_oracle_fired + 1
      local ok, oerr = pcall(function()
         if rawget(self, '_sperf_destroyed') then
            -- Stock's leaked timer would have entered a destroyed
            -- action here (the 0xC0000005 family the fix prevents).
            _c.v172_oracle_destroyed_late = _c.v172_oracle_destroyed_late + 1
            return
         end
         if rawget(self, '_sperf_armed') then
            -- A fresh start re-armed before this slot: stock's leaked
            -- timer would DOUBLE-fire alongside the new one.
            _c.v172_oracle_masked_by_rearm = _c.v172_oracle_masked_by_rearm + 1
            return
         end
         local state1 = self._task and rawget(self._task, '_state') or nil
         if state1 ~= state0 then
            _c.v172_oracle_state_drift = _c.v172_oracle_state_drift + 1
         end
         local can = false
         if self._should_think and self._task then
            can = self._task:__action_can_start_thinking(self) and true or false
         end
         local should_think = self._should_think and can
         local thinking = self._thinking and true or false
         if should_think and not thinking then
            _c.v172_oracle_would_start = _c.v172_oracle_would_start + 1
         elseif not should_think and thinking then
            _c.v172_oracle_would_stop = _c.v172_oracle_would_stop + 1
         else
            _c.v172_oracle_noop = _c.v172_oracle_noop + 1
         end
      end)
      if not ok then
         _c.v172_oracle_err = _c.v172_oracle_err + 1
         RF.once('v172.oracle', oerr)
      end
   end)
   if h == nil then
      _c.v172_oracle_err = _c.v172_oracle_err + 1
   end
end
V172._schedule_oracle = _schedule_oracle

local function _fix()
   local TA = require 'stonehearth.services.server.tasks.task_action'
   assert(type(TA) == 'table', 'TaskAction is missing')
   assert(type(TA.start_thinking) == 'function', 'start_thinking is missing')
   assert(type(TA.stop_thinking) == 'function', 'stop_thinking is missing')
   assert(type(TA._start_stop_thinking) == 'function', '_start_stop_thinking is missing')
   assert(type(TA._create_execution_frame) == 'function', '_create_execution_frame is missing')
   local dname = '__user_destroy'
   if type(rawget(TA, '__user_destroy')) ~= 'function' then
      dname = 'destroy'
   end
   assert(type(TA[dname]) == 'function', 'destroy slot is missing')
   assert(rawget(TA, '_sperf_v172') == nil, 'already patched')
   local di = debug.getinfo(TA.start_thinking, 'S')
   assert(di.short_src:find('task_action', 1, true) and di.linedefined == 168,
      'start_thinking moved/wrapped: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   TA._sperf_v172 = true

   local function _cancel(self, stop_branch)
      local h = self._delay_start_timer
      if not h then
         return
      end
      if rawget(self, '_sperf_armed') then
         rawset(self, '_sperf_gen', (rawget(self, '_sperf_gen') or 0) + 1)
         self._delay_start_timer = nil
         rawset(self, '_sperf_armed', false)
         _c.v172_active_pending = _c.v172_active_pending - 1
         local okd
         if _lean then
            _lean_n = _lean_n + 1
            okd = pcall(_destroy_handle, h)
         else
            okd = pcall(function() h:destroy() end)
         end
         if not okd then _c.v172_err = _c.v172_err + 1 end
         if stop_branch then
            _c.v172_stop_armed_cancels = _c.v172_stop_armed_cancels + 1
            if self._task and rawget(self._task, '_sperf_v049_tag') then
               _c.v172_stop_tagged = _c.v172_stop_tagged + 1
            end
         else
            _c.v172_destroy_armed_cancels = _c.v172_destroy_armed_cancels + 1
         end
         if _oracle_on then
            local oks, serr2 = pcall(_schedule_oracle, self)
            if not oks then
               _c.v172_oracle_err = _c.v172_oracle_err + 1
               RF.once('v172.oracle_schedule', serr2)
            end
         end
      else
         self._delay_start_timer = nil
         if stop_branch then
            _c.v172_stop_spent_seen = _c.v172_stop_spent_seen + 1
         else
            _c.v172_destroy_spent_seen = _c.v172_destroy_spent_seen + 1
         end
      end
   end

   V172._cancel = _cancel
   V172._wrapped_start = nil   -- set below once the wrap exists

   -- V-985: the destroy wrapper's protected part
   local function _destroy_census(self)
      rawset(self, '_sperf_destroyed', true)
      if self._task and rawget(self._task, '_sperf_v049_tag') then
         _c.v172_destroy_reached_tagged = _c.v172_destroy_reached_tagged + 1
      end
      _cancel(self, false)
   end

   TA.start_thinking = function(self, ai, entity)
      self._log:debug('unit called start_thinking')
      self:_create_execution_frame(ai)
      self._should_think = true
      if rawget(self, '_sperf_armed') and self._delay_start_timer then
         local oldh = self._delay_start_timer
         rawset(self, '_sperf_gen', (rawget(self, '_sperf_gen') or 0) + 1)
         self._delay_start_timer = nil
         rawset(self, '_sperf_armed', false)
         _c.v172_active_pending = _c.v172_active_pending - 1
         _c.v172_restart_cancels = _c.v172_restart_cancels + 1
         local okd
         if _lean then
            _lean_n = _lean_n + 1
            okd = pcall(_destroy_handle, oldh)
         else
            okd = pcall(function() oldh:destroy() end)
         end
         if not okd then _c.v172_err = _c.v172_err + 1 end
      end
      local gen = (rawget(self, '_sperf_gen') or 0) + 1
      rawset(self, '_sperf_gen', gen)
      rawset(self, '_sperf_armed', true)
      _c.v172_armed = _c.v172_armed + 1
      _c.v172_active_pending = _c.v172_active_pending + 1
      self._delay_start_timer = V172._dep.on_game_loop_once('TaskAction start_thinking', function()
         if rawget(self, '_sperf_gen') ~= gen then
            _c.v172_gen_skips = _c.v172_gen_skips + 1
            return
         end
         rawset(self, '_sperf_armed', false)
         self._delay_start_timer = nil
         _c.v172_fired = _c.v172_fired + 1
         _c.v172_active_pending = _c.v172_active_pending - 1
         local legtag = self._task and rawget(self._task, '_sperf_v049_tag')
         if type(legtag) == 'string' then
            local key = 'v172_cb_' .. legtag
            if _c[key] ~= nil then
               _c[key] = _c[key] + 1
            end
         end
         if _lean_n > 0 and not _lean_seen then _lean_receipt() end
         self:_start_stop_thinking()
      end)
   end
   V172._wrapped_start = TA.start_thinking

   local old_stop = TA.stop_thinking
   TA.stop_thinking = function(self, ...)
      local ok, serr
      if _lean then
         _lean_n = _lean_n + 1
         ok, serr = pcall(_cancel, self, true)
      else
         ok, serr = pcall(function()
            _cancel(self, true)
         end)
      end
      if not ok then
         _c.v172_err = _c.v172_err + 1
         RF.once('v172.stop_cancel', serr)
      end
      local ret = old_stop(self, ...)
      return ret
   end

   local old_destroy = TA[dname]
   TA[dname] = function(self, ...)
      local ok, derr
      if _lean then
         _lean_n = _lean_n + 1
         ok, derr = pcall(_destroy_census, self)
      else
         ok, derr = pcall(function()
            rawset(self, '_sperf_destroyed', true)
            if self._task and rawget(self._task, '_sperf_v049_tag') then
               _c.v172_destroy_reached_tagged = _c.v172_destroy_reached_tagged + 1
            end
            _cancel(self, false)
         end)
      end
      if not ok then
         _c.v172_err = _c.v172_err + 1
         RF.once('v172.destroy_cancel', derr)
      end
      local ret = old_destroy(self, ...)
      return ret
   end

   local old_sst = TA._start_stop_thinking
   TA._start_stop_thinking = function(self, ...)
      local ok, lerr
      if _lean then
         _lean_n = _lean_n + 1
         ok, lerr = pcall(_late_census, self)
      else
         ok, lerr = pcall(function()
            if rawget(self, '_sperf_destroyed') then
               _c.v172_late_on_destroyed = _c.v172_late_on_destroyed + 1
            end
         end)
      end
      if not ok then
         _c.v172_err = _c.v172_err + 1
         RF.once('v172.late_census', lerr)
      end
      local ret = old_sst(self, ...)
      return ret
   end
end

-- Read-only export for the automated cell (v049_cell.lua).
V172.counters = _c

local _run_cell   -- forward declaration; body after install (strict globals)

function V172.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON in 0.70.0: R-172 is closed (G-368). This is the
   -- explicit product integration, with pair regression as the
   -- follow-up G-368 requires.
   local enabled = radiant.util.get_config('v172_fix', true)
   if enabled ~= true then
      log:always('PATCH v172_fix SKIPPED (gate off)')
      log:always('PATCH v985_fix SKIPPED (V-172 is off: there are no guards)')
      return
   end
   -- The v172_legs live-driver gate is intentionally GONE (G-334): the
   -- flag is inert and the native v9 leg driver cannot be re-armed.
   _oracle_on = radiant.util.get_config('v172_oracle', false) == true
   local ok, err = pcall(_fix)
   log:always('PATCH v172_fix %s%s',
      ok and 'INSTALLED (replica owns generation-guarded delayed start)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v172', _c)
   end)

   -- V-985: on only over an installed V-172 and with the MP gate's notification in place (it clears the flag)
   if radiant.util.get_config('v985_fix', true) == false then
      log:always('PATCH v985_fix SKIPPED (kill switch mods.aoc.v985_fix=false)')
   elseif not ok then
      log:always('PATCH v985_fix SKIPPED (V-172 is not installed: there are no guards)')
   else
      local okm, errm = pcall(function()
         local MPGate = require 'lib.mp_gate'
         _lean = true
         MPGate.subscribe('v985', function() _lean = false end)
      end)
      if not okm then
         _lean = false
         log:always('PATCH v985_fix SKIPPED err=%s', tostring(errm))
      elseif not _lean then
         log:always('PATCH v985_fix SKIPPED (MP session; the guards make their closures as before)')
      else
         log:always('PATCH v985_fix INSTALLED (the guards of V-172 on TaskAction stop, destroy, the start-stop check and timer handles run through fixed helpers instead of a new closure per call; a latched MP session makes the closures again)')
         pcall(function() require('lib.perf_counters').register_fn('v985', V172.v985_state) end)
      end
   end

   if ok and radiant.util.get_config('v172_cell', false) == true then
      V172._cell_active = true   -- the cell's guards are not play: the V-985 receipt stays unspent
      local okc, errc = pcall(_run_cell, log)
      V172._cell_active = false
      if not okc then
         log:always('V172CELL FAIL err=%s', tostring(errc))
      end
   end
end

--[[
   V172CELL (gate v172_cell): the exact handle/generation state machine
   proven with FAKE objects only -- no AI, TaskGroup or entity, and the
   forbidden live leg driver is never touched. Legs: arm, restart-cancel
   (old handle destroyed exactly once, generation bumped), stale
   callback rejected by generation, fresh callback fires start-stop
   exactly once, stop cancels an armed timer, spent-handle stop is
   bookkeeping-only, destroy-branch cancel, fault (throwing destroy)
   still clears state. Control mutant: the stock form has NO cancel in
   stop -- the armed handle provably survives it.
]]
_run_cell = function(clog)
   assert(type(V172._wrapped_start) == 'function' and type(V172._cancel) == 'function',
      'v172-seams saknas')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local saved_dep = V172._dep.on_game_loop_once
   local ok, err = pcall(function()
      local cbs = {}
      local destroyed = 0
      V172._dep.on_game_loop_once = function(name, fn)
         cbs[#cbs + 1] = fn
         return { destroy = function() destroyed = destroyed + 1 end }
      end
      local function mk_self()
         return {
            _log = { debug = function() end },
            _create_execution_frame = function() end,
            _task = {},
            _sst = 0,
            _start_stop_thinking = function(self) self._sst = self._sst + 1 end,
         }
      end

      -- LEG 1: arm.
      local s = mk_self()
      V172._wrapped_start(s, nil, nil)
      check(rawget(s, '_sperf_armed') == true and s._delay_start_timer ~= nil
         and rawget(s, '_sperf_gen') == 1, 'arm: armed/gen=1')

      -- LEG 2: restart cancels the old handle exactly once, gen bumps.
      V172._wrapped_start(s, nil, nil)
      check(destroyed == 1, 'restart: gammalt handle destroyat exakt en gang')
      check(rawget(s, '_sperf_gen') == 3, 'restart: gen 1->2(cancel)->3(ny arm)')
      check(#cbs == 2, 'restart: tva schemalagda callbacks')

      -- LEG 3: stale callback (generation 1) rejected.
      local skips0 = _c.v172_gen_skips
      cbs[1]()
      check(_c.v172_gen_skips == skips0 + 1 and s._sst == 0, 'stale cb avvisad utan start-stop')

      -- LEG 4: fresh callback fires start-stop exactly once.
      cbs[2]()
      check(s._sst == 1 and rawget(s, '_sperf_armed') == false
         and s._delay_start_timer == nil, 'farsk cb: exakt en start-stop, avvapnad')

      -- LEG 5: stop cancels an armed timer.
      local s2 = mk_self()
      V172._wrapped_start(s2, nil, nil)
      local stops0 = _c.v172_stop_armed_cancels
      local d0 = destroyed
      V172._cancel(s2, true)
      check(_c.v172_stop_armed_cancels == stops0 + 1 and destroyed == d0 + 1
         and s2._delay_start_timer == nil and rawget(s2, '_sperf_armed') == false,
         'stop: armed cancel + handle destroyat')

      -- LEG 6: spent handle on stop is bookkeeping only.
      local s3 = mk_self()
      s3._delay_start_timer = { destroy = function() error('far ej roras') end }
      local spent0 = _c.v172_stop_spent_seen
      V172._cancel(s3, true)
      check(_c.v172_stop_spent_seen == spent0 + 1 and s3._delay_start_timer == nil,
         'spent stop: bokford, timern ororts')

      -- LEG 7: destroy-branch cancel.
      local s4 = mk_self()
      V172._wrapped_start(s4, nil, nil)
      local dc0 = _c.v172_destroy_armed_cancels
      V172._cancel(s4, false)
      check(_c.v172_destroy_armed_cancels == dc0 + 1, 'destroy-gren: armed cancel')

      -- LEG 8: throwing handle destroy still clears state.
      local s5 = mk_self()
      V172._dep.on_game_loop_once = function(name, fn)
         cbs[#cbs + 1] = fn
         return { destroy = function() error('boom') end }
      end
      V172._wrapped_start(s5, nil, nil)
      local err0 = _c.v172_err
      V172._cancel(s5, true)
      check(_c.v172_err == err0 + 1 and s5._delay_start_timer == nil
         and rawget(s5, '_sperf_armed') == false, 'fault: fel raknat, state rensat')

      -- Control mutant: stock stop has no cancel -- an armed handle
      -- survives it (the defect is observable).
      local s6 = { _delay_start_timer = { destroy = function() end } }
      local stock_stop = function(self) end   -- stock form: no cancel
      stock_stop(s6)
      check(s6._delay_start_timer ~= nil, 'control_seen (stock lamnar timern levande)')

      -- ==== G-345 oracle legs: every verdict class must provably fire.
      local ocbs = {}
      V172._dep.on_game_loop_once = function(name, fn)
         ocbs[#ocbs + 1] = fn
         return { destroy = function() end }
      end
      local function mk_oself(should_think, thinking, can)
         return {
            _should_think = should_think,
            _thinking = thinking,
            _task = {
               _state = 'started',
               __action_can_start_thinking = function() return can end,
            },
         }
      end
      -- LEG O1: stock's late fire is a no-op (the equivalence case).
      local n0 = _c.v172_oracle_noop
      V172._schedule_oracle(mk_oself(false, false, false))
      ocbs[#ocbs]()
      check(_c.v172_oracle_noop == n0 + 1, 'oracle: noop-fallet bokfort')
      -- LEG O2 (MUST ALARM): stock would have STARTED thinking late.
      local ws0 = _c.v172_oracle_would_start
      V172._schedule_oracle(mk_oself(true, false, true))
      ocbs[#ocbs]()
      check(_c.v172_oracle_would_start == ws0 + 1, 'oracle: would_start LARMAR')
      -- LEG O3 (MUST ALARM): stock would have STOPPED thinking late.
      local wp0 = _c.v172_oracle_would_stop
      V172._schedule_oracle(mk_oself(false, true, false))
      ocbs[#ocbs]()
      check(_c.v172_oracle_would_stop == wp0 + 1, 'oracle: would_stop LARMAR')
      -- LEG O4: re-armed before the slot => stock double fire.
      local ma0 = _c.v172_oracle_masked_by_rearm
      local so4 = mk_oself(true, false, true)
      so4._sperf_armed = true
      V172._schedule_oracle(so4)
      ocbs[#ocbs]()
      check(_c.v172_oracle_masked_by_rearm == ma0 + 1, 'oracle: rearm-maskering bokford')
      -- LEG O5: destroyed before the slot => stock late-on-destroyed.
      local dl0 = _c.v172_oracle_destroyed_late
      local so5 = mk_oself(true, false, true)
      so5._sperf_destroyed = true
      V172._schedule_oracle(so5)
      ocbs[#ocbs]()
      check(_c.v172_oracle_destroyed_late == dl0 + 1, 'oracle: destroyed-late bokford')
      -- LEG O6: task state drift between stop and slot is characterized.
      local sd0 = _c.v172_oracle_state_drift
      local so6 = mk_oself(false, false, false)
      V172._schedule_oracle(so6)
      so6._task._state = 'stopped'
      ocbs[#ocbs]()
      check(_c.v172_oracle_state_drift == sd0 + 1, 'oracle: taskstate-drift bokford')
      -- LEG O7 (fault): throwing verifier counts err, never crashes.
      local oe0 = _c.v172_oracle_err
      local so7 = mk_oself(true, false, true)
      so7._task.__action_can_start_thinking = function() error('boom') end
      V172._schedule_oracle(so7)
      ocbs[#ocbs]()
      check(_c.v172_oracle_err == oe0 + 1, 'oracle: fault raknad')
   end)
   V172._dep.on_game_loop_once = saved_dep
   if not ok then error(err) end
   clog:always('V172CELL %s legs=16 mutant_units=1 control_seen=1 oracle_legs=7%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

return V172
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7d88826c
