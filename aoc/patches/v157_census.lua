--[[
   Measure the hydrology processor phase before attributing any of the
   observed 83 to 90 ms/minute tick cost to it.
   Wraps ACE _process_water_processors (ace_hydrology_service.lua:171-202,
   read 2026-08-16) and reports per-run: calls, ms (1 us host clock),
   elevation span (max-min+1) versus OCCUPIED buckets (counted via pairs
   over the existing bucket table in O(occupied), with no integer scan of our
   own), and processor count. Close the performance track
   if the phase is under 10 ms/min or span/occupied is near one.
   Config gate v157_census, default off. Do not use it in benchmark verdict runs.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v157'))

local V157 = {}

local _installed = false
local _c = {
   calls = 0, ms_x100 = 0, max_ms_x100 = 0,
   span_sum = 0, span_max = 0,
   occupied_sum = 0, occupied_max = 0,
   procs_sum = 0, procs_max = 0,
   no_clock = 0,
}

-- Read-only export for the fixture cell (patches/v157_cell.lua).
V157.counters = _c

local function _census()
   local HS = require 'stonehearth.services.server.hydrology.hydrology_service'
   assert(type(HS) == 'table', 'HydrologyService missing')
   assert(type(HS._process_water_processors) == 'function',
      '_process_water_processors missing')
   assert(rawget(HS, '_sperf_v157') == nil, 'already installed')
   local di = debug.getinfo(HS._process_water_processors, 'S')
   assert(di.short_src:find('ace_hydrology_service', 1, true)
      and di.linedefined == 171,
      'ACE body moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   HS._sperf_v157 = true

   -- 1 us host clock (frame-cached radiant.get_realtime is useless here).
   local host = rawget(_G, '_host')
   local now_us = host and host.get_realtime_us and function()
      return host:get_realtime_us()
   end or nil
   if not now_us then
      _c.no_clock = 1
   end

   local old = HS._process_water_processors
   HS._process_water_processors = function(self, ...)
      local span = 0
      local occupied = 0
      local procs = 0
      if self._min_elevation and self._max_elevation then
         span = self._max_elevation - self._min_elevation + 1
      end
      local buckets = self._water_processor_buckets
      if buckets then
         for _, bucket in pairs(buckets) do
            occupied = occupied + 1
            for _ in pairs(bucket) do
               procs = procs + 1
            end
         end
      end

      local t0 = now_us and now_us() or nil
      local rets = { old(self, ...) }
      if t0 then
         local dt = now_us() - t0
         local ms100 = math.floor(dt / 10)   -- us -> hundredths of ms
         _c.ms_x100 = _c.ms_x100 + ms100
         if ms100 > _c.max_ms_x100 then
            _c.max_ms_x100 = ms100
         end
      end

      _c.calls = _c.calls + 1
      _c.span_sum = _c.span_sum + span
      if span > _c.span_max then _c.span_max = span end
      _c.occupied_sum = _c.occupied_sum + occupied
      if occupied > _c.occupied_max then _c.occupied_max = occupied end
      _c.procs_sum = _c.procs_sum + procs
      if procs > _c.procs_max then _c.procs_max = procs end

      return unpack(rets)
   end
end

function V157.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v157_census', false)
   if enabled ~= true then
      log:always('PATCH v157_census SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_census)
   log:always('PATCH v157_census %s%s',
      ok and 'INSTALLED (processor-phase ms/span/occupied)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v157 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V157CENSUS %s calls=%d ms=%.2f max_ms=%.2f span_sum=%d span_max=%d occ_sum=%d occ_max=%d procs_sum=%d procs_max=%d no_clock=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.calls, _c.ms_x100 / 100, _c.max_ms_x100 / 100,
            _c.span_sum, _c.span_max, _c.occupied_sum, _c.occupied_max,
            _c.procs_sum, _c.procs_max, _c.no_clock)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V157
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9973044c
