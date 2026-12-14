--[[
   V-157 fixture (route aoc:drive_v157 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, disposable worlds).

   ACE's processor loop (_process_water_processors, ace_hydrology_service.lua:171-202)
   walks every integer elevation from max to min on each hydrology tick even when
   only a few elevations hold a processor. The finding's own gate: a controlled
   fixture at known world-y must first give occupied > 0 (three processor-free
   worlds measured nothing). This cell registers two DUMMY processors through the
   real registration API (register_water_processor(entity_id, processor, elevation);
   water_sponge_component.lua:180-181 registers the same way) at y0 and y0+gap,
   lets the v157_census wrapper (gate v157_census) time the UNCHANGED loop for a
   window, and unregisters them. The dummies do no water work, so the measured wall
   is the loop's own cost at that span -- the sparse-elevation branch itself.
     arm {gap}   register the dummies, return the census snapshot
     read        census snapshot (calls, ms, span/occupied/procs maxima, live min/max)
     disarm      unregister, return the snapshot
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v157cell'))

local fx = { a = nil, b = nil, ids = { 900000157, 900000158 }, armed = false }

local function _dummy(name)
   local d = { name = name, ticks = 0 }
   function d:on_tick_water_processor() self.ticks = self.ticks + 1 end
   function d:reset_processed_this_tick() end
   return d
end

local function _snapshot()
   local V157 = require 'patches.v157_census'
   local c = V157.counters or {}
   local hs = stonehearth.hydrology
   local HS = radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service')
   return {
      ok = true, ok_n = 1,
      census_installed = (type(HS) == 'table' and rawget(HS, '_sperf_v157') ~= nil) and 1 or 0,
      calls = c.calls or 0, ms_x100 = c.ms_x100 or 0, max_ms_x100 = c.max_ms_x100 or 0,
      span_max = c.span_max or 0, occupied_max = c.occupied_max or 0, procs_max = c.procs_max or 0,
      no_clock = c.no_clock or 0,
      min_elev = (hs and hs._min_elevation) or -1, max_elev = (hs and hs._max_elevation) or -1,
      ticks_a = fx.a and fx.a.ticks or 0, ticks_b = fx.b and fx.b.ticks or 0,
      armed = fx.armed and 1 or 0,
   }
end

function CELL.arm(arg)
   assert(not fx.armed, 'already armed')
   local gap = tonumber(arg and arg.gap) or 120
   local hs = stonehearth.hydrology
   assert(hs and type(hs.register_water_processor) == 'function', 'ACE hydrology registration missing')
   local y0 = 0
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      local l = t and t:get_landing_location()
      if l then y0 = l.y end
   end)
   fx.a, fx.b = _dummy('a'), _dummy('b')
   hs:register_water_processor(fx.ids[1], fx.a, y0)
   hs:register_water_processor(fx.ids[2], fx.b, y0 + gap)
   fx.armed = true
   local s = _snapshot()
   s.y0, s.gap = y0, gap
   log:always('V157FIX armed y0=%d gap=%d min=%s max=%s', y0, gap, tostring(s.min_elev), tostring(s.max_elev))
   return s
end

function CELL.read()
   return _snapshot()
end

function CELL.disarm()
   local hs = stonehearth.hydrology
   if fx.armed and hs then
      pcall(function() hs:unregister_water_processor(fx.ids[1], fx.a) end)
      pcall(function() hs:unregister_water_processor(fx.ids[2], fx.b) end)
   end
   local s = _snapshot()
   fx.armed = false
   s.armed = 0
   log:always('V157FIX disarmed ticks_a=%d ticks_b=%d', s.ticks_a, s.ticks_b)
   return s
end

function CELL.drive(cmd, arg)
   assert(cmd == 'arm' or cmd == 'read' or cmd == 'disarm', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 822d01ab
