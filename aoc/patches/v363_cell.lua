--[[
   V-363 native pair, server half (aoc:drive_v363 via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only). Module under test: patches/v363_fix.lua (client renderer).

   Disposable defense zones on real terrain points beside a player_1 citizen, made through the stock
   CombatService:set_defense_zone_leash (stonehearth:defense_zone, visualization on), so the client creates the real
   DefenseZoneRenderer and its ZoneRenderer. A zone set up with hud = true also gets the component's own
   set_force_hud_view(true) before the client sees it, so its designation node is drawn (DefenseZoneRenderer reads
   force_hud_view at initialize); a plain zone draws no designation node outside the HUD view. Member churn goes through
   the component's own register_entity / unregister_entity, which mark its datastore changed: the client renderer's
   _update then calls set_region with an identical region -- the carrier V-363 skips.
     'setup' {range, hud}  one zone + four disposable member entities; returns the zone id, its location and slot k
     'churn' {k, i}        on zone slot k: register (odd i) or unregister (even i) of member ((i-1) % 4) + 1
     'cleanup'             destroys every zone and member; confirms each is invalid
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local PLAYER = 'player_1'
local st = { zones = {} }

local function anchor_point(k)
   local pop = stonehearth.population:get_population(PLAYER)
   assert(pop, 'no player_1 population')
   for _, c in pop:get_citizens():each() do
      local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if p then return Point3(p.x + 4 + 14 * (k - 1), p.y, p.z + 4) end
   end
   error('no placed player_1 citizen')
end

local function make(uri, at)
   local e = radiant.entities.create_entity(uri, { owner = PLAYER })
   radiant.entities.set_player_id(e, PLAYER)
   if at then radiant.terrain.place_entity(e, at) end
   return e
end

function CELL.drive(cmd, arg)
   arg = arg or {}
   if cmd == 'setup' then
      local k = #st.zones + 1
      -- placed first: create_leash reads the zone's world location; everything below happens in this one server call,
      -- before the client sees the entity, so its renderer initializes with the final force_hud_view
      local zone = make('stonehearth:object:transient', anchor_point(k))
      local hud = arg.hud == true or arg.hud == 1
      stonehearth.combat:set_defense_zone_leash(zone, tonumber(arg.range) or 5, true)
      local dz = zone:get_component('stonehearth:defense_zone')
      if hud then dz:set_force_hud_view(true) end
      local members = {}
      for i = 1, 4 do members[i] = make('stonehearth:object:transient', nil) end
      st.zones[k] = { zone = zone, members = members }
      local loc = radiant.entities.get_world_grid_location(zone)
      return { k = k, zone_id = zone:get_id(), x = loc and loc.x or 0, y = loc and loc.y or 0, z = loc and loc.z or 0,
               range = dz and dz:get_range() or -1, hud = hud and 1 or 0 }
   elseif cmd == 'churn' then
      local z = st.zones[tonumber(arg.k) or 1]
      assert(z, 'no zone slot ' .. tostring(arg.k))
      local i = tonumber(arg.i) or 1
      local m = z.members[((i - 1) % 4) + 1]
      local dz = z.zone:get_component('stonehearth:defense_zone')
      if i % 2 == 1 then dz:register_entity(m) else dz:unregister_entity(m) end
      local count = 0
      for _ in pairs(dz:get_data().registered_entities or {}) do count = count + 1 end
      return { i = i, registered = count }
   elseif cmd == 'cleanup' then
      local destroyed, still = 0, 0
      for _, z in ipairs(st.zones) do
         local all = { z.zone }
         for _, m in ipairs(z.members) do all[#all + 1] = m end
         for _, e in ipairs(all) do
            if e:is_valid() then radiant.entities.destroy_entity(e) end
            if e:is_valid() then still = still + 1 else destroyed = destroyed + 1 end
         end
      end
      st = { zones = {} }
      return { destroyed = destroyed, still = still }
   end
   error('unknown command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 61417b4c
