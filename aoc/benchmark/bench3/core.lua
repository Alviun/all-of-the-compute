--[[
   Benchmark v3 core (both VMs): deterministic fixed-work scenarios.

   A scenario does exactly the same work on every run. Inputs come from the scenario's own fixed data or from
   ctx.rng (a pure-Lua generator with a fixed seed), never from the game's native RNG, which cannot be seeded.
   The world (benchmark:world:bench3) has no free AI; nothing else competes with a synchronous scenario because
   one RPC runs to completion on the main thread.

   Two kinds:
     sync   setup -> warmup reps -> timed reps -> teardown, all inside one call. Each rep performs exactly
            `ops` operations. One full Lua GC runs after setup and the collector stays stopped across the reps
            (an untimed full collection runs between reps only past GC_LIMIT_KB of garbage, counted as gc_mid),
            so no rep's time contains collector work; the Lua bytes a rep allocates are measured beside the time
            (they are deterministic and stand in for the GC cost the stop hides).
     ticks  setup -> start -> the game runs N loops -> finish. Time is the sum of host-clock spans from
            radiant:gameloop:start to radiant:gameloop:end over the scenario's loops (main-thread tick work,
            no idle wait between ticks). Used where the engine's own scheduler does the work (AI, pathfinder
            jobs, hydrology ticks). Driven by start/poll so the host waits without blocking a loop. An optional
            result(state, ctx) adds the scenario's own flat fields to the final poll reply.

   Every rep ends with an untimed fingerprint of what the work produced. A sync scenario's fingerprint must be
   identical on every rep and on every run; the summary row carries it so a run that did different work cannot
   pass as the same benchmark.

   Times come from lib/host_clock (certified, never throws, -1 when unavailable). Rows:
     BENCH3 SCEN  name=.. kind=.. ops=.. reps=.. us_op_med=.. us_op_min=.. us_op_p10=.. us_op_p90=.. mad_pct=..
                  bytes_op=.. fp=.. fp_stable=0|1 ok=0|1 err=..
   Statistics are per run. Cross-run comparison belongs to tools/bench3_compare.ps1.
]]

local Clock = require 'lib.host_clock'

local Core = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench3'))

Core.scenarios = {}
Core.order = {}
Core.results = {}

-- 31 timed reps: p10 is then the 4th fastest rep, robust to a few lucky or disturbed reps
local DEFAULT_REPS = 31
local DEFAULT_WARMUP = 5
-- garbage a sync run may accumulate with the collector stopped before an untimed full collection
local GC_LIMIT_KB = 32 * 1024
local SEED = 0x3B3C3D

---------------------------------------------------------------------------------------------------------------------
-- deterministic generator (Park-Miller minimal standard); every scenario gets its own stream from its name

local function _hash(s)
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483647 end
   return h
end

function Core.rng(name)
   local state = (SEED + _hash(tostring(name))) % 2147483647
   if state == 0 then state = 1 end
   local R = {}
   function R.next()
      state = (state * 16807) % 2147483647
      return state
   end
   -- integer in [lo, hi]
   function R.int(lo, hi)
      return lo + (R.next() % (hi - lo + 1))
   end
   function R.float()
      return R.next() / 2147483647
   end
   return R
end

