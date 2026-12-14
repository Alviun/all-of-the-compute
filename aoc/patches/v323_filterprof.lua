--[[
   V323FILTERPROF (gate v323_prof, default OFF) -- per-filter
   attribution for the flat `filter_cache_cb` bucket (V-323). The
   engine bucket cannot name which filter pays, so a profiler-only
   hook wraps each filter impl at its FIRST registration in
   AiService:filter_from_key (ai_service.lua:548) -- the registry and
   every normal cache partition then share the same wrapped closure
   from the start.

   Diagnostics mode only: never default on. Registrations that
   happened BEFORE the hook cannot be counted and are reported as
   pre_hook_unseen (they keep pure stock closures). Inline filters
   that bypass the registry are outside coverage by construction
   (contract: census, never claim identity).

   FINAL prints the top filters by wall so save-vs-micro shares can be
   attributed per description.
]]

local V323 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v323'))

local _installed = false
local _c = { registrations = 0, wrapped = 0, calls = 0,
             fast_calls = 0, uncovered_filter_seen = 0, err = 0 }
V323.counters = _c

-- pick_clock's now() is in SECONDS; convert to microseconds (mega6
-- lesson: 2.26M calls printed wall_us=0 under the µs assumption).
local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000000 end
   end
end)

local _stats = {}   -- "ns|key" -> { calls, wall_us }
local _nstats = 0
local STATS_CAP = 4096
-- G-631 point 5: coverage oracle. Weak set of OUR wrapped closures;
-- any filter reaching the fast seam outside the set is uncovered
-- (registered pre-hook, or a callsite keeping the original impl fn).
local _wrapped_set = setmetatable({}, { __mode = 'k' })

