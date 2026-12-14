--[[
   V-365 real-verdict cell on demand (reached through patches/v365_cell.lua's drive; route aoc:drive_v365, gated by
   mods.aoc.drive_rpc; harness only). The finding's automatic verdict: a NON-SQUARE room with asymmetric painted
   walls and a wall hole, rotated 1-4 times through Build2's real command path (BuildingService:do_command ->
   rotate_command -> mutation_utils.rotate -> RoomData:rotate -> WallMap:rotate -> PerimeterWallData:rotate), with
   undo/redo. The digest is what render/cost consume: per wall the endpoints, height/offset, the paint and hole
   region cubes (with tags) and the voxels of those regions that actually lie ON the wall shape
   (region:intersect_region(wall:get_shape())), plus fixtures. The fix keeps the on-wall paint/hole voxels through
   every rotation (the regions turn with the endpoints); the shipped body leaves the regions in the old orientation,
   so after one rotation the paint/hole voxels on the walls drop (the reported symptom); four rotations restore the
   original digest in both legs (the identity), undo restores the original and redo the rotated digest.
   The rotations go through the real service without the module's cell flag, so the fix's counters and its one
   `V365 DELIVERED #1` are natural to the harness building (provenance stated in the rows).
     real_setup    disposable building + room 7x5 + paint (one side) + hole (another side) -> digest 0
     real_rotate   { n } rotations, each its own command/undo transaction -> digest, on-wall counts
     real_undo     { n } undos -> digest;  real_redo { n } redos -> digest
     real_state    digest + counters;  real_cleanup destroys the building
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v365real_cell'))
local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3

local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local FLOOR = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local ROOF = 'stonehearth:build:brushes:roof:blue_slate_peaked_roof'   -- a peaked (non-flat) brush keeps the drop walls
local PAINT_TAG = 7
local SESSION = { player_id = 'player_1' }

local rl = {}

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

local function _counters(out)
   local V = require 'patches.v365_rotatefix'
   local c = type(V) == 'table' and V.counters or nil
   out.v365_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v365_' .. k] = v end end
   out.v365_in_cell_n = (type(V) == 'table' and V._in_cell) and 1 or 0
end

local function _resp()
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   return r
end

-- Through the real command path: begin_undo_transaction / mutate / commit / end (building_service.lua:594-620).
local function _cmd(name, ...)
   local r = _resp()
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

local function _rdigest(region)
   local parts = {}
   for cube in region:each_cube() do
      parts[#parts + 1] = string.format('%d,%d,%d>%d,%d,%d#%d', cube.min.x, cube.min.y, cube.min.z, cube.max.x, cube.max.y, cube.max.z, cube.tag or 0)
   end
   table.sort(parts)
   return table.concat(parts, '|')
end

local function _walls(room)
   local list = {}
   for _, walls in room:get_wall_map():each() do
      for _, w in ipairs(walls) do list[#list + 1] = w end
   end
   table.sort(list, function(a, b) return (tostring(a.p1) .. tostring(a.p2)) < (tostring(b.p1) .. tostring(b.p2)) end)
   return list
end

-- The consumer-side digest: per wall the endpoints, height/offset, both regions and how many of their voxels lie ON
-- the wall shape (what render/cost clip against), plus fixtures; returns digest, painted-on-walls, holed-on-walls, n.
local function _digest(room)
   local parts, painted, holed, cut_total = {}, 0, 0, 0
   for _, w in ipairs(_walls(room)) do
      local shape = w:get_shape()
      -- get_shape() is the wall slab MINUS the hole region (perimeter_wall_data.lua:83), so hole ∩ shape is 0 by
      -- definition (batch200/200b/200c "the hole landed on no wall" was this census, not the fixture). The consumer
      -- facts are: the hole region lies inside the wall slab (its bounds box, wall-local like the shape) AND the shape
      -- is cut there by exactly that area. Paint stays measured on the remaining slab.
      local box = Region3(shape:get_bounds())
      local cr = w.color_region or Region3()
      local hr = w.hole_region or Region3()
      local on_c = cr:intersect_region(shape):get_area()
      local on_h = hr:intersect_region(box):get_area()
      local cut = box:get_area() - shape:get_area()
      painted = painted + on_c
      holed = holed + on_h
      cut_total = cut_total + cut
      local nfix = 0
      for _ in pairs(w.fixtures or {}) do nfix = nfix + 1 end
      parts[#parts + 1] = string.format('%s>%s h%s o%s c[%s] on%d h[%s] on%d cut%d f%d',
         tostring(w.p1), tostring(w.p2), tostring(w.height), tostring(w.offset), _rdigest(cr), on_c, _rdigest(hr), on_h, cut, nfix)
   end
   return table.concat(parts, ' ; '), painted, holed, #parts, cut_total
end

local function _room()
   assert(rl.room, 'no room recorded')
   local room = stonehearth.building:get_data(rl.room)
   assert(room, 'room data missing for bid ' .. tostring(rl.room))
   return room
end

local function _state(out)
   local d, p, h, n, cut = _digest(_room())
   out.digest_sha = tostring(#d) .. ':' .. tostring(radiant.util and radiant.util.string_hash and radiant.util.string_hash(d) or '?')
   out.digest = d
   out.painted_on_walls = p
   out.holed_on_walls = h
   out.cut_on_walls = cut
   out.walls = n
   out.painted0 = rl.p0 or -1
   out.holed0 = rl.h0 or -1
   out.cut0 = rl.c0 or -1
   out.digest_equal_original_n = (rl.d0 ~= nil and d == rl.d0) and 1 or 0
   out.digest_equal_rot1_n = (rl.d1 ~= nil and d == rl.d1) and 1 or 0
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      local BS = stonehearth.building
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or 22), o.z + (tonumber(arg and arg.dz) or 18))
      local x, y, z = base.x, base.y, base.z
      rl.building = BS:_create_new_building('player_1')
      out.building = tostring(rl.building)
      rl.kind = (arg and arg.kind == 'roof') and 'roof' or 'room'
      if rl.kind == 'roof' then
         -- a NON-SQUARE peaked roof (7 x 5) WITH drop walls through the real command path (RoofData.Make defaults:
         -- drop_walls, max_height 4, margin 1; the drop walls stand from the roof's base y, like the room's walls)
         -- do_command packs {...} and unpacks it (building_service.lua:598/613): a nil in the middle truncates the
         -- arguments (batch202: roof_brush arrived nil -> create_nine_grid_brush overload error), so the options
         -- are passed explicitly in RoofData's default shape (roof_data.lua:39-48) and no nil precedes the brushes.
         local roof_options = { gradient = { front = true, back = true }, y_offset = 0, slope = 1, max_height = 4,
                                margin = { front = 1, right = 1, left = 1, back = 1 }, drop_walls = true }
         local r = _cmd('add_roof_command', rl.building, { x = x, y = y, z = z }, { x = x + 7, y = y, z = z + 5 }, roof_options, false, ROOF, WALL)
         rl.room = r and r.structure_bid
         assert(rl.room, 'no roof bid from add_roof_command')
      else
         -- a NON-SQUARE room (7 x 5 in x/z) through the real command path
         local r = _cmd('add_room_command', rl.building, { x = x, y = y, z = z }, { x = x + 7, y = y, z = z + 5 }, WALL, false, FLOOR, false)   -- false, not nil: same packing hazard
         rl.room = r and r.structure_bid
         assert(rl.room, 'no room bid from add_room_command')
      end
      out.kind = rl.kind
      out.room = tostring(rl.room)
      local bids = {}
      bids[tostring(rl.room)] = true
      -- asymmetric paint: a slab across the east side (whichever wall column the room put there), one voxel high band
      _cmd('paint_command', rl.building, bids, { { min = { x = x + 6, y = y + 1, z = z + 1 }, max = { x = x + 9, y = y + 3, z = z + 3 }, tag = PAINT_TAG } })
      -- a hole on a wall OTHER than the painted one, derived from that wall's real shape (wall-local bounds + its
      -- world origin, the frame BuildingData:add_hole translates the world cube into) so the cube provably reaches
      -- the wall the real command clips against (batch200: a guessed world cube landed on no wall)
      local target
      for _, w in ipairs(_walls(_room())) do
         if (w.color_region or Region3()):get_area() == 0 then target = w; break end
      end
      assert(target, 'no unpainted wall for the hole')
      local wb = target:get_shape():get_bounds()
      local wo = target:get_world_origin()
      local hole = { min = { x = wb.min.x + wo.x, y = wb.min.y + wo.y + 1, z = wb.min.z + wo.z }, max = { x = wb.max.x + wo.x, y = math.min(wb.max.y, wb.min.y + 3) + wo.y, z = wb.max.z + wo.z } }
      if (wb.max.x - wb.min.x) >= (wb.max.z - wb.min.z) then
         hole.min.x = wb.min.x + wo.x + 1; hole.max.x = math.min(wb.max.x - 1, wb.min.x + 3) + wo.x
      else
         hole.min.z = wb.min.z + wo.z + 1; hole.max.z = math.min(wb.max.z - 1, wb.min.z + 3) + wo.z
      end
      out.hole_cube = string.format('%d,%d,%d>%d,%d,%d on wall %s>%s (world origin %s)', hole.min.x, hole.min.y, hole.min.z, hole.max.x, hole.max.y, hole.max.z, tostring(target.p1), tostring(target.p2), tostring(wo))
      _cmd('add_hole_command', rl.building, bids, hole)
      -- per-wall frame dump after the hole (batch200b: a cube inside the wall's world bounds still holed nothing):
      -- p1>p2, own origin, world origin, shape bounds, hole/color region bounds and areas
      local dump = {}
      for _, w in ipairs(_walls(_room())) do
         local sb = w:get_shape():get_bounds()
         local hr = w.hole_region or Region3()
         local crg = w.color_region or Region3()
         dump[#dump + 1] = string.format('%s>%s o=%s wo=%s shape=%s>%s hole=%d%s color=%d', tostring(w.p1), tostring(w.p2), tostring(w.origin), tostring(w:get_world_origin()),
            tostring(sb.min), tostring(sb.max), hr:get_area(), hr:get_area() > 0 and ('@' .. tostring(hr:get_bounds().min) .. '>' .. tostring(hr:get_bounds().max)) or '', crg:get_area())
      end
      out.wall_dump = table.concat(dump, ' || ')
      local rd = _room()
      out.floor_hole_area = (rd.hole_region and rd.hole_region:get_area()) or -1
      local d0, p0, h0, n0, c0 = _digest(_room())
      rl.d0, rl.p0, rl.h0, rl.c0 = d0, p0, h0, c0
      out.digest0 = d0
      out.painted0, out.holed0, out.walls, out.cut0 = p0, h0, n0, c0
      assert(n0 >= 4, 'room has fewer than four walls: ' .. tostring(n0))
      assert(p0 > 0, 'the paint landed on no wall (painted_on_walls=0)')
      assert(h0 > 0, 'the hole region lies on no wall slab (holed_on_walls=0)')
      assert(c0 == h0, 'the wall shape is not cut where the hole region lies (cut=' .. tostring(c0) .. ' hole=' .. tostring(h0) .. ')')
      _counters(out)
      out.base = tostring(base)
      log:always('V365REAL carrier: building %s room %s at %s walls=%d painted_on_walls=%d holed_on_walls=%d', out.building, out.room, tostring(base), n0, p0, h0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_rotate(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local n = tonumber(arg and arg.n) or 1
      local bids = {}
      bids[tostring(rl.room)] = true
      for _ = 1, n do
         _cmd('rotate_command', rl.building, bids)
      end
      rl.rotations = (rl.rotations or 0) + n
      out.rotations_total = rl.rotations
      _state(out)
      if rl.rotations == 1 and not rl.d1 then rl.d1 = out.digest; out.digest_equal_rot1_n = 1 end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_undo(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local n = tonumber(arg and arg.n) or 1
      for _ = 1, n do stonehearth.building:undo(rl.building) end
      rl.rotations = (rl.rotations or 0) - n
      out.rotations_total = rl.rotations
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_redo(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local n = tonumber(arg and arg.n) or 1
      for _ = 1, n do stonehearth.building:redo(rl.building) end
      rl.rotations = (rl.rotations or 0) + n
      out.rotations_total = rl.rotations
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   pcall(function()
      if rl.building then
         local okd = pcall(function() stonehearth.building:destroy_building(rl.building) end)
         out.destroyed_n = okd and 1 or 0
         out.building_left_n = stonehearth.building:get_building(rl.building) and 1 or 0
      end
   end)
   rl = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v365real_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f68311d3
