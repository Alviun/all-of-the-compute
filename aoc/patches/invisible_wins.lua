--[[
   Server optimizations with no player-visible surface.

   Each wrapper preserves event order and public state. ACE-owned targets are
   version-locked and unknown shapes fail open.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('invis'))

local InvisibleWins = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _i1_buff_refcount()
   local BuffsComponent = require 'stonehearth.components.buffs.buffs_component'
   assert(type(BuffsComponent.remove_buff) == 'function', 'remove_buff missing')
   local old_remove = BuffsComponent.remove_buff
   BuffsComponent.remove_buff = function(self, uri, remove_all_stacks, ...)
      local before = self._sv.ref_counts[uri]
      old_remove(self, uri, remove_all_stacks, ...)
      if before and before > 1 and not remove_all_stacks
            and self._sv.ref_counts[uri] == before then
         -- Apply the decrement omitted by the original no-op branch.
         self._sv.ref_counts[uri] = before - 1
         self.__saved_variables:mark_changed()
      end
   end
end

local function _i2_score_on_death()
   -- V301-EXEMPT: outcome feeds the assert below -> installer log line.
   local ok, PlayerScoreData = pcall(require, 'stonehearth.services.server.score.player_score_data')
   assert(ok and PlayerScoreData, 'player_score_data missing')
   assert(type(PlayerScoreData.remove_entity_from_score) == 'function', 'target missing')
   assert(type(PlayerScoreData._update_average) == 'function', '_update_average missing')
   assert(type(PlayerScoreData._update_median) == 'function', '_update_median missing')

   PlayerScoreData.remove_entity_from_score = function(self, entity)
      if not entity or not entity:is_valid() then
         return
      end
      local id = entity:get_id()
      local contrib = self._contributing_entities[id]
      if not contrib then
         return
      end
      self._contributing_entities[id] = nil
      for category, reasons in pairs(contrib) do
         for reason, value in pairs(reasons) do
            self._sv.total_scores:add(category, self._sv.total_scores:get(category) - value)
            self._sv.category_scores:add(reason, self._sv.category_scores:get(reason) - value)
            -- Use the stored owner ID because player-change callbacks run after
            -- the entity has adopted its new owner.
            if reason == 'aggregate_average' then
               self:_update_average(self._sv.player_id, category)
            elseif reason == 'aggregate_median' then
               self:_update_median(self._sv.player_id, category, reason)
            end
         end
      end
      self:_trigger_update_timer()
   end
end

local function _i3_aggro_log_strip()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, _aoc_pin_name), require('lib.ace_version').why(_aoc_pin_name))
   local AggroObserver = require 'stonehearth.ai.observers.aggro_observer'
   -- ACE's wrapper must already be applied (we run after ACE) and must have
   -- saved the vanilla fn under this name (ace_aggro_observer.lua:4)
   assert(type(AggroObserver._ace_old__is_killable) == 'function', 'ACE wrapper chain missing')

   -- Minimal replica of vanilla _is_killable (aggro_observer.lua:268-294).
   AggroObserver._ace_old__is_killable = function(self, target)
      if not target or not target:is_valid() then
         return false
      end

      local entity_data = radiant.entities.get_entity_data(target, 'stonehearth:killable')
      if entity_data and entity_data.killable_by_anyone == false then
         if not stonehearth.combat:entity_can_target_type(self._sv._entity, entity_data.target_type) then
            return false
         end
      end

      if not target:get_component('stonehearth:attributes') then
         return false
      end

      local health = radiant.entities.get_health(target)
      return health ~= nil and health > 0
   end
end

local function _i4_dependency_dedup()
   local AttributesComponent = require 'stonehearth.components.attributes.attributes_component'
   assert(type(AttributesComponent._load_dependencies) == 'function', '_load_dependencies missing')

   AttributesComponent._load_dependencies = function(self, equation, attribute)
      for variable_name in string.gmatch(equation, "[%a_]+") do
         local dependency_table = self._sv._dependencies[variable_name]
         if not dependency_table then
            dependency_table = {}
            self._sv._dependencies[variable_name] = dependency_table
         end
         local found = false
         for _, dep in ipairs(dependency_table) do
            if dep == attribute then
               found = true
               break
            end
         end
         if not found then
            table.insert(dependency_table, attribute)
         end
      end
   end
end

function InvisibleWins.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('invisible-wins bundle installing (%s)', tostring(ctx))
   _fix('i1_buff_refcount', _i1_buff_refcount)
   _fix('i2_score_on_death', _i2_score_on_death)
   _fix('i4_dependency_dedup', _i4_dependency_dedup)
   if rawget(_G, 'stonehearth_ace') then
      _fix('i3_aggro_log_strip', _i3_aggro_log_strip)
   end
end

return InvisibleWins
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c52a97e3
