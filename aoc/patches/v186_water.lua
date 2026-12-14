
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v186'))

local V186 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = { calls = 0, skipped = 0, modified = 0, compare_fault = 0, err = 0 }
V186.counters = _c

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v186_water'), 'ACE version mismatch: ' .. tostring(info and info.version))
   local WC = radiant.mods.require('stonehearth.components.water.water_component')
   assert(type(WC) == 'table', 'WaterComponent saknas')
   assert(rawget(WC, '_sperf_v186') == nil, 'already patched')
   local d = debug.getinfo(WC._update_destination, 'S')
   assert(d.short_src:find('ace_water_component', 1, true) and d.linedefined == 615,
      '_update_destination moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined))
   WC._sperf_v186 = true

   WC._update_destination = function(self)
      _c.calls = _c.calls + 1
      local destination = self._sv._top_layer:get():extruded('y', 0, 1)
      local destination_component = self._entity:add_component('destination')
      destination_component:set_auto_update_adjacent(true)
      local equal = false
      local okCmp = pcall(function()
         local cur = destination_component:get_region()
         equal = (cur ~= nil) and cur:get():equals(destination) or false
      end)
      if okCmp and equal == true then
         _c.skipped = _c.skipped + 1
         return
      end
      if not okCmp then
         _c.compare_fault = _c.compare_fault + 1
         RF.once('v186.compare', 'jamforelsefel (fallback stockmodify)')
      end
      destination_component:get_region():modify(function(cursor)
            cursor:copy_region(destination)
         end)
      _c.modified = _c.modified + 1
   end
end

function V186.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v186_fix', true) ~= true then
      log:always('PATCH v186_fix SKIPPED (kill switch mods.aoc.v186_fix=false)')
      return
   end
   if radiant.util.get_config('v540_census', false) == true or radiant.util.get_config('k030_census', false) == true then
      log:always('PATCH v186_fix SKIPPED (aktiv census -- omsesidigt exklusiva)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v186_fix %s%s',
      ok and 'INSTALLED (exact no-change destination gate)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   if not ok then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v186 summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V186 %s calls=%d skipped=%d modified=%d cmpfault=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.calls, _c.skipped, _c.modified, _c.compare_fault, _c.err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V186
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ef7d8237
