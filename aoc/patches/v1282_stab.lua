--[[
   Batch 3 stability, server (one kill switch each, default on; MPGate.latched_for first; one bounded receipt each,
   never while V._cell_active). Two pinned replicas: the reference bodies with the one marked edit each (offline:
   tools/tests/v1282_stab.test.lua runs each against the real body and checks the replica text against the reference
   lines).
   V-1282 (v1282_fix, with ACE) ACE's FishTrapComponent:_perform_server_setup (fish_trap_component.lua 43-75) runs from
     the anchor's parent trace and calls recheck_water_entity(true). A trap that finds no water in front of it destroys
     itself inside that call (_update_water_region :420-421, V-409's replica keeps the same branch), and the setup went
     on with the destroyed entity (ghost check, transform listener, reset_trap or _drop_trap): the engine raised
     'invalid reference in native get_id' from the trace. The replica stops when the entity is no longer valid after
     the recheck; a valid trap's setup is the stock one. No other AOC module holds this slot (V-732 wraps
     set_water_entity and destroy, V-409 replaces _update_water_region; both are reached through self).
   V-1302 (v1302_fix) the game's JoinCombat:_update_think_output (join_combat_action.lua 23-70, ACE leaves it) measured
     the distance to every party member that targets an enemy. A member that is not in the world has no location, and
     location:distance_to_squared(nil) raised: in start_thinking the figure's AI then hit 'bad frame transition', in
     the party's target_acquired listener the update was lost. The replica skips such a member, and every member when
     the figure itself has no location (no think output, as when no member fights). With everyone in the world it
     picks the same member as stock.
]]
local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1282'))

