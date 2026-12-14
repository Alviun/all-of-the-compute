--[[
   V-1530 A patrol party member without a place in the world sits out the formation walk instead of failing (gate
   v1530_fix, default on; kill switch mods.aoc.v1530_fix=false; server, with and without ACE; MPGate first).

   The game's WalkInFormation:start_thinking (ai/actions/walk_in_formation_action.lua:15-41, reached through ACE's
   patrol_as_party_action.lua:18-40) reads the member's grid location (:28) and the leader's (:33); a member that has
   no place in the world gives nil, the test against the waypoint (:31) lets nil through and member_location:distance_to
   (:35) fails (diagnostics 93bb59e3: 9 errors at 2 installs to 0.99.3). The action already gives up quietly when the
   leader has no party component (:20-23).

   Fix: a wrapper on start_thinking: when the member or the leader has no grid location the action gives no think
   output and returns, as it does without a party component; every other call runs the game's body. MP runs the game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1530'))
local _installed = false
local _c = { calls = 0, no_location = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'WalkInFormation', 'start_thinking', { 'stonehearth/ai/actions/walk_in_formation_action.lua' }, 15, 41, '69a13456:1377' }

function V._make(old, location_of)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args, ...)
      end
      _c.calls = _c.calls + 1
      local leader = args and args.leader
      if location_of(entity) == nil or (leader ~= nil and leader:is_valid() and location_of(leader) == nil) then
         _c.no_location = _c.no_location + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1530 DELIVERED #1 a patrol member without a place in the world sat out a formation walk')
         end
         return
      end
      return old(self, ai, entity, args, ...)
   end
end

function V._install(C, matches, location_of)
   if type(C) ~= 'table' then error('WalkInFormation missing', 0) end
   if rawget(C, '_aoc_v1530') ~= nil then error('already patched', 0) end
   local fn = rawget(C, 'start_thinking')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('start_thinking is not the game\'s pinned body: ' .. tostring(got), 0) end
   C._aoc_v1530 = true
   C.start_thinking = V._make(fn, location_of)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1530_fix', true) == false then
      log:always('PATCH v1530_fix SKIPPED (kill switch mods.aoc.v1530_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local F = radiant.mods.require('stonehearth.ai.actions.walk_in_formation_action')   -- a compound factory
      V._install(type(F) == 'table' and (rawget(F, '_base_action') or F) or nil, require('patches.v098_lazy_matmap').matches,
         function(e) return radiant.entities.get_world_grid_location(e) end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1530', _c) end) end
   log:always('PATCH v1530_fix %s', ok and 'INSTALLED (a patrol member without a place in the world sits out a formation walk; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 670cf0c2
