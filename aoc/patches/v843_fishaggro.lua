--[[
   V-843 (gate v843_fix, default on, kill switch mods.aoc.v843_fix=false; SP-only via lib.mp_gate). Alviun 2026-10-27:
   monsters must never target fish. In his save a giant zombie kept the ACE fish `stonehearth_ace:fish:dark` 25 blocks
   below it in water as its primary target: it engaged, its path search failed, it dropped the target and went idle,
   then picked it up again, standing still between "engaged in combat" and idle.

   ACE's fish carry the player `aquatic_animals` (stonehearth_ace/mixins/aquatic/aquatic.json), which hostile players
   such as the undead treat as an enemy, and a health attribute, so the stock aggro observer
   (aggro_observer.lua:107-120) tracks them like any killable entity in its sight sensor.

   Fix: AggroObserver._on_added_to_sensor ignores a target whose player is `aquatic_animals` and removes any entry the
   aggro table may still hold for it (a target kept from before, which the sensor reports again after a load). Every
   other target runs the stock body. Fish traps and harvesting are untouched; only combat target selection changes.
   MP keeps stock. One bounded `V843 DELIVERED #1` the first time a real target is skipped.
]]

local MPGate = require 'lib.mp_gate'

local V843 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v843'))
local _installed = false
local _c = { skipped = 0, removed = 0, mp = 0, faults = 0, delivered = 0 }
V843.counters = _c
V843.AQUATIC_PLAYER = 'aquatic_animals'

local function _aquatic(target)
   return target ~= nil and target:is_valid() and target:get_player_id() == V843.AQUATIC_PLAYER
end
V843._aquatic = _aquatic

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (no aquatic animals)')
   local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   assert(type(AO) == 'table', 'AggroObserver missing')
   assert(rawget(AO, '_aoc_v843') == nil, 'already patched')
   local orig = AO._on_added_to_sensor
   assert(type(orig) == 'function', '_on_added_to_sensor missing')
   local d = debug.getinfo(orig, 'S')
   assert(tostring(d.short_src):find('aggro_observer', 1, true) and d.linedefined == 107 and d.lastlinedefined == 120,
      '_on_added_to_sensor is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   AO._aoc_v843 = true
   AO._on_added_to_sensor = function(self, id, target, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, id, target, ...)
      end
      local ok, fish = pcall(_aquatic, target)
      if not ok then
         _c.faults = _c.faults + 1
         return orig(self, id, target, ...)
      end
      if not fish then
         return orig(self, id, target, ...)
      end
      _c.skipped = _c.skipped + 1
      pcall(function()
         local tt = self._target_table
         if tt and tt:get_value(target) ~= nil then
            tt:remove_entry(target:get_id())
            _c.removed = _c.removed + 1
         end
      end)
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V843 DELIVERED #1 a monster did not take a fish in the water as a combat target') end)
      end
   end
end

function V843.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v843_fix', true) == false then
      log:always('PATCH v843_fix SKIPPED (kill switch mods.aoc.v843_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v843_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v843', _c) end)
   log:always('PATCH v843_fix INSTALLED (monsters never take a fish (player aquatic_animals) as a combat target; MP keeps stock)')
end

return V843
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9f44254b
