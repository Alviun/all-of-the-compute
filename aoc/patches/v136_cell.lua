--[[
   V-136 delivery fixture (route aoc:drive_v136 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only, the world is never saved). One real comfy bed owned by player_1 is placed
   beside the first citizen; the page then opens its owner picker with the unit frame's own call
   (App.stonehearthClient.doCommand with the change_owner command: fire_event radiant_assign_owner_to_entity,
   stonehearth/data/commands/change_owner), which builds the PeoplePicker through App.gameView.addView
   (bed_ownership_picker.js:152-180). Nothing here calls the V-136 module or the picker.
     bed_setup     place the bed; report it and the citizen URIs the picker should list
     bed_cleanup   destroy the bed (its owner is never set)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v136_cell'))
local PLAYER = 'player_1'
local BED_URI = 'stonehearth:furniture:comfy_bed'

local fx = {}

local function _citizens()
   local list = {}
   for _, c in stonehearth.population:get_population(PLAYER):get_citizens():each() do
      if c and c:is_valid() then list[#list + 1] = c end
   end
   return list
end

function CELL.bed_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.bed == nil, 'already set up')
      local cits = _citizens()
      assert(#cits > 0, 'no citizens for ' .. PLAYER)
      local loc = radiant.entities.get_world_grid_location(cits[1])
      assert(loc, 'first citizen has no world location')
      local bed = radiant.entities.create_entity(BED_URI, { owner = PLAYER })
      local at = radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(loc.x + 3, loc.y, loc.z + 3))
      radiant.terrain.place_entity(bed, at)
      fx.bed = bed
      local oo = bed:get_component('stonehearth:ownable_object')
      out.bed_id = bed:get_id()
      out.ownable_n = oo and 1 or 0
      out.citizens = #cits
      out.citizen_ids = {}
      for i, c in ipairs(cits) do out.citizen_ids[i] = c:get_id() end
      out.at = string.format('%d,%d,%d', at.x, at.y, at.z)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V136CELL bed_setup ok=%d bed=%s citizens=%s err=%s', out.ok_n, tostring(out.bed_id), tostring(out.citizens), tostring(out.err))
   return out
end

function CELL.bed_cleanup()
   local out = { ok_n = 0, destroyed = 0, already_invalid = 0 }
   local ok, err = pcall(function()
      local bed = fx.bed
      fx.bed = nil
      if bed and bed:is_valid() then
         radiant.entities.destroy_entity(bed)
         if bed:is_valid() then out.still_valid = 1 else out.destroyed = 1 end
      else
         out.already_invalid = 1
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V136CELL bed_cleanup ok=%d destroyed=%d already_invalid=%d err=%s', out.ok_n, out.destroyed, out.already_invalid, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'bed_setup' then return CELL.bed_setup() end
   if cmd == 'bed_cleanup' then return CELL.bed_cleanup() end
   error('unknown V-136 command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file efffca40
