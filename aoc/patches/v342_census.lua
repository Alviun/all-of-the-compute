--[[
   V-342 census (gate v342_census, default OFF; client). Build2's
   StructureRenderer rebuilds BOTH the color node and the shadow node
   on every structure update: on_changed (structure_renderer.lua:
   99-102) unconditionally destroys and recreates the voxel nodes
   (:57-74, :76-93) for every region_collision_shape callback (:45-54).
   Contracted first verdict: call volume, region size and wall time.
   Read-only wrap; the micro bench's house builds are the live carrier.
   Wall time comes from lib.host_clock (certified microseconds; -1 when
   unavailable, never a silent 0); the row also carries the slowest call
   and the busiest second (summed wall of the calls inside one host
   second), so a construction burst shows beside the session total.
]]

local V342 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v342'))
local _installed = false
local _c = { calls = 0, dest_area = 0, dest_cubes = 0, wall_us = 0, err = 0, max_call_us = 0, max_sec_us = 0, max_sec_calls = 0 }
V342.counters = _c

local HC = require 'lib.host_clock'
local _sec, _sec_us, _sec_calls = nil, 0, 0

-- Books one timed call into the per-second window (host seconds).
local function _book(t0, us)
   if us > _c.max_call_us then _c.max_call_us = us end
   local s = math.floor(t0 / 1000000)
   if s ~= _sec then _sec, _sec_us, _sec_calls = s, 0, 0 end
   _sec_us = _sec_us + us
   _sec_calls = _sec_calls + 1
   if _sec_us > _c.max_sec_us then _c.max_sec_us = _sec_us; _c.max_sec_calls = _sec_calls end
end
V342._book = _book

local function _install()
   local SR = radiant.mods.require('stonehearth.renderers.structure.structure_renderer')
   assert(type(SR) == 'table', 'StructureRenderer saknas')
   assert(rawget(SR, '_sperf_v342') == nil, 'already censused')
   local old = SR.on_changed
   assert(type(old) == 'function', 'on_changed saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('structure_renderer', 1, true)
      and d.linedefined == 99 and d.lastlinedefined == 102,
      'on_changed driftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   SR._sperf_v342 = true
   HC.certify()

   SR.on_changed = function(self, ...)
      local t0 = HC.now_us()
      local r = old(self, ...)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         local us = HC.elapsed_us(t0)
         if us then
            _c.wall_us = _c.wall_us + us
            _book(t0, us)
         end
         local dst = self._entity:get('destination')
         if dst then
            local reg = dst:get_region():get()
            _c.dest_area = _c.dest_area + reg:get_area()
            _c.dest_cubes = _c.dest_cubes + reg:get_num_rects()
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return r
   end

   radiant.set_realtime_interval('sperf v342 census', 60000, function()
      local timed = HC.available()
      log:always('V342CENSUS SUMMARY calls=%d dest_area=%d dest_cubes=%d wall_us=%d max_call_us=%d max_sec_us=%d max_sec_calls=%d clock=%s res_us=%d err=%d (dubbel nodrebuild per call)',
         _c.calls, _c.dest_area, _c.dest_cubes,
         timed and math.floor(_c.wall_us + 0.5) or -1, timed and _c.max_call_us or -1, timed and _c.max_sec_us or -1,
         _c.max_sec_calls, timed and 'ok' or HC.reason(), HC.resolution_us(), _c.err)
   end)
   pcall(function()
      require('lib.perf_counters').register('v342', _c)
   end)
end

function V342.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v342_census', false) ~= true then
      log:always('PATCH v342_census SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v342_census %s%s',
      ok and 'INSTALLED (dubbel-nodrebuild-census pa StructureRenderer)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V342
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2f5af914
