--[[
   V-796 mining-ladder census cell (route aoc:drive_v796 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only; observation only). Steam report 2026-10-22 (Cyber): ladders are not removed after
   a mining task when a ladder already stood on the corner edge of the mining zone. The layout is laid by the harness:
   a 3x3 pit five blocks deep on flat ground, a player ladder in its north-west corner built through the build
   service's own create_ladder_command form (request_ladder_to with user_removable, then insta_build), and a 3x3x8
   mining zone under the pit floor (dig_region, no merging) whose corner column is the ladder's. The town's workers
   then mine it for real; ACE's mining zone adds its ladders as it goes and removes them when the zone is gone.
     setup{dx,dz}   pit, player ladder, mining zone; census
     state          zone, its ladder handles, and every ladder builder within the site: base, handles, user
                    extension, desired and actual height, build mode
     cleanup        zone and fixture ladders destroyed (terrain is not restored)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v796_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local fx = {}

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(x, z)
   local on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _flat_site(o, dx0, dz0)
   for ring = 0, 5 do
      for _, d in ipairs({ { 0, 0 }, { -8, 0 }, { 8, 0 }, { 0, -8 }, { 0, 8 } }) do
         if ring > 0 or (d[1] == 0 and d[2] == 0) then
            local x, z = o.x + dx0 + d[1] * ring, o.z + dz0 + d[2] * ring
            local c = _ground(x, z)
            local flat = true
            for ix = -3, 3 do
               for iz = -3, 3 do
                  if _ground(x + ix, z + iz).y ~= c.y then flat = false end
               end
            end
            if flat then
               local area = Cube3(Point3(x - 3, c.y - 10, z - 3), Point3(x + 4, c.y + 3, z + 4))
               local busy = 0
               for _, e in pairs(radiant.terrain.get_entities_in_cube(area)) do
                  if e:get_id() ~= radiant._root_entity_id then busy = busy + 1 end
               end
               if busy == 0 then return c end
            end
         end
      end
   end
   error('no flat, empty 7x7 site near the landing location')
end

local function _builders()
   local lm = stonehearth.build._sv.ladder_manager
   return lm and lm._sv.ladder_builders or {}
end

local function _census(out)
   local c = fx.c
   out.zone_valid_n = (fx.zone and fx.zone:is_valid()) and 1 or 0
   if out.zone_valid_n == 1 then
      local zc = fx.zone:get_component('stonehearth:mining_zone')
      out.zone_area = zc:get_region():get():get_area()
      out.zone_handles = zc._sv._ladder_handles and #zc._sv._ladder_handles or 0
   else
      out.zone_area = 0
      out.zone_handles = -1
   end
   local parts, n, with_rungs = {}, 0, 0
   for key, b in pairs(_builders()) do
      local base = b._sv.base
      if base and math.abs(base.x - c.x) <= 3 and math.abs(base.z - c.z) <= 3 and base.y >= c.y - 16 and base.y <= c.y + 2 then
         n = n + 1
         local ladder = b._sv.ladder
         local valid = ladder and ladder:is_valid()
         local desired, actual = -1, -1
         pcall(function()
            desired = ladder:get_component('stonehearth:ladder'):get_desired_height()
            actual = ladder:get_component('vertical_pathing_region'):get_region():get():get_area()
         end)
         if actual > 0 then with_rungs = with_rungs + 1 end
         local owners = {}
         for _, h in ipairs(b._sv.ladder_handles or {}) do
            local to = h.get_climb_to and h:get_climb_to()
            owners[#owners + 1] = (h == b._sv.user_extension_handle and 'U' or 'Z') .. '@' .. tostring(to and to.y)
         end
         parts[#parts + 1] = string.format('lb%s base=%d,%d,%d handles=%d[%s] user_ext=%d removal=%s desired=%d actual=%d mode=%s ladder=%s',
            tostring(b._sv.id), base.x - c.x, base.y - c.y, base.z - c.z, #(b._sv.ladder_handles or {}), table.concat(owners, ','),
            b._sv.user_extension_handle and 1 or 0, tostring(b._sv.user_requested_removal), desired, actual,
            tostring(b._sv._build_mode), valid and tostring(ladder:get_id()) or 'gone')
      end
   end
   out.builders = n
   out.builders_with_rungs = with_rungs
   out.census = table.concat(parts, ' | ')
   out.player_builder_n = (fx.player_builder and fx.player_builder._sv.ladder and fx.player_builder._sv.ladder:is_valid()) and 1 or 0
end

function CELL.setup(arg)
   assert(fx.c == nil, 'carrier already armed; cleanup first')
   local o = _origin()
   local c = _flat_site(o, tonumber(arg and arg.dx) or 26, tonumber(arg and arg.dz) or 18)
   fx.c = c
   local out = { site = tostring(c) }
   -- the existing pit: 3x3, five deep; its floor is standable at c.y - 5
   radiant.terrain.subtract_region(Region3(Cube3(Point3(c.x - 1, c.y - 5, c.z - 1), Point3(c.x + 2, c.y, c.z + 2))))
   -- the player's ladder in the north-west corner against the west wall (create_ladder_command's form)
   local h = stonehearth.build:request_ladder_to('player_1', Point3(c.x - 1, c.y - 1, c.z - 1), Point3(1, 0, 0),
      { user_removable = true, category = 'common' })
   fx.player_handle = h
   fx.player_builder = h and h:get_builder()
   assert(fx.player_builder, 'player ladder request gave no builder')
   fx.player_builder:insta_build()
   -- the mining zone under the pit floor; its north-west corner column is the ladder's. ACE plans mining ladders only
   -- for a zone taller than 4 (ace_mining_zone_component.lua:64-66) and a column taller than the reach (:433), so the
   -- default depth is 8 (batch15: a 4-deep zone was mined out without any zone ladder)
   local depth = tonumber(arg and arg.depth) or 8
   local cube = Cube3(Point3(c.x - 1, c.y - 5 - depth, c.z - 1), Point3(c.x + 2, c.y - 5, c.z + 2))
   fx.zone = stonehearth.mining:dig_region('player_1', Region3(cube), nil, { disable_merging = true })
   assert(fx.zone and fx.zone:is_valid(), 'dig_region gave no zone')
   out.zone_id = fx.zone:get_id()
   local okA, auto = pcall(function()
      return stonehearth.client_state:get_client_gameplay_setting('player_1', 'stonehearth_ace', 'auto_remove_mining_zone_ladders', true)
   end)
   out.auto_remove = okA and tostring(auto) or 'err'
   _census(out)
   log:always('V796CELL setup site=%s zone=%d builders=%d %s', out.site, out.zone_id, out.builders, out.census)
   return out
end

function CELL.state(arg)
   assert(fx.c, 'no carrier armed')
   local out = {}
   _census(out)
   return out
end

function CELL.cleanup(arg)
   local out = { destroyed_n = 0 }
   if fx.zone and fx.zone:is_valid() then
      pcall(radiant.entities.destroy_entity, fx.zone)
      out.destroyed_n = out.destroyed_n + 1
   end
   if fx.c then
      local c = fx.c
      for _, b in pairs(_builders()) do
         local base = b._sv.base
         if base and math.abs(base.x - c.x) <= 3 and math.abs(base.z - c.z) <= 3 and base.y >= c.y - 16 and base.y <= c.y + 2 then
            if pcall(function() b:destroy_immediately() end) then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
   end
   fx = {}
   log:always('V796CELL cleanup destroyed=%d', out.destroyed_n)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v796_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 943d04e5
