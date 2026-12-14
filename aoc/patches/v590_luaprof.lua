--[[
   Subcategory time census for the engine's opaque lua bucket: accumulated
   wall-clock per chosen system, published as lua:aoc:prof_* counters and
   a 60-second summary line. Diagnostic only -- the wrapper cost itself
   makes this flag forbidden in judgment pairs.

   Installation refuses loudly when the host clock's observable step is
   coarser than 0.1 ms, because per-call durations below the step would
   quantize to zero and report false emptiness.
]]

local SubProfiler = require 'lib.sub_profiler'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v590prof'))

local V590LuaProf = {}

local _installed = false
local _c = {}
-- Read-only export: the V-179 cell (v179_fixture.lua) reads exact
-- prof_task_feed deltas from here.
V590LuaProf.counters = _c

local TARGETS = {
   { name = 'prof_calendar_loop', method = '_on_event_loop',
     path = 'stonehearth.services.server.calendar.calendar_service' },
   { name = 'prof_hydro_tick', method = '_on_tick',
     path = 'stonehearth.services.server.hydrology.hydrology_service' },
   { name = 'prof_restock_next', method = '_get_next_restockable_item',
     path = 'stonehearth.services.server.inventory.restock_director' },
   { name = 'prof_storage_passes', method = 'passes',
     path = 'stonehearth.components.storage.storage_component' },
   { name = 'prof_task_feed', method = '_feed',
     path = 'stonehearth.services.server.tasks.task_feeder' },
   { name = 'prof_score_change', method = 'change_score',
     path = 'stonehearth.services.server.score.score_service' },
   -- V-154: end_undo_transaction calls get_costs for every blueprint.
   -- (building.lua:388-393,650); both timed to separate the transaction
   -- rate from the cost-pass weight.
   { name = 'prof_bld_undo', method = 'end_undo_transaction',
     path = 'stonehearth.components.building2.building' },
   -- V-157: the processor pass iterates every integer elevation between
   -- max and min (ace_hydrology_service.lua:109-202); its share of the
   -- tick must be measured before any attribution.
   { name = 'prof_hydro_proc', method = '_process_water_processors',
     path = 'stonehearth.services.server.hydrology.hydrology_service' },
   { name = 'prof_bld_costs', method = 'get_costs',
     path = 'stonehearth.components.building2.building' },
}

-- Per-event breakdown of the dispatch channel. events.trigger carries all
-- synchronous listener work (and the async queue re-enters it at
-- events.lua:442), so keying time by event name maps WHICH event families
-- carry the cost. Nested triggers attribute their time to the OUTERMOST
-- event (calls are counted at every depth); the name table is capped and
-- spills into '~overflow'.
local _ev = {}
local _ev_count = 0
local EV_CAP = 512
local _ev_depth = 0

local function _wrap_trigger(clock_now)
   local ev_module = rawget(_G, 'radiant') and radiant.events
   assert(type(ev_module) == 'table' and type(ev_module.trigger) == 'function',
      'radiant.events.trigger is missing')
   assert(rawget(ev_module, '_sperf_prof_events') == nil, 'already profiled')
   ev_module._sperf_prof_events = true
   _c.prof_events_ms = 0
   _c.prof_events_calls = 0
   local now = clock_now
   local old = ev_module.trigger
   ev_module.trigger = function(object, event, ...)
      _c.prof_events_calls = _c.prof_events_calls + 1
      local key = type(event) == 'string' and event or '~nonstring'
      local slot = _ev[key]
      if not slot then
         if _ev_count >= EV_CAP then
            key = '~overflow'
            slot = _ev[key]
         end
         if not slot then
            slot = { acc = 0, ms = 0, calls = 0 }
            _ev[key] = slot
            _ev_count = _ev_count + 1
         end
      end
      slot.calls = slot.calls + 1
      _ev_depth = _ev_depth + 1
      if _ev_depth > 1 then
         local a, b, c, d, e, f = old(object, event, ...)
         _ev_depth = _ev_depth - 1
         return a, b, c, d, e, f
      end
      local t0 = now()
      local a, b, c, d, e, f = old(object, event, ...)
      local dt = now() - t0
      _ev_depth = _ev_depth - 1
      slot.acc = slot.acc + dt
      if slot.acc >= 0.001 then
         local whole = math.floor(slot.acc * 1000)
         slot.ms = slot.ms + whole
         slot.acc = slot.acc - whole / 1000
         _c.prof_events_ms = _c.prof_events_ms + whole
      end
      return a, b, c, d, e, f
   end
end

