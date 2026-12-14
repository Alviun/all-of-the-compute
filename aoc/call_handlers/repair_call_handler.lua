--[[
   Player-world repair RPCs. Nothing here runs unless invoked explicitly over
   the bridge on the player's word; there is no timer, gate or install.

   destroy_orphan_ladder(entity): removes ONE ladder entity that no live
   LadderBuilder owns any more (the 2026-09-03 v176 regression left two such
   ladders on a finished house: the scaffolding destroy aborted before the
   builders were destroyed, ladder_manager._sv.ladder_builders no longer maps
   their base, or maps a builder whose ladder is a different entity). A ladder
   whose base still maps to a valid builder that owns this very entity is
   refused; the stock remove_ladder_command only removes player extensions and
   cannot reach these.
]]

local Entity = _radiant.om.Entity
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('aoc_repair'))

local RepairCallHandler = class()

function RepairCallHandler:destroy_orphan_ladder(session, response, entity)
   local out = { destroyed = false, reason = '' }
   local ok, err = pcall(function()
      if not radiant.util.is_a(entity, Entity) or not entity:is_valid() then
         out.reason = 'not a valid entity'
         return
      end
      if not entity:get_component('stonehearth:ladder') then
         out.reason = 'no stonehearth:ladder component (' .. tostring(entity:get_uri()) .. ')'
         return
      end
      local base = radiant.entities.get_world_grid_location(entity)
      if not base then
         out.reason = 'ladder has no world location'
         return
      end
      out.base = tostring(base)
      local lm = stonehearth.build and stonehearth.build._sv and stonehearth.build._sv.ladder_manager
      local builder = lm and lm:debug_get_ladder_builder(base:key_value()) or nil
      if builder then
         local okl, ladder = pcall(function() return builder:get_ladder() end)
         local live = okl and ladder ~= nil and (not ladder.is_valid or ladder:is_valid())
         if live and ladder == entity then
            out.reason = 'a live ladder builder still owns this ladder (refused)'
            return
         end
         out.builder = okl and ('builder present, its ladder=' .. tostring(ladder)) or ('builder getter threw: ' .. tostring(ladder))
      else
         out.builder = 'no builder mapped at base'
      end
      log:always('AOCREPAIR orphan ladder %s at %s destroyed (%s)', tostring(entity), out.base, tostring(out.builder))
      radiant.entities.destroy_entity(entity)
      out.destroyed = true
   end)
   if not ok then
      out.reason = 'error: ' .. tostring(err)
      log:always('AOCREPAIR orphan ladder FAILED err=%s', tostring(err))
   end
   response:resolve(out)
end

return RepairCallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7cbd1b91
