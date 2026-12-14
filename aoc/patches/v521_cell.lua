--[[
   V-521 real carrier on demand (route aoc:drive_v521 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A disposable non-square room through the real command path, a wooden door added
   to one of its walls with an explicit direction (add_fixture_command copies it into the data: that Point3 is the
   OBJECT every later undo snapshot of the fixture shares), rotate_command on the room (RoomData:rotate ->
   PerimeterWallData:rotate -> FixtureData:rotate through the shared file-local helper), undo. Readings: the shared
   direction object's components before/after the rotation, the live data's direction and rotation, and both after
   undo. Fix leg (v521_fix on): the shared object keeps its components, the live direction is the clockwise turn on a
   fresh object, undo brings the original direction back. Control (default off): the rotation mutates the shared
   object (positive control) and undo restores rotation 0 with the MUTATED direction -- the finding. Cell rotations
   run under V521._in_cell (cell_rotates), never the receipt.
     real_setup{dx,dz}   building, room, door; direction snapshot
     real_rotate{n}      rotate the room n times through rotate_command
     real_undo{n}        undo n times through stonehearth.building:undo
     real_state          readings
     real_find{building,room,fixture}  the load half: resolve a saved carrier by id (no drive)
     real_cleanup        destroy the building
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v521_cell'))
local Point3 = _radiant.csg.Point3

local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local FLOOR = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local DOOR = 'stonehearth:portals:wooden_door'
local SESSION = { player_id = 'player_1' }

local rl = {}

local function _module()
   local V = require 'patches.v521_fixturedirection'
   assert(type(V) == 'table', 'v521 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v521_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v521_' .. k] = v end end
   out.v521_in_cell_n = V._in_cell and 1 or 0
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

local function _resp()
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   return r
end

-- Through the real command path: begin_undo_transaction / mutate / commit / end (building_service.lua:594-620).
-- do_command packs {...} and unpacks it, so no nil may sit in the middle of the argument list (batch202).
local function _cmd(name, ...)
   local r = _resp()
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

local function _xyz(p)
   if not p then return 'nil' end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

local function _walls(room)
   local list = {}
   for _, walls in room:get_wall_map():each() do
      for _, w in ipairs(walls) do list[#list + 1] = w end
   end
   table.sort(list, function(a, b) return (tostring(a.p1) .. tostring(a.p2)) < (tostring(b.p1) .. tostring(b.p2)) end)
   return list
end

local function _fixture()
   assert(rl.fbid, 'no fixture recorded')
   local d = stonehearth.building:get_data(rl.fbid)
   assert(d, 'fixture data missing for bid ' .. tostring(rl.fbid))
   return d
end

local function _state(out)
   local fd = _fixture()
   out.dir0 = rl.dir0
   out.shared_obj_now = _xyz(rl.dir_obj)                              -- the ORIGINAL direction object, as it is now
   out.dir_now = _xyz(fd.direction)                                   -- the live data's direction
   out.dir_same_object_n = (fd.direction == rl.dir_obj) and 1 or 0    -- identity: does the live data still hold the original object
   out.rotation_now = fd.rotation
   out.rotations_total = rl.rotations or 0
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      local BS = stonehearth.building
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or 26), o.z + (tonumber(arg and arg.dz) or 22))
      local x, y, z = base.x, base.y, base.z
      rl.building = BS:_create_new_building('player_1')
      out.building = tostring(rl.building)
      local FD = radiant.mods.require('stonehearth.lib.building.fixture_data')
      out.wrapped_n = rawget(FD, '_aoc_v521') and 1 or 0
      -- a NON-SQUARE room (7 x 5); false, not nil, for the optional column brush (do_command packing)
      local r = _cmd('add_room_command', rl.building, { x = x, y = y, z = z }, { x = x + 7, y = y, z = z + 5 }, WALL, false, FLOOR, false)
      rl.room = r and r.structure_bid
      assert(rl.room, 'no room bid from add_room_command')
      out.room = tostring(rl.room)
      local room = BS:get_data(rl.room)
      assert(room, 'room data missing')
      local walls = _walls(room)
      assert(#walls >= 4, 'room has fewer than four walls')
      local w = walls[1]
      -- a perimeter wall's bid IS the room's bid (PerimeterWallData:__init -> BuildingData:_init(building_id, room_id));
      -- the wall itself is the owner SUB-bid (wall_id). RoomData:add_fixture puts a fixture without a sub-bid into
      -- the room's own table, where PerimeterWallData:rotate never sees it.
      rl.owner = w:get_bid()
      rl.wall_id = w:get_wall_id()
      assert(rl.wall_id ~= nil and rl.wall_id ~= rl.owner, 'wall id missing or equal to the room bid')
      out.wall = tostring(rl.owner) .. '/' .. tostring(rl.wall_id)
      -- a door on that wall with an explicit direction; quality is false (never nil: do_command packing)
      local f = _cmd('add_fixture_command', rl.building, rl.owner, DOOR, false, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 1 }, rl.wall_id, 0)
      rl.fbid = f and f.structure_bid
      assert(rl.fbid, 'no fixture bid from add_fixture_command')
      out.fixture = tostring(rl.fbid)
      local fd = _fixture()
      rl.dir_obj = fd.direction            -- the shared object (add_fixture_command's own Point3 copy)
      rl.dir0 = _xyz(rl.dir_obj)
      rl.rotations = 0
      rl.base = {}
      for k, v in pairs(V.counters) do rl.base[k] = v end
      _state(out)
      _counters(out)
      out.base = tostring(base)
      log:always('V521REAL carrier: building %s room %s wall %s door %s direction %s', out.building, out.room, out.wall, out.fixture, rl.dir0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_rotate(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local V = _module()
      local n = tonumber(arg and arg.n) or 1
      local bids = {}
      bids[tostring(rl.room)] = true
      V._in_cell = true
      local okr, errr = pcall(function()
         for _ = 1, n do _cmd('rotate_command', rl.building, bids) end
      end)
      V._in_cell = false
      assert(okr, tostring(errr))
      rl.rotations = (rl.rotations or 0) + n
      _state(out)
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
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- The load half of the save/load leg (G-957): the saved building and door resolved by id in the fresh VM. The door's
-- loaded direction object becomes the reference object the next rotation must leave untouched.
function CELL.real_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      local BS = stonehearth.building
      rl.building = tonumber(arg and arg.building)
      rl.room = tonumber(arg and arg.room)
      rl.fbid = tonumber(arg and arg.fixture)
      out.building_n = (rl.building and BS:get_building(rl.building)) and 1 or 0
      assert(out.building_n == 1, 'saved building not found')
      local FD = radiant.mods.require('stonehearth.lib.building.fixture_data')
      out.wrapped_n = rawget(FD, '_aoc_v521') and 1 or 0
      local fd = _fixture()
      rl.dir_obj = fd.direction
      rl.dir0 = _xyz(rl.dir_obj)
      rl.rotations = 0
      rl.base = {}
      for k, v in pairs(V.counters) do rl.base[k] = v end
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
      local V = _module()
      V._in_cell = false
      if rl.building then
         pcall(function() stonehearth.building:destroy_building(rl.building) end)
         out.building_left_n = stonehearth.building:get_building(rl.building) and 1 or 0
         if out.building_left_n == 0 then out.destroyed_n = 1 end
      end
      _counters(out)
   end)
   rl = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v521_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17a43310