local function _mk_update_wrapper(old, now)
   local acc = 0
   return function(...)
      _c.prof_update_calls = (_c.prof_update_calls or 0) + 1
      local t0 = now()
      local a, b = old(...)
      local dt = now() - t0
      acc = acc + dt
      if acc >= 0.001 then
         local whole = math.floor(acc * 1000)
         _c.prof_update_ms = (_c.prof_update_ms or 0) + whole
         acc = acc - whole / 1000
      end
      return a, b
   end
end

local function _wrap_update(clock_now)
   local ev = radiant.events
   assert(type(ev) == 'table' and type(ev._update) == 'function', 'events._update saknas')
   local d = debug.getinfo(ev._update, 'S')
   -- Accept the known C++ event body and the legacy body.
   -- Cover the default C++ event path and the legacy path at 503-512.
   local ok_shape = d.short_src:find('events', 1, true)
      and ((d.linedefined == 58 and d.lastlinedefined == 68)
         or (d.linedefined == 503 and d.lastlinedefined == 512))
   assert(ok_shape,
      '_update moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(rawget(ev, '_sperf_prof_update') == nil, 'already wrapped')
   ev._sperf_prof_update = true
   _c.prof_update_ms = 0
   _c.prof_update_calls = 0
   ev._update = _mk_update_wrapper(ev._update, clock_now)
end

-- V-310 cell: synthetic manager, one-time F5 wrapper, and off-mode identity.
local function _run_v310_cell(k)
   _c.prof_update_ms = _c.prof_update_ms or 0
   _c.prof_update_calls = _c.prof_update_calls or 0

   local t = { v = 0 }
   local fake_now = function() return t.v end
   local seq = {}
   local w = _mk_update_wrapper(function(a1, a2)
      seq[#seq + 1] = 'old'
      t.v = t.v + 0.002
      return 'r1', a2
   end, fake_now)
   local r1, r2 = w('x', 'y')
   k.fake_ret = (r1 == 'r1' and r2 == 'y' and #seq == 1) and 1 or 0

   local cb = _c.prof_update_calls
   local wb = _mk_update_wrapper(function() error('v310bomb', 0) end, fake_now)
   local okE, errE = pcall(wb)
   k.fake_err = ((not okE) and tostring(errE) == 'v310bomb'
      and _c.prof_update_calls == cb + 1) and 1 or 0

   local inside = nil
   local before = _c.prof_update_calls
   local w2 = _mk_update_wrapper(function() inside = _c.prof_update_calls end, fake_now)
   w2()
   k.fake_order = (inside == before + 1) and 1 or 0

   -- LEG 4: accumulate two synthetic milliseconds per call.
   local msB = _c.prof_update_ms
   w('a', 'b')
   k.fake_timing = ((_c.prof_update_ms - msB) >= 2) and 1 or 0

   local wDef = function()
      pcall(function() error('v310bomb2', 0) end)
   end
   local okD = pcall(wDef)
   k.control_seen = okD and 1 or 0

   -- Mode legs: on uses wrapped state plus one F5 wrapper; off preserves pristine identity.
   local ev = radiant.events
   local dd = debug.getinfo(ev._update, 'S')
   local pristine = dd.short_src:find('events', 1, true)
      and ((dd.linedefined == 58 and dd.lastlinedefined == 68)
         or (dd.linedefined == 503 and dd.lastlinedefined == 512))
   if rawget(ev, '_sperf_prof_update') == true then
      k.mode = 1
      k.off_identity = -1
      k.wrapped_state = (dd.short_src:find('v590_luaprof', 1, true) ~= nil
         and not pristine) and 1 or 0
      local ok2 = pcall(_wrap_update, fake_now)
      k.double_wrap = (not ok2) and 1 or 0
   else
      k.mode = 0
      k.off_identity = (pristine and true or false) and 1 or 0
      k.wrapped_state = -1
      k.double_wrap = -1
   end
end

-- Per-timer breakdown of the calendar loop: every game timer carries a
-- reason string (calendar_service.lua:276-290), so the callback is wrapped
-- at creation keyed by that reason. PERSISTENT timers are never wrapped --
-- their callbacks pass through save/restore machinery and must keep their
-- original identity; they are counted unwrapped instead.
local _tm = {}
local _tm_count = 0
local TM_CAP = 512
-- Persistent timers are never wrapped; their creation RATE per reason is
-- still safe to count (read-only) and names part of the unattributed
-- calendar remainder.
local _pt = {}
local _pt_count = 0

local function _wrap_calendar_timers(clock_now)
   local CS = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
   assert(type(CS) == 'table', 'CalendarService class is missing')
   assert(type(CS._create_timer) == 'function', '_create_timer is missing')
   assert(rawget(CS, '_sperf_prof_timers') == nil, 'already profiled')
   CS._sperf_prof_timers = true
   _c.prof_timers_ms = 0
   _c.prof_timers_calls = 0
   _c.prof_timers_persistent_skipped = 0
   local now = clock_now
   local old_create = CS._create_timer
   CS._create_timer = function(self, reason, duration, fn, repeating, persistent)
      if persistent or type(fn) ~= 'function' then
         if persistent then
            _c.prof_timers_persistent_skipped = _c.prof_timers_persistent_skipped + 1
            local pkey = type(reason) == 'string' and reason or '~noname'
            if _pt[pkey] == nil and _pt_count < 256 then
               _pt[pkey] = 0
               _pt_count = _pt_count + 1
            end
            if _pt[pkey] ~= nil then
               _pt[pkey] = _pt[pkey] + 1
            end
         end
         return old_create(self, reason, duration, fn, repeating, persistent)
      end
      local key = type(reason) == 'string' and reason or '~noname'
      local slot = _tm[key]
      if not slot then
         if _tm_count >= TM_CAP then
            key = '~overflow'
            slot = _tm[key]
         end
         if not slot then
            slot = { acc = 0, ms = 0, calls = 0 }
            _tm[key] = slot
            _tm_count = _tm_count + 1
         end
      end
      local wrapped = function(...)
         slot.calls = slot.calls + 1
         _c.prof_timers_calls = _c.prof_timers_calls + 1
         local t0 = now()
         local a, b, c, d = fn(...)
         local dt = now() - t0
         slot.acc = slot.acc + dt
         if slot.acc >= 0.001 then
            local whole = math.floor(slot.acc * 1000)
            slot.ms = slot.ms + whole
            slot.acc = slot.acc - whole / 1000
            _c.prof_timers_ms = _c.prof_timers_ms + whole
         end
         return a, b, c, d
      end
      return old_create(self, reason, duration, wrapped, repeating, persistent)
   end

   -- Non-persistent alarms carry no reason but do carry their time string;
   -- key them as alarm@<time>. Persistent alarms stay untouched.
   if type(CS.set_alarm) == 'function' then
      local old_alarm = CS.set_alarm
      CS.set_alarm = function(self, time, fn)
         if type(fn) ~= 'function' then
            return old_alarm(self, time, fn)
         end
         local key = 'alarm@' .. tostring(time)
         local slot = _tm[key]
         if not slot then
            if _tm_count >= TM_CAP then
               key = '~overflow'
               slot = _tm[key]
            end
            if not slot then
               slot = { acc = 0, ms = 0, calls = 0 }
               _tm[key] = slot
               _tm_count = _tm_count + 1
            end
         end
         local wrapped = function(...)
            slot.calls = slot.calls + 1
            _c.prof_timers_calls = _c.prof_timers_calls + 1
            local t0 = now()
            local a, b, c, d = fn(...)
            local dt = now() - t0
            slot.acc = slot.acc + dt
            if slot.acc >= 0.001 then
               local whole = math.floor(slot.acc * 1000)
               slot.ms = slot.ms + whole
               slot.acc = slot.acc - whole / 1000
               _c.prof_timers_ms = _c.prof_timers_ms + whole
            end
            return a, b, c, d
         end
         return old_alarm(self, time, wrapped)
      end
   end
end

local function _top_persistent(n)
   local arr = {}
   for name, count in pairs(_pt) do
      arr[#arr + 1] = { name = name, count = count }
   end
   table.sort(arr, function(a, b) return a.count > b.count end)
   local parts = {}
   for i = 1, math.min(n, #arr) do
      parts[#parts + 1] = arr[i].name .. '=' .. arr[i].count
   end
   return table.concat(parts, ' ')
end

local function _top_timers(n)
   local arr = {}
   for name, slot in pairs(_tm) do
      if slot.ms > 0 or slot.calls > 100 then
         arr[#arr + 1] = { name = name, ms = slot.ms, calls = slot.calls }
      end
   end
   table.sort(arr, function(a, b) return a.ms > b.ms end)
   local parts = {}
   for i = 1, math.min(n, #arr) do
      parts[#parts + 1] = string.format('%s=%dms/%d', arr[i].name, arr[i].ms, arr[i].calls)
   end
   return table.concat(parts, ' ')
end

local function _top_events(n)
   local arr = {}
   for name, slot in pairs(_ev) do
      if slot.ms > 0 or slot.calls > 100 then
         arr[#arr + 1] = { name = name, ms = slot.ms, calls = slot.calls }
      end
   end
   table.sort(arr, function(a, b) return a.ms > b.ms end)
   local parts = {}
   for i = 1, math.min(n, #arr) do
      parts[#parts + 1] = string.format('%s=%dms/%d', arr[i].name, arr[i].ms, arr[i].calls)
   end
   return table.concat(parts, ' ')
end

function V590LuaProf.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Deterministic counter hand-off for the V-179 cell: the module-path
   -- require proved unreliable from a sibling patch file, so the cell
   -- reads via the aoc global instead.
   local sp = rawget(_G, 'aoc')
   if sp then
      sp.v590_counters = _c
   end

   if radiant.util.get_config('v310_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v310_nonce', 'none'))
      radiant.set_realtime_timer('v310 cell start', 25000, function()
         local k = { mode = -1, fake_ret = -1, fake_err = -1, fake_order = -1,
                     fake_timing = -1, off_identity = -1, wrapped_state = -1,
                     double_wrap = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_v310_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V310CELL korfel: %s', tostring(errc))
         end
         log:always('V310CELL RESULT nonce=%s schema=2 mode=%d fake_ret=%d fake_err=%d fake_order=%d fake_timing=%d off_identity=%d wrapped_state=%d double_wrap=%d control_seen=%d err=%d',
            nonce, k.mode, k.fake_ret, k.fake_err, k.fake_order, k.fake_timing,
            k.off_identity, k.wrapped_state, k.double_wrap, k.control_seen, k.err)
      end)
   end

   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('lua_subprofiler', false)
   if enabled ~= true then
      log:always('PATCH v590_luaprof SKIPPED (disabled via config lua_subprofiler)')
      return
   end

   -- The clock must prove itself before any timing is trusted. The frame-
   -- cached radiant.get_realtime is rejected by the probe; the engine's
   -- microsecond clock is the expected winner. The whole body is pcall-
   -- fenced so a probe failure can never kill the entry install chain.
   local installed = 0
   local ok_body, err_body = pcall(function()
      local clock_now, clock_name, step, zeros = SubProfiler.pick_clock(2000, 0.0001)
      if not clock_now then
         log:always('PATCH v590_luaprof SKIPPED (no candidate clock advances finely enough for per-call timing)')
         return
      end
      log:always('PATCH v590_luaprof clock=%s step=%.9f s zeros=%d', clock_name, step, zeros)
      local ok_ev, err_ev = pcall(_wrap_trigger, clock_now)
      log:always('PROFILE prof_events per-event %s%s', ok_ev and 'WRAPPED' or 'SKIPPED',
         ok_ev and '' or (' err=' .. tostring(err_ev)))
      -- V-310: events._update drives the game-loop channel under USE_CPP_EVENTS.
      local ok_up, err_up = pcall(_wrap_update, clock_now)
      log:always('PROFILE prof_update gameloop %s%s', ok_up and 'WRAPPED' or 'SKIPPED',
         ok_up and '' or (' err=' .. tostring(err_up)))
      if ok_up then installed = installed + 1 end
      local ok_tm, err_tm = pcall(_wrap_calendar_timers, clock_now)
      log:always('PROFILE prof_timers per-reason %s%s', ok_tm and 'WRAPPED' or 'SKIPPED',
         ok_tm and '' or (' err=' .. tostring(err_tm)))
      installed = SubProfiler.install_targets(TARGETS, _c, log, clock_now)
      if ok_ev then installed = installed + 1 end
   end)
   if not ok_body then
      log:always('PATCH v590_luaprof SKIPPED err=%s', tostring(err_body))
      return
   end
   log:always('PATCH v590_luaprof INSTALLED (%d of %d targets wrapped)',
      installed, #TARGETS)
   if installed == 0 then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v590 prof summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         local parts = {}
         for _, t in ipairs(TARGETS) do
            local ms = _c[t.name .. '_ms']
            local calls = _c[t.name .. '_calls']
            if ms ~= nil then
               parts[#parts + 1] = string.format('%s=%dms/%d', t.name, ms, calls)
            end
         end
         log:always('V590PROF %s events_total=%dms/%d %s', finished and 'FINAL' or 'SUMMARY',
            _c.prof_events_ms or 0, _c.prof_events_calls or 0, table.concat(parts, ' '))
         log:always('V590EVENTS %s top=[%s]', finished and 'FINAL' or 'SUMMARY',
            _top_events(14))
         log:always('V590TIMERS %s total=%dms/%d persistent_skipped=%d top=[%s]',
            finished and 'FINAL' or 'SUMMARY',
            _c.prof_timers_ms or 0, _c.prof_timers_calls or 0,
            _c.prof_timers_persistent_skipped or 0, _top_timers(14))
         log:always('V590PERSIST %s creates_by_reason=[%s]',
            finished and 'FINAL' or 'SUMMARY', _top_persistent(12))
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v590', _c)
   end)
end

return V590LuaProf
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 03e0f173
