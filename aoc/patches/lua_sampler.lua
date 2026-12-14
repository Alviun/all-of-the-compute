--[[
   Sampling census for the WHOLE opaque lua bucket: a count-based
   debug.sethook fires every K VM instructions and buckets the
   interrupted function by short_src:linedefined. Instruction share
   approximates pure-Lua execution share -- time spent inside C calls
   does not advance the instruction counter and is therefore invisible
   here (that share is what the v590 wall-clock wrappers and the engine
   buckets carry). Diagnostic only: the hook costs real time, so this
   flag is forbidden in judgment pairs, exactly like lua_subprofiler.

   Coroutine coverage: Lua 5.1 hooks are per-thread and are NOT
   inherited. coroutine.create is wrapped (gated) so every new Lua-side
   coroutine gets the same hook; threads created directly by C bypass
   this and are counted only while the main thread runs them
   synchronously. hooked_cos in the summary shows the wrap's reach.

   Gate: lua_sampler (default off). Interval: lua_sampler_interval
   (VM instructions per sample, default 10000).

   The release-949 mod sandbox has no debug.sethook, so in the game this
   always installs as SKIPPED (2026-10-09, Ottoman); it runs only in the
   offline VM. For in-game attribution use res_probe's timed entry points
   (res_probe=true, res_probe_ms=N: RESPROBE CALL/TICK rows).
]]

local LuaSampler = {}

local _installed = false
local _c = {
   samples = 0, hooked_cos = 0, nil_frames = 0, err = 0,
}
LuaSampler.counters = _c

local _buckets = {}
local _bucket_n = 0
local BUCKET_CAP = 4096

-- Kept module-local so the hook body touches only upvalues.
local _dgetinfo = nil

local function _hook()
   local info = _dgetinfo(2, 'S')
   _c.samples = _c.samples + 1
   local key
   if info == nil then
      _c.nil_frames = _c.nil_frames + 1
      key = '~noframe'
   else
      key = info.short_src .. ':' .. tostring(info.linedefined)
   end
   local n = _buckets[key]
   if n == nil then
      if _bucket_n >= BUCKET_CAP then
         key = '~overflow'
         n = _buckets[key] or 0
      else
         _bucket_n = _bucket_n + 1
         n = 0
      end
   end
   _buckets[key] = n + 1
end

-- FINDINGS section 54 control: with the hook armed, a known busy Lua
-- loop MUST dominate fresh samples; an instrument that cannot see a
-- known-hot function is decoration. Counters and buckets are zeroed
-- afterwards so the census starts clean.
local function _run_control(log, dsethook, interval)
   local function control_burn()
      local acc = 0
      for i = 1, 2000000 do
         acc = acc + i
      end
      return acc
   end
   local info = _dgetinfo(control_burn, 'S')
   local mykey = info.short_src .. ':' .. tostring(info.linedefined)
   local s0 = _c.samples
   dsethook(_hook, '', interval)
   control_burn()
   dsethook()
   local got = (_buckets[mykey] or 0)
   local ok = _c.samples > s0 and got > 0
   log:always('LUASAMPLER CONTROL %s new_samples=%d burn_bucket=%d',
      ok and 'PASS' or 'FAIL', _c.samples - s0, got)
   _buckets = {}
   _bucket_n = 0
   for k in pairs(_c) do
      _c[k] = 0
   end
   return ok
end

local function _top_line(limit)
   local arr = {}
   for k, n in pairs(_buckets) do
      arr[#arr + 1] = { k = k, n = n }
   end
   table.sort(arr, function(a, b) return a.n > b.n end)
   local parts = {}
   local total = _c.samples
   for i = 1, math.min(limit, #arr) do
      local e = arr[i]
      local pct = total > 0 and math.floor(e.n * 1000 / total + 0.5) / 10 or 0
      parts[#parts + 1] = string.format('%s=%d(%.1f%%)', e.k, e.n, pct)
   end
   return table.concat(parts, ' ')
end

local function _start_telemetry(log, dsethook)
   -- 5 s tick, SUMMARY every 12th, FINAL within 5 s of benchmark_done.
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('lua sampler', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      local tag = finished and 'FINAL' or 'SUMMARY'
      log:always('LUASAMPLER %s total=%d hooked_cos=%d buckets=%d noframe=%d err=%d',
         tag, _c.samples, _c.hooked_cos, _bucket_n, _c.nil_frames, _c.err)
      log:always('LUASAMPLER TOP %s [%s]', tag, _top_line(15))
      if finished then
         done = true
         -- Disarm the main-thread hook; coroutine hooks die with their
         -- threads.
         pcall(function() dsethook() end)
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function LuaSampler.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('luasampler'))

   if radiant.util.get_config('lua_sampler', false) ~= true then
      log:always('PATCH lua_sampler SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(function()
      local dbg = rawget(_G, 'debug')
      assert(type(dbg) == 'table', 'debug table missing in sandbox')
      assert(type(dbg.sethook) == 'function', 'debug.sethook missing in sandbox')
      assert(type(dbg.getinfo) == 'function', 'debug.getinfo missing in sandbox')
      _dgetinfo = dbg.getinfo
      local interval = tonumber(radiant.util.get_config('lua_sampler_interval', 10000)) or 10000
      assert(interval >= 1000, 'interval below 1000 would distort the run')

      assert(_run_control(log, dbg.sethook, interval), 'control failed')

      -- Cover Lua-created coroutines: hooks are per-thread in 5.1.
      local co = rawget(_G, 'coroutine')
      if type(co) == 'table' and type(co.create) == 'function' then
         local old_create = co.create
         co.create = function(f)
            local thread = old_create(f)
            -- V301-EXEMPT: a thread that cannot be hooked still runs stock.
            local okh = pcall(function() dbg.sethook(thread, _hook, '', interval) end)
            if okh then
               _c.hooked_cos = _c.hooked_cos + 1
            else
               _c.err = _c.err + 1
            end
            return thread
         end
      end

      dbg.sethook(_hook, '', interval)
      _start_telemetry(log, dbg.sethook)
   end)
   log:always('PATCH lua_sampler %s%s',
      ok and 'INSTALLED (count-hook lua attribution census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('luasmp', _c)
      end)
   end
end

return LuaSampler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c58483c8
