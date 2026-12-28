--[[
   V-1716 A thought that should follow another one comes, and a Loner minds only their own kind (gate v1716_fix, default
   on; kill switch mods.aoc.v1716_fix=false; server; MPGate first; with and without ACE).

   Four thoughts name the one that follows them (thoughts.json next_thought): the pioneering spirit of a new town is
   followed by settling in, a talk a Loner did not want by being alone with their thoughts, enjoyed company by
   loneliness, a crafter's fruitful work by idle hands. HappinessComponent:_expire_thought_event
   (happiness_component.lua:718-726) reads the number of stacks before it takes one away and compares it with 0, but a
   thought that is there has 1. So none of the four ever came when the time was up.

   Fix: when the last stack of a thought ends because its time is up, the one that follows is queued as the game's own
   code means to; the caller adds it. A thought that is taken away (a trait that goes, a new stack that pushes out the
   oldest) is not followed: LonerTrait.destroy takes both of its thoughts away and must not leave one behind.

   LonerTrait:_on_conversation_results (loner_trait.lua:40-56) reads the species of the Loner twice and never the
   partner's, so a talk with a pet counted as one with a person. The game's own comment says what is meant.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1716'))
local _installed = false
local _c = { followed = 0, other_species = 0, delivered = 0, delivered_loner = 0 }
V.counters = _c
V._cell_active = false

function V._install_happiness(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1716') == nil, 'HappinessComponent missing or already patched')
   local orig = C._expire_thought_event
   assert(type(orig) == 'function' and type(C._queue_pending_thought) == 'function', '_expire_thought_event missing')
   rawset(C, '_aoc_v1716', true)
   C._expire_thought_event = function(self, event, expire_time, category_name, ...)
      if MPGate.latched() then return orig(self, event, expire_time, category_name, ...) end
      local key = event and not event.expired and event.end_time and expire_time and event.end_time <= expire_time and event.thought_key
      local last = key and self._sv._thought_stacks[key] == 1
      local pending = #self._pending_thoughts
      orig(self, event, expire_time, category_name, ...)
      if not last or #self._pending_thoughts ~= pending then return end     -- a game that queues it itself is left alone
      local data = self:get_thought_data_for_key(key)
      local follower = data and data.next_thought
      if not follower then return end
      self:_queue_pending_thought(follower, { tooltip_args = event.tooltip_args })
      _c.followed = _c.followed + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1716 DELIVERED #1 %s: %s is followed by %s', tostring(self._entity), key, follower) end)
      end
   end
end

local function species(entity)
   local data = radiant.entities.get_entity_data(entity, 'stonehearth:species')
   return data and data.id
end

function V._install_loner(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1716') == nil, 'LonerTrait missing or already patched')
   local orig = C._on_conversation_results
   assert(type(orig) == 'function', '_on_conversation_results missing')
   rawset(C, '_aoc_v1716', true)
   C._on_conversation_results = function(self, ...)
      if not MPGate.latched() then
         local target = stonehearth.conversation:get_target(self._sv._entity)
         if radiant.entities.exists(target) then
            local own, other = species(self._sv._entity), species(target)
            if own and other and own ~= other then
               _c.other_species = _c.other_species + 1
               if _c.delivered_loner == 0 and not V._cell_active then
                  _c.delivered_loner = 1
                  pcall(function() log:always('V1716 DELIVERED #2 %s does not mind a talk with %s', tostring(self._sv._entity), tostring(target)) end)
               end
               return
            end
         end
      end
      return orig(self, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1716_fix', true) == false then
      log:always('PATCH v1716_fix SKIPPED (kill switch mods.aoc.v1716_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install_happiness(radiant.mods.require('stonehearth.components.happiness.happiness_component'))
      V._install_loner(radiant.mods.require('stonehearth.data.traits.loner.loner_trait'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1716', _c) end) end
   log:always('PATCH v1716_fix %s', ok and 'INSTALLED (a thought that should follow another one comes; a Loner minds only their own kind)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c1e2eb7a
