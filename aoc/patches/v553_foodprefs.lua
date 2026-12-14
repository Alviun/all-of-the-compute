--[[
   V-553 (gate v553_fix, default on; kill switch mods.aoc.v553_fix=false; server, with ACE; MPGate.latched_for first):
   ACE's food and drink traits no longer overwrite each other's preferences.

   ACE's AceFoodPreferenceTrait:_load_preferences (ace_food_preference_script.lua:52-68) turns every field its trait does
   not name into '', and activate (:38-49) writes all four (food preferences and intolerances, drink preferences and
   intolerances) from them, so the trait activated last overwrites the others; destroy (:12-36, over the game's
   food_preference_script.lua:35-50) clears the food fields whoever set them and leaves the drink preference. prefprobe
   (cells_fix_20261204_084153): fish -> dairy_love gives food=dairy drink=dairy; with tea_love the food goes empty;
   tea_love removed leaves drink=tea while dairy_love stays. Ottoman's copy: 1 of 22 citizens had lost a food trait.

   Fix: a trait owns only the fields its own JSON names (raw data, before ACE's normalisation). Per field the owner
   added last wins (a serial per trait, saved with it, from the game clock at its first activation); when an owner
   goes, the field returns to the previous owner's value, else ''. activate is ACE's body with the four writes
   replaced by that per-field choice over the citizen's active traits; destroy is ACE's, followed by the same choice
   over the traits left. Thought responses stay ACE's.

   Load: ACE's ConsumptionComponent:activate (ace_consumption_component.lua:13-60) sets the drink preferences and
   both intolerances to '' on every activation, and on a load the traits activate first, so ACE alone loses them at
   every load (the save cell svepsave: drink=tea before the save, '' after; Ottoman's lost intolerance). The choice
   therefore also runs after the consumption component's activate when the citizen has active traits.
]]
local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v553'))
local _installed = false
local _c = { activates = 0, destroys = 0, writes = 0, restored = 0, reapplied = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false
V.PIN_ACTIVATE = { 'monkey_patches/ace_food_preference_script.lua', 38, 49, '5c78dd81:764' }
V.PIN_DESTROY = { 'monkey_patches/ace_food_preference_script.lua', 12, 36, '79ed31ba:1135' }

-- field -> json value key, json effect key, consumption setter
V.FIELDS = {
   { 'food_preferences', 'preference_effect', 'set_food_preferences' },
   { 'food_intolerances', 'intolerance_effect', 'set_food_intolerances' },
   { 'drink_preferences', 'drink_preference_effect', 'set_drink_preferences' },
   { 'drink_intolerances', 'drink_intolerance_effect', 'set_drink_intolerances' },
}

V._active = {}   -- entity id -> { [trait] = true }
local _tick = 0

local function _owned(trait)
   local json = radiant.resources.load_json(trait._sv._uri)
   local data = type(json) == 'table' and json.data or {}
   local owned = {}
   for _, f in ipairs(V.FIELDS) do
      if data[f[1]] ~= nil then owned[f[1]] = { data[f[1]], data[f[2]] } end
   end
   return owned
end

local function _serial(trait)
   local s = trait._sv._aoc_v553_serial
   if type(s) ~= 'number' then
      _tick = _tick + 1
      local now = 0
      pcall(function() now = stonehearth.calendar:get_elapsed_time() end)
      s = now + _tick * 1e-6
      trait._sv._aoc_v553_serial = s
      trait.__saved_variables:mark_changed()
   end
   return s
end

-- the per-field choice over the citizen's active traits
function V._apply(entity)
   local consumption = entity:get_component('stonehearth:consumption')
   if not consumption then return end
   local set = V._active[entity:get_id()] or {}
   for _, f in ipairs(V.FIELDS) do
      local best, best_s
      for trait in pairs(set) do
         local o = trait._aoc_v553_owned and trait._aoc_v553_owned[f[1]]
         if o then
            local s = _serial(trait)
            if not best_s or s > best_s then best, best_s = o, s end
         end
      end
      if best then
         consumption[f[3]](consumption, best[1], best[2])
      else
         consumption[f[3]](consumption, '')
      end
      _c.writes = _c.writes + 1
   end
end

-- ACE's activate (ace_food_preference_script.lua:38-49): the four writes go through the per-field choice
function V._wrap_activate(orig)
   return function(self, ...)
      if MPGate.latched_for('v553_fix') then return orig(self, ...) end
      local entity = self._sv._entity
      local consumption = entity:get_component('stonehearth:consumption')
      if consumption then
         self._aoc_v553_owned = _owned(self)
         _serial(self)
         local id = entity:get_id()
         V._active[id] = V._active[id] or setmetatable({}, { __mode = 'k' })   -- a trait whose citizen goes without destroy is not kept
         V._active[id][self] = true
         V._apply(entity)
         _c.activates = _c.activates + 1
      end

      self:_map_thoughts()
   end
end

function V._wrap_destroy(orig)
   return function(self, ...)
      local a, b = orig(self, ...)
      if MPGate.latched_for('v553_fix') then return a, b end
      local ok, err = pcall(function()
         local entity = self._sv._entity
         local set = entity and V._active[entity:get_id()]
         if set and set[self] then
            set[self] = nil
            if next(set) == nil then V._active[entity:get_id()] = nil end
            _c.destroys = _c.destroys + 1
            if entity:is_valid() then
               V._apply(entity)
               if V._active[entity:get_id()] then
                  _c.restored = _c.restored + 1
                  if _c.delivered == 0 and not V._cell_active then
                     _c.delivered = 1
                     log:always('V553 DELIVERED #1 a removed food or drink trait left the other traits\' preferences in place')
                  end
               end
            end
         end
      end)
      if not ok then
         _c.faults = _c.faults + 1
         pcall(function() log:always('V553 destroy fault: %s', tostring(err)) end)
      end
      return a, b
   end
end

-- after the consumption component's own activate (which clears three of the fields), the choice again
function V._wrap_consumption_activate(orig)
   return function(self, ...)
      local a, b = orig(self, ...)
      if not MPGate.latched_for('v553_fix') then
         local ok, err = pcall(function()
            local e = rawget(self, '_entity')
            if e and e:is_valid() and V._active[e:get_id()] then
               V._apply(e)
               _c.reapplied = _c.reapplied + 1
            end
         end)
         if not ok then
            _c.faults = _c.faults + 1
            pcall(function() log:always('V553 consumption activate fault: %s', tostring(err)) end)
         end
      end
      return a, b
   end
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v553_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v553_fix', true) == false then
      log:always('PATCH v553_fix SKIPPED (kill switch mods.aoc.v553_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local T = radiant.mods.require('stonehearth.data.traits.food_preference.food_preference_script')
      assert(type(T) == 'table', 'FoodPreferenceTrait missing')
      local act, des = rawget(T, 'activate'), rawget(T, '__user_destroy')
      local okA, whyA = TIG._matches(act, V.PIN_ACTIVATE)
      assert(okA, "ACE's activate is not the pinned body: " .. tostring(whyA))
      local okD, whyD = TIG._matches(des, V.PIN_DESTROY)
      assert(okD, "ACE's destroy is not the pinned body: " .. tostring(whyD))
      local CC = radiant.mods.require('stonehearth.components.consumption.consumption_component')
      local cact = type(CC) == 'table' and rawget(CC, 'activate')
      assert(type(cact) == 'function', 'ConsumptionComponent.activate missing')
      T.activate = V._wrap_activate(act)
      rawset(T, '__user_destroy', V._wrap_destroy(des))
      CC.activate = V._wrap_consumption_activate(cact)
      V.on = true
   end)
   if not ok then
      log:always('PATCH v553_fix SKIPPED (%s)', tostring(err))
      return
   end
   log:always('PATCH v553_fix INSTALLED (each food or drink trait owns only the fields it names; the last added wins per field and a removed one gives the field back; also after the consumption component\'s activate on a load)')
   pcall(function() require('lib.perf_counters').register('v553', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dc6165e6
