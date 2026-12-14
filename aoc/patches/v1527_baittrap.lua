--[[
   V-1527 A bait trap leaves alone a wild animal that has no trap data (gate v1527_fix, default on; kill switch
   mods.aoc.v1527_fix=false; server, with and without ACE; MPGate first).

   The game's bait trap accepts every entity of the critters player (bait_trap_component.lua:161-162), and try_trap
   (:165-188) then reads the animal's stonehearth:bait_trap entity data without a check (:167-168). Animals without that
   data, ACE's wild young (cow, sheep, turkey, rabbit, duck, ostrich), its duck and Candledark frog and the game's own
   woodchuck and mammoth among them, stop the trap with «attempt to index local 'data' (a nil value)» when they walk
   into it (diagnostics 3b14410a: 5 errors at 2 installs to 0.99.0).

   Fix: a wrapper on try_trap: an animal without the data, or whose data has no catch_chance arithmetic can use (a mod's critter in
   the trapping grounds' spawn list; :173 «attempt to perform arithmetic on local 'catch_chance'», diagnostics 13309282,
   CR-793), is not caught and nothing is triggered (false, the outcome of the failed call today without the error);
   every other animal runs the game's body unchanged, its random draws included. A catch_chance without
   trigger_trap_on_failure_chance (:179) is not covered (never seen; it would need a body replica). MP runs the game's
   body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1527'))
local _installed = false
local _c = { calls = 0, no_data = 0, no_chance = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'BaitTrapComponent', 'try_trap', { 'stonehearth/components/trapping/bait_trap_component.lua' }, 165, 188, '89fdb846:917' }

function V._make(old, get_entity_data)
   return function(self, target, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, target, ...)
      end
      _c.calls = _c.calls + 1
      local data = get_entity_data(target, 'stonehearth:bait_trap')
      local untrappable = data == nil or type(data) ~= 'table' or tonumber(data.catch_chance) == nil
      if untrappable then
         if data == nil then _c.no_data = _c.no_data + 1 else _c.no_chance = _c.no_chance + 1 end
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1527 DELIVERED #1 a bait trap left alone an animal without usable trap data')
         end
         return false
      end
      return old(self, target, ...)
   end
end

function V._install(C, matches, get_entity_data)
   if type(C) ~= 'table' then error('BaitTrapComponent missing', 0) end
   if rawget(C, '_aoc_v1527') ~= nil then error('already patched', 0) end
   local fn = rawget(C, 'try_trap')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('try_trap is not the game\'s pinned body: ' .. tostring(got), 0) end
   if type(get_entity_data) ~= 'function' then error('radiant.entities.get_entity_data missing', 0) end
   C._aoc_v1527 = true
   C.try_trap = V._make(fn, get_entity_data)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1527_fix', true) == false then
      log:always('PATCH v1527_fix SKIPPED (kill switch mods.aoc.v1527_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.trapping.bait_trap_component'),
         require('patches.v098_lazy_matmap').matches,
         function(e, key) return radiant.entities.get_entity_data(e, key) end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1527', _c) end) end
   log:always('PATCH v1527_fix %s', ok and 'INSTALLED (a bait trap leaves alone an animal without usable trap data; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1908760
