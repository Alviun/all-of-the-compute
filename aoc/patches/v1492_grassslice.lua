--[[
   V-1492 A pasture's grass spots come from one terrain query for the layer under it instead of one per square (kill
   switch v1492_fix, default on; server, ACE; MPGate first; live switch). Codex G-1395 point 1, G-1397.
   ACE's AceShepherdPastureComponent:_find_grass_spawn_points (ace_shepherd_pasture_component.lua:523-538), which
   _spawn_grass runs when the grass cap does not already stop it (V-613), asks radiant.terrain.get_block_kind_at for
   every square of the pasture one block down (100 native queries for 10 x 10). The replica asks
   radiant.terrain.intersect_cube once for that layer, marks the squares whose cube's tag is of kind 'grass'
   (radiant.terrain.get_block_kind_from_tag, the same lookup get_block_kind_at ends in) and then walks x = 1..size.x,
   z = 1..size.z in ACE's order, inserting the same world_loc + Point3(x - 1, -1, z - 1) points. A square covered by
   two cubes of different kinds (never seen in the terrain region) would make the two differ, so the cell
   tools/cells/v1492.ps1 compares both lists on every pasture of a real town at the same instant. Installed after V-613,
   which pins the same body at its own install.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1492'))
local _installed = false
local _c = { calls = 0, queries_saved = 0, mp = 0, live_off = 0, odd = 0 }
V.counters = _c
V.PIN = { 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua', 523, 538, '6d039408:926' }
V.orig = nil

V._deps = {
   intersect_cube = function(c) return radiant.terrain.intersect_cube(c) end,
   kind_from_tag = function(t) return radiant.terrain.get_block_kind_from_tag(t) end,
   cube = function(a, b) return Cube3(a, b) end,
}

-- ace_shepherd_pasture_component.lua:523-538 with one layer query
function V._replica(self)
   local grass = {}
   local size = self:get_size()
   local world_loc = radiant.entities.get_world_grid_location(self._entity)
   local sx, sz = size.x, size.z
   local lo = world_loc + Point3(0, -1, 0)
   local region = V._deps.intersect_cube(V._deps.cube(lo, lo + Point3(sx, 1, sz)))
   local grassy = {}
   for cube in region:each_cube() do
      if V._deps.kind_from_tag(cube.tag) == 'grass' then
         for x = cube.min.x, cube.max.x - 1 do
            for z = cube.min.z, cube.max.z - 1 do
               grassy[(x - lo.x) * sz + (z - lo.z)] = true
            end
         end
      end
   end
   for x = 1, sx do
      for z = 1, sz do
         if grassy[(x - 1) * sz + (z - 1)] then
            local location = world_loc + Point3(x - 1, -1, z - 1)
            table.insert(grass, location)
         end
      end
   end
   _c.queries_saved = _c.queries_saved + sx * sz - 1
   return grass
end

local function _plain(self)
   local ok, size = pcall(function() return self:get_size() end)
   if not ok or type(size) ~= 'table' and type(size) ~= 'userdata' then return false end
   local sx, sz = size.x, size.z
   return type(sx) == 'number' and type(sz) == 'number' and sx >= 1 and sz >= 1 and sx == math.floor(sx) and sz == math.floor(sz)
      and sx <= 256 and sz <= 256 and radiant.entities.get_world_grid_location(self._entity) ~= nil
end

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1492_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      if not _plain(self) then
         _c.odd = _c.odd + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      return V._replica(self)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'ShepherdPastureComponent missing')
   assert(rawget(C, '_aoc_v1492_installed') == nil, 'already patched')
   local orig = C._find_grass_spawn_points
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_find_grass_spawn_points is not the pinned ACE body: ' .. tostring(why))
   V.orig = orig
   rawset(C, '_aoc_v1492_installed', true)
   C._find_grass_spawn_points = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1492_fix', true) == false then
      log:always('PATCH v1492_fix SKIPPED (kill switch mods.aoc.v1492_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1492', _c) end)
      LiveSwitch.register('v1492_fix', true)
   end
   log:always('PATCH v1492_fix %s', ok and 'INSTALLED (a pasture\'s grass spots come from one terrain query for the layer under it)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75aae0e8
