--[[
   V-1590 (gate v1590_fix, default on; kill switch mods.aoc.v1590_fix=false; server, ACE; lib.mp_gate first: a session
   latched as multiplayer runs ACE's). An ACE heating lamp that is not lit no longer has its warmth sensor tested.

   ACE's heating lamps (tower braziers, stone torches and braziers; sensor_list.sensors.warmth, radius 25) carry a
   warmth sensor that only the warmth aura reads: warmth_source_buff.json (sensor_name 'warmth', pulse 20m), which ACE's
   lamp adds when it is lit and removes when it is put out (monkey_patches/ace_lamp_component.lua:234-270). An unlit
   lamp's sensor is still queued whenever anything moves within its tiles and tested for nothing (Codex G-1444: nine
   unlit tower braziers in Rhekholm, seven unlit torches and braziers in Ottoman).

   The mechanism is lib/aura_sensor_park.lua: the sensor is parked while nothing on the lamp reads it, woken by the
   lamp's own buff event when it is lit again, before the aura's first pulse, and put back inside every save. Firepits
   (stonehearth:firepit) are not covered. A lamp whose own warmth buff would pulse at once on the sensor is never
   parked. No lamp code, data or rendering is touched. One bounded `V1590 DELIVERED #1` outside a cell.
]]

local Park = require 'lib.aura_sensor_park'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1590'))
local _installed = false
V.SENSOR = 'warmth'

local function covers(e)
   return e:get_component('stonehearth:lamp') ~= nil and e:get_component('stonehearth:firepit') == nil
end

-- the lamp's own buff, when it would pulse at once on the parked sensor
local function immediate(e, sensor)
   local lamp = e:get_component('stonehearth:lamp')
   local sv = lamp and lamp._sv
   if type(sv) ~= 'table' then return true end
   if sv.buff_source and sv.buff ~= nil then
      if type(sv.buff) ~= 'string' then return true end
      return Park.pulses_at_once(sv.buff, sensor)
   end
   return false
end

V.K = Park.kind({
   name = 'v1590', sensor = V.SENSOR, covers = covers, immediate = immediate,
   receipt = function(n, readers)
      return string.format('V1590 DELIVERED #1 %d unlit heating lamps no longer have their warmth sensor tested; %d with a reader keep theirs', n, readers)
   end,
})
V.counters = V.K.counters

function V.state() return V.K.state() end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1590_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1590_fix', true) == false then
      log:always('PATCH v1590_fix SKIPPED (kill switch mods.aoc.v1590_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.csg.Cube3i) ~= 'nil' and type(_radiant.csg.Point3i) ~= 'nil', 'Cube3i or Point3i missing')
      assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE missing')
   end)
   if not ok then
      log:always('PATCH v1590_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.K.set(true)
   Park.hook()
   pcall(function() require('lib.perf_counters').register('v1590', V.K.counters) end)
   log:always('PATCH v1590_fix INSTALLED (an unlit ACE heating lamp no longer has its warmth sensor tested; lighting it wakes the sensor before the first warmth pulse; every own sensor is put back inside a save; a session latched as multiplayer runs ACE\'s)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 12c904f4
