--[[
   V-1672 A thing reserved by someone who is gone can be reserved again after a load (gate v1672_fix, default on; kill
   switch mods.aoc.v1672_fix=false; server; MPGate first).

   A lasting reservation is saved with the thing (lease_component.lua; lasting ones are made by a trade for the goods on
   offer and by ACE's fire pit for its wood and embers). When the one who holds it is removed from the world and the
   town is saved, the save has the reservation but no owner. The game's code handles both a missing owner and a removed
   one when it only asks (can_acquire :113-126: "free"), but the reservation itself asks only whether the owner is
   removed (:62) and stops at a script error (8de32815, players' error reports since 0.99.2). So the thing looks free,
   every hearthling that tries to take it fails, and nobody can ever carry it away.

   Fix: a reservation without an owner is taken away just before the game's own code runs, which then makes a new one as
   it does for an owner who was removed. Every other reservation is the game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1672'))
local _installed = false
local _c = { freed = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

function V._install(C)
   assert(rawget(C, '_aoc_v1672') == nil, 'already patched')
   local orig = rawget(C, 'acquire')
   assert(type(orig) == 'function' and type(rawget(C, '_get_faction')) == 'function', 'the lease component has another shape')
   C._aoc_v1672 = true
   C.acquire = function(self, lease_name, entity, persistent, duration, faction)
      if entity and not MPGate.latched() then
         local factions = self._factions
         local leases = factions and factions[faction or radiant.entities.get_player_id(entity)]
         local lease = leases and leases[lease_name]
         if lease and lease.owner == nil then
            leases[lease_name] = nil
            _c.freed = _c.freed + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V1672 DELIVERED #1 %s was reserved (%s) by someone who is gone; it can be taken again', tostring(self._entity), tostring(lease_name)) end)
            end
         end
      end
      return orig(self, lease_name, entity, persistent, duration, faction)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1672_fix', true) == false then
      log:always('PATCH v1672_fix SKIPPED (kill switch mods.aoc.v1672_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.components.lease.lease_component')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1672', _c) end) end
   log:always('PATCH v1672_fix %s', ok and 'INSTALLED (a thing reserved by someone who is gone can be reserved again)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 91a99d08
