--[[
   V-1654 Healers among the enemies heal again outside a fight (gate v1654_fix, default on; kill switch
   mods.aoc.v1654_fix=false; server; MPGate first; ACE only).

   When a healer's friend is hurt but not in a fight, ACE gives the healing to the healer's town as a job for its
   "healing" group (ace_find_healable_target_observer.lua:80-100), so that a herbalist can do it too. Only a player's town
   has that group (population/data/player_task_groups.json); the towns of the forest, the goblins, the undead and other
   peoples have two groups (humanoid_task_groups.json). There Town:create_task_for_group stops at its assertion: the
   Entling Mage of ACE's forest raids and the game's own cleric among other peoples heal nobody, and every change of a
   hurt friend gives the script error "task group stonehearth:task_groups:healing not in town".

   Fix: for such a healer the job goes to the healer's own unit-control group, where the game without ACE puts every
   healing and ACE every healing in a fight. ACE's body runs unchanged: for the length of that one call the town's
   "healing" group is the healer's own, and it is taken out again also after a fault.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1654'))
local _installed = false
local _c = { calls = 0, own_group = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.GROUP = 'stonehearth:task_groups:healing'
V.SOLO = 'stonehearth:task_groups:solo:combat_unit_control'

-- the town whose healing group is missing, and the healer's own group
function V.missing(self, target)
   if not (target and target:is_valid()) or stonehearth.combat:is_in_combat(target) then return nil end
   local town = stonehearth.town:get_town(self._entity)
   local groups = town and town._task_groups
   if type(groups) ~= 'table' or groups[V.GROUP] ~= nil then return nil end
   local ai = self._entity:get_component('stonehearth:ai')
   return groups, ai and ai:get_task_group(V.SOLO)
end

function V._install(C)
   assert(type(C) == 'table', 'FindHealableTargetObserver missing')
   assert(rawget(C, '_aoc_v1654') == nil, 'already patched')
   local orig = C._heal_target
   assert(type(orig) == 'function', '_heal_target missing')
   rawset(C, '_aoc_v1654', true)
   C._heal_target = function(self, target, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, target, ...)
      end
      _c.calls = _c.calls + 1
      local found, groups, own = pcall(V.missing, self, target)
      if not found then
         _c.faults = _c.faults + 1
         return orig(self, target, ...)
      end
      if not groups or not own then return orig(self, target, ...) end
      groups[V.GROUP] = own
      -- V301-EXEMPT: raised again unchanged below, after the group is out of the town.
      local ok, err = pcall(orig, self, target, ...)
      groups[V.GROUP] = nil
      if not ok then error(err, 0) end
      _c.own_group = _c.own_group + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1654 DELIVERED #1 %s heals %s through its own group', tostring(self._entity), tostring(target)) end)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1654_fix', true) == false then
      log:always('PATCH v1654_fix SKIPPED (kill switch mods.aoc.v1654_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1654', _c) end) end
   log:always('PATCH v1654_fix %s', ok and 'INSTALLED (healers without a town of their own heal outside a fight)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd7bd381
