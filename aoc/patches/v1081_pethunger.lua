--[[
   V-1081 (gate v1081_fix, default on; kill switch false; server, ACE only): a pet's hunger rethink reads its calories
   once instead of twice.

   ACE's PetEat:_rethink (ai/actions/pet/pet_eat_action.lua:41-65) asks the consumption component for its hunger score
   and then its hunger state; both base getters (consumption_component.lua:63-75 and :77-88) read the same calories
   value. While both getters are the pinned base bodies, the replica reads calories once and computes the score and
   the state with their exact expressions; otherwise it calls both as before. Every ai call (debug text with the score,
   think output set or cleared, utility, the looking_for_food event) is the same (offline, 20 000 sequences:
   tools/tests/v1081_pethunger.test.lua). Pinned bodies; multiplayer latch first.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1081'))

local _installed = false
local _c = { calls = 0, passed = 0 }
V.counters = _c

V.PIN_RETHINK = { 'stonehearth_ace/ai/actions/pet/pet_eat_action.lua', 41, 65, 'f55beb1b:1138' }
V.PIN_STATE = { 'stonehearth/components/consumption/consumption_component.lua', 63, 75, 'e136193f:782' }
V.PIN_SCORE = { 'stonehearth/components/consumption/consumption_component.lua', 77, 88, 'cbba9223:686' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V.wrap(orig, score_fn, state_fn)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      local consumption = self._entity:get_component('stonehearth:consumption')
      if not consumption or consumption.get_hunger_score ~= score_fn or consumption.get_hunger_state ~= state_fn then
         _c.passed = _c.passed + 1
         return orig(self)
      end
      _c.calls = _c.calls + 1
      -- consumption_component.lua:77-88 and :63-75 on one calories read
      local calories = consumption._expendable_resources_component:get_value('calories')
      local hunger_score
      if calories <= consumption._malnourished_threshold then
         hunger_score = 1.0
      elseif calories <= consumption._famished_threshold then
         hunger_score = 0.66 + 0.33 * (1 - (calories - consumption._malnourished_threshold) / (consumption._famished_threshold - consumption._malnourished_threshold))
      elseif calories <= consumption._hungry_threshold then
         hunger_score = 0.33 + 0.33 * (1 - (calories - consumption._famished_threshold) / (consumption._hungry_threshold - consumption._famished_threshold))
      else
         hunger_score = 0.33 * (1 - (calories - consumption._hungry_threshold) / (consumption._sated_threshold - consumption._hungry_threshold))
      end
      local levels = stonehearth.constants.hunger_levels
      local hunger_state
      if calories > consumption._sated_threshold then
         hunger_state = levels.SATED
      elseif calories <= consumption._malnourished_threshold then
         hunger_state = levels.STARVING
      elseif calories <= consumption._famished_threshold then
         hunger_state = levels.FAMISHED
      elseif calories <= consumption._hungry_threshold then
         hunger_state = levels.HUNGRY
      else
         hunger_state = levels.NEUTRAL
      end
      -- pet_eat_action.lua:49-64
      if hunger_state >= stonehearth.constants.hunger_levels.HUNGRY then
         self._ai:set_debug_progress('ready; hunger = ' .. hunger_score)
         if not self._ready then
            self._ai:set_think_output()
            self._ready = true
            radiant.events.trigger_async(self._entity, 'stonehearth:entity:looking_for_food')
         end
      else
         self._ai:set_debug_progress('not ready; hunger = ' .. hunger_score)
         if self._ready then
            self._ai:clear_think_output()
            self._ready = false
         end
      end

      self._ai:set_utility(hunger_score)
   end
end

-- P: the PetEat class (the compound factory's _base_action); CC: the consumption component class
function V.install_on(P, CC)
   assert(type(P) == 'table' and rawget(P, '_aoc_v1081') == nil, 'class missing or already patched')
   local ok, why = _pinned(rawget(P, '_rethink'), V.PIN_RETHINK)
   assert(ok, 'PetEat:_rethink is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(type(CC) == 'table' and CC.get_hunger_state or nil, V.PIN_STATE)
   assert(ok, 'get_hunger_state is not the pinned base body: ' .. tostring(why))
   ok, why = _pinned(CC.get_hunger_score, V.PIN_SCORE)
   assert(ok, 'get_hunger_score is not the pinned base body: ' .. tostring(why))
   rawset(P, '_aoc_v1081', true)
   P._rethink = V.wrap(rawget(P, '_rethink'), CC.get_hunger_score, CC.get_hunger_state)
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1081_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1081_fix', true) == false then
      log:always('PATCH v1081_fix SKIPPED (kill switch mods.aoc.v1081_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local f = radiant.mods.require('stonehearth_ace.ai.actions.pet.pet_eat_action')
      V.install_on(f and f._base_action, radiant.mods.require('stonehearth.components.consumption.consumption_component'))
   end)
   if ok then
      log:always('PATCH v1081_fix INSTALLED (a pet hunger rethink reads its calories once)')
   else
      log:always('PATCH v1081_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1081', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5ce67455
