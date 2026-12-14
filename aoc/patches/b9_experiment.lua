-- Disabled experiment for the stockpile component typo in reconsider_entity.
-- It activates a previously dead branch and therefore requires isolated A/B.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('b9exp'))

local B9Experiment = {}

local ACE_VERSION_LOCK = '0.9.6.21b'

function B9Experiment.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Preserve the config caller frame.
   local enabled = radiant.util.get_config('b9_experiment', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(function()
      local ace = rawget(_G, 'stonehearth_ace') ~= nil
      local AiService = radiant.mods.require('stonehearth.services.server.ai.ai_service')
      assert(type(AiService.reconsider_entity) == 'function', 'reconsider_entity missing')
      assert(type(AiService._add_reconsidered_entity) == 'function', '_add_reconsidered_entity missing')
      assert(rawget(AiService, '_sperf_b9_old_reconsider_entity') == nil, 'already patched')

      AiService._sperf_b9_old_reconsider_entity = AiService.reconsider_entity

      if ace then
         -- Version-locked replica of ACE's implementation.
         assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
         local info = radiant.resources.load_json('/stonehearth_ace/version.json')
         local version = info and tostring(info.version)
         assert(require('lib.ace_version').known(version, 'b9_experiment'),
            string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))

         -- Match the active optimized body so the component name is the only delta.
         AiService.reconsider_entity = function(self, entity, reason, reconsider_parent)
            if not entity or not entity:is_valid() then
               return
            end

            self:_add_reconsidered_entity(entity, reason)

            local player_id = radiant.entities.get_player_id(entity)
            if player_id and player_id ~= '' then
               local inventory = stonehearth.inventory:get_inventory(player_id)
               if inventory and inventory:is_initialized() then
                  local container = inventory:container_for(entity)
                  if container then
                     local is_stockpile = container:get_component('stonehearth:stockpile')   -- Preserve the stockpile exception.
                     if not is_stockpile then
                        local storage_comp = container:get_component('stonehearth:storage')
                        if storage_comp then
                           storage_comp:reconsider_entity_in_filter_caches(entity:get_id(), entity)
                        end
                        self:_add_reconsidered_entity(container, reason .. '(also triggering container)')
                     end
                  end
               end
            end

            if reconsider_parent then
               local parent = radiant.entities.get_parent(entity)
               if parent and parent:get_id() ~= radiant._root_entity_id then
                  self:_add_reconsidered_entity(parent, reason .. '(reconsider_parent)')
               end
            end
         end
      else
         -- Vanilla replica (ai_service.lua:514-546) with the component name corrected.
         AiService.reconsider_entity = function(self, entity, reason, reconsider_parent)
            if not entity or not entity:is_valid() then
               return
            end

            self:_add_reconsidered_entity(entity, reason)

            local player_id = radiant.entities.get_player_id(entity)
            if player_id then
               local inventory = stonehearth.inventory:get_inventory(player_id)
               if inventory then
                  local container = inventory:container_for(entity)
                  if container then
                     local is_stockpile = container:get_component('stonehearth:stockpile')   -- Preserve the stockpile exception.
                     if not is_stockpile then
                        self:_add_reconsidered_entity(container, reason .. '(also triggering container)')
                     end
                  end
               end
            end

            if reconsider_parent then
               local parent = radiant.entities.get_parent(entity)
               if parent and parent:get_id() ~= radiant._root_entity_id then
                  self:_add_reconsidered_entity(parent, reason .. '(reconsider_parent)')
               end
            end
         end
      end
   end)
   if not ok then
      log:always('B9EXP SKIPPED err=%s', tostring(err))
      return
   end

   log:always('B9EXP INSTALLED -- stockpile exception enabled in experiment mode')
end

return B9Experiment
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 92ca8598
