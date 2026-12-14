--[[
   V-922 (gate v922_fix, default on after its cells; kill switch mods.aoc.v922_fix=false; SP only via lib.mp_gate; Alviun
   2026-10-31 with a screenshot of a Meteoric Fragment in the void beside the map). ACE's meteor shower
   (data/weather/event_meteor_shower/event_meteor_shower.lua:56-84) draws the impact column inside the map since
   0.9.6.22 (max-1 on both axes; 0.9.6.21b drew up to the Cube3's exclusive max, a column outside the map), but still
   places the ore wherever the search ends: find_placement_point (radiant terrain.lua:314-403) only tries points at the
   start height and returns the start point with found=false when none is standable (:390-393); the body ignores found
   and places the ore there.
   Fix: a pinned replica of _spawn_meteorite (span + body hash) whose only change is that an impact whose search found
   nothing and whose point is not standable for the ore is dropped exactly like the water case (the ore destroyed, no
   effects). Both rng draws, the search, the water check, the effects, the placement and the next timer are the shipped
   lines; the constants are ACE 0.9.6.22's file locals.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V922 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v922'))
local _installed = false
local _c = { spawns = 0, dropped_off_map = 0, mp = 0, delivered = 0 }
V922.counters = _c
V922._cell_active = false   -- set by patches/v1960_cell.lua for its call: the receipt stays unspent

local PATH = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower'
local FILE = 'data/weather/event_meteor_shower/event_meteor_shower'
V922.PIN = { 56, 84, 'b1a0499e:2194' }

-- ACE's file locals (event_meteor_shower.lua:3, 7-11)
local METEORITE_INTERVAL = '120m+350m'
local METEORITE_EFFECTS = {
   'stonehearth_ace:effects:meteorite_effect'
}
local METEORITE_GROUND_EFFECT = 'stonehearth_ace:effects:meteorite_impact_ground'

V922._deps = {
   rng = function() return _radiant.math.get_default_rng() end,
}

-- Lua 5.1 dump without the top-level source string (the v643 form)
function V922.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for i = 1, #body do h = (h * 33 + body:byte(i)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

-- event_meteor_shower.lua:56-84 with the one change marked AOC
local function _spawn_meteorite(self)
   local rng = V922._deps.rng()
   _c.spawns = _c.spawns + 1
   local effect = METEORITE_EFFECTS[rng:get_int(1, #METEORITE_EFFECTS)]
   local meteorite = radiant.entities.create_entity('stonehearth_ace:resources:starsteel:ore', { owner = '' } )
   -- Choose a point to hit.
   local terrain_bounds = stonehearth.terrain:get_bounds()
   local x = rng:get_int(terrain_bounds.min.x, terrain_bounds.max.x - 1)
   local z = rng:get_int(terrain_bounds.min.z, terrain_bounds.max.z - 1)
   local pt = radiant.terrain.get_point_on_terrain(Point3(x, terrain_bounds.max.y, z))
   local ground_point, found = radiant.terrain.find_placement_point(pt, 0, 10, meteorite)

   -- Don't hit water.
   local search_cube = Cube3(ground_point - Point3(1, 2, 1),
                             ground_point + Point3(1, 2, 1))
   local is_in_water = next(radiant.terrain.get_entities_in_cube(search_cube, function(e)
                            return e:get_component('stonehearth:water') ~= nil
                            end)) ~= nil
   -- AOC: nowhere to land (the search found nothing and its start point is not standable)
   local off_map = not found and not radiant.terrain.is_standable(meteorite, ground_point)
   if off_map then
      _c.dropped_off_map = _c.dropped_off_map + 1
      if _c.delivered == 0 and not V922._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V922 DELIVERED #1 a meteor with no ground to land on was dropped instead of placed in the void') end)
      end
   end
   if not is_in_water and not off_map then
      ground_point.y = ground_point.y + 1  -- On top of the terain voxel.
      self:_spawn_effect_at(ground_point, effect)
      self:_spawn_effect_at(ground_point, METEORITE_GROUND_EFFECT)

      radiant.terrain.place_entity_at_exact_location(meteorite, ground_point)
   else
      radiant.entities.destroy_entity(meteorite)
   end
   self._sv._meteorite_timer = stonehearth.calendar:set_persistent_timer('event_meteor_shower ligtning', METEORITE_INTERVAL, radiant.bind(self, '_spawn_meteorite'))
end
V922._spawn_meteorite = _spawn_meteorite

function V922._wrap(C)
   assert(type(C) == 'table', 'EventMeteorShowerWeather missing')
   assert(rawget(C, '_aoc_v922') == nil, 'already patched')
   local old = rawget(C, '_spawn_meteorite')
   assert(type(old) == 'function', '_spawn_meteorite missing')
   local d = debug.getinfo(old, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) and d.linedefined == V922.PIN[1] and d.lastlinedefined == V922.PIN[2],
      '_spawn_meteorite is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local h = V922.body_hash(old)
   assert(h == V922.PIN[3], '_spawn_meteorite body differs: read ' .. tostring(h) .. ' pinned ' .. V922.PIN[3])
   rawset(C, '_aoc_v922', true)
   rawset(C, '_spawn_meteorite', function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      return _spawn_meteorite(self)
   end)
end

function V922.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v922_fix', true) == false then
      log:always('PATCH v922_fix SKIPPED (kill switch mods.aoc.v922_fix=false)')
      return
   end
   local ok, err = pcall(function() V922._wrap(radiant.mods.require(PATH)) end)
   if not ok then
      log:always('PATCH v922_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v922', _c) end)
   log:always('PATCH v922_fix INSTALLED (meteor impacts drawn inside the map and dropped when there is no ground to land on; MP keeps stock)')
end

return V922
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2d8d9c21
