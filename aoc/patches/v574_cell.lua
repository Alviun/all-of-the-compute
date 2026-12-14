--[[
   V-574 real carrier on demand (route aoc:drive_v574 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The live MiningService:get_block_to_mine (shipped in the control leg, the fix in
   the fix leg) is asked for a real two-block mining zone whose nearest block in zone-local terms is unambiguous:
   at a terrain step where the block WEST of a standable point sits at the worker's own level (local distance 1)
   and the ground block EAST lies one deeper (local distance sqrt 2). Because the zone's origin is the region's
   minimum corner, the nearest block carries the SMALLER local coordinates, which is exactly the case the shipped
   world/local mix ranks last whenever the world position is large: the shipped body picks the farther east block,
   the fix picks the west one. Each probe creates the zone (dig_region with merging disabled), asks the live body,
   computes both selections with the module's replica (shipped = measured against the world position, local = the
   fix) and destroys the zone in the same call, so no real miner ever touches it. Several probes at different step
   spots around the village give the "same local configuration at different world positions" arm.
     real_probe{radius,seed}   find a step spot, create the zone, ask, record, destroy (one RPC)
     real_cleanup              destroy anything a failed probe left behind
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local fx = { zones = {}, used = {}, added = {} }

local function _module()
   local V = require 'patches.v574_local_nearest'
   assert(type(V) == 'table', 'v574 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v574_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v574_' .. k] = v end end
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

local function _top(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return on
end

local function _p(pt) return pt and string.format('%d,%d,%d', pt.x, pt.y, pt.z) or 'nil' end

-- A standable point P whose west neighbour column tops one block higher (a terrain block at P.y) and whose east
-- neighbour tops at the same level (its ground block at P.y-1); the search walks outward from the origin.
local function _find_step(radius, seed)
   local o = _origin()
   local start = tonumber(seed) or 0
   for r = 6 + start, radius do
      for dx = -r, r do
         for _, dz in ipairs({ -r, r }) do
            local x, z = o.x + dx, o.z + dz
            local key = x .. ',' .. z
            if not fx.used[key] then
               local p = _top(x, z)
               local w = p and _top(x - 1, z)
               local e = p and _top(x + 1, z)
               if p and w and e and w.y == p.y + 1 and e.y == p.y then
                  fx.used[key] = true
                  return p, o
               end
            end
         end
      end
      for dz = -r + 1, r - 1 do
         for _, dx in ipairs({ -r, r }) do
            local x, z = o.x + dx, o.z + dz
            local key = x .. ',' .. z
            if not fx.used[key] then
               local p = _top(x, z)
               local w = p and _top(x - 1, z)
               local e = p and _top(x + 1, z)
               if p and w and e and w.y == p.y + 1 and e.y == p.y then
                  fx.used[key] = true
                  return p, o
               end
            end
         end
      end
   end
   return nil, o
end

-- The positively bound form (G-957): flat ground has no natural step, so the cell makes one. Near origin+{dx,dz} it
-- takes a standable P whose west and east columns top at P's level and whose 3x1x2 air strip holds no entity, and
-- adds one terrain block (the ground's own tag) WEST of P at P's level. The probe removes that block again before it
-- returns.
local function _make_step(dx, dz)
   local o = _origin()
   -- batch300 v300a: +-20 had no flat, empty strip within 4 blocks of dz; search dz +-24 and x toward the far side
   -- (+x spots stay +x, -x spots stay -x, so the discriminating side is kept)
   local step = dx >= 0 and 1 or -1
   for k = 0, 48 * 7 - 1 do
      local zi = k % 49
      local x = o.x + dx + step * math.floor(k / 49)
      local z = o.z + dz + (zi % 2 == 0 and zi / 2 or -(zi + 1) / 2)
      local p = _top(x, z)
      local w = p and _top(x - 1, z)
      local e = p and _top(x + 1, z)
      if p and w and e and w.y == p.y and e.y == p.y and not fx.used[x .. ',' .. z] then
         local strip = Cube3(Point3(x - 1, p.y, z), Point3(x + 2, p.y + 2, z + 1))
         local busy = 0
         for _, ent in pairs(radiant.terrain.get_entities_in_cube(strip)) do
            if ent:get_id() ~= radiant._root_entity_id then busy = busy + 1 end
         end
         if busy == 0 then
            local west = Point3(x - 1, p.y, z)
            local tag = radiant.terrain.get_block_tag_at(Point3(x - 1, p.y - 1, z))
            assert(tag, 'no ground tag under ' .. _p(west))
            radiant.terrain.add_point(west, tag)
            fx.used[x .. ',' .. z] = true
            fx.added[#fx.added + 1] = west
            local p2 = _top(x, z)
            local w2 = _top(x - 1, z)
            assert(p2 and p2.y == p.y and w2 and w2.y == p.y + 1, 'added step did not read back at ' .. _p(west))
            return p, o
         end
      end
   end
   return nil, o
end

local function _remove_added()
   local n = 0
   for i = #fx.added, 1, -1 do
      if pcall(radiant.terrain.subtract_point, fx.added[i]) then
         n = n + 1
         table.remove(fx.added, i)
      end
   end
   return n
end

function CELL.real_probe(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local V = _module()
      local p, o
      if arg and arg.dx ~= nil then
         p, o = _make_step(tonumber(arg.dx) or 0, tonumber(arg.dz) or 0)
         out.made_step_n = p and 1 or 0
         assert(p, 'no flat, empty 3x1 site near offset ' .. tostring(arg.dx) .. ',' .. tostring(arg.dz))
      else
         local radius = tonumber(arg and arg.radius) or 40
         p, o = _find_step(radius, arg and arg.seed)
         assert(p, 'no terrain step (west +1, east level) within ' .. radius .. ' of the origin')
      end
      out.origin = _p(o)
      out.from = _p(p)
      local west = Point3(p.x - 1, p.y, p.z)        -- the raised block at the worker's level: local distance 1
      local east = Point3(p.x + 1, p.y - 1, p.z)    -- the ground block one deeper: local distance sqrt 2
      local region = Region3()
      region:add_cube(Cube3(west, west + Point3(1, 1, 1)))
      region:add_cube(Cube3(east, east + Point3(1, 1, 1)))
      local zone = stonehearth.mining:dig_region('player_1', region, nil, { disable_merging = true })
      assert(zone and zone:is_valid(), 'dig_region returned no zone')
      fx.zones[#fx.zones + 1] = zone
      -- the destination region normally fills from the region trace on a later frame; force it now (public API)
      zone:add_component('stonehearth:mining_zone'):update_destination(true)
      local location = radiant.entities.get_world_grid_location(zone)
      out.zone = tostring(zone)
      out.location = _p(location)
      local dest = zone:add_component('destination'):get_region():get()
      out.dest_blocks = dest:get_area()
      out.dest_has_west_n = dest:contains(west - location) and 1 or 0
      out.dest_has_east_n = dest:contains(east - location) and 1 or 0
      local svc = stonehearth.mining
      V._cell_active = true
      local live, live_res = svc:get_block_to_mine(p, zone)
      V._cell_active = false
      local shipped = V._select(svc, p, zone, false, false)
      local local_pick = V._select(svc, p, zone, false, true)
      out.live = _p(live)
      out.shipped = _p(shipped)
      out.local_pick = _p(local_pick)
      out.live_is_west_n = (live and live == west) and 1 or 0
      out.live_is_east_n = (live and live == east) and 1 or 0
      out.local_is_west_n = (local_pick and local_pick == west) and 1 or 0
      out.shipped_is_east_n = (shipped and shipped == east) and 1 or 0
      out.live_eq_local_n = (live and local_pick and live == local_pick) and 1 or 0
      out.live_eq_shipped_n = (live and shipped and live == shipped) and 1 or 0
      out.d_live = live and V._local_dist_sq(live, p, location) or -1
      out.d_shipped = shipped and V._local_dist_sq(shipped, p, location) or -1
      out.d_local = local_pick and V._local_dist_sq(local_pick, p, location) or -1
      -- world contracts of the live answer: a zone block, the worker adjacent to it, the reservation a world column
      out.live_in_dest_n = (live and dest:contains(live - location)) and 1 or 0
      out.live_adjacent_n = (live and svc:get_adjacent_for_destination_block(live):contains(p)) and 1 or 0
      out.live_reserved_n = (live and live_res and live_res:contains(live)) and 1 or 0
      out.live_below_worker_n = (live and live.x == p.x and live.z == p.z and live.y < p.y) and 1 or 0
      -- teardown in the same call: no real miner ever sees the zone
      radiant.entities.destroy_entity(zone)
      out.zone_gone_n = (not zone:is_valid()) and 1 or 0
      table.remove(fx.zones)
      out.restored = _remove_added()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then
      out.err = tostring(err)
      out.restored = _remove_added()
   end
   return out
end

function CELL.real_cleanup()
   local out = { ok_n = 0, destroyed = 0 }
   pcall(function()
      for _, z in ipairs(fx.zones) do
         if z:is_valid() then pcall(radiant.entities.destroy_entity, z); out.destroyed = out.destroyed + 1 end
      end
      local okm, V = pcall(_module)
      if okm and V then V._cell_active = false end
      out.restored = _remove_added()
      _counters(out)
   end)
   fx = { zones = {}, used = {}, added = {} }
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v574_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5aec1a1f
