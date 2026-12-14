--[[
   V-1589 (gate v1589_fix, default on; kill switch mods.aoc.v1589_fix=false; server, ACE; lib.mp_gate first: a session
   latched as multiplayer runs ACE's). An ACE herbalist planter whose range sensor no tending aura reads no longer has
   it tested.

   ACE's planters carry a range sensor of radius 6 (mixins/herbalist_planter/herbalist_planter.json:35) that only the
   tending aura reads: tended_planter_buff.json (sensor_name 'range', pulse 30m, a 12 h buff) is the planter's
   quality_buffs entry, added when a herbalist tends it (herbalist_planter_component.lua:691). Between tendings the
   engine still queues the sensor whenever anything moves within its tiles and tests it for nothing; in the saves
   Codex read (G-1442) most planters carry no tending buff (40 of 40, 13 of 15, 9 of 11).

   The mechanism is lib/aura_sensor_park.lua: the sensor is parked while nothing on the planter reads it, woken by the
   planter's own buff event before the aura's first pulse, put back inside every save. A planter whose quality_buffs
   name an aura that pulses at once on the range sensor is never parked. One bounded `V1589 DELIVERED #1` outside a cell.
]]

local Park = require 'lib.aura_sensor_park'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1589'))
local _installed = false
V.COMPONENT = 'stonehearth_ace:herbalist_planter'
V.SENSOR = 'range'

local function covers(e)
   return e:get_component(V.COMPONENT) ~= nil
end

-- an aura of the planter's own data that would pulse at once on the parked sensor
local function immediate(e, sensor)
   local data = radiant.entities.get_component_data(e, V.COMPONENT)
   local list = type(data) == 'table' and data.quality_buffs or nil
   if list == nil then return false end
   if type(list) ~= 'table' then return true end
   for _, uri in pairs(list) do
      if Park.pulses_at_once(uri, sensor) then return true end
   end
   return false
end

V.K = Park.kind({
   name = 'v1589', sensor = V.SENSOR, covers = covers, immediate = immediate,
   receipt = function(n, readers)
      return string.format('V1589 DELIVERED #1 %d herbalist planters whose range sensor no tending aura reads no longer have it tested; %d with a reader keep theirs', n, readers)
   end,
})
V.counters = V.K.counters

function V.state() return V.K.state() end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1589_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1589_fix', true) == false then
      log:always('PATCH v1589_fix SKIPPED (kill switch mods.aoc.v1589_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.csg.Cube3i) ~= 'nil' and type(_radiant.csg.Point3i) ~= 'nil', 'Cube3i or Point3i missing')
      assert(type(radiant.mods.require('stonehearth_ace.components.herbalist_planter.herbalist_planter_component')) == 'table', 'ACE herbalist planter missing')
   end)
   if not ok then
      log:always('PATCH v1589_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.K.set(true)
   Park.hook()
   pcall(function() require('lib.perf_counters').register('v1589', V.K.counters) end)
   log:always('PATCH v1589_fix INSTALLED (an ACE herbalist planter whose range sensor no tending aura reads no longer has it tested; its buff event wakes it before the first pulse; every own sensor is put back inside a save; a session latched as multiplayer runs ACE\'s)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b4be3921
