--[[
   CR-346 client census for V-1037 (gate cr346c_census, default off; client; read-only). Once a minute it samples real
   entities around the camera the way ACE's heatmap does (a full sampling cube around an origin, entities in it), and for
   every entity with a wilderness value compares ACE's wilderness_util.get_value_from_entity with the contained form: when
   the entity region's bounds lie inside the sampling cube, value * region:get_area() / region:get_area() without the
   intersection. It also checks that the native intersection with the containing cube has exactly the region's area.
   Nothing it computes is used by the game. One CR346C row per sweep with totals.
]]

local CR346C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346c'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local _installed = false
local _c = { sweeps = 0, origins = 0, samples = 0, valued = 0, contained = 0, same = 0, diff = 0, area_same = 0, area_diff = 0, faults = 0 }
CR346C.counters = _c

local function _inside(b, cube)
   return b.min.x >= cube.min.x and b.min.y >= cube.min.y and b.min.z >= cube.min.z
      and b.max.x <= cube.max.x and b.max.y <= cube.max.y and b.max.z <= cube.max.z
end

local function _sweep(W)
   _c.sweeps = _c.sweeps + 1
   local cam = stonehearth.camera and stonehearth.camera:get_position()
   local cx, cz = cam and cam.x or 0, cam and cam.z or 0
   local around = Cube3(Point3(cx - 90, -200, cz - 90), Point3(cx + 90, 400, cz + 90))
   local origins = {}
   for _, e in pairs(radiant.terrain.get_entities_in_cube(around)) do
      local loc = radiant.entities.get_world_grid_location(e)
      if loc then origins[#origins + 1] = loc end
      if #origins >= 80 then break end
   end
   for _, origin in ipairs(origins) do
      _c.origins = _c.origins + 1
      for _, r in ipairs({ 6, 10 }) do
         local cube = Cube3(Point3.zero):inflated(Point3(r, r, r)):translated(origin + Point3(0, 1, 0))
         for _, item in pairs(radiant.terrain.get_entities_in_cube(cube)) do
            local ok = pcall(function()
               _c.samples = _c.samples + 1
               if not W.has_wilderness_value(item) then return end
               _c.valued = _c.valued + 1
               local sampling_region = Region3(cube)
               local stock = W.get_value_from_entity(item, sampling_region)
               local base = W.get_value_from_entity(item, nil)
               local region = W._get_region(item)
               if base ~= 0 and region and not region:empty() and _inside(region:get_bounds(), cube) then
                  _c.contained = _c.contained + 1
                  local cand = base * region:get_area() / region:get_area()
                  if cand == stock then _c.same = _c.same + 1 else _c.diff = _c.diff + 1 end
                  if region:intersect_region(sampling_region):get_area() == region:get_area() then
                     _c.area_same = _c.area_same + 1
                  else
                     _c.area_diff = _c.area_diff + 1
                  end
               end
            end)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
   end
end

local function _install()
   local W = radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util')
   assert(type(W) == 'table' and type(W.get_value_from_entity) == 'function' and type(W._get_region) == 'function', 'wilderness_util missing')
   radiant.set_realtime_interval('aoc cr346c census', 60000, function()
      local ok = pcall(_sweep, W)
      if not ok then _c.faults = _c.faults + 1 end
      log:always('CR346C sweeps=%d origins=%d samples=%d valued=%d contained=%d same=%d diff=%d area_same=%d area_diff=%d faults=%d',
         _c.sweeps, _c.origins, _c.samples, _c.valued, _c.contained, _c.same, _c.diff, _c.area_same, _c.area_diff, _c.faults)
   end)
end

function CR346C.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('cr346c_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346c_census %s', ok and 'INSTALLED (read-only: V-1037 contained wilderness samples on native regions)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 38bee04d
