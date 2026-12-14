--[[
   V-665 cell (route aoc:drive_v665 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). Thorulf and Karuna are created the way their camps create them: game_master_lib.create_citizens with
   from_population (roles bonecarving_thorulf / mountain_folk_karuna) for the world's human_npcs player, no tuning, no
   equipment, at a terrain point away from the town.
     spawn     create both; per NPC its uri, npc flag, job and every equipped slot=uri; V-665's counters
     teardown  destroy both
   The cell marks V-665 as cell-active so its bounded DELIVERED receipt stays unspent.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local NPC = 'human_npcs'
local OWNER = 'player_1'
local GML = 'stonehearth.lib.game_master.game_master_lib'
local ROLES = { { key = 'thorulf', role = 'bonecarving_thorulf', gender = 'male' },
                { key = 'karuna', role = 'mountain_folk_karuna', gender = 'female' } }
local made = {}

local function gear(e)
   local ec = e:get_component('stonehearth:equipment')
   local t = {}
   if ec then
      for slot, item in pairs(ec:get_all_items() or {}) do
         if item and item:is_valid() then t[#t + 1] = tostring(slot) .. '=' .. tostring(item:get_uri()) end
      end
   end
   table.sort(t)
   return table.concat(t, ',')
end

function CELL.spawn(arg)
   local out = { ok_n = 0, err = '' }
   local V665
   pcall(function() V665 = require 'patches.v665_npcgear' end)
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population(NPC)
      assert(pop, 'no ' .. NPC .. ' population')
      local gml = radiant.mods.require(GML)
      assert(type(gml) == 'table' and type(gml.create_citizens) == 'function', 'game_master_lib.create_citizens missing')
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local dist = tonumber(arg and arg.dist) or 40
      local at = radiant.terrain.find_placement_point(o + Point3(dist, 0, 0), 0, 8)
      assert(at, 'no terrain point')
      out.at = tostring(at)
      if V665 then V665._cell_active = true end
      for i, r in ipairs(ROLES) do
         local list = gml.create_citizens(pop, { from_population = { role = r.role, gender = r.gender, min = 1, max = 1 } },
            at + Point3(0, 0, (i - 1) * 3), { player_id = OWNER })
         local e = type(list) == 'table' and list[1] or nil
         assert(e and e:is_valid(), 'no ' .. r.key .. ' created')
         made[#made + 1] = e
         out[r.key .. '_uri'] = tostring(e:get_uri())
         out[r.key .. '_npc'] = stonehearth.player:is_npc(e) and 1 or 0
         local job = e:get_component('stonehearth:job')
         out[r.key .. '_job'] = job and tostring(job:get_job_uri()) or 'none'
         out[r.key .. '_gear'] = gear(e)
      end
      out.ok_n = 1
   end)
   if V665 then V665._cell_active = false end
   if not ok then out.err = tostring(err) end
   if V665 then
      local c = V665.counters
      out.v665 = string.format('citizens=%d geared=%d pieces=%d skipped_slot=%d skipped_shape=%d faults=%d delivered=%d',
         c.citizens, c.geared, c.pieces, c.skipped_slot, c.skipped_shape, c.faults, c.delivered)
   end
   return out
end

function CELL.teardown()
   local out = { ok_n = 1, torn = 0 }
   for _, e in ipairs(made) do
      pcall(function() if e:is_valid() then radiant.entities.destroy_entity(e); out.torn = out.torn + 1 end end)
   end
   made = {}
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ spawn = CELL.spawn, teardown = CELL.teardown })[tostring(cmd)]
   assert(f, 'v665_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 77d44b9b
