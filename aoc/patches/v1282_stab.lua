--[[
   Batch 3 stability, server (kill switch default on; MPGate.latched_for first; one bounded receipt, never while
   V._cell_active). A pinned replica: the reference body with the one marked edit (offline: tools/tests/v1282_stab.test.lua
   runs it against the real body and checks the replica text against the reference lines). V-1282 (ACE's fish trap
   setup) was here until ACE 0.9.6.23b fixed it itself (removed in 1.1.0, CR-984).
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
local _c = { joins = 0, members_skipped = 0, figure_unplaced = 0, delivered_v1302 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

V.PINS = {
   v1302 = { 'stonehearth/ai/actions/combat/join_combat_action.lua', 23, 70, 'afae7c3a:1740' },
   -- ACE 0.9.6.22c owns the action (its manifest replaces the game's file): its body skips a member that is not in the
   -- world and a member without a position, but still reads the figure's own position unchecked (:56)
   v1302_ace = { 'stonehearth_ace/ai/actions/combat/join_combat_action.lua', 23, 72, '1c813cfe:1853' },
}
V.CLASSES = {
   v1302 = 'stonehearth.ai.actions.combat.join_combat_action',
}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

local function _member_skipped(location)
   _c.members_skipped = _c.members_skipped + 1
   if not location then _c.figure_unplaced = _c.figure_unplaced + 1 end
   _receipt('v1302', 'a figure joining combat skipped a party member that is not in the world (stock raised in its thinking)')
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
   C = type(m) == 'table' and rawget(m, '_base_action') or nil
   assert(type(C) == 'table', V.CLASSES[id] .. ' class missing')
   local name = '_update_think_output'
   local f = rawget(C, name)
   local ok, why = TIG._matches(f, V.PINS[id])
   if not ok and id == 'v1302' and TIG._matches(f, V.PINS.v1302_ace) then
      return C, name, f, 'ace'
   end
   assert(ok, name .. ' is not the pinned body (read ' .. tostring(why) .. ')')
   return C, name, f
end

local TEXT = {
   v1302_fix = 'a figure joining combat skips a party member that is not in the world instead of raising',
}

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1302_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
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
   o.on_v1302_fix = V.on.v1302_fix and 1 or 0
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c7626932