local V = {}
local _installed = false
local _c = { setups = 0, setups_stopped = 0, joins = 0, members_skipped = 0, figure_unplaced = 0,
             delivered_v1282 = 0, delivered_v1302 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

V.PINS = {
   v1282 = { 'stonehearth_ace/components/fish_trap/fish_trap_component.lua', 43, 75, '98a27323:1670' },
   v1302 = { 'stonehearth/ai/actions/combat/join_combat_action.lua', 23, 70, 'afae7c3a:1740' },
   -- ACE 0.9.6.22c owns the action (its manifest replaces the game's file): its body skips a member that is not in the
   -- world and a member without a position, but still reads the figure's own position unchecked (:56)
   v1302_ace = { 'stonehearth_ace/ai/actions/combat/join_combat_action.lua', 23, 72, '1c813cfe:1853' },
}
V.CLASSES = {
   v1282 = 'stonehearth_ace.components.fish_trap.fish_trap_component',
   v1302 = 'stonehearth.ai.actions.combat.join_combat_action',
}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

local function _setup_stopped()
   _c.setups_stopped = _c.setups_stopped + 1
   _receipt('v1282', 'a fish trap that found no water at its setup stopped there instead of going on with the destroyed trap')
end

local function _member_skipped(location)
   _c.members_skipped = _c.members_skipped + 1
   if not location then _c.figure_unplaced = _c.figure_unplaced + 1 end
   _receipt('v1302', 'a figure joining combat skipped a party member that is not in the world (stock raised in its thinking)')
end

-- V-1282: fish_trap_component.lua 43-75, the one edit marked
local function R1282(self)
   self:_destroy_parent_listener()

   local biome = stonehearth.world_generation:get_biome_alias()
   local settings = radiant.shallow_copy(self._json)

   local biome_settings = biome and settings.biomes and (settings.biomes[biome] or settings.biomes['*'])
   if biome_settings then
      settings.biomes = nil
      radiant.util.merge_into_table(settings, biome_settings)
   end
   self._biome_settings = settings

   self._season_listener = radiant.events.listen(stonehearth.seasons, 'stonehearth:seasons:changed', function()
         self:_update_settings_for_season()
         self:_recalc_effective_water_volume()
      end)
   self:_update_settings_for_season()
   self:recheck_water_entity(true)
   -- V-1282: a trap without water destroyed itself in the recheck; the rest would run on the destroyed entity
   if not self._entity:is_valid() then _setup_stopped(); return end

   if not self._entity:get_component('stonehearth:ghost_form') then
      self._transform_listener = radiant.events.listen(self._entity, 'stonehearth_ace:on_transformed', function()
         self:reset_trap()
      end)

      if self._is_create then
         self:reset_trap()
      else
         self:_drop_trap()
         self:_run_trip_effects()
      end
   end
end

-- V-1302: join_combat_action.lua 23-70, the one edit marked
local function R1302(self, ai, entity, args)
   local party_component = radiant.entities.get_party_component(entity)
   if not party_component then
      return
   end

   local target = stonehearth.combat:get_primary_target(entity)
   if target then
      -- already in combat, nothing to do
      -- no need to clear think output
      return
   end

   local stance = stonehearth.combat:get_stance(entity)
   if stance ~= 'aggressive' then
      return
   end

   local closest_distance_sq = nil
   local closest_member = nil
   local location = radiant.entities.get_world_location(entity)

   for id, member in party_component:each_member() do
      if member ~= entity then
         local target = stonehearth.combat:get_primary_target(member)
         local targeting_an_enemy = target ~= nil
                                and target:get_player_id() ~= member:get_player_id()
                                -- to avoid combat units chasing hunters into "combat" with animals
                                and radiant.entities.get_attribute(target, 'menace', 1) >= stonehearth.constants.combat.MIN_MENACE_FOR_COMBAT
         if targeting_an_enemy then
            local member_location = radiant.entities.get_world_location(member)
            -- V-1302: a member (or the figure) that is not in the world has no distance; stock raised here
            if location and member_location then
               local distance_sq = location:distance_to_squared(member_location)
               if not closest_distance_sq or distance_sq < closest_distance_sq then
                  closest_distance_sq = distance_sq
                  closest_member = member
               end
            else
               _member_skipped(location)
            end
         end
      end
   end

   -- don't chase if we're already close to our ally, looks silly and can ai spin when
   -- chase entity executes trivially
   if closest_member and closest_distance_sq > 4 then
      self._ready = true
      ai:set_think_output({ entity = closest_member })
      self:_cleanup()
   end
end

local function _w1282(orig)
   return function(self, ...)
      if MPGate.latched_for('v1282_fix') then return orig(self, ...) end
      _c.setups = _c.setups + 1
      R1282(self, ...)   -- not a tail call: an error inside keeps this frame in its traceback
   end
end

-- V-1302 on ACE 0.9.6.22c's body: a figure without a position of its own leaves the thinking before the body runs.
-- Everything ACE's body does before its party loop (no party, a target of its own, a stance that is not aggressive)
-- changes nothing, and in the loop such a figure either finds no fighting ally (nothing happens) or raises at :56; so
-- leaving early is ACE's body without the raise. A placed figure runs ACE's body unchanged.
local function _w1302ace(orig)
   return function(self, ai, entity, args, ...)
      if MPGate.latched_for('v1302_fix') then return orig(self, ai, entity, args, ...) end
      _c.joins = _c.joins + 1
      if radiant.entities.get_world_location(entity) == nil then
         _c.figure_unplaced = _c.figure_unplaced + 1
         _receipt('v1302', 'a figure without a position of its own left joining combat (ACE 0.9.6.22c raised there)')
         return
      end
      return orig(self, ai, entity, args, ...)
   end
end

local function _w1302(orig)
   return function(self, ai, entity, args, ...)
      if MPGate.latched_for('v1302_fix') then return orig(self, ai, entity, args, ...) end
      _c.joins = _c.joins + 1
      R1302(self, ai, entity, args)   -- not a tail call: an error inside keeps this frame in its traceback
   end
end

-- the class that holds the pinned body in its own slot
local function _slot(id)
   local m = radiant.mods.require(V.CLASSES[id])
   local C = m
   if id == 'v1302' then C = type(m) == 'table' and rawget(m, '_base_action') or nil end
   assert(type(C) == 'table', V.CLASSES[id] .. ' class missing')
   local name = id == 'v1282' and '_perform_server_setup' or '_update_think_output'
   local f = rawget(C, name)
   local ok, why = TIG._matches(f, V.PINS[id])
   if not ok and id == 'v1302' and TIG._matches(f, V.PINS.v1302_ace) then
      return C, name, f, 'ace'
   end
   assert(ok, name .. ' is not the pinned body (read ' .. tostring(why) .. ')')
   return C, name, f
end

local TEXT = {
   v1282_fix = 'a fish trap that finds no water at its setup stops there instead of going on with the destroyed trap',
   v1302_fix = 'a figure joining combat skips a party member that is not in the world instead of raising',
}

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1282_fix', 'v1302_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1282_fix then
      if rawget(_G, 'stonehearth_ace') == nil then
         err.v1282_fix = 'ACE not present; stock has no fish traps'
      else
         local ok, why = pcall(function()
            local C, name, f = _slot('v1282')
            V.orig.v1282 = f
            C[name] = _w1282(f)
         end)
         if not ok then err.v1282_fix = tostring(why) else V.on.v1282_fix = true end
      end
   end
   if want.v1302_fix then
      local ok, why = pcall(function()
         local C, name, f, ace = _slot('v1302')
         V.orig.v1302 = f
         V.v1302_variant = ace or 'stock'
         C[name] = ace and _w1302ace(f) or _w1302(f)
      end)
      if not ok then err.v1302_fix = tostring(why) else V.on.v1302_fix = true end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1282', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1282_fix', 'v1302_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c7626932
