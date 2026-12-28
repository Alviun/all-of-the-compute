--[[
   V-1740 Fear is felt after the flight, and half light is no reward (gate v1740_fix, default on; kill switch
   mods.aoc.v1740_fix=false; server; MPGate first; with and without ACE).

   CombatStateComponent:set_panicking_from (combat_state_component.lua:249-257) notes "add the thought" at every change
   of what the hearthling flees from, the end of a flight included, and _set_in_combat (:112-125) gives the thought
   "Feared for my life" (-8, 18 h) when a fight ends. Two things follow:
     - somebody who flees without fighting, as every worker does, gets no thought. The note stays, and the thought comes
       after the next fight, however bravely that one was fought.
     - somebody who panicked in a fight gets the thought after it, the end of the flight notes it anew, and the next fight
       without any panic gives it again.
   Fix: the end of a flight notes nothing. If the thought is still owed when the flight ends outside a fight, it comes
   then; inside a fight it comes when the fight ends, as in the game.

   ACE splits light into more steps (data/happiness/thoughts.json, darkness): full light, 10, is neutral (0), 0 to 5 is
   "light" (0) and hidden, but 5 to 10 is "bright", +3 with the game's old text "Dark Environment: This area isn't very
   well lit". ACE has no text of its own for that step. Somebody who stands a little in the dark was thus happier than
   somebody in full light, for being in the dark. Fix: that step counts as the "light" step below it. If full light itself
   comes to give the bonus, nothing is changed.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1740'))
local _installed = false
local _c = { after_flight = 0, not_noted = 0, half_light = 0, delivered = 0, delivered_light = 0 }
V.counters = _c
V._cell_active = false

local PANICKED = 'stonehearth:thoughts:combat:panicked'
local DARKNESS = 'stonehearth:thoughts:darkness'
local FULL_LIGHT = 10      -- ace_darkness_observer.lua LIGHT_SCORE

function V._install_flight(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1740') == nil, 'CombatStateComponent missing or already patched')
   local orig = C.set_panicking_from
   assert(type(orig) == 'function' and type(C._set_in_combat) == 'function', 'set_panicking_from missing')
   rawset(C, '_aoc_v1740', true)
   C.set_panicking_from = function(self, threat, ...)
      if MPGate.latched() then return orig(self, threat, ...) end
      local was, owed = self._sv.panicking_from_id, self._should_add_panic_thought
      orig(self, threat, ...)
      if was == nil or self._sv.panicking_from_id ~= nil then return end      -- a flight begins or goes on
      if owed and not self._in_combat then
         self._should_add_panic_thought = false
         if not self._entity:get_component('stonehearth:thoughts') then return end      -- a squirrel flees too, and has no moods
         radiant.entities.add_thought(self._entity, PANICKED)
         _c.after_flight = _c.after_flight + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1740 DELIVERED #1 %s feels the fear after the flight', tostring(self._entity)) end)
         end
      else
         self._should_add_panic_thought = owed
         _c.not_noted = _c.not_noted + 1
      end
   end
end

function V._install_light(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1740') == nil, 'HappinessComponent missing or already patched')
   local orig = C._get_thought_data_for_value
   assert(type(orig) == 'function' and type(C.get_category_data) == 'function', '_get_thought_data_for_value missing')
   rawset(C, '_aoc_v1740', true)
   C._get_thought_data_for_value = function(self, category_name, value, ...)
      local data = orig(self, category_name, value, ...)
      if category_name ~= DARKNESS or not data or MPGate.latched() then return data end
      local steps = self:get_category_data(category_name).thresholds
      local bright, light = steps.bright, steps.light
      if data ~= bright or not light or orig(self, category_name, FULL_LIGHT) == bright then return data end
      _c.half_light = _c.half_light + 1
      if _c.delivered_light == 0 and not V._cell_active then
         _c.delivered_light = 1
         pcall(function() log:always('V1740 DELIVERED #2 %s gets no bonus for half light', tostring(self._entity)) end)
      end
      return light
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1740_fix', true) == false then
      log:always('PATCH v1740_fix SKIPPED (kill switch mods.aoc.v1740_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install_flight(radiant.mods.require('stonehearth.components.combat_state.combat_state_component'))
      V._install_light(radiant.mods.require('stonehearth.components.happiness.happiness_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1740', _c) end) end
   log:always('PATCH v1740_fix %s', ok and 'INSTALLED (fear is felt after the flight; half light is no reward)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 30b891d8
