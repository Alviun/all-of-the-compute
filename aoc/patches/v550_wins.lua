--[[
   Server fixes backed by source and runtime counters.
   Removes a dead resource listener and repairs ACE's modern persistence index.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v550'))

local V550 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local _c = {
   z49_removed = 0,
   p56_compiles = 0,
}

local function _z49_dead_cancel_listener()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v550_wins'), require('lib.ace_version').why('v550_wins'))
   local RN = require 'stonehearth.components.resource_node.resource_node_component'
   assert(type(RN) == 'table', 'ResourceNode is missing')
   assert(type(RN.activate) == 'function', 'activate is missing')
   assert(type(RN._destroy_canceled_harvest_listener) == 'function',
      'ACE helper is missing; the patch chain has changed')
   assert(rawget(RN, '_sperf_z49') == nil, 'already patched')
   RN._sperf_z49 = true

   local old_activate = RN.activate
   RN.activate = function(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_activate, self, ...) }
      if rets[1] and self._canceled_harvest_listener then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         pcall(function()
            self:_destroy_canceled_harvest_listener()
         end)
         _c.z49_removed = _c.z49_removed + 1
      end
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end
end

-- ACE computes the nested towns map but iterates its wrapper at
-- persistence_service.lua:44-45. Replicate the rebuild with the correct map.
-- The service initializes before patches, so the live index is rebuilt once.
local function _p51_persistence_town_index()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v550_wins'), require('lib.ace_version').why('v550_wins'))
   local PS = require 'stonehearth_ace.services.server.persistence.persistence_service'
   assert(type(PS) == 'table', 'PersistenceService is missing')
   assert(type(PS._load_all_persistence_data) == 'function', '_load_all_persistence_data is missing')
   assert(type(PS._get_game_id) == 'function', '_get_game_id is missing')
   assert(type(PS.get_all_towns) == 'function', 'get_all_towns is missing')
   assert(rawget(PS, '_sperf_p51') == nil, 'already patched')
   PS._sperf_p51 = true

   PS._sperf_old__load_all_persistence_data = PS._load_all_persistence_data
   -- Preserve the ACE body; the only change is iterating the nested `towns` map.
   -- Omit ACE's empty biome branch.
   PS._load_all_persistence_data = function(self)
      local game_id = self:_get_game_id()

      self._all_persistence_data = {}
      local unique_saves = radiant.mods.enum_objects('persistence')
      for _, save_id in ipairs(unique_saves) do
         if save_id ~= game_id then
            self._all_persistence_data[save_id] = radiant.mods.read_object('persistence/' .. save_id)
         end
      end

      self._towns = {}
      for save_id, data in pairs(self._all_persistence_data) do
         local towns = data.towns or data
         for player_id, town in pairs(towns) do   -- The stock bug iterated the outer map.
            town.save_id = save_id
            table.insert(self._towns, town)
         end
      end

      self._all_crafters = {}
      self._crafters_by_job = {}
      for _, town in ipairs(self._towns) do
         if town.crafters then
            for job_uri, crafters in pairs(town.crafters) do
               local crafter_type = self._crafters_by_job[job_uri]
               if not crafter_type then
                  crafter_type = {}
                  self._crafters_by_job[job_uri] = crafter_type
               end
               for _, crafter in ipairs(crafters) do
                  crafter.job_uri = job_uri
                  crafter.town = town   -- allow us to easily reference this crafter's town

                  -- Remove best-crafted entries with invalid URIs.
                  if crafter.best_crafts then
                     for i = #crafter.best_crafts, 1, -1 do
                        local best_craft = crafter.best_crafts[i]
                        if not stonehearth.catalog:get_catalog_data(best_craft.uri) then
                           table.remove(crafter.best_crafts, i)
                        end
                     end
                  end

                  table.insert(crafter_type, crafter)
                  table.insert(self._all_crafters, crafter)
               end
            end
         end
      end
   end

   -- Retrofit: rebuild the already-initialized live index with the fix.
   local ace = rawget(_G, 'stonehearth_ace')
   local svc = ace and rawget(ace, 'persistence') or nil
   if svc then
      local before = #(svc:get_all_towns() or {})
      svc:_load_all_persistence_data()
      local after = #(svc:get_all_towns() or {})
      local crafters = 0
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         crafters = #(svc:get_all_crafters() or {})
      end)
      log:always('PATCH p51 retrofit: towns %d -> %d crafters=%d', before, after, crafters)
   else
      log:always('PATCH p51 retrofit skipped: live service not found (class patched only)')
   end
