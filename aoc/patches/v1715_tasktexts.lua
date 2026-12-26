--[[
   V-1715 What a hearthling is doing, in words that fit (gate v1715_fix, default on; kill switch mods.aoc.v1715_fix=false;
   server, multiplayer too: only the text in the citizen list and on the selected hearthling changes).

   The engine writes an action's own text (status_text_key) through the AI component's set_status_text_key when the action
   starts, and leaves the text that was there when the action has none (FUN_1810cccd0 / FUN_180f6deb0).
     - Tilling a new field says "planting crop" (till_entire_field_action.lua:3): it says "plowing field".
     - Fetching better equipment has no text (upgrade_equipment_action.lua): "getting better equipment".
     - Going to destroy something marked with Destroy has no text (clear_item_adjacent.lua): "destroying <name>", set when
       the action starts, like the game's harvest text.
     - ACE's simple well and crude beds are upgraded under the general "transforming <name>" (transform_adjacent.lua:22-30),
       while ACE's own "upgrading <name>" is used by nothing: these four say "upgrading".
     - One idle spell in EVERY of the towns' own hearthlings reads ACE's unused joke instead of "idle", until the hearthling
       does something else. get_status_text_key still answers "idle" for it, so code that asks is not fooled. A plain
       count picks the spell: the game's random numbers are not touched.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1715'))
local _installed = false
local _c = { plow = 0, gear = 0, destroy = 0, upgrade = 0, spells = 0, cheese = 0 }
V.counters = _c

local GAME, OWN = 'stonehearth:ai.actions.status_text.', 'aoc:ai.actions.status_text.v1715_'
V.IDLE, V.CHEESE = GAME .. 'idle', OWN .. 'cheese'
V.PLANT, V.PLOW = GAME .. 'plant_crop', OWN .. 'plow'
V.GEAR, V.DESTROY = OWN .. 'gear', OWN .. 'destroy'
V.TRANSFORM, V.UPGRADE = 'stonehearth_ace:ai.actions.status_text.transform', 'stonehearth_ace:ai.actions.status_text.upgrading'
V.UPGRADES = {
   ['stonehearth_ace:construction:simple:water_well'] = true,
   ['stonehearth_ace:furniture:clay_bed_crude'] = true,
   ['stonehearth_ace:furniture:stone_bed_crude'] = true,
   ['stonehearth_ace:furniture:wood_bed_crude'] = true,
}
V.EVERY = 50
local KIND = { [V.IDLE] = 'idle', [V.TRANSFORM] = 'transform', [V.PLOW] = 'plow', [V.GEAR] = 'gear', [V.DESTROY] = 'destroy' }

local _told = {}
local function _tell(kind, entity)
   _c[kind] = _c[kind] + 1
   if not _told[kind] then
      _told[kind] = true
      pcall(function() log:always('V1715 DELIVERED %s: %s', kind, tostring(entity)) end)
   end
end

-- one of a player town's own hearthlings (idle is also what animals, visitors and monsters do)
local function _hearthling(e)
   if not e or not e:is_valid() then return false end
   local pop = stonehearth.population:get_population(e:get_player_id())
   return pop and not pop:is_npc() and pop:is_citizen(e) or false
end

local function _upgraded(e)
   return e and e:is_valid() and V.UPGRADES[e:get_uri()] or false
end

function V._wrap_set(old)
   return function(self, key, data, ...)
      local kind = KIND[key]
      if kind == 'idle' then
         local was = self._sv.status_text_key
         if was == V.CHEESE then
            key = V.CHEESE
         elseif was ~= V.IDLE then
            local ok, own = pcall(_hearthling, self._entity)
            if ok and own then
               _c.spells = _c.spells + 1
               if _c.spells % V.EVERY == 0 then
                  key = V.CHEESE
                  _tell('cheese', self._entity)
               end
            end
         end
      elseif kind == 'transform' then
         local ok, yes = pcall(_upgraded, data and data.target)
         if ok and yes then
            key = V.UPGRADE
            _tell('upgrade', self._entity)
         end
      elseif kind then
         _tell(kind, self._entity)
      end
      return old(self, key, data, ...)
   end
end

function V._wrap_get(old)
   return function(self, ...)
      local key = old(self, ...)
      if key == V.CHEESE then return V.IDLE end
      return key
   end
end

-- till, gear: the compound actions of the two files (their class is the factory's _base_action); clear: ClearItemAdjacent
function V._install(AI, till, gear, clear)
   assert(type(AI) == 'table' and rawget(AI, '_aoc_v1715') == nil, 'AIComponent missing or already patched')
   local set, get = AI.set_status_text_key, AI.get_status_text_key
   assert(type(set) == 'function' and type(get) == 'function', 'the activity text functions are missing')
   local T, G = till and till._base_action, gear and gear._base_action
   assert(type(T) == 'table' and T.status_text_key == V.PLANT, 'the tilling action has another text')
   assert(type(G) == 'table' and G.status_text_key == nil, 'the equipment action has a text')
   assert(type(clear) == 'table' and clear.does == 'stonehearth:clear_item_adjacent' and clear.start == nil, 'the destroy action has another shape')
   rawset(AI, '_aoc_v1715', true)
   AI.set_status_text_key = V._wrap_set(set)
   AI.get_status_text_key = V._wrap_get(get)
   T.status_text_key = V.PLOW
   G.status_text_key = V.GEAR
   clear.start = function(self, ai, entity, args)
      ai:set_status_text_key(V.DESTROY, { target = args.item })
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1715_fix', true) == false then
      log:always('PATCH v1715_fix SKIPPED (kill switch mods.aoc.v1715_fix=false)')
      return
   end
   local every = tonumber(radiant.util.get_config('v1715_every', V.EVERY))      -- cells only
   if every and every >= 1 then V.EVERY = math.floor(every) end
   local req = radiant.mods.require
   local ok, err = pcall(function()
      V._install(req('stonehearth.components.ai.ai_component'), req('stonehearth.ai.actions.till_entire_field_action'),
         req('stonehearth.ai.actions.upgrade_equipment.upgrade_equipment_action'), req('stonehearth.ai.actions.clear_item_adjacent'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1715', _c) end) end
   log:always('PATCH v1715_fix %s', ok and 'INSTALLED (plowing, destroying, fetching better equipment and upgrading say so in the citizen list)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6fa7401e
