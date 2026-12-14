--[[
   V279CENSUS -- debug-serialization census for V-279: the mining loot
   path evaluates table_tostring(loot) as a log ARGUMENT in two
   first-party sites (ace_mining_zone_component.lua:325-339 and
   ace_dig_adjacent_action.lua:55-68) even when the debug level is off;
   Lua evaluates arguments regardless. The Verified next step is an
   automatic mining cell measuring calls, loot size and
   serialization-us BEFORE any gate is built.

   Gates:
     v279_census - wrap radiant.util.table_tostring (util.lua:288):
       calls, wall_us, bytes, and per-family attribution via the
       caller's source (mining_zone / dig_adjacent / other).
     v279_mine   - carrier: create a small disposable mining zone at
       T+80s so workers actually mine in the micro world.
]]

local V279 = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v279'))

local _installed = false
local _c = {
   calls = 0, wall_us = 0, bytes = 0,
   mine_calls = 0, dig_calls = 0, other_calls = 0, err = 0,
}
V279.counters = _c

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

local function _install_census()
   assert(type(radiant.util.table_tostring) == 'function', 'table_tostring saknas')
   local d = debug.getinfo(radiant.util.table_tostring, 'S')
   assert(d.short_src:find('util', 1, true) and d.linedefined == 288,
      'table_tostring okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   assert(rawget(radiant.util, '_sperf_v279') == nil, 'already censused')
   radiant.util._sperf_v279 = true

   local old = radiant.util.table_tostring
   radiant.util.table_tostring = function(...)
      _c.calls = _c.calls + 1
      -- Run-1 lesson: getinfo(3) from inside a pcall closure resolved
      -- to the wrapper itself -- every call landed in `other`. Level 2
      -- straight from the wrapper is the caller.
      local ci = debug.getinfo(2, 'S')
      local src = ci and ci.short_src or ''
      if src:find('mining_zone', 1, true) then
         _c.mine_calls = _c.mine_calls + 1
      elseif src:find('dig_adjacent', 1, true) then
         _c.dig_calls = _c.dig_calls + 1
      else
         _c.other_calls = _c.other_calls + 1
      end
      local t0 = _clock and _clock() or 0
      local r = old(...)
      if _clock then
         _c.wall_us = _c.wall_us + (_clock() - t0)
      end
      if type(r) == 'string' then
         _c.bytes = _c.bytes + #r
      end
      return r
   end
end

local function _make_zone()
   local ok, err = pcall(function()
      local g = radiant.terrain.get_point_on_terrain(Point3(44, 0, 44))
      -- A 6x6, 4-deep dig region just below the surface.
      local region = Region3()
      region:add_cube(Cube3(
         Point3(g.x - 3, g.y - 4, g.z - 3),
         Point3(g.x + 3, g.y, g.z + 3)))
      local zone = stonehearth.mining:dig_down('player_1', region,
         stonehearth.constants.mining.purpose.MINING, {})
      log:always('V279MINE zone=%s region_area=%d',
         tostring(zone and zone:get_id() or nil), region:get_area())
   end)
   if not ok then
      log:always('V279MINE FAIL err=%s', tostring(err))
   end
end

function V279.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_census = radiant.util.get_config('v279_census', false) == true
   local want_mine = radiant.util.get_config('v279_mine', false) == true
   if not want_census and not want_mine then
      return
   end
   if want_census then
      local ok, err = pcall(_install_census)
      log:always('PATCH v279_census %s%s',
         ok and 'INSTALLED (table_tostring calls/wall/bytes per familj)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_mine then
      radiant.set_realtime_timer('sperf v279 zone', 80000, _make_zone)
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v279 census', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V279CENSUS %s calls=%d mine=%d dig=%d other=%d wall_us=%d bytes=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.calls, _c.mine_calls, _c.dig_calls, _c.other_calls,
            math.floor(_c.wall_us + 0.5), _c.bytes, _c.err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V279
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f98d6ca9
