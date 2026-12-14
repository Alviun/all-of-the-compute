--[[
   V-233 renderer scene (route aoc:drive_v233 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A fixed row of ACE frostfeast light strings -- their colour map carries
   glowing voxels, which ACE's material map renders with glowy_voxel, a material with EMISSIVE contexts -- placed as
   root entities near the harness village's centre, for the disposable renderer save v233_scene (G-975: an active
   EMISSIVE carrier in a frame whose inputs a paused load holds identical). No gameplay reading, no cleanup: the save
   is the fixture.
     scene_setup    places the row once (a second call places nothing); entity ids and positions
     scene_state    the light strings standing at the row's positions (the load half)
     scene_clear_units  destroys every AI entity in the village area (the static scene: no idle animation phase)
     bloom_setup    G-980 BLOOM carrier for the save v233_bloom: a row of stock corruption tentacles, whose render
                    material has a BLOOM context, placed once in front of the light strings with their effect_list
                    removed before they reach the world (no particles, no animation: identical BLOOM geometry per load)
     bloom_state    the tentacles standing at the row's positions and how many still carry an effect_list
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local URI = 'stonehearth_ace:decoration:frostfeast:light_string:horizontal'
local ROW = { { x = -6, z = 4 }, { x = -2, z = 4 }, { x = 2, z = 4 }, { x = 6, z = 4 } }
local BLOOM_URI = 'stonehearth:corrupt:tentacle_dark'
local BLOOM_ROW = { { x = -4, z = 10 }, { x = 0, z = 10 }, { x = 4, z = 10 } }

local function _at(p, uri)
   local found = {}
   for _, e in pairs(radiant.terrain.get_entities_at_point(p)) do
      if e:get_uri() == (uri or URI) then
         found[#found + 1] = e
      end
   end
   return found
end

function CELL.scene_setup(arg)
   local out = { placed = 0, present = 0, ids = '', where = '' }
   local ids, where = {}, {}
   for _, r in ipairs(ROW) do
      local p = radiant.terrain.get_point_on_terrain(Point3(r.x, 20, r.z))
      local have = _at(p)
      if #have > 0 then
         out.present = out.present + 1
         ids[#ids + 1] = tostring(have[1]:get_id())
      else
         local e = radiant.entities.create_entity(URI, { owner = 'player_1' })
         radiant.terrain.place_entity(e, p, { force_iconic = false })
         out.placed = out.placed + 1
         ids[#ids + 1] = tostring(e:get_id())
      end
      where[#where + 1] = string.format('%d,%d,%d', p.x, p.y, p.z)
   end
   out.ids = table.concat(ids, ';')
   out.where = table.concat(where, ';')
   return out
end

function CELL.scene_state(arg)
   local out = { standing = 0, ids = '' }
   local ids = {}
   for _, r in ipairs(ROW) do
      local have = _at(radiant.terrain.get_point_on_terrain(Point3(r.x, 20, r.z)))
      if #have > 0 then
         out.standing = out.standing + 1
         ids[#ids + 1] = tostring(have[1]:get_id())
      end
   end
   out.ids = table.concat(ids, ';')
   return out
end

function CELL.bloom_setup(arg)
   local out = { placed = 0, present = 0, ids = '', where = '' }
   local ids, where = {}, {}
   for _, r in ipairs(BLOOM_ROW) do
      local p = radiant.terrain.get_point_on_terrain(Point3(r.x, 20, r.z))
      local have = _at(p, BLOOM_URI)
      if #have > 0 then
         out.present = out.present + 1
         ids[#ids + 1] = tostring(have[1]:get_id())
      else
         local e = radiant.entities.create_entity(BLOOM_URI)
         -- the effect list carries the aura particles and the idle animation; removed before placement
         e:remove_component('effect_list')
         radiant.terrain.place_entity(e, p, { force_iconic = false })
         out.placed = out.placed + 1
         ids[#ids + 1] = tostring(e:get_id())
      end
      where[#where + 1] = string.format('%d,%d,%d', p.x, p.y, p.z)
   end
   out.ids = table.concat(ids, ';')
   out.where = table.concat(where, ';')
   return out
end

function CELL.bloom_state(arg)
   local out = { standing = 0, with_effects = 0, ids = '' }
   local ids = {}
   for _, r in ipairs(BLOOM_ROW) do
      local have = _at(radiant.terrain.get_point_on_terrain(Point3(r.x, 20, r.z)), BLOOM_URI)
      if #have > 0 then
         out.standing = out.standing + 1
         ids[#ids + 1] = tostring(have[1]:get_id())
         if have[1]:get_component('effect_list') then
            out.with_effects = out.with_effects + 1
         end
      end
   end
   out.ids = table.concat(ids, ';')
   return out
end

-- every entity with an AI in the village area is destroyed (citizens, critters): their idle animation phase differs
-- between loads of the same paused save, so the static scene has no units at all
function CELL.scene_clear_units(arg)
   local out = { destroyed = 0, left = 0 }
   local Cube3 = _radiant.csg.Cube3
   local box = Cube3(Point3(-70, -20, -70), Point3(71, 60, 71))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(box)) do
      if e:is_valid() and e:get_component('stonehearth:ai') then
         radiant.entities.destroy_entity(e)
         out.destroyed = out.destroyed + 1
      end
   end
   for _, e in pairs(radiant.terrain.get_entities_in_cube(box)) do
      if e:is_valid() and e:get_component('stonehearth:ai') then
         out.left = out.left + 1
      end
   end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v233_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3374128d
