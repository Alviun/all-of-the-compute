--[[
   V-153 census cell, server half (route aoc:drive_v153 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Legs: census on (v153_census=true) and census off (positive control: the same
   real commands run). A disposable non-square room through the real command path with a wooden door on one wall
   (owner = room bid, sub-owner = wall id; the V-521 fixture), then real displace_fixture_command moves of that door
   along its own wall: the same-owner, same-sub-owner carrier of the Verified entry, server side.
     real_setup{dx,dz}  building, room, door; the door's origin, owner, sub-owner and the wall's axis
     move{sign}         one step of the door along its wall through displace_fixture_command, census deltas for it
     undo{n}            undo n times through stonehearth.building:undo (transaction integrity)
     state              the door's origin/owner/sub-owner now and the census row of the last move
     cleanup            destroys the building
   The client preview half has no RPC route: the client census prints V153CENSUS client rows during manual drags.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v153_cell'))
local Point3 = _radiant.csg.Point3

local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local FLOOR = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local DOOR = 'stonehearth:portals:wooden_door'
local SESSION = { player_id = 'player_1' }

local rl = {}

local function C()
   local m = require 'patches.v153_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _live()
   local M = radiant.mods.require('stonehearth.lib.building.mutation_utils')
   return (M and rawget(M, '_aoc_v153c') == true) and 1 or 0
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

-- Through the real command path (building_service.lua:594-620); no nil in the middle of the argument list.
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

local function _door()
   assert(rl.fbid, 'no fixture recorded')
   local d = stonehearth.building:get_data(rl.fbid)
   assert(d, 'fixture data missing for bid ' .. tostring(rl.fbid))
   return d
end

local function _door_state(out)
   local fd = _door()
   out.door_origin = _xyz(fd:get_origin())
   out.door_owner = fd:get_owner_bid()
   out.door_sub = tostring(fd:get_owner_sub_bid())
   out.door_sub_same_n = (fd:get_owner_sub_bid() == rl.wall_id) and 1 or 0
end

local function _deltas(out, c0)
   local c1 = C().snapshot()
   for _, k in ipairs({ 'calls', 'returned', 'same_owner', 'same_sub', 'cross_owner', 'adds', 'adds_same_owner', 'normalized', 'private',
                        'private_added', 'flags_clean', 'eligible', 'eligible_us', 'adds_us', 'add_returned_self', 'removes', 'wallmap_adds',
                        'wallmap_removes', 'dirty_mutated', 'dirty_added', 'dirty_removed', 'rebuild_room', 'rebuild_roof', 'rebuild_wall',
                        'rebuild_fixture', 'rebuild_other', 'us_sum', 'cell_calls', 'ctx_leaked', 'open_err', 'err', 'add_room' }) do
      out['d_' .. k] = (c1[k] or 0) - (c0[k] or 0)
   end
end

function CELL.real_setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; cleanup first')
      out.census_live_n = _live()
      local BS = stonehearth.building
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or -24), o.z + (tonumber(arg and arg.dz) or 20))
      local x, y, z = base.x, base.y, base.z
      rl.building = BS:_create_new_building('player_1')
      out.building = tostring(rl.building)
      local r = _cmd('add_room_command', rl.building, { x = x, y = y, z = z }, { x = x + 7, y = y, z = z + 5 }, WALL, false, FLOOR, false)
      rl.room = r and r.structure_bid
      assert(rl.room, 'no room bid from add_room_command')
      local room = BS:get_data(rl.room)
      local walls = _walls(room)
      assert(#walls >= 4, 'room has fewer than four walls')
      local w = walls[1]
      rl.owner = w:get_bid()
      rl.wall_id = w:get_wall_id()
      assert(rl.wall_id ~= nil and rl.wall_id ~= rl.owner, 'wall id missing or equal to the room bid')
      -- the wall's axis: a step along it keeps the door on the same wall
      rl.step = (w.p1.x ~= w.p2.x) and { x = 1, y = 0, z = 0 } or { x = 0, y = 0, z = 1 }
      out.wall = tostring(rl.owner) .. '/' .. tostring(rl.wall_id)
      out.axis = rl.step.x == 1 and 'x' or 'z'
      local f = _cmd('add_fixture_command', rl.building, rl.owner, DOOR, false, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 1 }, rl.wall_id, 0)
      rl.fbid = f and f.structure_bid
      assert(rl.fbid, 'no fixture bid from add_fixture_command')
      out.fixture = tostring(rl.fbid)
      _door_state(out)
      rl.origin0 = out.door_origin
      log:always('V153REAL carrier: building %s room %s wall %s door %s origin %s axis %s', out.building, tostring(rl.room), out.wall, out.fixture,
         out.door_origin, out.axis)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.move(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(rl.fbid, 'no carrier; real_setup first')
      local sign = (tonumber(arg and arg.sign) or 1) >= 0 and 1 or -1
      local fd = _door()
      local room = stonehearth.building:get_data(rl.owner)
      local ro, fo, dir = room:get_origin(), fd:get_origin(), fd:get_direction()
      local pos = { x = ro.x + fo.x + sign * rl.step.x, y = ro.y + fo.y, z = ro.z + fo.z + sign * rl.step.z }
      local normal = { x = dir.x, y = dir.y, z = dir.z }
      local c0 = C().snapshot()
      local n0 = #C()._rows
      local Cm = C()
      Cm._in_cell = true
      local okC, errC = pcall(_cmd, 'displace_fixture_command', rl.building, rl.fbid, rl.owner, pos, normal, rl.wall_id)
      Cm._in_cell = false
      assert(okC, tostring(errC))
      _deltas(out, c0)
      local row = Cm._rows[#Cm._rows]
      if row and #Cm._rows > n0 then
         out.row_class = row.class
         out.row_normalized, out.row_private, out.row_eligible = row.normalized, row.private, row.eligible
         out.row_mutated, out.row_added, out.row_rooms, out.row_walls = row.mutated, row.added, row.rooms, row.walls
         out.row_us = math.floor(row.us)
         out.row_add_us = math.floor(row.add_us)
      end
      _door_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V153CELL move ok=%d calls=%s same_owner=%s normalized=%s private=%s eligible=%s wm_adds=%s rooms=%s door=%s sub_same=%s err=%s', out.ok_n,
      tostring(out.d_calls), tostring(out.d_same_owner), tostring(out.d_normalized), tostring(out.d_private), tostring(out.d_eligible),
      tostring(out.d_wallmap_adds), tostring(out.d_rebuild_room), tostring(out.door_origin), tostring(out.door_sub_same_n), out.err)
   return out
end

function CELL.undo(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local n = tonumber(arg and arg.n) or 1
      local c0 = C().snapshot()
      for _ = 1, n do stonehearth.building:undo(rl.building) end
      _deltas(out, c0)
      _door_state(out)
      out.restored_n = (out.door_origin == rl.origin0) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V153CELL undo ok=%d door=%s restored=%s err=%s', out.ok_n, tostring(out.door_origin), tostring(out.restored_n), out.err)
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      out.census_live_n = _live()
      _door_state(out)
      out.origin0 = rl.origin0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0, cleanup_err = '' }
   local ok, err = pcall(function()
      pcall(function() C()._in_cell = false end)
      if rl.building then
         pcall(function() stonehearth.building:destroy_building(rl.building) end)
         out.building_left_n = stonehearth.building:get_building(rl.building) and 1 or 0
         if out.building_left_n == 0 then out.destroyed_n = 1 end
      end
   end)
   rl = {}
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V153CELL cleanup ok=%d destroyed=%d err=%s', out.ok_n, out.destroyed_n, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v153_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d91e7a42
