--[[
   Scenario sweep lab endpoints (server; gated by mods.aoc.drive_rpc) for tools/cells/sweep.ps1.
   sweep_citizen  -- the first valid citizen of the caller's player, for the selection / character sheet / promotion tree
                     steps (the reply carries the entity, which the page receives as its object address).
   sweep_raid     -- 'spawn' n goblins with cleavers ~18 blocks from a citizen, each with aggro on a few citizens so
                     the town's own soldiers and the goblins fight through the normal combat path; 'teardown' destroys
                     the spawned goblins that are still there. Creates the goblins NPC player like the game when absent.
   sweep_entities -- one entity of each kind the unit frame shows (citizen, pet, livestock, wild animal, workbench,
                     storage, stockpile, farm, building, placed furniture, tree, crop, door, ladder, monster) for
                     tools/cells/uicensus.ps1's selection steps; read only.
]]

local Point3 = _radiant.csg.Point3
local GOBLIN_URI = 'stonehearth:monsters:goblins:goblin'
local CLEAVER = 'stonehearth:weapons:jagged_cleaver'

local SweepLabHandler = class()
local _raid = {}

local function _gated(response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return false
   end
   return true
end

local function _citizens(player_id, limit)
   local out = {}
   local pop = stonehearth.population:get_population(player_id)
   if pop then
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then
            out[#out + 1] = c
            if #out >= limit then break end
         end
      end
   end
   return out
end

function SweepLabHandler:sweep_citizen(session, response)
   if not _gated(response) then return end
   local c = _citizens(session.player_id, 1)[1]
   if not c then
      response:resolve({ ok_n = 0, err = 'no citizen' })
      return
   end
   response:resolve({ ok_n = 1, entity = c, id = c:get_id() })
end

function SweepLabHandler:sweep_raid(session, response, cmd, n)
   if not _gated(response) then return end
   if cmd == 'teardown' then
      local destroyed = 0
      for _, g in ipairs(_raid) do
         if g:is_valid() then
            radiant.entities.destroy_entity(g)
            destroyed = destroyed + 1
         end
      end
      _raid = {}
      response:resolve({ ok_n = 1, destroyed = destroyed })
      return
   end
   local ok, res = pcall(function()
      local targets = _citizens(session.player_id, 6)
      assert(#targets > 0, 'no citizen to raid')
      local o = radiant.entities.get_world_grid_location(targets[1])
      assert(o, 'citizen has no location')
      if not stonehearth.population:get_population('goblins') then
         stonehearth.player:add_player('goblins', 'stonehearth:kingdoms:goblin', { is_npc = true })
      end
      local count = math.max(1, math.min(tonumber(n) or 8, 20))
      for i = 1, count do
         local g = radiant.entities.create_entity(GOBLIN_URI, { owner = 'goblins' })
         pcall(radiant.entities.equip_item, g, CLEAVER)
         local p = radiant.terrain.get_point_on_terrain(Point3(o.x + 18 + (i % 4), o.y, o.z + math.floor(i / 4)))
         radiant.terrain.place_entity_at_exact_location(g, p)
         for _, t in ipairs(targets) do
            pcall(function() radiant.entities.get_target_table(g, 'aggro'):set_value(t, 10) end)
         end
         _raid[#_raid + 1] = g
      end
      return { ok_n = 1, spawned = count, at = tostring(o) }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- the first entity of each kind, in one pass over the simulation's entities; nothing is changed
local function _classify(e, player_id)
   local owner = radiant.entities.get_player_id(e)
   local mine = owner == player_id
   local uri = e:get_uri() or ''
   local placed = false
   local mob = e:get_component('mob')
   if mob and mob:get_parent() then placed = true end
   if not placed then return nil end
   if mine and e:get_component('stonehearth:pet') then return 'pet' end
   if e:get_component('stonehearth:workshop') and mine then return 'workbench' end
   if e:get_component('stonehearth:stockpile') and mine then return 'stockpile' end
   if e:get_component('stonehearth:storage') and mine then return 'storage' end
   if e:get_component('stonehearth:farmer_field') and mine then return 'farm' end
   if e:get_component('stonehearth:build2:building') and mine then return 'building' end
   if e:get_component('stonehearth:portal') and mine then return 'door' end
   if e:get_component('stonehearth:ladder') then return 'ladder' end
   if e:get_component('stonehearth:crop') then return 'crop' end
   if e:get_component('stonehearth:resource_node') and uri:find('trees', 1, true) then return 'tree' end
   local ai = e:get_component('stonehearth:ai')
   if ai and not e:get_component('stonehearth:job') then
      if mine and uri:find('critters', 1, true) then return 'livestock' end
      if not mine and uri:find('critters', 1, true) then return 'wild_animal' end
      if not mine and uri:find('monsters', 1, true) then return 'monster' end
   end
   if mine and e:get_component('stonehearth:entity_forms') and not ai then return 'furniture' end
   return nil
end

function SweepLabHandler:sweep_entities(session, response)
   if not _gated(response) then return end
   local ok, res = pcall(function()
      local out = { ok_n = 1, kinds = 0 }
      local c = _citizens(session.player_id, 1)[1]
      if c then out.citizen = c; out.kinds = 1 end
      for _, e in pairs(_radiant.sim.get_all_entities()) do
         if e and e:is_valid() then
            local kind = _classify(e, session.player_id)
            if kind and out[kind] == nil then
               out[kind] = e
               out.kinds = out.kinds + 1
            end
         end
      end
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

return SweepLabHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a7e46ea3
