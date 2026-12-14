--[[
   V-702 read-only census, set_now form (gate v702_census, default OFF; server only; no product change, no receipt,
   never a speed claim: no net, no candidate, no paired run under benchmarks/SPEC.md). G-1039 revision: no global swap,
   no state that outlives a call.

   TimeTracker:set_now (radiant/controllers/time_tracker_controller.lua:54-108) runs every due timer through
   radiant.xpcall(function() timer:fire(now) end) at :91, one closure per due fire. One class serves the realtime
   tracker (radiant._sv.time_tracker: tick_realtime -> increment_now), the game state tracker
   (radiant._sv.game_state_time_tracker: radiant.update -> gamestate.set_now) and the calendar tracker
   (stonehearth.calendar._sv._time_tracker: CalendarService:_on_event_loop :538, :start :155); any other instance is
   booked as other.

   Fires (closures allocated) are NOT observed in this form: rows carry fires=unobserved. Recorded per tracker:
     calls/done  set_now calls started / returned; open = calls - done (still running at the row, or raised; such a
                 call has no wall). Global inflight: wrapped set_now frames on the stack while the row is written (the
                 tick runs inside a realtime set_now); raised = sum(open) - inflight: calls that raised
     nested      calls made while another set_now runs below them on the current coroutine's stack
     queued      timers the call's loop will examine, counted before the call; qmax, qh=0,1,2-3,4-7,8-15,16-31,32+;
                 qskip: calls not counted. An upper bound on fires (it includes inactive, destroyed and not yet due
                 timers), never a fire count
     us          inclusive set_now wall (lib.host_clock) minus the census's own tick work inside it; top_us: calls with
                 no set_now below them; max_us: largest single call
   Global: depth_max; walk_lv/walk_cut (stack levels read, walks stopped at the cap); self_us (the census's pre-call
   bookkeeping, timed); own fires/us (its 5 s tick is itself a realtime timer); mp_calls; live (each named tracker
   present and on the wrapped class). Walls are -1 with timing_ok=0 whenever the host clock is or becomes unavailable.
   Calibration (recorded, not a gain claim; once the game runs, inside a 50 ms budget): ns per closure of the :91 shape
   (zero-argument closure over a loop-local timer and the parameter now) against the same loop without it, batched and
   one per call (the latter also pays the now upvalue a one-fire call allocates); allocation-driven GC steps that run
   during the loop are inside these walls; allocation size and GC work are not separated (heap deltas taken while the
   incremental collector runs are not a size); the host clock read and one stack-level read (the census's own costs).

   Seam: TimeTracker.set_now on the live class (the game state tracker's metatable; unclasslib instances index their
   class), pass-through. The original is called exactly once, with the caller's arguments, in a non-tail call that is
   not protected: its returns go back unchanged and its errors propagate unchanged (the exit booking is then skipped;
   the call stays open and counts in raised). Per call the census writes only its own counters: radiant.xpcall, the timers, the tracker
   and its queue are read, never written; nesting is read from the stack with debug.getinfo and the own-work offset is
   a local of the call, so no depth, frame or swap survives an error. The pre-call bookkeeping runs in a pcall of its own
   before the original; if it fails the census skips that call (err) and tail-calls the original. Stack difference: one
   Lua frame (the wrapper) under set_now and no added C boundary, so yields behave as in stock; tracebacks show the
   wrapper frame (MP and skipped calls: a tail call).
   queued is exactly the number of iterations of the :75 loop, from the pinned source: :68-73 visit buckets
   _last_bucket_processed .. floor(now / _bucket_size) and ipairs stops at the first nil; :62 sets _next_timers before
   the loop, so set_timer (:169-171) appends there during dispatch and never to a bucket; a same-tracker nested set_now
   fails at :56 before touching a bucket; _queue_next_timers (:101) and _remove_inactive_timers (:104) run after the
   loop. The count reads _sv, _buckets and each bucket with rawget and refuses (qskip) any table with a metatable, a
   non-number shape or a range of SCAN_MAX buckets or more; it calls no method and no metamethod. Code outside the
   pinned file that writes a tracker's private buckets during its dispatch is outside this proof.
   Pins (span + compiled-body hash, V-700 scheme): TimeTracker set_now, increment_now, set_timer, _queue_next_timers,
   _remove_inactive_timers (the local _queue_timer_immediately is not reachable; the proof does not use its body).
   MP: MPGate.latched() first -> the original by tail call, nothing counted or timed; a session MP at install is skipped.
   Composition: refused while res_probe is requested (it wraps TimeTracker.set_timer/increment_now, the persistent timer
   fire and radiant.gamestate.set_now); v590_luaprof (lua_subprofiler) times calendar callbacks inside the cl walls
   (recorded v590=1); stock timer stats (timer_stats_interval: inc2d per active timer checked, inside the wall) are
   recorded as stats=; v049_fix/v550_census wrap TimerController.fire inside the walls. ACE overrides none of these.
   Limits: nesting through a coroutine resumed inside a callback is not on the walking stack (that call counts as
   depth 1 and its wall is also in top_us); fires and the closure share of the wall are not measured.
   Rows: V702CENSUS SUMMARY every 60 s and FINAL once aoc.benchmark_done (5 s tick); perf counters v702census_*.
]]

local Clock = require 'lib.host_clock'
local MPGate = require 'lib.mp_gate'

local V702 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v702census'))
local _installed = false
local getinfo = debug.getinfo

local TTF = 'radiant/controllers/time_tracker_controller.lua'
-- { file suffix, linedefined, lastlinedefined, compiled-body hash }
local TT_PINS = {
   set_now = { TTF, 54, 108, 'acd8b45d:1811' },
   increment_now = { TTF, 129, 132, 'b265d847:204' },
   set_timer = { TTF, 154, 181, '62896f3e:1142' },
   _queue_next_timers = { TTF, 183, 195, '0124b237:832' },
   _remove_inactive_timers = { TTF, 112, 123, '1396f2ff:625' },
}
local TT_ORDER = { 'set_now', 'increment_now', 'set_timer', '_queue_next_timers', '_remove_inactive_timers' }
V702.TT_PINS = TT_PINS

local KINDS = { 'rt', 'gs', 'cl', 'ot' }
local FIELDS = { 'calls', 'done', 'nested', 'queued', 'qmax', 'qskip', 'us', 'top_us', 'max_us' }
local WALLS = { 'us', 'top_us', 'max_us' }
local HIST_N = 7
local SCAN_MAX, WALK_MAX = 1024, 256
local CAL_N, CAL_K, CAL_ROUNDS, CAL_BUDGET_US = 2000, 1000, 3, 50000
V702.KINDS, V702.FIELDS, V702.HIST_N, V702.SCAN_MAX, V702.WALK_MAX = KINDS, FIELDS, HIST_N, SCAN_MAX, WALK_MAX

-- counter names per kind, prebuilt so the per-call paths index _c with existing strings
local KEY = {}
for i, k in ipairs(KINDS) do
   local K = { h = {} }
   for _, f in ipairs(FIELDS) do K[f] = k .. '_' .. f end
   for b = 0, HIST_N - 1 do K.h[b] = k .. '_qh' .. b end
   KEY[i] = K
end

local _c, _st, _cal
local function _reset()
   _c = { timing_ok = 0, res_us = -1, own_fires = 0, own_us = 0, self_us = 0, depth_max = 0, walk_lv = 0, walk_cut = 0,
          mp_calls = 0, err = 0 }
   for i = 1, #KINDS do
      for _, f in ipairs(FIELDS) do _c[KEY[i][f]] = 0 end
      for b = 0, HIST_N - 1 do _c[KEY[i].h[b]] = 0 end
   end
   _st = { state = 'off', refused = 'none', t0_us = nil, g0 = 0, v590 = 0 }
   _cal = { done = false, err = 'none', closure_ns = -1, closure_min_ns = -1, closure_max_ns = -1, closure1_ns = -1,
            clock_ns = -1, walk_ns = -1, n = 0, k = 0, rounds = 0, wall_us = -1 }
end
_reset()

local ORIG, CLASS = nil, nil
local _kinds = setmetatable({}, { __mode = 'k' })   -- tracker -> kind index (named trackers only; identity cache)

-- Compiled body after the dump header and the chunk name (same digest as V-114/V-617/V-642/V-700).
function V702.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _norm(s)
   s = tostring(s or ''):gsub('^[@=]', '')
   s = s:gsub('\\', '/')
   return (s:lower())
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

-- p = { file, linedefined, lastlinedefined, hash }
local function _pin(fn, name, p)
   assert(type(fn) == 'function', name .. ' missing')
   local d = getinfo(fn, 'S')
   local src = _norm(d.source or d.short_src)
   assert(_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V702.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _err(e)
   _c.err = _c.err + 1
   if _c.err <= 3 then log:always('V702CENSUS bookkeeping error #%d: %s', _c.err, tostring(e)) end
end

-- the host clock is or became unavailable: every wall reads -1 from here on
local function _untimed()
   _c.timing_ok = 0
   _c.own_us, _c.self_us = -1, -1
   for i = 1, #KINDS do
      for _, f in ipairs(WALLS) do _c[KEY[i][f]] = -1 end
   end
end

local function _calendar_tracker()
   local st = rawget(_G, 'stonehearth')
   local cal = type(st) == 'table' and st.calendar or nil
   local sv = type(cal) == 'table' and cal._sv or nil
   return type(sv) == 'table' and sv._time_tracker or nil
end

local function _kind(self)
   local k = _kinds[self]
   if k ~= nil then return k end
   local sv = radiant._sv
   if type(sv) == 'table' then
      if rawequal(sv.time_tracker, self) then
         k = 1
      elseif rawequal(sv.game_state_time_tracker, self) then
         k = 2
      end
   end
   if k == nil and rawequal(_calendar_tracker(), self) then k = 3 end
   if k == nil then return 4 end
   _kinds[self] = k
   return k
end

-- 0, 1, 2-3, 4-7, 8-15, 16-31, 32+
local function _bucket(n)
   if n < 2 then return n end
   local b, lim = 2, 4
   while n >= lim and b < HIST_N - 1 do
      b, lim = b + 1, lim * 2
   end
   return b
end

-- set_now frames already running on the current coroutine's stack (level 0 getinfo, 1 here); nothing is kept
local function _stack_below()
   local n, lv = 0, 2
   while true do
      local info = getinfo(lv, 'f')
      if info == nil then return n, lv - 2, false end
      if rawequal(info.func, ORIG) then n = n + 1 end
      lv = lv + 1
      if lv - 2 >= WALK_MAX then return n, lv - 2, true end
   end
end

-- timers the :75 loop will examine for set_now(now) on this tracker, or nil when the queue cannot be read plainly
local function _queued(self, now)
   if type(self) ~= 'table' or type(now) ~= 'number' then return nil end
   local sv = rawget(self, '_sv')
   if type(sv) ~= 'table' or getmetatable(sv) ~= nil then return nil end
   local buckets, size, i = rawget(sv, '_buckets'), rawget(sv, '_bucket_size'), rawget(sv, '_last_bucket_processed')
   if type(buckets) ~= 'table' or getmetatable(buckets) ~= nil or type(size) ~= 'number' or not (size > 0) or type(i) ~= 'number' then
      return nil
   end
   local last = math.floor(now / size)
   if not (last - i < SCAN_MAX) then return nil end
   local n = 0
   while i <= last do
      local b = rawget(buckets, i)
      if b ~= nil then
         if type(b) ~= 'table' or getmetatable(b) ~= nil then return nil end
         local k = 1
         while rawget(b, k) ~= nil do k = k + 1 end
         n = n + k - 1
      end
      i = i + 1
   end
   return n
end

-- pre-call bookkeeping (pcall'd): every read first, then the counters
local function _enter(self, now)
   local kind = _kind(self)
   local below, lv, cut = _stack_below()
   local q = _queued(self, now)
   local K = KEY[kind]
   local depth = below + 1
   _c[K.calls] = _c[K.calls] + 1
   if depth > 1 then _c[K.nested] = _c[K.nested] + 1 end
   if depth > _c.depth_max then _c.depth_max = depth end
   _c.walk_lv = _c.walk_lv + lv
   if cut then _c.walk_cut = _c.walk_cut + 1 end
   if q == nil then
      _c[K.qskip] = _c[K.qskip] + 1
   else
      _c[K.queued] = _c[K.queued] + q
      if q > _c[K.qmax] then _c[K.qmax] = q end
      local hk = K.h[_bucket(q)]
      _c[hk] = _c[hk] + 1
   end
   return kind, depth
end

local function _leave_body(kind, depth, dt, own0)
   local K = KEY[kind]
   _c[K.done] = _c[K.done] + 1
   if _c.timing_ok ~= 1 then return end
   if dt == nil then
      _untimed()
      return
   end
   local w = dt - (_c.own_us - own0)
   if w < 0 then w = 0 end
   _c[K.us] = _c[K.us] + w
   if depth == 1 then _c[K.top_us] = _c[K.top_us] + w end
   if w > _c[K.max_us] then _c[K.max_us] = w end
end

local function _leave(kind, depth, t0, own0, ...)
   local dt = nil
   if t0 ~= nil then dt = Clock.elapsed_us(t0) end
   local ok, e = pcall(_leave_body, kind, depth, dt, own0)
   if not ok then _err(e) end
   return ...
end

-- the pre-call bookkeeping's own wall, then the start of the timed span (nil when untimed)
local function _start(ta)
   if ta == nil or _c.timing_ok ~= 1 then return nil end
   local s = Clock.elapsed_us(ta)
   if s == nil then
      _untimed()
      return nil
   end
   _c.self_us = _c.self_us + s
   return Clock.now_us()
end

local function _wrapper(self, ...)
   if MPGate.latched() then
      _c.mp_calls = _c.mp_calls + 1
      return ORIG(self, ...)
   end
   local ta = nil
   if _c.timing_ok == 1 then ta = Clock.now_us() end
   local ok, kind, depth = pcall(_enter, self, (...))
   if not ok then
      _err(kind)
      return ORIG(self, ...)
   end
   local t0 = _start(ta)
   return _leave(kind, depth, t0, _c.own_us, ORIG(self, ...))
end

-- ---------------------------------------------------------------- arming
-- tr = { rt, gs, cl }: the named trackers; the class is read off the game state tracker
function V702.arm(tr)
   assert(type(tr) == 'table' and type(tr.gs) == 'table', 'game state TimeTracker missing')
   local C = getmetatable(tr.gs)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'TimeTracker class not reachable through the game state tracker')
   for _, k in ipairs({ 'rt', 'cl' }) do
      if tr[k] ~= nil then assert(rawequal(getmetatable(tr[k]), C), k .. ' tracker on a different class') end
   end
   assert(rawget(C, '_aoc_v702') == nil, 'already installed')
   for _, name in ipairs(TT_ORDER) do _pin(rawget(C, name), 'TimeTracker.' .. name, TT_PINS[name]) end
   local timed = Clock.certify()
   -- every check above precedes the first write
   ORIG, CLASS = rawget(C, 'set_now'), C
   _c.timing_ok = timed and 1 or 0
   _c.res_us = Clock.resolution_us()
   if not timed then _untimed() end
   rawset(C, '_aoc_v702', true)
   rawset(C, 'set_now', _wrapper)
   _st.state = 'armed'
   _st.t0_us = timed and Clock.now_us() or nil
   local okg, g = pcall(radiant.gamestate.now)
   _st.g0 = (okg and type(g) == 'number') and g or 0
end

-- ---------------------------------------------------------------- calibration
local function _median(t)
   local s = {}
   for i, v in ipairs(t) do s[i] = v end
   table.sort(s)
   return s[math.floor((#s + 1) / 2)]
end

local _cal_sink = nil

-- The :91 shape: a zero-argument closure over the loop-local timer and the parameter now, one per iteration.
local function _bench_batch(arr, now)
   local sink
   for _, timer in ipairs(arr) do
      sink = function() timer:fire(now) end
   end
   return sink
end

local function _bench_batch_base(arr, now)
   local sink
   for _, timer in ipairs(arr) do
      sink = timer
   end
   return sink, now
end

-- one closure per call: also allocates the now upvalue a one-fire set_now call allocates
local function _bench_one(timer, now)
   return function() timer:fire(now) end
end

local function _bench_one_base(timer, now)
   return timer, now
end

-- n closures per loop, k clock and stack-level reads per loop, three rounds; touches no census counter
function V702.calibrate(n, k, budget_us)
   n = tonumber(n) or CAL_N
   k = tonumber(k) or CAL_K
   budget_us = tonumber(budget_us) or CAL_BUDGET_US
   local function need(ok, why) if not ok then error(why, 0) end end
   need(_c.timing_ok == 1, 'timing unavailable')
   local start = Clock.now_us()
   need(start ~= nil, 'clock failed')
   local function lap(v)
      need(v ~= nil, 'clock failed')
      local e = Clock.elapsed_us(start)
      need(e ~= nil, 'clock failed')
      need(e <= budget_us, 'over budget ' .. tostring(e) .. ' us')
      return v
   end
   local arr, t = {}, {}
   for i = 1, n do arr[i] = t end
   local ck, wk, cl, cb, one, oneb = {}, {}, {}, {}, {}, {}
   for r = 1, CAL_ROUNDS do
      local t0 = Clock.now_us()
      for _ = 1, k do Clock.now_us() end
      ck[r] = lap(Clock.elapsed_us(t0))
      t0 = Clock.now_us()
      for _ = 1, k do getinfo(1, 'f') end
      wk[r] = lap(Clock.elapsed_us(t0))
      t0 = Clock.now_us()
      _cal_sink = _bench_batch(arr, r)
      cl[r] = lap(Clock.elapsed_us(t0))
      t0 = Clock.now_us()
      _cal_sink = _bench_batch_base(arr, r)
      cb[r] = lap(Clock.elapsed_us(t0))
      t0 = Clock.now_us()
      for i = 1, n do _cal_sink = _bench_one(t, i) end
      one[r] = lap(Clock.elapsed_us(t0))
      t0 = Clock.now_us()
      for i = 1, n do _cal_sink = _bench_one_base(t, i) end
      oneb[r] = lap(Clock.elapsed_us(t0))
   end
   _cal_sink = nil
   local per, per1 = {}, {}
   for r = 1, CAL_ROUNDS do
      per[r] = (cl[r] - cb[r]) * 1000 / n
      per1[r] = (one[r] - oneb[r]) * 1000 / n
   end
   local med, med1 = _median(per), _median(per1)
   if not (med > 0 and med1 > 0) then error('unresolved: closure loops not slower than the bare loops', 0) end
   local wall = Clock.elapsed_us(start)
   _cal.closure_ns = med
   _cal.closure_min_ns = math.min(per[1], per[2], per[3])
   _cal.closure_max_ns = math.max(per[1], per[2], per[3])
   _cal.closure1_ns = med1
   _cal.clock_ns = _median(ck) * 1000 / k
   _cal.walk_ns = _median(wk) * 1000 / k
   _cal.n, _cal.k, _cal.rounds = n, k, CAL_ROUNDS
   _cal.wall_us = wall or -1
   _cal.done = true
end

-- ---------------------------------------------------------------- views and rows
-- 'rt:1,gs:1,cl:1': 1 present on the wrapped class, 0 present elsewhere (or the class slot replaced), -1 absent
local function _live()
   local sv = radiant._sv
   local list = { { 'rt', type(sv) == 'table' and sv.time_tracker or nil }, { 'gs', type(sv) == 'table' and sv.game_state_time_tracker or nil },
                  { 'cl', _calendar_tracker() } }
   local wrapped = CLASS ~= nil and rawequal(rawget(CLASS, 'set_now'), _wrapper)
   local parts, stats = {}, 0
   for _, e in ipairs(list) do
      local t, v = e[2], -1
      if t ~= nil then
         v = (wrapped and rawequal(getmetatable(t), CLASS)) and 1 or 0
         if type(t) == 'table' and rawget(t, '_timer_stats') ~= nil then stats = stats + 1 end
      end
      parts[#parts + 1] = e[1] .. ':' .. v
   end
   return table.concat(parts, ','), stats
end

local function _int(v)
   return math.floor(v + 0.5)
end

-- open calls per kind, set_now frames on the stack now, and the difference (calls that raised)
local function _open_view()
   local open, total = {}, 0
   for i = 1, #KINDS do
      open[i] = _c[KEY[i].calls] - _c[KEY[i].done]
      total = total + open[i]
   end
   local inflight = (_stack_below())
   return open, inflight, total - inflight
end

-- flat values for the test and the cell (never the key `n`)
function V702.snapshot()
   local out = {}
   for key, v in pairs(_c) do out[key] = v end
   local open, inflight, raised = _open_view()
   for i, k in ipairs(KINDS) do out[k .. '_open'] = open[i] end
   out.inflight, out.raised = inflight, raised
   for key, v in pairs(_cal) do out['cal_' .. key] = v end
   out.state, out.refused = _st.state, _st.refused
   out.live = (_live())
   return out
end

function V702.report(tag)
   local real_ms, game_ms = -1, -1
   if _c.timing_ok == 1 and _st.t0_us ~= nil then
      local e = Clock.elapsed_us(_st.t0_us)
      if e == nil then _untimed() else real_ms = e / 1000 end
   end
   local okg, g = pcall(radiant.gamestate.now)
   if okg and type(g) == 'number' then game_ms = g - _st.g0 end
   local groups = {}
   local calls, queued, top = 0, 0, 0
   local open, inflight, raised = _open_view()
   for i, k in ipairs(KINDS) do
      local K = KEY[i]
      local parts = {}
      for _, f in ipairs(FIELDS) do
         parts[#parts + 1] = f .. '=' .. _int(_c[K[f]])
         if f == 'done' then parts[#parts + 1] = 'open=' .. open[i] end
      end
      local h = {}
      for b = 0, HIST_N - 1 do h[#h + 1] = tostring(_c[K.h[b]]) end
      parts[#parts + 1] = 'qh=' .. table.concat(h, ',')
      groups[#groups + 1] = k .. '[' .. table.concat(parts, ' ') .. ']'
      calls, queued, top = calls + _c[K.calls], queued + _c[K.queued], top + _c[K.top_us]
   end
   if _c.timing_ok ~= 1 then top = -1 end
   local live, stats = _live()
   local row = string.format('V702CENSUS %s real_ms=%d game_ms=%d fires=unobserved %s all[calls=%d queued=%d top_us=%d] own[fires=%d us=%d] calib[closure_ns=%.1f closure_min_ns=%.1f closure_max_ns=%.1f closure1_ns=%.1f clock_ns=%.1f walk_ns=%.1f n=%d k=%d rounds=%d wall_us=%d err=%s] inflight=%d raised=%d depth_max=%d walk_lv=%d walk_cut=%d self_us=%d mp_calls=%d mp=%d live=%s stats=%d v590=%d timing_ok=%d res_us=%d clock=%s state=%s refused=%s err=%d',
      tag, real_ms, game_ms, table.concat(groups, ' '), calls, queued, _int(top), _c.own_fires, _int(_c.own_us),
      _cal.closure_ns, _cal.closure_min_ns, _cal.closure_max_ns, _cal.closure1_ns, _cal.clock_ns, _cal.walk_ns,
      _cal.n, _cal.k, _cal.rounds, _int(_cal.wall_us), (tostring(_cal.err):gsub('%s+', '_')), inflight, raised, _c.depth_max, _c.walk_lv, _c.walk_cut,
      _int(_c.self_us), _c.mp_calls, MPGate.latched() and 1 or 0, live, stats, _st.v590, _c.timing_ok, _int(_c.res_us),
      (tostring(Clock.reason()):gsub('%s+', '_')), _st.state, _st.refused, _c.err)
   log:always('%s', row)
   return row
end

local function _tick_body(state)
   if not _cal.done and _st.state == 'armed' then
      local okr, running = pcall(radiant.gamestate.is_running)
      if okr and running then
         local okc, why = pcall(V702.calibrate)
         _cal.done = true
         if not okc then _cal.err = tostring(why) end
      end
   end
   local sp = rawget(_G, 'aoc')
   local finished = type(sp) == 'table' and sp.benchmark_done == true
   if finished or state.ticks % 12 == 0 then
      local ok, e = pcall(V702.report, finished and 'FINAL' or 'SUMMARY')
      if not ok then _err(e) end
   end
   if finished then
      state.done = true
      local iv = state.interval
      state.interval = nil
      if iv then
         local okd, why = pcall(iv.destroy, iv)
         if not okd then _err(why) end
      end
   end
end

-- 5 s tick (a realtime interval, so it runs inside a realtime set_now): calibration once the game runs, SUMMARY every
-- 12th tick, FINAL once aoc.benchmark_done; its wall is reported as own and left out of every enclosing set_now wall
function V702.tick(state)
   if state.done then return end
   local t0 = nil
   if _c.timing_ok == 1 then
      t0 = Clock.now_us()
      if t0 == nil then _untimed() end
   end
   state.ticks = state.ticks + 1
   _c.own_fires = _c.own_fires + 1
   local ok, e = pcall(_tick_body, state)
   if not ok then _err(e) end
   if t0 == nil then return end
   local d = Clock.elapsed_us(t0)
   if d == nil then
      _untimed()
   elseif _c.timing_ok == 1 then
      _c.own_us = _c.own_us + d
   end
end

function V702.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local gate = radiant.util.get_config('v702_census', nil)
   if gate ~= true then
      log:always('PATCH v702_census SKIPPED (%s)', gate == false and 'kill switch mods.aoc.v702_census=false' or 'default off; census only')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v702_census SKIPPED (MP session; single-player census only)')
      return
   end
   local ok, err = pcall(function()
      assert(radiant.util.get_config('res_probe', false) ~= true,
         'res_probe requested (it wraps TimeTracker.set_timer/increment_now, the persistent timer fire and radiant.gamestate.set_now)')
      _st.v590 = radiant.util.get_config('lua_subprofiler', false) == true and 1 or 0
      local sv = radiant._sv
      assert(type(sv) == 'table', 'radiant._sv missing')
      V702.arm({ rt = sv.time_tracker, gs = sv.game_state_time_tracker, cl = _calendar_tracker() })
   end)
   if not ok then
      log:always('PATCH v702_census SKIPPED err=%s', tostring(err))
      return
   end
   local live = _live()
   log:always('PATCH v702_census INSTALLED (read-only: TimeTracker.set_now calls, nesting, pre-call queue and inclusive walls per tracker; fires unobserved; no global swap; MP pass-through; timing_ok=%d res_us=%d clock=%s live=%s v590=%d)',
      _c.timing_ok, _int(_c.res_us), (tostring(Clock.reason()):gsub('%s+', '_')), live, _st.v590)
   pcall(function() require('lib.perf_counters').register('v702census', _c) end)
   local state = { ticks = 0, done = false, interval = nil }
   state.interval = radiant.set_realtime_interval('aoc v702 census summary', 5000, function() V702.tick(state) end)
end

-- test seam: internal identities, never written through
function V702._debug()
   return { orig = ORIG, wrapper = _wrapper, class = CLASS }
end

return V702
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 36104b76
