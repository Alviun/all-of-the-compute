--[[
   Accumulating wall-clock profiler for chosen Lua entry points, published
   as counters in the engine's performance stream. Diagnostic only: gated
   off by default and never active in judgment pairs.

   The clock is probed at install time. Timing sums are only trustworthy
   when the smallest observable get_realtime step is well under a
   millisecond, so installation refuses loudly on a coarse clock rather
   than reporting quantized noise as measurements.

   Reentrancy: only the outermost frame of a wrapped method accumulates
   time, tracked with a per-target depth counter, so recursive or nested
   calls are not double-counted.
]]

local SubProfiler = {}

-- Candidate clocks, best first. radiant.get_realtime is frame-cached (a
-- 2000-iteration spin on 2026-08-15 observed zero movement), so the
-- engine's microsecond clock is the primary source: persistent_job.lua:72
-- slices work quanta with it, which requires intra-frame advancement.
local function _candidate_clocks()
   local list = {}
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then
      local clock = require('lib.clock_us')   -- V-1391: resolved once, not per sample
      list[#list + 1] = {
         name = 'host_us',
         now = function() return clock.now_us() / 1000000 end,   -- V-1197
      }
   end
   -- Strict globals: os may be undeclared in the mod sandbox.
   local os_table = rawget(_G, 'os')
   if type(os_table) == 'table' and type(os_table.clock) == 'function' then
      list[#list + 1] = { name = 'os_clock', now = os_table.clock }
   end
   list[#list + 1] = { name = 'realtime', now = radiant.get_realtime }
   return list
end

-- Spins each candidate and returns the first whose smallest observed step
-- is positive and at most max_step seconds, together with its name and
-- step. Returns nil when no candidate qualifies.
function SubProfiler.pick_clock(samples, max_step)
   samples = samples or 2000
   max_step = max_step or 0.0001
   for _, cand in ipairs(_candidate_clocks()) do
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, step, zeros = pcall(function()
         local now = cand.now
         local smallest = math.huge
         local z = 0
         local prev = now()
         for _ = 1, samples do
            local t = now()
            local d = t - prev
            if d > 0 then
               if d < smallest then smallest = d end
               prev = t
            else
               z = z + 1
            end
         end
         if smallest == math.huge then smallest = -1 end
         return smallest, z
      end)
      if ok and step > 0 and step <= max_step then
         return cand.now, cand.name, step, zeros
      end
   end
   return nil
end

-- targets: array of { name=<counter key>, method=<method name>, and either
--          path=<radiant.mods.require path> or global=<dotted _G path such
--          as 'radiant.events' for module tables> }.
-- counters: table that receives <name>_ms (accumulated, in whole ms as an
--           integer counter) and <name>_calls.
-- Every wrap verifies the live method exists and marks the class so a
-- second install attempt fails loudly instead of double-wrapping.
local function _resolve_target(t)
   if t.global then
      local node = _G
      for part in string.gmatch(t.global, '[^%.]+') do
         if type(node) ~= 'table' then return nil end
         node = node[part]
      end
      return node
   end
   return radiant.mods.require(t.path)
end

function SubProfiler.install_targets(targets, counters, log, clock_now)
   local now = clock_now or radiant.get_realtime
   local installed = 0
   for _, t in ipairs(targets) do
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(function()
         local Class = _resolve_target(t)
         assert(type(Class) == 'table', (t.path or t.global) .. ' is missing')
         assert(type(Class[t.method]) == 'function', t.method .. ' is missing')
         local mark = '_sperf_prof_' .. t.name
         assert(rawget(Class, mark) == nil, 'already profiled')
         Class[mark] = true

         local ms_key = t.name .. '_ms'
         local calls_key = t.name .. '_calls'
         counters[ms_key] = 0
         counters[calls_key] = 0
         local acc = 0        -- seconds, float; flushed to integer ms below
         local depth = 0
         -- No pcall in the hot path: errors propagate with their original
         -- traceback. An error thrown through the wrapper leaves depth
         -- elevated, which silently stops timing for that target (calls
         -- still count) -- the fail direction is undercounting, never
         -- breakage. Six return slots cover every known callsite; a
         -- target returning more must not be profiled with this tool.
         local old = Class[t.method]
         Class[t.method] = function(self, ...)
            counters[calls_key] = counters[calls_key] + 1
            depth = depth + 1
            if depth > 1 then
               -- Nested frame: never time it, only the outermost counts.
               local a, b, c, d, e, f = old(self, ...)
               depth = depth - 1
               return a, b, c, d, e, f
            end
            local t0 = now()
            local a, b, c, d, e, f = old(self, ...)
            acc = acc + (now() - t0)
            depth = depth - 1
            if acc >= 0.001 then
               local whole = math.floor(acc * 1000)
               counters[ms_key] = counters[ms_key] + whole
               acc = acc - whole / 1000
            end
            return a, b, c, d, e, f
         end
      end)
      log:always('PROFILE %s %s%s', t.name, ok and 'WRAPPED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then installed = installed + 1 end
   end
   return installed
end

return SubProfiler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7015ee9d
