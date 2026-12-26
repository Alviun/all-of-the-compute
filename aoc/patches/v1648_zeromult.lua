--[[
   V-1648 A bonus in percent also counts when it starts from nothing (gate v1648_fix, default on; kill switch
   mods.aoc.v1648_fix=false; server; MPGate first).

   Three attributes are a share on top of the normal value, so "nothing special" is 0: calculate_healing adds
   base * multiplicative_heal_modifier (the game's combat_service.lua:296-326), calculate_damage adds
   base * multiplicative_dmg_modifier (:212-223, ACE's ace_combat_service.lua:123-139) and ACE adds
   healing * multiplicative_heal_received_modifier (:201-222). ACE's buffs change them with "multiply", and
   AttributesComponent:_recalculate (attributes_component.lua:421-517) takes value * multiply + add: 0 * 1.1 is still 0.
   So the cleric's Blessed Regalia and Heroes' Legacy ("Healing Efficiency by 10%" and "by 12%") heal nothing extra, the
   cleric's weakening aura, the weakening toxin and cold weather take no damage away, and an enemy that is Flanked,
   Rebuked or Shocked is healed as before.

   Fix: a factor m on such a share v means (1 + v) * m - 1, which is v * m + (m - 1). While _recalculate runs for one of
   the names, the missing m - 1 stands last in the entity's modifier list as one more modifier and is taken out again;
   the body, its rounding, limits and events are the game's own. An attribute without a "multiply" is not touched.

   ACE's Potion of Last Stand has the same fate by a name: it raises multiplicative_damage_modifier, which nothing reads,
   so "Damage dealt is greatly increased" gives nothing. modify_attribute gets the name calculate_damage reads. Its "will
   not receive any healing effects" is a "max 0" on the share, which is a plain heal; none is -1.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1648'))
local _installed = false
local _c = { corrected = 0, mp = 0, faults = 0, renamed = 0, unhealed = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.SHARES = {
   multiplicative_heal_modifier = true,
   multiplicative_dmg_modifier = true,
   multiplicative_heal_received_modifier = true,
}

-- a name only ACE's potion writes and nothing reads
V.NAMES = { multiplicative_damage_modifier = 'multiplicative_dmg_modifier' }
V.NO_HEALING = 'multiplicative_heal_received_modifier'

-- the factors on one attribute: all of them, and those the player may see
function V._factors(list)
   local all, seen, n = 1, 1, 0
   for _, modifier in ipairs(list) do
      local m = modifier:get_multiply_by()
      if m then
         n = n + 1
         all = all * m
         if not modifier:get_private() then seen = seen * m end
      end
   end
   return all, seen, n
end

local function _extra(Modifier, self, name, add, private)
   local modifier = Modifier(self, name)
   modifier:_set_add_by(add)
   modifier:_set_private(private)
   return modifier
end

function V._install(C, Modifier)
   assert(type(C) == 'table', 'AttributesComponent missing')
   assert(rawget(C, '_aoc_v1648') == nil, 'already patched')
   local orig = C._recalculate
   assert(type(orig) == 'function', '_recalculate missing')
   assert(type(Modifier) == 'table' and type(Modifier._set_add_by) == 'function' and type(Modifier._set_private) == 'function'
      and type(Modifier.get_multiply_by) == 'function' and type(Modifier.get_private) == 'function', 'AttributeModifier changed')
   local modify = C.modify_attribute
   assert(type(modify) == 'function', 'modify_attribute missing')
   rawset(C, '_aoc_v1648', true)
   C.modify_attribute = function(self, name, data, ...)
      if MPGate.latched() then return modify(self, name, data, ...) end
      if V.NAMES[name] then
         _c.renamed = _c.renamed + 1
         name = V.NAMES[name]
      elseif name == V.NO_HEALING and type(data) == 'table' and data.max == 0 then
         _c.unhealed = _c.unhealed + 1
         local own = {}   -- the table is the buff's shared JSON
         for k, v in pairs(data) do own[k] = v end
         own.max = -1
         data = own
      end
      return modify(self, name, data, ...)
   end
   C._recalculate = function(self, name, ...)
      if not V.SHARES[name] then return orig(self, name, ...) end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, name, ...)
      end
      local list = self._modifiers and self._modifiers[name]
      if not list or #list == 0 then return orig(self, name, ...) end
      local all, seen, n = V._factors(list)
      if n == 0 or (all == 1 and seen == 1) then return orig(self, name, ...) end
      local count = #list
      list[count + 1] = _extra(Modifier, self, name, seen - 1, nil)
      if all ~= seen then list[count + 2] = _extra(Modifier, self, name, all - seen, true) end
      -- V301-EXEMPT: raised again unchanged below, after the two extra modifiers are out of the list.
      local ok, err = pcall(orig, self, name, ...)
      for i = #list, count + 1, -1 do list[i] = nil end
      if not ok then
         _c.faults = _c.faults + 1
         error(err, 0)
      end
      _c.corrected = _c.corrected + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1648 DELIVERED #1 %s on %s counts x%.2f (was 0)', name, tostring(self._entity), all) end)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1648_fix', true) == false then
      log:always('PATCH v1648_fix SKIPPED (kill switch mods.aoc.v1648_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.attributes.attributes_component'),
         radiant.mods.require('stonehearth.components.attributes.attribute_modifier'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1648', _c) end) end
   log:always('PATCH v1648_fix %s', ok and 'INSTALLED (a percentage on healing or damage also counts when it starts from nothing)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ae8957f5
