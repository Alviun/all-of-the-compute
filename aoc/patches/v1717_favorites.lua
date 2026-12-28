--[[
   V-1717 ACE's food and drink traits: the bonus is for the favorite, a trait without a thought of its own does not
   silence one that has it, and orcs do not get Alcohol Intolerance (gate v1717_fix, default on; kill switch
   mods.aoc.v1717_fix=false; server; MPGate first; ACE only).

   1. ACE's consume_calories and consume_drink (ace_consumption_component.lua:168-201, 283-313) ask only whether the
      hearthling has a favorite, not whether this is it: a tea lover got half as much again out of every drink. In the
      game alone the question was enough, because everything but the favorite is unpalatable there.
      While either body runs the two questions are answered for the item that is eaten or drunk.
   2. _map_thoughts (food_preference_script.lua:59-62, ace_food_preference_script.lua:88-90) also maps the general
      thought of a disgusting meal onto itself for a trait that names none, and the last one mapped wins. Salad Disgust
      then gave the general thought (-10) and not its own (-6) next to a drink trait. That empty mapping is taken back.
   3. ACE lists Alcohol Intolerance twice, in the drink group and outside it. The orcs' list takes it out of the group
      only, so an orc could still draw it. A kingdom whose list took it out of the group does not draw it.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1717'))
local _installed = false
local _c = { not_favorite = 0, favorite = 0, unmapped = 0, struck = 0, delivered = 0, delivered_map = 0, delivered_orc = 0 }
V.counters = _c
V._cell_active = false
V.ATE = 'stonehearth:thoughts:eating:ate_unpalatable'
V.DRANK = 'stonehearth:thoughts:drinking:unpalatable'
V.TRAIT, V.GROUP = 'stonehearth_ace:traits:alcohol_intolerance', 'drink_preference'

local function deliver(n, ...)
   if _c[n] ~= 0 or V._cell_active then return end
   _c[n] = 1
   local args = { ... }
   pcall(function() log:always(unpack(args)) end)
end

function V._install_consumption(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1717') == nil, 'ConsumptionComponent missing or already patched')
   for _, m in ipairs({ 'consume_calories', 'consume_drink', '_has_food_preferences', '_has_drink_preferences' }) do
      assert(type(C[m]) == 'function', m .. ' missing')
   end
   rawset(C, '_aoc_v1717', true)
   for _, m in ipairs({ 'consume_calories', 'consume_drink' }) do
      local orig = C[m]
      C[m] = function(self, item, ...)
         if MPGate.latched() then return orig(self, item, ...) end
         local before = self._aoc_v1717_item
         self._aoc_v1717_item = item
         local ok, err = pcall(orig, self, item, ...)
         self._aoc_v1717_item = before
         if not ok then error(err, 0) end
      end
   end
   for m, field in pairs({ _has_food_preferences = '_food_preferences', _has_drink_preferences = '_drink_preferences' }) do
      local orig = C[m]
      C[m] = function(self, ...)
         local has = orig(self, ...)
         local item = self._aoc_v1717_item
         if not has or item == nil then return has end
         if radiant.entities.is_material(item, self._sv[field]) then
            _c.favorite = _c.favorite + 1
            return has
         end
         _c.not_favorite = _c.not_favorite + 1
         deliver('delivered', 'V1717 DELIVERED #1 %s gets no favorite\'s bonus for %s', tostring(self._entity), tostring(item))
         return false
      end
   end
end

function V._install_thoughts(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1717') == nil, 'FoodPreferenceTrait missing or already patched')
   local orig = C._map_thoughts
   assert(type(orig) == 'function', '_map_thoughts missing')
   rawset(C, '_aoc_v1717', true)
   C._map_thoughts = function(self, ...)
      orig(self, ...)
      if MPGate.latched() then return end
      local thoughts = self._sv._entity:get_component('stonehearth:thoughts')
      if not thoughts then return end
      for _, f in ipairs({ { '_unpalatable_thought', '_unpalatable_thought_id', V.ATE }, { '_drink_unpalatable_thought', '_drink_unpalatable_thought_id', V.DRANK } }) do
         if self[f[1]] == f[3] and self[f[2]] and thoughts:remove_response(self[f[2]], f[3]) then
            _c.unmapped = _c.unmapped + 1
            deliver('delivered_map', 'V1717 DELIVERED #2 %s: %s leaves the thought of a disgusting meal to the trait that has one', tostring(self._sv._entity), tostring(self._sv._uri))
         end
      end
   end
end

function V._install_traits(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1717') == nil, 'PopulationFaction missing or already patched')
   local orig = C._pick_random_trait
   assert(type(orig) == 'function' and type(C._get_traits) == 'function', '_pick_random_trait missing')
   rawset(C, '_aoc_v1717', true)
   C._pick_random_trait = function(self, citizen, current, available, options, ...)
      if not MPGate.latched() and type(available) == 'table' and available[V.TRAIT] then
         local index = self:_get_traits(options and options.foreign_population_uri)
         local group = index and index.groups and index.groups[V.GROUP]
         if group and group[V.TRAIT] == nil then
            available[V.TRAIT] = nil            -- the draw's own copy (deep_copy in _assign_citizen_traits)
            _c.struck = _c.struck + 1
            deliver('delivered_orc', 'V1717 DELIVERED #3 %s cannot draw Alcohol Intolerance: their kingdom\'s list takes it out', tostring(citizen))
         end
      end
      return orig(self, citizen, current, available, options, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1717_fix', true) == false then
      log:always('PATCH v1717_fix SKIPPED (kill switch mods.aoc.v1717_fix=false)')
      return
   end
   local parts, why = {}, {}
   for _, p in ipairs({ { 'favorite', V._install_consumption, 'stonehearth.components.consumption.consumption_component' },
                        { 'thought', V._install_thoughts, 'stonehearth.data.traits.food_preference.food_preference_script' },
                        { 'orcs', V._install_traits, 'stonehearth.services.server.population.population_faction' } }) do
      local ok, err = pcall(function() p[2](radiant.mods.require(p[3])) end)
      if ok then parts[#parts + 1] = p[1] else why[#why + 1] = p[1] .. ': ' .. tostring(err) end
   end
   if #parts > 0 then pcall(function() require('lib.perf_counters').register('v1717', _c) end) end
   log:always('PATCH v1717_fix %s', #why == 0 and 'INSTALLED (the bonus is for the favorite food or drink; own thoughts of a disgusting meal are kept; orcs draw no Alcohol Intolerance)'
      or ('SKIPPED err=' .. table.concat(why, ' | ') .. (#parts > 0 and ('; in: ' .. table.concat(parts, ', ')) or '')))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f198666
