--[[
   V-608 (gate v608_fix, default on; kill switch mods.aoc.v608_fix=false; SP/MP via lib.mp_gate).
   ACE UseEquippedConsumable:run (use_equipped_consumable_action.lua:124-136) applies the equipped consumable
   (ConsumablesLib.use_consumable), plays its use effect and only then destroys it, and nothing of the use is saved. A
   save taken during the effect (or a run stopped there) keeps the item in the slot; after the load it is used again,
   so one potion gives its effect twice (CR-236: the same small healing potion healed, was saved inside the effect,
   came back after the load and healed a second time).
   Fix (pinned body replica, the original's order and effect): right after a successful use the item's id is written
   to the citizen's equipment data (_sv._aoc_v608_used, saved with the world) and removed when the item is destroyed
   at the end. A run that finds its slot item already marked (used before a save, or a stopped run) destroys it
   without using it again; after a load the marked items still in a slot are destroyed at once. Effect, animation,
   cooldown and equipment are unchanged; an unmarked item is used exactly as before.
]]

local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local V608 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v608'))
local _installed = false
local _c = { used = 0, marked = 0, spent_again = 0, swept = 0, mp = 0, delivered = 0 }
V608.counters = _c
V608.ALIAS = 'stonehearth_ace:actions:use_equipped_consumable'
V608.PIN = { 'use_equipped_consumable_action.lua', 124, 136 }
V608.PIN_23B = { 'use_equipped_consumable_action.lua', 124, 135 }   -- ACE 0.9.6.23b: run uses the item readied at start
V608._ace23b = false
V608._cell_active = false

local function _used(eq) return eq and rawget(eq, '_sv') and eq._sv._aoc_v608_used end

function V608.mark(eq, item)
   eq._sv._aoc_v608_used = eq._sv._aoc_v608_used or {}
   eq._sv._aoc_v608_used[item:get_id()] = true
   eq.__saved_variables:mark_changed()
   _c.marked = _c.marked + 1
end

function V608.clear(eq, id)
   local t = _used(eq)
   if t and t[id] then
      t[id] = nil
      if next(t) == nil then eq._sv._aoc_v608_used = nil end
      eq.__saved_variables:mark_changed()
   end
end

function V608.is_marked(eq, item)
   local t = _used(eq)
   return t ~= nil and t[item:get_id()] == true
end

local function _receipt(what)
   if V608._cell_active or _c.delivered > 0 then return end
   _c.delivered = 1
   log:always('V608 DELIVERED #1 a consumable used before a save (or a stopped use) was %s instead of being used a second time', what)
end

-- after a load: a marked item still in a consumable slot is the one already used
function V608.sweep()
   local n = 0
   for _, pop in pairs(stonehearth.population:get_all_populations()) do
      for _, cit in pop:get_citizens():each() do
         local eq = cit:is_valid() and cit:get_component('stonehearth:equipment')
         local t = _used(eq)
         if t then
            local item = eq:get_item_in_slot('consumable')
            for id in pairs(t) do
               if item and item:is_valid() and item:get_id() == id then
                  radiant.entities.destroy_entity(item)
                  n = n + 1
               end
            end
            eq._sv._aoc_v608_used = nil
            eq.__saved_variables:mark_changed()
         end
      end
   end
   _c.swept = _c.swept + n
   if n > 0 then _receipt('removed after the load') end
   return n
end

-- ACE 0.9.6.23b :124-135 (the item readied at start, while ready, valid and still needed); the changes are marked
function V608._run_23b(self, ai, entity, ConsumablesLib)
   local consumable = self._equipped_consumable
   if self._ready and consumable and consumable:is_valid() and self._recheck_fn and self._recheck_fn() then
      local equipment_comp = entity:get_component('stonehearth:equipment')
      -- V-608: already used (before a save, or a stopped run): spent, not used again
      if equipment_comp and V608.is_marked(equipment_comp, consumable) then
         local id = consumable:get_id()
         radiant.entities.destroy_entity(consumable)
         V608.clear(equipment_comp, id)
         _c.spent_again = _c.spent_again + 1
         _receipt('removed when it would be used')
         return
      end
      if ConsumablesLib.use_consumable(consumable, entity, entity) then
         -- V-608: the use is recorded with the world before the effect plays
         _c.used = _c.used + 1
         local id = consumable:get_id()
         if equipment_comp then
            local okm, e = pcall(V608.mark, equipment_comp, consumable)
            if not okm then RF.once('v608.mark', e) end
         end
         local data = ConsumablesLib.get_consumable_data(consumable)
         if data.use_effect then
            ai:execute('stonehearth:run_effect', { effect = data.use_effect })
         end
         radiant.entities.destroy_entity(consumable)
         if equipment_comp then V608.clear(equipment_comp, id) end
      end
   end
end

local function _pin(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   V608._ace23b = src:find(V608.PIN_23B[1], 1, true) ~= nil and d.linedefined == V608.PIN_23B[2] and d.lastlinedefined == V608.PIN_23B[3]
   assert(V608._ace23b or (src:find(V608.PIN[1], 1, true) and d.linedefined == V608.PIN[2] and d.lastlinedefined == V608.PIN[3]),
      'run is not ACE\'s body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local C = radiant.mods.load_script(V608.ALIAS)
   assert(type(C) == 'table' and type(C.run) == 'function', V608.ALIAS .. ' missing')
   assert(rawget(C, '_aoc_v608') == nil, 'already patched')
   _pin(C.run)
   local ConsumablesLib = radiant.mods.require('stonehearth.ai.lib.consumables_lib')
   assert(type(ConsumablesLib) == 'table' and type(ConsumablesLib.use_consumable) == 'function', 'ConsumablesLib missing')
   local old_run = C.run
   C._aoc_v608 = true
   -- ACE :124-136; the changes are marked
   C.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old_run(self, ai, entity, args)
      end
      if V608._ace23b then return V608._run_23b(self, ai, entity, ConsumablesLib) end
      local equipment_comp = entity:get_component('stonehearth:equipment')
      local consumable = equipment_comp and equipment_comp:get_item_in_slot('consumable')
      if consumable then
         -- V-608: already used (before a save, or a stopped run): spent, not used again
         if V608.is_marked(equipment_comp, consumable) then
            local id = consumable:get_id()
            radiant.entities.destroy_entity(consumable)
            V608.clear(equipment_comp, id)
            _c.spent_again = _c.spent_again + 1
            _receipt('removed when it would be used')
            return
         end
         if ConsumablesLib.use_consumable(consumable, entity, entity) then
            -- V-608: the use is recorded with the world before the effect plays
            _c.used = _c.used + 1
            local okm, e = pcall(V608.mark, equipment_comp, consumable)
            if not okm then RF.once('v608.mark', e) end
            local id = consumable:get_id()
            local data = ConsumablesLib.get_consumable_data(consumable)
            if data.use_effect then
               ai:execute('stonehearth:run_effect', { effect = data.use_effect })
            end
            radiant.entities.destroy_entity(consumable)
            V608.clear(equipment_comp, id)
         end
      end
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      local ok, e = pcall(V608.sweep)
      if not ok then RF.once('v608.sweep', e) end
   end)
end

function V608.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v608_fix', true) == false then
      log:always('PATCH v608_fix SKIPPED (kill switch mods.aoc.v608_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v608_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v608_fix INSTALLED (an equipped consumable is used once: the use is saved before its effect plays)')
end

return V608
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b1bd9c9