local function _install()
   local ai = stonehearth.ai
   assert(type(ai) == 'table' and type(ai.filter_from_key) == 'function',
      'AiService saknas')
   local d = debug.getinfo(ai.filter_from_key, 'S')
   assert((d.short_src:find('ai_service', 1, true) and d.linedefined == 548)
      or d.short_src:find('aoc/patches/', 1, true),
      'filter_from_key okand agare: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   assert(rawget(ai, '_sperf_v323') == nil, 'already hooked')
   ai._sperf_v323 = true

   local old = ai.filter_from_key
   ai.filter_from_key = function(self, namespace, filter_key, filter_impl_fn)
      _c.registrations = _c.registrations + 1
      local wrapped_fn = filter_impl_fn
      if type(filter_impl_fn) == 'function' and _nstats < STATS_CAP then
         local skey = tostring(namespace) .. '|' .. tostring(filter_key)
         local ent = _stats[skey]
         if ent == nil then
            ent = { calls = 0, wall_us = 0 }
            _stats[skey] = ent
            _nstats = _nstats + 1
         end
         _c.wrapped = _c.wrapped + 1
         wrapped_fn = function(...)
            _c.calls = _c.calls + 1
            ent.calls = ent.calls + 1
            if _clock then
               local t0 = _clock()
               local a, b, c2 = filter_impl_fn(...)
               ent.wall_us = ent.wall_us + (_clock() - t0)
               return a, b, c2
            end
            return filter_impl_fn(...)
         end
         _wrapped_set[wrapped_fn] = true
      end
      return old(self, namespace, filter_key, wrapped_fn)
   end

   -- G-631 coverage oracle at the fast seam: count-only stacking on
   -- whatever owns fast_call_filter_fn (stock, R-417's release body,
   -- or a known own census wrapper); everything delegates unchanged.
   local fcf = ai.fast_call_filter_fn
   assert(type(fcf) == 'function', 'fast_call_filter_fn saknas')
   local df = debug.getinfo(fcf, 'S')
   local fsrc = tostring(df.source or ''):gsub('\\', '/'):lower()
   if fsrc:sub(1, 1) == '@' then fsrc = fsrc:sub(2) end
   local fcf_ok = fsrc:sub(-#'stonehearth/services/server/ai/ai_service.lua') == 'stonehearth/services/server/ai/ai_service.lua'
   for _, own in ipairs({ 'aoc/patches/v417_fix.lua', 'aoc/patches/v061_census.lua',
                          'aoc/patches/v165_profile.lua', 'aoc/patches/v165_fix.lua',
                          'aoc/patches/v417_fastcensus.lua' }) do
      if fsrc:sub(-#own) == own then fcf_ok = true end
   end
   assert(fcf_ok, 'fast_call_filter_fn okand agare: ' .. fsrc)
   ai.fast_call_filter_fn = function(self, filter_fn, entity)
      _c.fast_calls = _c.fast_calls + 1
      if filter_fn ~= nil and not _wrapped_set[filter_fn] then
         _c.uncovered_filter_seen = _c.uncovered_filter_seen + 1
      end
      return fcf(self, filter_fn, entity)
   end
end

-- G-631 overhead floor: measure the instrument's own shell cost so
-- the attributed signal can be compared against it. Pure in-process
-- calibration; reported once at FINAL.
local function _overhead_row()
   if not _clock then
      log:always('V323OVERHEAD clock=saknas')
      return
   end
   local N = 200000
   local noop = function(x) return x end
   local ent = { calls = 0, wall_us = 0 }
   local shell = function(...)
      ent.calls = ent.calls + 1
      local t0 = _clock()
      local a = noop(...)
      ent.wall_us = ent.wall_us + (_clock() - t0)
      return a
   end
   local t0 = _clock()
   for i = 1, N do noop(i) end
   local bare_us = _clock() - t0
   t0 = _clock()
   for i = 1, N do shell(i) end
   local shell_us = _clock() - t0
   local per_call_ns = (shell_us - bare_us) / N * 1000
   log:always('V323OVERHEAD shell_ns_per_call=%.1f est_total_overhead_us=%.0f calls=%d (signal maste ligga klart over detta golv)',
      per_call_ns, per_call_ns * _c.calls / 1000, _c.calls)
end

-- ---------------------------------------------------------------------
-- G-633 closure tool (gate v323_tool, default OFF, diagnostics only).
-- Three ordered requirements from the verdict:
--   1. classify every NEW uncovered closure ONCE (source:linedefined,
--      cached per function; later sightings only bump its class count);
--   2. count calls/results counter-only (no clock on the normal path);
--   3. time-probe a PREREGISTERED 1/N of calls per filter, with the
--      counter shell and the sample shell calibrated SEPARATELY.
-- Mutually exclusive with v323_prof (both want the same two seams).
-- ---------------------------------------------------------------------
local SAMPLE_N = 64   -- preregistered before any run; never adaptive

local _t = { registrations = 0, wrapped = 0, calls = 0,
             r_true = 0, r_false = 0, r_other = 0,
             sampled = 0, fast_calls = 0,
             uncovered_calls = 0, uncovered_distinct = 0 }
V323.tool_counters = _t

local _tstats = {}    -- "ns|key" -> { calls, r_true, sampled, sample_wall_us }
local _ntstats = 0
local _twrapped = setmetatable({}, { __mode = 'k' })
local _uncls_fn = setmetatable({}, { __mode = 'k' })  -- fn -> class string
local _uncls_count = {}                               -- class -> sightings

local function _install_tool()
   assert(radiant.util.get_config('v323_prof', false) ~= true,
      'v323_tool och v323_prof ar omsesidigt uteslutande')
   local ai = stonehearth.ai
   assert(type(ai) == 'table' and type(ai.filter_from_key) == 'function',
      'AiService saknas')
   local d = debug.getinfo(ai.filter_from_key, 'S')
   assert((d.short_src:find('ai_service', 1, true) and d.linedefined == 548)
      or d.short_src:find('aoc/patches/', 1, true),
      'filter_from_key okand agare: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   assert(rawget(ai, '_sperf_v323t') == nil, 'already hooked')
   ai._sperf_v323t = true

   local old = ai.filter_from_key
   ai.filter_from_key = function(self, namespace, filter_key, filter_impl_fn)
      _t.registrations = _t.registrations + 1
      local wrapped_fn = filter_impl_fn
      if type(filter_impl_fn) == 'function' and _ntstats < STATS_CAP then
         local skey = tostring(namespace) .. '|' .. tostring(filter_key)
         local ent = _tstats[skey]
         if ent == nil then
            ent = { calls = 0, r_true = 0, sampled = 0, sample_wall_us = 0 }
            _tstats[skey] = ent
            _ntstats = _ntstats + 1
         end
         _t.wrapped = _t.wrapped + 1
         wrapped_fn = function(...)
            _t.calls = _t.calls + 1
            ent.calls = ent.calls + 1
            local a, b, c2
            if _clock and ent.calls % SAMPLE_N == 0 then
               -- preregistered 1/N probe: only this call pays a clock
               local t0 = _clock()
               a, b, c2 = filter_impl_fn(...)
               ent.sample_wall_us = ent.sample_wall_us + (_clock() - t0)
               ent.sampled = ent.sampled + 1
               _t.sampled = _t.sampled + 1
            else
               a, b, c2 = filter_impl_fn(...)
            end
            if a == true then
               _t.r_true = _t.r_true + 1
               ent.r_true = ent.r_true + 1
            elseif a == false or a == nil then
               _t.r_false = _t.r_false + 1
            else
               _t.r_other = _t.r_other + 1
            end
            return a, b, c2
         end
         _twrapped[wrapped_fn] = true
      end
      return old(self, namespace, filter_key, wrapped_fn)
   end

   -- Fast seam: classify each new uncovered closure exactly once.
   local fcf = ai.fast_call_filter_fn
   assert(type(fcf) == 'function', 'fast_call_filter_fn saknas')
   local df = debug.getinfo(fcf, 'S')
   local fsrc = tostring(df.source or ''):gsub('\\', '/'):lower()
   if fsrc:sub(1, 1) == '@' then fsrc = fsrc:sub(2) end
   local fcf_ok = fsrc:sub(-#'stonehearth/services/server/ai/ai_service.lua') == 'stonehearth/services/server/ai/ai_service.lua'
   for _, own in ipairs({ 'aoc/patches/v417_fix.lua', 'aoc/patches/v061_census.lua',
                          'aoc/patches/v165_profile.lua', 'aoc/patches/v165_fix.lua',
                          'aoc/patches/v417_fastcensus.lua' }) do
      if fsrc:sub(-#own) == own then fcf_ok = true end
   end
   assert(fcf_ok, 'fast_call_filter_fn okand agare: ' .. fsrc)
   ai.fast_call_filter_fn = function(self, filter_fn, entity)
      _t.fast_calls = _t.fast_calls + 1
      if filter_fn ~= nil and not _twrapped[filter_fn] then
         _t.uncovered_calls = _t.uncovered_calls + 1
         local cls = _uncls_fn[filter_fn]
         if cls == nil then
            -- First sighting: classify ONCE. This seam is entered from
            -- NATIVE ai code, so any throw here dies in the native
            -- frame without an error block (M8 class) -- getinfo must
            -- be type-guarded and pcall-protected.
            if type(filter_fn) == 'function' then
               local okG, du = pcall(debug.getinfo, filter_fn, 'S')
               if okG and du then
                  cls = tostring(du.short_src) .. ':' .. tostring(du.linedefined)
               else
                  cls = 'getinfo-failed'
               end
            else
               cls = 'non-function:' .. type(filter_fn)
            end
            _uncls_fn[filter_fn] = cls
            _t.uncovered_distinct = _t.uncovered_distinct + 1
         end
         _uncls_count[cls] = (_uncls_count[cls] or 0) + 1
      end
      return fcf(self, filter_fn, entity)
   end
end

-- Separate shell calibration per G-633: the always-on counter shell
-- and the 1/N sample shell measured independently against a bare loop.
local function _tool_overhead_row()
   if not _clock then
      log:always('V323TOOLOVH clock=saknas')
      return
   end
   local N = 200000
   local noop = function(x) return x end
   local ent = { calls = 0, r_true = 0, sampled = 0, sample_wall_us = 0 }
   local cshell = function(...)
      ent.calls = ent.calls + 1
      local a = noop(...)
      if a == true then ent.r_true = ent.r_true + 1 end
      return a
   end
   local sshell = function(...)
      ent.calls = ent.calls + 1
      local a
      if ent.calls % SAMPLE_N == 0 then
         local t0 = _clock()
         a = noop(...)
         ent.sample_wall_us = ent.sample_wall_us + (_clock() - t0)
         ent.sampled = ent.sampled + 1
      else
         a = noop(...)
      end
      if a == true then ent.r_true = ent.r_true + 1 end
      return a
   end
   local t0 = _clock()
   for i = 1, N do noop(i) end
   local bare_us = _clock() - t0
   t0 = _clock()
   for i = 1, N do cshell(i) end
   local counter_us = _clock() - t0
   ent.calls = 0
   t0 = _clock()
   for i = 1, N do sshell(i) end
   local sample_us = _clock() - t0
   -- G-637 p5: the sample shell contains the counter shell, so the
   -- incremental sampling cost is reported explicitly as their diff.
   local counter_ns = (counter_us - bare_us) / N * 1000
   local sample_ns = (sample_us - bare_us) / N * 1000
   log:always('V323TOOLOVH counter_ns_per_call=%.1f sample_ns_per_call=%.1f incremental_sample_ns_per_call=%.1f sample_n=%d est_counter_overhead_us=%.0f est_sample_overhead_us=%.0f calls=%d',
      counter_ns, sample_ns, sample_ns - counter_ns,
      SAMPLE_N, counter_ns * _t.calls / 1000,
      sample_ns * _t.calls / 1000, _t.calls)
end

local function _tool_row(tag)
   log:always('V323TOOL %s registrations=%d wrapped=%d calls=%d r_true=%d r_false=%d r_other=%d sampled=%d sample_n=%d distinct=%d fast_calls=%d uncovered_calls=%d uncovered_distinct=%d',
      tag, _t.registrations, _t.wrapped, _t.calls, _t.r_true, _t.r_false,
      _t.r_other, _t.sampled, SAMPLE_N, _ntstats, _t.fast_calls,
      _t.uncovered_calls, _t.uncovered_distinct)
end

local function _tool_final()
   _tool_row('FINAL')
   pcall(_tool_overhead_row)
   local rows = {}
   for k, e in pairs(_tstats) do
      rows[#rows + 1] = { k = k, calls = e.calls, r_true = e.r_true,
                          sampled = e.sampled, wall = e.sample_wall_us }
   end
   table.sort(rows, function(a, b) return a.wall > b.wall end)
   for i = 1, math.min(15, #rows) do
      local r = rows[i]
      -- est_wall extrapolates the 1/N probe; always labeled est.
      log:always('V323TOOLTOP %d sample_wall_us=%d est_wall_us=%d sampled=%d calls=%d r_true=%d %s',
         i, math.floor(r.wall + 0.5), math.floor(r.wall * SAMPLE_N + 0.5),
         r.sampled, r.calls, r.r_true, r.k)
   end
   local urows = {}
   for k, n in pairs(_uncls_count) do
      urows[#urows + 1] = { k = k, n = n }
   end
   table.sort(urows, function(a, b) return a.n > b.n end)
   for i = 1, math.min(10, #urows) do
      log:always('V323UNCOV %d sightings=%d %s', i, urows[i].n, urows[i].k)
   end
end

function V323.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v323_tool', false) == true then
      local okt, errt = pcall(_install_tool)
      log:always('PATCH v323_tool %s%s',
         okt and ('INSTALLED (classify-once + counter-only + 1/' .. SAMPLE_N .. '-sampling, diagnostikläge)') or 'SKIPPED',
         okt and '' or (' err=' .. tostring(errt)))
      if okt then
         _tool_row('SUMMARY')
         if radiant.util.get_config('benchmark', false) == true then
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
               pcall(_tool_final)
            end)
         end
      end
   end
   if radiant.util.get_config('v323_prof', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v323_prof %s%s',
      ok and 'INSTALLED (per-filter wall-attribution, diagnostikläge)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v323 prof', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V323PROF %s registrations=%d wrapped=%d calls=%d distinct=%d fast_calls=%d uncovered_filter_seen=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.registrations, _c.wrapped, _c.calls, _nstats,
            _c.fast_calls, _c.uncovered_filter_seen)
         if finished then
            pcall(_overhead_row)
            local rows = {}
            for k, e in pairs(_stats) do
               rows[#rows + 1] = { k = k, calls = e.calls, wall = e.wall_us }
            end
            table.sort(rows, function(a, b) return a.wall > b.wall end)
            for i = 1, math.min(15, #rows) do
               local r = rows[i]
               log:always('V323TOP %d wall_us=%d calls=%d %s',
                  i, math.floor(r.wall + 0.5), r.calls, r.k)
            end
         end
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V323
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 41c16d5b