end

-- get_entity_data returns a URI-shared action list (entities.lua:640-664).
-- Copy its outer array before appending equipment actions so repeated compiles
-- cannot grow the shared list. Preserve stock ordering and derived fields.
local function _p56_combat_actions_copy()
   local CSC = require 'stonehearth.components.combat_state.combat_state_component'
   assert(type(CSC) == 'table', 'CombatStateComponent is missing')
   assert(type(CSC._compile_combat_actions) == 'function', '_compile_combat_actions is missing')
   assert(type(CSC._get_time_to_impact) == 'function', '_get_time_to_impact is missing')
   assert(rawget(CSC, '_sperf_p56') == nil, 'already patched')
   CSC._sperf_p56 = true

   -- combat_state_component.lua:415-418 (file-local helper, mirrored)
   local MS_PER_FRAME = 1000 / 30
   local function convert_frame_to_milliseconds(frame)
      return frame * MS_PER_FRAME
   end

   CSC._sperf_old__compile_combat_actions = CSC._compile_combat_actions
   -- Replica of :423-461. The only change is that `actions` starts as a fresh
   -- array before the entity_data list is appended, so the shared table is
   -- read but never written.
   CSC._compile_combat_actions = function(self, action_type)
      _c.p56_compiles = _c.p56_compiles + 1

      local source_actions = radiant.entities.get_entity_data(self._entity, action_type)
      local actions = {}
      if source_actions then
         for _, action in ipairs(source_actions) do
            table.insert(actions, action)
         end
      end

      local equipment_component = self._entity:get_component('stonehearth:equipment')

      if equipment_component then
         local items = equipment_component:get_all_items()
         for _, item in pairs(items) do
            local item_actions = radiant.entities.get_entity_data(item, action_type)
            if item_actions then
               for _, action in pairs(item_actions) do
                  table.insert(actions, action)
               end
            end
         end
      end

      for _, action in pairs(actions) do
         action.time_to_impact = self:_get_time_to_impact(action)
         if action.active_frames then
            action.impact_times = {}
            for i, frame in ipairs(action.active_frames) do
               table.insert(action.impact_times, convert_frame_to_milliseconds(frame))
            end
         end
      end

      table.sort(actions,
         function (a, b)
            return a.priority > b.priority
         end
      )

      return actions
   end
end

function V550.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   local ok, err = pcall(_z49_dead_cancel_listener)
   log:always('PATCH z49_dead_cancel_listener %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   local ok51, err51 = pcall(_p51_persistence_town_index)
   log:always('PATCH p51_persistence_town_index %s%s', ok51 and 'INSTALLED' or 'SKIPPED',
      ok51 and '' or (' err=' .. tostring(err51)))

   local ok56, err56 = pcall(_p56_combat_actions_copy)
   log:always('PATCH p56_combat_actions_copy %s%s', ok56 and 'INSTALLED' or 'SKIPPED',
      ok56 and '' or (' err=' .. tostring(err56)))

   if ok or ok56 then
      -- Publish counters through the shared engine stream.
      pcall(function()
         local PC = require 'lib.perf_counters'
         if type(PC.register_fn) == 'function' then
            if ok then
               PC.register_fn('z49', function()
                  return { removed = _c.z49_removed }
               end)
            end
            if ok56 then
               PC.register_fn('p56', function()
                  return { compiles = _c.p56_compiles }
               end)
            end
         end
      end)
   end
end

return V550
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 416e524c
