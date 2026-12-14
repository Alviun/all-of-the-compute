--[[
   V-363/V-364 natural delivery fixture, server half (route aoc:drive_v1365 via call_handlers/cell_dispatch_handler.lua,
   pseudo-id 1365; gated by mods.aoc.drive_rpc; harness only). It lays out a fixture and nothing else: two disposable
   citizens of player_1 promoted to footman near the town (ACE's combat job adds each to the population's party_1) and
   terrain points for a defend banner and two patrol banners. Every product step -- the party defend command, member
   removal and re-adding, patrol banner creation and placement, the military mode and selection -- goes through the
   page's normal RPC exactly as the UI sends it; no product cell flag is set.

   'setup'   -> the citizens' ids, party_1's entity id, and the points
   'state'   -> party_1 membership of each citizen and each citizen's leash zone id
   'cleanup' -> the citizens leave party_1 and are destroyed; every created object is accounted
   'item' {uri} / 'item_cleanup' -> (V-680/V-681 delivery) one item of player_1 placed on the ground near the town, so
               the real inventory tracker reports a change to any open item palette; destroyed afterwards
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local fx = nil
local items = {}

local function _valid(e)
   local ok, v = pcall(function() return e and e:is_valid() end)
   return ok and v == true
end

local function _party1()
   local pop = stonehearth.population:get_population('player_1')
   return pop and pop:get_party_by_name('party_1') or nil
end

local function _member_of(party, e)
   local ok, r = pcall(function()
      local pc = party:get_component('stonehearth:party')
      return pc and pc:get_members()[e:get_id()] ~= nil
   end)
   return ok and r == true
end

local function _p(pt) return { x = pt.x, y = pt.y, z = pt.z } end

function CELL.drive(cmd, arg)
   if cmd == 'setup' then
      assert(fx == nil, 'fixture already set up')
      local pop = stonehearth.population:get_population('player_1')
      assert(pop, 'no player_1 population')
      local anchor
      for _, c in pop:get_citizens():each() do
         local loc = radiant.entities.get_world_grid_location(c)
         if loc then anchor = loc; break end
      end
      assert(anchor, 'no placed citizen to anchor the fixture')
      local function ground(dx, dz)
         return radiant.terrain.get_point_on_terrain(Point3(anchor.x + dx, 0, anchor.z + dz))
      end
      fx = { citizens = {}, ids = {} }
      for i = 1, 2 do
         local c = pop:create_new_citizen()
         assert(c, 'citizen not created')
         fx.citizens[#fx.citizens + 1] = c
         fx.ids[#fx.ids + 1] = c:get_id()
         radiant.terrain.place_entity(c, ground(3 + i, 3))
         c:add_component('stonehearth:job'):promote_to('stonehearth:jobs:footman')
      end
      local party = _party1()
      return { ids = fx.ids, party = party and party:get_id() or -1,
               -- defend2 lies ~42 voxels from defend, so B's own marker cannot touch the party zone's supported
               -- region (in cells_fix 151231 the old zone's redraw after B left was a real rebuild, cause unbound)
               defend = _p(ground(9, 9)), defend2 = _p(ground(48, -4)), banner1 = _p(ground(-8, 2)), banner2 = _p(ground(-8, 10)),
               in_party = (party and _member_of(party, fx.citizens[1]) and _member_of(party, fx.citizens[2])) and 1 or 0 }
   elseif cmd == 'state' then
      assert(fx, 'not set up')
      local party = _party1()
      local out = { members = 0, leashed = 0, zone_a = -1, zone_b = -1, old_registered = -1, old_valid = 0 }
      for i, c in ipairs(fx.citizens) do
         if party and _member_of(party, c) then out.members = out.members + 1 end
         local ok, z = pcall(function()
            local cs = c:get_component('stonehearth:combat_state')
            local leash = cs and cs:get_leash_data()
            return leash and leash.defense_zone and leash.defense_zone:get_id() or nil
         end)
         if ok and z then
            out.leashed = out.leashed + 1
            out.zone = z
            if i == 1 then out.zone_a = z else out.zone_b = z end
         end
      end
      -- (G-1132 V-363 carrier) the remembered party zone: still valid, and how many entities it has registered
      if type(arg) == 'table' and tonumber(arg.zone) then
         local zone = radiant.entities.get_entity(tonumber(arg.zone))
         if zone and zone:is_valid() then
            out.old_valid = 1
            local okR, n, list = pcall(function()
               local dz = zone:get_component('stonehearth:defense_zone')
               local ids = {}
               for id in pairs(dz._sv.registered_entities) do ids[#ids + 1] = tonumber(id) or -1 end
               table.sort(ids)
               return #ids, table.concat(ids, ',')
            end)
            if okR then out.old_registered = n; out.old_ids = list end
         end
      end
      return out
   elseif cmd == 'cleanup' then
      if not fx then return { destroyed = 0, still = 0, removed = 0 } end
      local party = _party1()
      local out = { destroyed = 0, still = 0, removed = 0, already_invalid = 0 }
      for _, c in ipairs(fx.citizens) do
         if _valid(c) then
            if party and _member_of(party, c) then
               pcall(function() party:get_component('stonehearth:party'):remove_member(c:get_id()) end)
               out.removed = out.removed + 1
            end
            pcall(function() radiant.entities.destroy_entity(c) end)
            if _valid(c) then out.still = out.still + 1 else out.destroyed = out.destroyed + 1 end
         else
            out.already_invalid = out.already_invalid + 1
         end
      end
      fx = nil
      return out
   elseif cmd == 'item' then
      local uri = type(arg) == 'table' and arg.uri or 'stonehearth:resources:wood:oak_log'
      local pop = stonehearth.population:get_population('player_1')
      local anchor
      for _, c in pop:get_citizens():each() do
         local loc = radiant.entities.get_world_grid_location(c)
         if loc then anchor = loc; break end
      end
      assert(anchor, 'no placed citizen to anchor the item')
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      items[#items + 1] = e
      local dx, dz = tonumber(type(arg) == 'table' and arg.dx) or 2, tonumber(type(arg) == 'table' and arg.dz) or -3
      local at = radiant.terrain.get_point_on_terrain(Point3(anchor.x + dx, 0, anchor.z + dz))
      if type(arg) == 'table' and arg.exact then
         -- the root itself, as a placed object (place_entity puts an entity_forms item's ICONIC form in the world and
         -- leaves the root without a parent -- the V-286 garland had no client render entity for that reason)
         radiant.terrain.place_entity_at_exact_location(e, at, { force_iconic = false })
      else
         radiant.terrain.place_entity(e, at)
      end
      local parent = e:get_component('mob') and e:get_component('mob'):get_parent()
      return { id = e:get_id(), uri = uri, count = #items, parent = parent and parent:get_id() or -1,
               loc = tostring(radiant.entities.get_world_grid_location(e)) }
   elseif cmd == 'item_cleanup' then
      local out = { destroyed = 0, still = 0 }
      for _, e in ipairs(items) do
         if _valid(e) then pcall(function() radiant.entities.destroy_entity(e) end) end
         if _valid(e) then out.still = out.still + 1 else out.destroyed = out.destroyed + 1 end
      end
      items = {}
      return out
   end
   error('unknown command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ccaca930
