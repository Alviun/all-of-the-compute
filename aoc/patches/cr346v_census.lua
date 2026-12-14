--[[
   CR-346 village shadow census (gate cr346v_census, default off; server; no product change). V-1008: for every real
   AceMiningService:get_reserved_region_for_block call, the native Region3 answers that the zone-local form would use are
   compared with the stock round trip on the same objects: the stock world region translated back by the zone origin
   must hold exactly the points of the local region (both subtractions empty), and intersects_region against the zone's
   reserved region must answer the same. The local region is the returned world region translated(-location) by the
   caller's origin read and, separately, a fresh zone-local rebuild through the same public getters (add_component,
   get_region, get_unsupported), so the comparison does not reuse the round trip it checks. The wrapper keeps the
   original call, returns and errors; the comparison runs under pcall after it.
   One CR346V row every 60 real seconds with totals.
]]

local CR346V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346v'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local _installed = false
local _c = { calls = 0, compared = 0, same_set = 0, same_hit = 0, diff_set = 0, diff_hit = 0, faults = 0, cubes = 0 }
CR346V.counters = _c

local function _install()
   -- the live class ACE mixes into (instances resolve the method through it)
   local MS = radiant.mods.require('stonehearth.services.server.mining.mining_service')
   assert(type(MS) == 'table' and type(MS.get_reserved_region_for_block) == 'function', 'mining service class missing')
   local orig = MS.get_reserved_region_for_block
   MS.get_reserved_region_for_block = function(self, block, from, mining_zone, ...)
      local r = { orig(self, block, from, mining_zone, ...) }
      _c.calls = _c.calls + 1
      local ok = pcall(function()
         local world = r[1]
         if not world then return end
         local location = radiant.entities.get_world_grid_location(mining_zone)
         local dest = mining_zone:add_component('destination')
         local reserved = dest:get_reserved():get()
         -- stock round trip and an independent local rebuild (the public helper's body minus its final translate)
         local round = world:translated(-location)
         local zc = mining_zone:add_component('stonehearth:mining_zone')
         local zone_region = zc:get_region():get()
         local lb = block - location
         local cube = Cube3(lb, lb + Point3.one)
         cube.min.y = zone_region:get_bounds().min.y
         local rebuilt = zone_region:intersect_region(Region3(cube))
         local unsupported = zc:get_unsupported()
         if not unsupported then
            rebuilt:subtract_region(unsupported)
            rebuilt:add_point(lb)
         end
         _c.compared = _c.compared + 1
         _c.cubes = _c.cubes + rebuilt:get_area()
         local same = (round - rebuilt):empty() and (rebuilt - round):empty()
         if same then _c.same_set = _c.same_set + 1 else _c.diff_set = _c.diff_set + 1 end
         if round:intersects_region(reserved) == rebuilt:intersects_region(reserved) then _c.same_hit = _c.same_hit + 1 else _c.diff_hit = _c.diff_hit + 1 end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return unpack(r)
   end
   radiant.set_realtime_interval('aoc cr346v census', 60000, function()
      pcall(function()
         log:always('CR346V calls=%d compared=%d same_set=%d diff_set=%d same_hit=%d diff_hit=%d cubes=%d faults=%d',
            _c.calls, _c.compared, _c.same_set, _c.diff_set, _c.same_hit, _c.diff_hit, _c.cubes, _c.faults)
      end)
   end)
end

function CR346V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('cr346v_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346v_census %s', ok and 'INSTALLED (read-only: V-1008 zone-local reservation parity on native regions)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bada46aa
