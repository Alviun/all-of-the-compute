--[[
   V-392 real parity cell (route aoc:drive_v392 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A real shipped template (ACE weaver_house_t1_ace: 30 blueprints) is placed through the live
   BuildingService:load_building path -- template_utils creates every blueprint, then runs update_data(deferred_build())
   for each, which reaches Building:update_support -> _set_as_support, the V-392 seam. Oracles inside ONE boot:
     union parity   the live support_region equals the union of the live ledger (_supported_regions) and equals what
                    the shipped _regenerate_support_region produces on the same building (set equality both ways,
                    area, bounds); raw cube representation is recorded, never judged
     counters       set_calls / incremental / full_replace / ... deltas per placement, and cell_union_adds: the region
                    additions the path performed (1 per incremental add, the ledger size per full rebuild)
     wall           placements alternate the fix path and the stock path (V392._cell_bypass), same template and offset
                    pattern, perf-timer ms around load_building; medians compared, no FPS claim
   Each placement is blown up again (a plan only, nothing built).
     place{bypass,dx,dz}   place one template, return counters/union parity/wall
     probe{sink,dx,dz}     place one template and replay the shipped support computation per blueprint (diagnostic)
     cleanup               blow up every building the cell placed
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local TEMPLATE = '/r/mods/stonehearth_ace/data/saved_objects/building_templates/weaver_house_t1_ace'
local SINK = -1   -- the template header's sunk = true
local fx = { buildings = {} }

local function _module()
   local ok, V = pcall(function()
      local m = require('patches.v392_supportunion')
      return m
   end)
   return ok and type(V) == 'table' and V or nil
end

local function _origin()
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no player_1 landing location')
   return o
end

local function _top(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return on
end

local function _same_set(a, b)
   local ab = a - b
   local ba = b - a
   return ab:empty() and ba:empty()
end

local function _bounds(r)
   if r:empty() then return 'empty' end
   local b = r:get_bounds()
   return string.format('%d,%d,%d>%d,%d,%d', b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
end

local function _cubes(r)
   local n = 0
   for _ in r:each_cube() do n = n + 1 end
   return n
end

-- The client's TemplatePlacementTool places a template at pos + TempBuilding:get_offset() + sink, where get_offset()
-- (components/building2/temp_building.lua:60-79) is (-mid.x, -min_y, -mid.z) over the blueprints' world real regions
-- in the template's SAVED coordinates: a template keeps the altitude it was saved at (probe cells_fix_20260927_151809:
-- world shapes at y=47..62 over ground y=10). One calibration placement at the ground measures those bounds, the
-- building is blown up again, and every later placement uses the client's own formula.
local function _world_bounds(bc)
   local min_y, box = nil, nil
   for _, bp in bc:get_blueprints():each() do
      local data = bp:get('stonehearth:build2:blueprint'):get_data()
      local r = data:get_world_real_region()
      if r:empty() then r = data:get_world_shape() end
      if not r:empty() then
         local b = r:get_bounds()
         if min_y == nil or b.min.y < min_y then min_y = b.min.y end
         if box == nil then box = b else box:grow(b) end
      end
   end
   return min_y, box
end

local function _calibrate(ground)
   if fx.rel then return fx.rel end
   local id = stonehearth.building:load_building('player_1', TEMPLATE, { x = ground.x, y = ground.y, z = ground.z },
      { x = ground.x, y = ground.y, z = ground.z }, 0)
   local bc = stonehearth.building._sv.buildings:get(id):get('stonehearth:build2:building')
   local min_y, box = _world_bounds(bc)
   pcall(function() stonehearth.building:blow_up_building(id, 'player_1') end)
   assert(min_y and box, 'template has no world bounds')
   local mid = (box.max + box.min) / 2
   -- the template-relative offset: world = saved + ground, so saved = world - ground
   fx.rel = { x = math.floor(-(mid.x - ground.x) + 0.5), y = -(min_y - ground.y), z = math.floor(-(mid.z - ground.z) + 0.5) }
   return fx.rel
end

local function _offset_for(ground)
   local rel = _calibrate(ground)
   return { x = ground.x + rel.x, y = ground.y + rel.y + SINK, z = ground.z + rel.z }, { x = ground.x, y = ground.y + SINK, z = ground.z }
end

function CELL.place(arg)
   local V = _module()
   assert(V and V.counters, 'v392 module missing')
   local o = _origin()
   local dx, dz = tonumber(arg and arg.dx) or 40, tonumber(arg and arg.dz) or 0
   local ground = _top(o.x + dx, o.z + dz)
   assert(ground, 'no ground at the placement offset')
   local off, rot = _offset_for(ground)
   local before = {}
   for k, v in pairs(V.counters) do before[k] = v end
   V._cell_bypass = arg and arg.bypass == true or false
   V._cell_active = true
   local timer = radiant.create_perf_timer()
   timer:start()
   local ok, id = pcall(function()
      -- the client's formula (template_placement_tool.lua:19,109-110): offset = pos + get_offset() + sink, rot_point =
      -- pos + sink; sunk templates (header sunk=true) sink by (0,-1,0)
      return stonehearth.building:load_building('player_1', TEMPLATE, off, rot, 0)
   end)
   local ms = timer:stop()
   V._cell_bypass = false
   V._cell_active = false
   assert(ok, 'load_building failed: ' .. tostring(id))
   local building = stonehearth.building._sv.buildings:get(id)
   assert(building, 'placed building ' .. tostring(id) .. ' not found')
   fx.buildings[#fx.buildings + 1] = id
   local bc = building:get('stonehearth:build2:building')
   local live = bc._sv.support_region:get()
   local ledger = _radiant.csg.Region3()
   local bids = 0
   for _, region in pairs(bc._sv._supported_regions) do
      ledger:add_region(region)
      bids = bids + 1
   end
   local live_copy = _radiant.csg.Region3()
   live_copy:add_region(live)
   -- the shipped full rebuild on the same live building (the stock rebuild clears and re-adds every ledgered region)
   local R = radiant.mods.require('stonehearth.components.building2.building')
   R._regenerate_support_region(bc)
   local rebuilt = bc._sv.support_region:get()
   local out = {
      id = id, bypass = arg and arg.bypass == true or false, wall_ms = ms, bids = bids,
      union_eq_ledger = _same_set(live_copy, ledger),
      union_eq_stock_rebuild = _same_set(live_copy, rebuilt),
      area_live = live_copy:get_area(), area_rebuilt = rebuilt:get_area(),
      bounds_live = _bounds(live_copy), bounds_rebuilt = _bounds(rebuilt),
      cubes_live = _cubes(live_copy), cubes_rebuilt = _cubes(rebuilt),
   }
   for k, v in pairs(V.counters) do out['d_' .. k] = v - (before[k] or 0) end
   return out
end

-- Why a placed template plan reaches no _set_as_support: place it (offset y = ground + sink) and replay the shipped
-- _get_supported_by_world (building.lua:1020-1026) per blueprint -- world-shape bounds against the ground, the box,
-- the clipped layer below and the supported result -- without touching the building.
function CELL.probe(arg)
   local Region3 = _radiant.csg.Region3
   local o = _origin()
   local dx, dz = tonumber(arg and arg.dx) or 40, tonumber(arg and arg.dz) or 0
   local sink = tonumber(arg and arg.sink) or SINK
   local ground = _top(o.x + dx, o.z + dz)
   assert(ground, 'no ground at the probe offset')
   local off, rot
   if arg and arg.calibrated == true then
      off, rot = _offset_for(ground)
   else
      local y = ground.y + sink
      off, rot = { x = ground.x, y = y, z = ground.z }, { x = ground.x, y = y, z = ground.z }
   end
   local id = stonehearth.building:load_building('player_1', TEMPLATE, off, rot, 0)
   fx.buildings[#fx.buildings + 1] = id
   local bc = stonehearth.building._sv.buildings:get(id):get('stonehearth:build2:building')
   local CLIP = _radiant.physics.Physics.CLIP_SOLID
   local out = { id = id, ground_y = ground.y, sink = sink, offset = string.format('%d,%d,%d', off.x, off.y, off.z), rel = fx.rel and string.format('%d,%d,%d', fx.rel.x, fx.rel.y, fx.rel.z) or '-', blueprints = 0, empty_shape = 0, removed = 0, supported = 0,
      min_y = 100000, max_y = -100000, rows = '' }
   local rows = {}
   for _, bp in bc:get_blueprints():each() do
      local ok, err = pcall(function()
         local data = bp:get('stonehearth:build2:blueprint'):get_data()
         out.blueprints = out.blueprints + 1
         if data:is_removed() then out.removed = out.removed + 1 end
         local ws = data:get_world_shape()
         if ws:empty() then out.empty_shape = out.empty_shape + 1; return end
         local b = ws:get_bounds()
         if b.min.y < out.min_y then out.min_y = b.min.y end
         if b.max.y > out.max_y then out.max_y = b.max.y end
         local box = Region3(b:inflated(_radiant.csg.Point3(1, 0, 1)))
         local clipped = _physics:clip_region_ignoring_bounds(box:translated(_radiant.csg.Point3(0, -1, 0)), CLIP, 0)
         local result = box - clipped:translated(_radiant.csg.Point3(0, 1, 0))
         result = _physics:clip_region_ignoring_bounds(result, CLIP, 0)
         if not result:empty() then out.supported = out.supported + 1 end
         if #rows < 6 then
            rows[#rows + 1] = string.format('bid=%s cls=%s y=%d..%d box=%d clipped=%d result=%d', tostring(data:get_bid()),
               tostring(rawget(data, '__classname') or '?'), b.min.y, b.max.y, box:get_area(), clipped:get_area(), result:get_area())
         end
      end)
      if not ok then rows[#rows + 1] = 'ERR ' .. tostring(err) end
   end
   out.rows = table.concat(rows, ' | ')
   return out
end

function CELL.cleanup(arg)
   local n, failed = 0, 0
   for i = #fx.buildings, 1, -1 do
      local id = fx.buildings[i]
      if pcall(function() stonehearth.building:blow_up_building(id, 'player_1') end) then n = n + 1 else failed = failed + 1 end
      table.remove(fx.buildings, i)
   end
   local V = _module()
   if V then V._cell_bypass = false; V._cell_active = false end
   return { removed = n, failed = failed }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v392_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8c60c093
