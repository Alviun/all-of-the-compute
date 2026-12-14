--[[
   V-114 fixture (route aoc:drive_v114 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, disposable worlds).

   The finding: ACE's per-tick _check_for_channel_merge scans every link and, for
   each merge candidate that reaches _can_equalize_water_levels, fetches both
   bodies' top-layer areas again (hydrology_service.lua:630-681), restarting the
   whole scan after every merge. Three processor-free worlds carried zero checks
   / equalize / merges. This cell replays Stonehearth's own first-party trigger
   (water_autotests.lua simple_merge1: a 5x5x5 lake at 4.5 water, an empty pit
   6 blocks east, then one block of the shared wall removed at the bottom on the
   next gameloop end) on real village terrain, listens for
   stonehearth:hydrology:water_bodies_merged, and reads the v580 census counters
   (each_link calls, merge checks, merges, equalize calls) around it.
     arm       build the lake + pit, schedule the wall breach, return the snapshot
     read      snapshot (counters, bodies, links, merged events)
     disarm    destroy the water bodies the fixture created; the dug terrain stays
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v114cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local fx = { armed = false, merged = 0, listener = nil, bodies_before = {}, x = 0, z = 0, y = 0 }

local function _counters()
   local m = require 'patches.v580_census'
   return m.counters or {}
end

local function _snap()
   local c = _counters()
   local hs = stonehearth.hydrology
   return {
      ok = true, ok_n = 1,
      each_link = c.v114_each_link_calls or 0, checks = c.v114_merge_checks or 0,
      merges = c.v114_merges or 0, equalize = c.v114_equalize_calls or 0,
      bodies = hs:num_water_bodies(), links = hs:num_links(), merged_events = fx.merged,
      armed = fx.armed and 1 or 0,
   }
end

-- water_autotests.lua:8-34, verbatim shapes on the real terrain height.
local function _remove_cube(x, z, w, l, depth)
   local y = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y
   local cube = Cube3(Point3(x, y - depth, z), Point3(x + w, y, z + l))
   radiant.terrain.subtract_cube(cube)
   return cube
end

local function _create_lake(x, z, w, l, depth, height)
   local cube = _remove_cube(x, z, w, l, depth)
   cube.max.y = cube.min.y + math.floor(height) + 1
   stonehearth.hydrology:create_water_body_with_region(Region3(cube), height)
   return cube
end

function CELL.arm()
   assert(not fx.armed, 'already armed')
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   local x, z = o.x + 18, o.z + 18
   assert(math.abs(x) <= 50 and math.abs(z) <= 50, 'fixture outside the village terrain: ' .. x .. ',' .. z)
   for id in pairs(stonehearth.hydrology:get_water_bodies()) do fx.bodies_before[id] = true end
   fx.merged = 0
   fx.listener = radiant.events.listen(stonehearth.hydrology, 'stonehearth:hydrology:water_bodies_merged', function()
      fx.merged = fx.merged + 1
   end)
   local lake = _create_lake(x, z, 5, 5, 5, 4.5)
   _remove_cube(x + 6, z, 5, 5, 5)
   -- simple_merge1: breach the 1-block wall (x+5) at the lake bottom on the next gameloop end.
   local hole = Point3(x + 5, lake.min.y, z + 2)
   radiant.events.listen_once(radiant, 'radiant:gameloop:end', function()
      radiant.terrain.subtract_point(hole)
   end)
   fx.armed, fx.x, fx.z, fx.y = true, x, z, lake.min.y
   local s = _snap()
   s.x, s.z, s.y, s.hole = x, z, lake.min.y, tostring(hole)
   log:always('V114FIX armed lake=(%d,%d) bottom_y=%d hole=%s bodies=%d links=%d', x, z, lake.min.y, tostring(hole), s.bodies, s.links)
   return s
end

function CELL.read()
   return _snap()
end

function CELL.disarm()
   if fx.listener then fx.listener:destroy(); fx.listener = nil end
   local n = 0
   for id, e in pairs(stonehearth.hydrology:get_water_bodies()) do
      if not fx.bodies_before[id] and e and e:is_valid() then
         pcall(function() stonehearth.hydrology:destroy_water_body(e) end)
         n = n + 1
      end
   end
   local s = _snap()
   s.destroyed = n
   fx.armed = false
   s.armed = 0
   log:always('V114FIX disarmed destroyed=%d merged_events=%d', n, fx.merged)
   return s
end

function CELL.drive(cmd, arg)
   assert(cmd == 'arm' or cmd == 'read' or cmd == 'disarm', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 627b5fa3
