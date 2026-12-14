--[[
   V-358 census cell (route aoc:drive_v358 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, server). The census (aoc/patches/v358_census.lua) is read-only; this cell only lays out a positive
   carrier and edits terrain so the water-tight deltas reach it.
     probe     census installed, live tracers, the legacy build service's presence, the UI restore-terrain command's
               service object, counters
     carrier   { dx, dz, size } a legacy terrain slab through the legacy service's own path: _create_terrain_slabs
               (the restore-terrain slab with remove_blocked_destinations set, build_service.lua:1745-1780), then
               add_fabricator per slab blueprint, the re-fabrication the legacy merge path performs
               (build_service.lua:747), whose start_project runs the flag test with the flag set. Every precondition
               (ground, air above it, legacy entry points) is checked before the first mutation.
     edit      { where = 'far'|'inside', op = 'dig'|'restore'|'fill'|'clear' } one terrain voxel: far = a ground voxel
               away from the slab (dig removes it, restore puts the same tag back), inside = a voxel of the slab cube
               (fill adds the far voxel's tag, clear removes it). Deltas arrive on the following ticks.
     state     counters, live tracers
     teardown  destroys the legacy building(s) and the cleared fabricator entities; terrain left as found
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v358_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local SESSION = { player_id = 'player_1' }

local fx = {}

local function V()
   local m = require 'patches.v358_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _state(out)
   local Vm = V()
   for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
   out.live = Vm.live()
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

-- The tag of a terrain voxel, nil when the voxel is air.
local function _tag_at(p)
   local tag
   local r = radiant.terrain.intersect_point(p)
   for c in r:each_cube() do tag = c.tag; break end
   return tag
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local FC = radiant.mods.require('stonehearth.components.fabricator.fabricator_component')
      out.census_live_n = (type(FC) == 'table' and rawget(FC, '_aoc_v358') == true and FC._trace_terrain == Vm.trace_terrain) and 1 or 0
      local B = rawget(stonehearth, 'build')
      out.legacy_service_n = (type(B) == 'table' and type(B._create_terrain_slabs) == 'function' and type(B.add_fabricator) == 'function') and 1 or 0
      local cmd = radiant.resources.load_json('stonehearth:commands:restore_terrain')
      out.ui_object = tostring(cmd and cmd.object)
      out.nonce = tostring(radiant.util.get_config('v358_nonce', 'none'))
      _state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.buildings == nil, 'carrier already armed; teardown first')
      local Vm = V()
      local B = stonehearth.build
      assert(type(B) == 'table' and type(B._create_terrain_slabs) == 'function' and type(B.add_fabricator) == 'function', 'legacy build service entry points missing')
      local build_util = radiant.mods.require('stonehearth.lib.build_util')
      assert(type(build_util) == 'table', 'build_util missing')
      local o = _origin()
      local size = tonumber(arg and arg.size) or 3
      local g = _ground(o.x + (tonumber(arg and arg.dx) or 26), o.z + (tonumber(arg and arg.dz) or -26))
      -- verify before mutating: the slab cube is air, the voxel under its centre is ground, a far ground voxel exists
      local slab = Cube3(Point3(g.x, g.y, g.z), Point3(g.x + size, g.y + 1, g.z + size))
      assert(radiant.terrain.intersect_cube(slab):empty(), 'the slab cube is not air at ' .. tostring(g))
      local below = Point3(g.x + 1, g.y - 1, g.z + 1)
      assert(_tag_at(below) ~= nil, 'no ground voxel under the slab at ' .. tostring(below))
      local fg = _ground(o.x + (tonumber(arg and arg.fdx) or -30), o.z + (tonumber(arg and arg.fdz) or -30))
      local far = Point3(fg.x, fg.y - 1, fg.z)
      local far_tag = _tag_at(far)
      assert(far_tag ~= nil, 'no far ground voxel at ' .. tostring(far))
      assert(math.abs(far.x - g.x) > size + 4 or math.abs(far.z - g.z) > size + 4, 'far voxel too close to the slab')

      local t0, l0 = Vm.counters.traced, Vm.live()
      local blueprints = B:_create_terrain_slabs(SESSION, Region3(slab))
      local nbp, flagged, refab = 0, 0, 0
      fx.buildings, fx.old_fabs, fx.blueprints = {}, {}, {}
      for id, bp in pairs(blueprints) do
         nbp = nbp + 1
         fx.blueprints[#fx.blueprints + 1] = bp
         local cd = bp:get_component('stonehearth:construction_data')
         if cd and cd:get_remove_blocked_destinations() then flagged = flagged + 1 end
         local building = build_util.get_building_for(bp)
         if building then fx.buildings[building:get_id()] = building end
         local old = build_util.get_fabricator_for(bp)
         if old then fx.old_fabs[#fx.old_fabs + 1] = old end
      end
      out.traced_by_slabs = Vm.counters.traced - t0
      for _, bp in ipairs(fx.blueprints) do
         B:add_fabricator(bp)
         refab = refab + 1
      end
      fx.slab = slab
      fx.inside = Point3(g.x + 1, g.y, g.z + 1)
      fx.far = far
      fx.far_tag = far_tag
      fx.dug = false
      fx.filled = false
      out.blueprints = nbp
      out.flagged = flagged
      out.refabricated = refab
      out.traced_delta = Vm.counters.traced - t0
      out.live_delta = Vm.live() - l0
      local nb = 0
      for _ in pairs(fx.buildings) do nb = nb + 1 end
      out.buildings = nb
      out.slab = tostring(slab.min) .. '>' .. tostring(slab.max)
      out.far = tostring(far)
      _state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V358CELL carrier ok=%d blueprints=%s flagged=%s traced_by_slabs=%s traced_delta=%s live_delta=%s err=%s',
      out.ok_n, tostring(out.blueprints), tostring(out.flagged), tostring(out.traced_by_slabs), tostring(out.traced_delta), tostring(out.live_delta), out.err)
   return out
end

-- A far edit needs no carrier: in the natural leg it measures what the existing tracers (if any) receive.
function CELL.edit(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local where = arg and arg.where or 'far'
      local op = arg and arg.op or 'dig'
      if where == 'far' and not fx.far then
         local o = _origin()
         local fg = _ground(o.x + (tonumber(arg and arg.fdx) or -30), o.z + (tonumber(arg and arg.fdz) or -30))
         fx.far = Point3(fg.x, fg.y - 1, fg.z)
         fx.far_tag = _tag_at(fx.far)
         assert(fx.far_tag ~= nil, 'no far ground voxel at ' .. tostring(fx.far))
         fx.natural = true
      end
      if where == 'far' and op == 'dig' then
         assert(not fx.dug, 'far voxel already dug')
         radiant.terrain.subtract_point(fx.far)
         fx.dug = true
      elseif where == 'far' and op == 'restore' then
         assert(fx.dug, 'far voxel not dug')
         radiant.terrain.add_point(fx.far, fx.far_tag)
         fx.dug = false
      elseif where == 'inside' and op == 'fill' then
         assert(fx.inside and not fx.filled, 'no carrier or already filled')
         radiant.terrain.add_point(fx.inside, fx.far_tag)
         fx.filled = true
      elseif where == 'inside' and op == 'clear' then
         assert(fx.filled, 'inside voxel not filled')
         radiant.terrain.subtract_point(fx.inside)
         fx.filled = false
      else
         error('unknown edit ' .. tostring(where) .. '/' .. tostring(op))
      end
      out.where, out.op = where, op
      out.point = tostring(where == 'far' and fx.far or fx.inside)
      _state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _state(out)
      out.summary = V().summary()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.teardown(arg)
   local out = { ok_n = 0, err = '', destroyed = 0, fabs_destroyed = 0, terrain_restored_n = 1 }
   local ok, err = pcall(function()
      if fx.filled then pcall(function() radiant.terrain.subtract_point(fx.inside); fx.filled = false end) end
      if fx.dug then pcall(function() radiant.terrain.add_point(fx.far, fx.far_tag); fx.dug = false end) end
      out.terrain_restored_n = (not fx.filled and not fx.dug) and 1 or 0
      for _, b in pairs(fx.buildings or {}) do
         if b:is_valid() then
            radiant.entities.destroy_entity(b)
            out.destroyed = out.destroyed + 1
         end
      end
      for _, f in ipairs(fx.old_fabs or {}) do
         if f:is_valid() then
            radiant.entities.destroy_entity(f)
            out.fabs_destroyed = out.fabs_destroyed + 1
         end
      end
      local left = 0
      for _, bp in ipairs(fx.blueprints or {}) do if bp:is_valid() then left = left + 1 end end
      out.blueprints_left = left
      _state(out)
   end)
   if not ok then out.err = tostring(err) end
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v358_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dfc29bf6
