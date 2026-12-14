-- Publishes mod counters through the engine's performance-counter stream.
-- Registered tables and functions are sampled again on every publication.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('perfcounters'))

local PerfCounters = {}

local _sources = {}          -- { { label = 'inventory', tbl = <live table> } }
local _started = false
local _interval = nil
local _published = 0

-- Do not tail-call this API: it derives the counter category from stack level 3.
local function _set(name, value, kind)
   local set = radiant.set_performance_counter
   if type(set) ~= 'function' then
      return false
   end
   set(name, value, kind)
   return true
end

-- The engine adds the lua:aoc prefix.
function PerfCounters.publish(name, value, kind)
   if type(value) ~= 'number' then
      return false
   end
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, published = pcall(_set, name, value, kind)
   if ok and published then
      _published = _published + 1
      return true
   end
   return false
end

-- Only flat numeric fields are suitable for the engine stream.
function PerfCounters.register(label, tbl)
   if type(label) ~= 'string' or type(tbl) ~= 'table' then
      return false
   end
   for i = 1, #_sources do
      if _sources[i].label == label then
         return false   -- Duplicate registration is an error, not an update.
      end
   end
   _sources[#_sources + 1] = { label = label, tbl = tbl }
   return true
end

-- Function sources support values assembled at read time.
function PerfCounters.register_fn(label, fn)
   if type(label) ~= 'string' or type(fn) ~= 'function' then
      return false
   end
   for i = 1, #_sources do
      if _sources[i].label == label then
         return false
      end
   end
   _sources[#_sources + 1] = { label = label, fn = fn }
   return true
end

local function _publish_all()
   for i = 1, #_sources do
      local src = _sources[i]
      local tbl = src.tbl
      if tbl == nil and src.fn ~= nil then
         -- Isolate broken sources from the rest of the publication batch.
         local ok, produced = pcall(src.fn)
         tbl = (ok and type(produced) == 'table') and produced or nil
      end
      if type(tbl) == 'table' then
         for key, value in pairs(tbl) do
            if type(value) == 'number' then
               PerfCounters.publish(src.label .. '_' .. key, value)
            end
         end
      end
   end
end

function PerfCounters.start()
   if _started then
      return
   end
   _started = true

   -- Match the probe sampling cadence.
   _interval = radiant.set_realtime_interval('sperf perf_counters', 5000, function()
      local ok, err = pcall(_publish_all)
      if not ok then
         log:always('PERFCOUNTERS publish failed err=%s', tostring(err))
      end
   end)

   -- Seed counters before the first probe sample.
   pcall(_publish_all)

   log:always('PERFCOUNTERS publisher started (%d sources)', #_sources)
end

-- Save loading replaces the pre-load time tracker, so the live probe also
-- republishes counters. Rewriting the same values is harmless.
function PerfCounters.publish_from_probe()
   local ok, err = pcall(_publish_all)
   if not ok then
      log:always('PERFCOUNTERS publish_from_probe failed err=%s', tostring(err))
   end
end

function PerfCounters.stats()
   return { sources = #_sources, published = _published }
end

return PerfCounters
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b6785b2d