-- stable fingerprint of plain values (numbers rounded to 1e-6, tables by sorted keys)
local function _fp_value(v, depth)
   local t = type(v)
   if t == 'number' then return string.format('%.6f', v) end
   if t == 'string' then return v end
   if t == 'boolean' then return v and 'T' or 'F' end
   if t == 'nil' then return '~' end
   if t == 'table' and depth < 6 then
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = tostring(k) end
      table.sort(keys)
      local parts = {}
      for _, k in ipairs(keys) do
         local raw = v[k]
         if raw == nil then raw = v[tonumber(k)] end
         parts[#parts + 1] = k .. '=' .. _fp_value(raw, depth + 1)
      end
      return '{' .. table.concat(parts, ',') .. '}'
   end
   return '<' .. t .. '>'
end

function Core.fingerprint(v)
   local s = _fp_value(v, 0)
   return string.format('%08x', _hash(s))
end

---------------------------------------------------------------------------------------------------------------------
-- registry

local REQUIRED = { sync = { 'setup', 'rep' }, ticks = { 'setup', 'start', 'poll' } }

function Core.register(def)
   assert(type(def) == 'table', 'scenario def must be a table')
   assert(type(def.name) == 'string' and def.name:match('^[%w_]+$'), 'scenario name must be [A-Za-z0-9_]')
   assert(Core.scenarios[def.name] == nil, 'duplicate scenario ' .. def.name)
   local kind = def.kind or 'sync'
   assert(REQUIRED[kind], 'unknown kind ' .. tostring(kind))
   for _, f in ipairs(REQUIRED[kind]) do
      assert(type(def[f]) == 'function', def.name .. ': missing ' .. f)
   end
   if kind == 'sync' then
      assert(type(def.ops) == 'number' and def.ops >= 1, def.name .. ': ops must be >= 1')
   end
   def.kind = kind
   def.group = def.group or 'misc'
   Core.scenarios[def.name] = def
   Core.order[#Core.order + 1] = def.name
   return def
end

function Core.list()
   local out = {}
   for _, name in ipairs(Core.order) do
      local s = Core.scenarios[name]
      out[#out + 1] = { name = name, kind = s.kind, group = s.group, ops = s.ops or 0 }
   end
   return out
end

---------------------------------------------------------------------------------------------------------------------
-- statistics

local function _sorted(t)
   local c = {}
   for i, v in ipairs(t) do c[i] = v end
   table.sort(c)
   return c
end

local function _quantile(sorted, q)
   if #sorted == 0 then return -1 end
   local pos = 1 + (#sorted - 1) * q
   local lo = math.floor(pos)
   local hi = math.min(#sorted, lo + 1)
   return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo)
end

function Core.stats(samples)
   local s = _sorted(samples)
   local med = _quantile(s, 0.5)
   local dev = {}
   for i, v in ipairs(s) do dev[i] = math.abs(v - med) end
   local mad = _quantile(_sorted(dev), 0.5)
   return {
      n = #s, med = med, min = s[1] or -1, max = s[#s] or -1,
      p10 = _quantile(s, 0.1), p90 = _quantile(s, 0.9),
      mad_pct = (med > 0) and (mad / med * 100) or -1,
   }
end

local function _r2(x) return math.floor(x * 100 + 0.5) / 100 end
-- per-op times keep five significant digits: a fixed decimal count quantizes a sub-microsecond op by several percent
local function _sig5(x)
   if x == 0 then return 0 end
   local e = math.floor(math.log10(math.abs(x)))
   local f = 10 ^ (4 - e)
   return math.floor(x * f + 0.5) / f
end

local function _row(r)
   log:always('BENCH3 SCEN name=%s group=%s kind=%s ops=%s reps=%s us_op_med=%s us_op_min=%s us_op_p10=%s us_op_p90=%s mad_pct=%s bytes_op=%s gc_mid=%s fp=%s fp_stable=%d ok=%d err=%s',
      r.name, r.group, r.kind, tostring(r.ops), tostring(r.reps), tostring(r.us_op_med), tostring(r.us_op_min),
      tostring(r.us_op_p10), tostring(r.us_op_p90), tostring(r.mad_pct), tostring(r.bytes_op), tostring(r.gc_mid or 0), tostring(r.fp),
      r.fp_stable and 1 or 0, r.ok and 1 or 0, tostring(r.err or ''))
end

---------------------------------------------------------------------------------------------------------------------
-- sync runner

local function _gc_restart() pcall(collectgarbage, 'restart') end

function Core.run_sync(s, opts)
   local reps = tonumber(opts.reps) or s.reps or DEFAULT_REPS
   local warmup = tonumber(opts.warmup) or s.warmup or DEFAULT_WARMUP
   local r = { name = s.name, group = s.group, kind = 'sync', ops = s.ops, reps = reps, ok = false, fp_stable = false }
   if not Clock.certify() then
      r.err = 'host clock unavailable: ' .. Clock.reason()
      _row(r)
      return r
   end
   local ctx = { rng = Core.rng(s.name), name = s.name }
   local state
   r.gc_mid = 0
   local gc_limit = tonumber(opts.gc_limit_kb) or GC_LIMIT_KB
   local ok, err = pcall(function()
      state = s.setup(ctx)
      local us, bytes, fp0 = {}, {}, nil
      r.fp_stable = true
      collectgarbage('collect')
      local base = collectgarbage('count')
      for i = 1, warmup + reps do
         -- A full collection before every rep cost ~0.3 s on a game heap and left each rep with cold caches; the
         -- collector instead stays stopped across all reps and runs (untimed) only when the run's garbage grows large.
         if collectgarbage('count') - base > gc_limit then
            collectgarbage('collect')
            base = collectgarbage('count')
            r.gc_mid = r.gc_mid + 1
         end
         collectgarbage('stop')
         local k0 = collectgarbage('count')
         local t0 = Clock.now_us()
         local okR, errR = pcall(s.rep, state, ctx, i)
         local d = Clock.elapsed_us(t0)
         local kb = collectgarbage('count') - k0
         assert(okR, 'rep ' .. i .. ': ' .. tostring(errR))
         assert(d ~= nil, 'host clock failed during rep ' .. i .. ': ' .. Clock.reason())
         local fp = s.check and s.check(state, ctx, i) or 'none'
         if fp0 == nil then fp0 = fp elseif fp ~= fp0 then r.fp_stable = false end
         if i > warmup then
            us[#us + 1] = d / s.ops
            bytes[#bytes + 1] = kb * 1024 / s.ops
         end
      end
      local st = Core.stats(us)
      local sb = Core.stats(bytes)
      r.us_op_med, r.us_op_min, r.us_op_p10, r.us_op_p90 = _sig5(st.med), _sig5(st.min), _sig5(st.p10), _sig5(st.p90)
      r.mad_pct = _r2(st.mad_pct)
      r.bytes_op = math.floor(sb.med + 0.5)
      r.fp = fp0
      r.samples = us
      r.ok = r.fp_stable
      if not r.fp_stable then r.err = 'fingerprint changed between reps' end
   end)
   _gc_restart()
   if s.teardown and state ~= nil then
      local okT, errT = pcall(s.teardown, state, ctx)
      if not okT then r.ok = false; r.err = (r.err or '') .. ' teardown: ' .. tostring(errT) end
   end
   if not ok then
      r.ok = false
      r.err = tostring(err)
   end
   Core.results[s.name] = r
   _row(r)
   return r
end

---------------------------------------------------------------------------------------------------------------------
-- ticks runner (start/poll from the host; loop spans are summed between start and finish)

local _active = nil   -- { s, ctx, state, spans, loops, t_start, listeners, done, r }

-- An optional result(state, ctx) of a ticks scenario adds flat fields (numbers or strings) to its final poll reply.
-- The reply's own keys are kept, and `n` is refused because the remoting encoder treats such a table as an array.
local RESULT_RESERVED = { active = true, done = true, name = true, ok = true, loops = true, total_us = true,
                          us_loop = true, fp = true, err = true, n = true }

-- Returns the fields, the names it could not carry (reserved or not flat: reported as result_dropped, never silent)
-- and an error text when the hook threw or returned something other than a table (the run then fails).
local function _result_fields(a)
   local out, dropped = {}, {}
   if not a.s.result then return out, dropped, nil end
   local ok, x = pcall(a.s.result, a.state, a.ctx)
   if not ok then return out, dropped, 'result: ' .. tostring(x) end
   if type(x) ~= 'table' then return out, dropped, 'result: returned ' .. type(x) end
   for k, v in pairs(x) do
      if type(k) == 'string' and not RESULT_RESERVED[k] and (type(v) == 'number' or type(v) == 'string') then
         out[k] = v
      else
         dropped[#dropped + 1] = tostring(k)
      end
   end
   table.sort(dropped)
   return out, dropped, nil
end

local function _stop_listeners(a)
   for _, h in ipairs(a.listeners or {}) do pcall(function() h:destroy() end) end
   a.listeners = {}
end

function Core.start_ticks(s, opts)
   assert(_active == nil, 'a ticks scenario is already running: ' .. tostring(_active and _active.s.name))
   assert(Clock.certify(), 'host clock unavailable: ' .. Clock.reason())
   local a = { s = s, ctx = { rng = Core.rng(s.name), name = s.name, opts = opts or {} }, spans = 0, loops = 0,
               cur = nil, listeners = {}, done = false,
               r = { name = s.name, group = s.group, kind = 'ticks', ops = 0, reps = 1, ok = false, fp_stable = true } }
   a.state = s.setup(a.ctx)
   a.listeners[#a.listeners + 1] = radiant.events.listen(radiant, 'radiant:gameloop:start', function()
      a.cur = Clock.now_us()
   end)
   a.listeners[#a.listeners + 1] = radiant.events.listen(radiant, 'radiant:gameloop:end', function()
      if a.cur then
         local d = Clock.elapsed_us(a.cur)
         if d then a.spans = a.spans + d else a.clock_failed = true end
         a.loops = a.loops + 1
         a.cur = nil
      end
   end)
   s.start(a.state, a.ctx)
   _active = a
   return { started = true, name = s.name }
end

function Core.poll_ticks()
   local a = _active
   if a == nil then return { active = false } end
   local okP, done, info = pcall(a.s.poll, a.state, a.ctx, a.loops)
   if not okP then
      a.r.err = 'poll: ' .. tostring(done)
      done = true
   end
   if not done then
      return { active = true, name = a.s.name, loops = a.loops, info = info }
   end
   _stop_listeners(a)
   local r = a.r
   -- a throwing checker fails the run: its error text must never stand in for a fingerprint
   local fp = 'none'
   if a.s.check then
      local okC, v = pcall(a.s.check, a.state, a.ctx)
      if okC then fp = v else fp = 'check_failed'; r.err = ((r.err and r.err .. ' ') or '') .. 'check: ' .. tostring(v) end
   end
   r.fp = type(fp) == 'string' and fp or Core.fingerprint(fp)
   local extra, dropped, errR = _result_fields(a)
   if errR then r.err = ((r.err and r.err .. ' ') or '') .. errR end
   r.ops = a.loops
   r.us_op_med = (a.loops > 0 and not a.clock_failed) and _r2(a.spans / a.loops) or -1
   r.us_op_min, r.us_op_p10, r.us_op_p90, r.mad_pct = -1, -1, -1, -1
   r.bytes_op = -1
   r.total_us = a.clock_failed and -1 or a.spans
   r.ok = (r.err == nil) and not a.clock_failed and a.loops > 0
   if a.s.teardown then
      local okT, errT = pcall(a.s.teardown, a.state, a.ctx)
      if not okT then r.ok = false; r.err = (r.err or '') .. ' teardown: ' .. tostring(errT) end
   end
   _active = nil
   Core.results[a.s.name] = r
   _row(r)
   log:always('BENCH3 TICKS name=%s loops=%d total_us=%s us_loop=%s', r.name, a.loops, tostring(r.total_us), tostring(r.us_op_med))
   local reply = { active = false, done = true, name = r.name, ok = r.ok and 1 or 0, loops = a.loops, total_us = r.total_us,
                   us_loop = r.us_op_med, fp = r.fp, err = r.err or '' }
   for k, v in pairs(extra) do reply[k] = v end
   if #dropped > 0 then reply.result_dropped = table.concat(dropped, ',') end
   return reply
end

---------------------------------------------------------------------------------------------------------------------
-- entry points used by the RPC handler

function Core.run(name, opts)
   local s = Core.scenarios[name]
   assert(s, 'unknown scenario ' .. tostring(name))
   assert(s.kind == 'sync', name .. ' is a ticks scenario: use start/poll')
   local r = Core.run_sync(s, opts or {})
   return { name = r.name, ok = r.ok and 1 or 0, ops = r.ops, reps = r.reps, us_op_med = r.us_op_med,
            us_op_min = r.us_op_min, us_op_p10 = r.us_op_p10, mad_pct = r.mad_pct, gc_mid = r.gc_mid, bytes_op = r.bytes_op, fp = r.fp,
            fp_stable = r.fp_stable and 1 or 0, err = r.err or '' }
end

function Core.start(name, opts)
   local s = Core.scenarios[name]
   assert(s, 'unknown scenario ' .. tostring(name))
   assert(s.kind == 'ticks', name .. ' is a sync scenario: use run')
   return Core.start_ticks(s, opts)
end

Core._reset_for_tests = function()
   Core.scenarios, Core.order, Core.results = {}, {}, {}
   _active = nil
end

return Core
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b8dd359e
