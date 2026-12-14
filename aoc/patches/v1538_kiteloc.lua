--[[
   V-1538 a ranged fighter whose target has no place in the world does not back off instead of failing (gate v1538_fix,
   default on; kill switch mods.aoc.v1538_fix=false; server, with ACE; MPGate first).

   ACE's CombatIdleKite:start_thinking (ai/actions/combat/combat_idle_kite_action.lua:16-45) reads the fighter's and the
   target's world locations (:30-31) and compares their heights (:34). A target that is still valid but stands nowhere
   (removed from the world, carried, being moved) gives nil, and :34 fails with «attempt to index local
   'target_location'» (seen once in a two-player boot, cells_control_20261208_152555). The action already gives up
   quietly for a friendly target or a fighter without a weapon (:19-27).

   Fix: a wrapper on start_thinking: when the target is gone, or the fighter or the target has no world location, the
   action gives no think output and returns, as it does without a weapon; every other call runs ACE's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1538'))
local _installed = false
local _c = { calls = 0, no_location = 0, delegated_mp = 0, cell_no_location = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'CombatIdleKite', 'start_thinking', { 'stonehearth_ace/ai/actions/combat/combat_idle_kite_action.lua' }, 16, 45, '8a54365d:1076' }

function V._make(old, location_of)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args, ...)
      end
      _c.calls = _c.calls + 1
      local target = type(args) == 'table' and args.target or nil
      if target == nil or not target:is_valid() or location_of(entity) == nil or location_of(target) == nil then
         if V._cell_active then
            _c.cell_no_location = _c.cell_no_location + 1
         else
            _c.no_location = _c.no_location + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V1538 DELIVERED #1 a fighter or its target had no place in the world: no backing off this time')
            end
         end
         return
      end
      return old(self, ai, entity, args, ...)
   end
end

function V._install(C, matches, location_of)
   if type(C) ~= 'table' then error('CombatIdleKite missing', 0) end
   if rawget(C, '_aoc_v1538') ~= nil then error('already patched', 0) end
   local fn = rawget(C, 'start_thinking')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('start_thinking is not ACE\'s pinned body: ' .. tostring(got), 0) end
   C._aoc_v1538 = true
   C.start_thinking = V._make(fn, location_of)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1538_fix', true) == false then
      log:always('PATCH v1538_fix SKIPPED (kill switch mods.aoc.v1538_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1538_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function()
      local F = radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_kite_action')   -- a compound factory
      V._install(type(F) == 'table' and (rawget(F, '_base_action') or F) or nil, require('patches.v098_lazy_matmap').matches,
         function(e) return radiant.entities.get_world_location(e) end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1538', _c) end) end
   log:always('PATCH v1538_fix %s', ok and 'INSTALLED (a ranged fighter whose target has no place in the world does not back off; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0890d807
