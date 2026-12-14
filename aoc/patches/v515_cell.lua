--[[
   V-515 real carrier on demand (route aoc:drive_v515 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A disposable 12 x 1 x 3 road through the real command path with one lantern on
   each future fragment (local origins on top of the slab), then a hole through the middle via add_hole_command --
   the HoleTool's own server path (BuildingService:add_hole_command -> mutation_utils._add_hole -> RoadData:add_hole
   -> the file-local _reflow_blocks). Exactly one lantern lands on the NEW fragment: stock moves it to world 2L, the
   fix keeps it at its real world position O + L. Readings per fixture: owner bid, local origin, world origin
   (BuildingData:get_world_origin), identity kept, moved flag; then undo and cleanup. Cell splits run under
   V515._in_cell (cell_moved), never the receipt.
     real_setup{dx,dz}   building, road, two lanterns; snapshot of local/world origins
     real_split          add_hole_command through the middle of the road
     real_undo           stonehearth.building:undo
     real_state          readings
     real_cleanup        destroy the building
     real_find{building,road,fa,fb,fa_w0,fb_w0,fa_l0,fb_l0}  the load half: resolve a saved carrier by id; the
                         pre-split origins come from the save's sidecar
   real_setup also reports the hole's corners, so a delivery can send the same hole through the page's RPC.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v515_cell'))
local Point3 = _radiant.csg.Point3

local ROAD_BRUSH = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
-- A floor-standing fixture with the UP direction: FixtureData:get_support_bounds (:256-265) is the bounds shifted by
-- -direction minus the bounds, i.e. the slice "behind" the fixture along its direction. batch244: a lantern with
-- direction (0,0,1) needed support at z-1 (a wall) and both fixtures were dropped by the split; with (0,1,0) the
-- support is the slab under the chair (the finding's own carrier is a supported chair on the new fragment).
local FIXTURE = 'stonehearth:furniture:wooden_chair'
local UP = { x = 0, y = 1, z = 0 }
local SESSION = { player_id = 'player_1' }

local rl = {}

local function _module()
   local V = require 'patches.v515_roadreflow'
   assert(type(V) == 'table', 'v515 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v515_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v515_' .. k] = v end end
   out.v515_in_cell_n = V._in_cell and 1 or 0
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

local function _p3(p) return Point3(p.x, p.y, p.z) end

local function _fixture_state(out, tag, bid)
   local BS = stonehearth.building
   local ok, d = pcall(function() return BS:has_data(bid) and BS:get_data(bid) or nil end)
   if not ok or not d then
      out[tag .. '_exists_n'] = 0
      return
   end
   out[tag .. '_exists_n'] = 1
   out[tag .. '_owner'] = tostring(d.owner_bid)
   out[tag .. '_local'] = _xyz(d:get_origin())
   local okw, w = pcall(function() return d:get_world_origin() end)
   out[tag .. '_world'] = okw and _xyz(w) or ('err:' .. tostring(w))
   out[tag .. '_moved_n'] = (d.owner_bid ~= rl.road) and 1 or 0
   local w0, l0 = rl.world0[bid], rl.local0[bid]
   out[tag .. '_world_kept_n'] = (okw and w0 and _xyz(w) == _xyz(w0)) and 1 or 0
   out[tag .. '_world_is_twice_local_n'] = (okw and l0 and _xyz(w) == _xyz(l0 + l0)) and 1 or 0
end

local function _state(out)
   out.road_exists_n = stonehearth.building:has_data(rl.road) and 1 or 0
   if out.road_exists_n == 1 then
      local road = stonehearth.building:get_data(rl.road)
      local n = 0
      for _ in pairs(road.fixtures or {}) do n = n + 1 end
      out.road_fixtures_n = n
      out.road_world = _xyz(road:get_world_origin())
   end
   _fixture_state(out, 'fa', rl.fa)
   _fixture_state(out, 'fb', rl.fb)
   local moved = {}
   if out.fa_moved_n == 1 then moved[#moved + 1] = 'fa' end
   if out.fb_moved_n == 1 then moved[#moved + 1] = 'fb' end
   out.moved = table.concat(moved, '+')
   out.moved_n = #moved
   local m = moved[1]
   if #moved == 1 then
      out.moved_owner = out[m .. '_owner']
      out.moved_local = out[m .. '_local']
      out.moved_world = out[m .. '_world']
      out.moved_world0 = _xyz(rl.world0[m == 'fa' and rl.fa or rl.fb])
      out.moved_world_kept_n = out[m .. '_world_kept_n']
      out.moved_world_is_twice_local_n = out[m .. '_world_is_twice_local_n']
      local other = (m == 'fa') and 'fb' or 'fa'
      out.other_retained_n = (out[other .. '_exists_n'] == 1 and out[other .. '_moved_n'] == 0 and out[other .. '_world_kept_n'] == 1) and 1 or 0
   end
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      local BS = stonehearth.building
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or 30), o.z + (tonumber(arg and arg.dz) or 30))
      local x, y, z = base.x, base.y, base.z
      rl.base = base
      rl.building = BS:_create_new_building('player_1')
      out.building = tostring(rl.building)
      local RD = radiant.mods.require('stonehearth.lib.building.road_data')
      out.wrapped_n = rawget(RD, '_aoc_v515') and 1 or 0
      local r = _cmd('add_road_command', rl.building, { x = x, y = y, z = z }, { x = x + 12, y = y + 1, z = z + 3 }, ROAD_BRUSH, { x = 0, y = 1, z = 0 })
      rl.road = r and r.structure_bid
      assert(rl.road, 'no road bid from add_road_command')
      out.road = tostring(rl.road)
      -- one lantern on each side of the future hole (local x 2 and 9, on top of the slab); quality/sub-bid false
      local fa = _cmd('add_fixture_command', rl.building, rl.road, FIXTURE, false, { x = 2, y = 1, z = 1 }, UP, false, 0)
      local fb = _cmd('add_fixture_command', rl.building, rl.road, FIXTURE, false, { x = 9, y = 1, z = 1 }, UP, false, 0)
      rl.fa, rl.fb = fa and fa.structure_bid, fb and fb.structure_bid
      assert(rl.fa and rl.fb, 'no fixture bids')
      out.fa, out.fb = tostring(rl.fa), tostring(rl.fb)
      rl.world0, rl.local0 = {}, {}
      for _, bid in ipairs({ rl.fa, rl.fb }) do
         local d = BS:get_data(bid)
         rl.world0[bid] = _p3(d:get_world_origin())
         rl.local0[bid] = _p3(d:get_origin())
      end
      local road = BS:get_data(rl.road)
      out.fa_in_road_n = road.fixtures[rl.fa] and 1 or 0
      out.fb_in_road_n = road.fixtures[rl.fb] and 1 or 0
      pcall(function()
         local d = BS:get_data(rl.fb)
         local b = d:get_support_bounds():translated(d:get_origin())
         out.fb_support = _xyz(b.min) .. '>' .. _xyz(b.max)
      end)
      rl.hole = { min = { x = x + 5, y = y, z = z }, max = { x = x + 7, y = y + 1, z = z + 3 } }
      out.hole_min, out.hole_max = _xyz(rl.hole.min), _xyz(rl.hole.max)
      rl.counters0 = {}
      for k, v in pairs(V.counters) do rl.counters0[k] = v end
      _state(out)
      _counters(out)
      out.base = tostring(base)
      log:always('V515REAL carrier: building %s road %s at %s lanterns %s/%s world %s/%s', out.building, out.road, _xyz(road:get_origin()), out.fa, out.fb, out.fa_world, out.fb_world)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_split(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building and rl.road, 'no carrier armed')
      local V = _module()
      local bids = {}
      bids[tostring(rl.road)] = true
      V._in_cell = true
      local oks, errs = pcall(function() _cmd('add_hole_command', rl.building, bids, rl.hole) end)
      V._in_cell = false
      assert(oks, tostring(errs))
      _state(out)
      _counters(out)
      for k, v in pairs(V.counters) do out['d_' .. k] = v - (rl.counters0[k] or 0) end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_undo(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building, 'no carrier armed')
      stonehearth.building:undo(rl.building)
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _parse(s)
   local x, y, z = tostring(s or ''):match('^(-?%d+),(-?%d+),(-?%d+)$')
   assert(x, 'bad point ' .. tostring(s))
   return Point3(tonumber(x), tonumber(y), tonumber(z))
end

-- The load half of the save/load leg (G-962): the saved building and chairs resolved by id in the fresh VM.
function CELL.real_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      local BS = stonehearth.building
      rl.building = tonumber(arg and arg.building)
      rl.road, rl.fa, rl.fb = tonumber(arg and arg.road), tonumber(arg and arg.fa), tonumber(arg and arg.fb)
      out.building_n = (rl.building and BS:get_building(rl.building)) and 1 or 0
      assert(out.building_n == 1, 'saved building not found')
      local RD = radiant.mods.require('stonehearth.lib.building.road_data')
      out.wrapped_n = rawget(RD, '_aoc_v515') and 1 or 0
      rl.world0 = { [rl.fa] = _parse(arg.fa_w0), [rl.fb] = _parse(arg.fb_w0) }
      rl.local0 = { [rl.fa] = _parse(arg.fa_l0), [rl.fb] = _parse(arg.fb_l0) }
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
   assert(type(f) == 'function' and cmd ~= 'drive', 'v515_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90e7a289
