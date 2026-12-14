--[[
   V-1355 A "no" to a Reembark offer that is already decided does nothing (gate v1355_fix, default on; kill switch
   mods.aoc.v1355_fix=false; server; MPGate first).

   ReembarkationEncounter:_on_reject (the game's services/server/game_master/controllers/encounters/
   reembarkation_encounter.lua:64-74; ACE keeps it) removes the bulletin only when it is still there, but always sets
   the reject edge and asks the arc for the next encounter. Both dialogs send one call per click, so a second "no"
   (or a late one) reaches the same, already decided offer: the arc then stops the encounter again, takes the graph's
   first edge for it, which for this offer is the yes/farewell path "destroy reembark_generator", and the old owner
   fails to reach the generator (field error 23959086 on three installs; Codex G-1357 and G-1385: 10/10 and 12
   scenarios, the generator survives and the next offer comes).

   Fix: before anything changes, a "no" whose offer no longer has its own bulletin, is celebrating a "yes", or has
   already chosen its edge returns without effect. The first "no", a fresh offer, the generator's timer and every
   "yes" run the game's method unchanged; the graph, destroy_tree and the yes path are untouched. Pinned to the game's
   body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1355'))
local _installed = false
local _c = { calls = 0, passed = 0, ignored = 0, mp = 0, delivered = 0, cell_ignored = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'reembarkation_encounter.lua', 64, 74, '3aba6815:605' }   -- the game's body; ACE keeps it (0.9.6.21b-0.9.6.22b)

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- true when this offer was already answered: no own bulletin, a "yes" being celebrated, or an edge already chosen
function V._decided(self)
   local sv = self._sv
   return sv == nil or not sv.bulletin or sv.is_celebrating == true or sv.resolved_out_edge ~= nil
end

function V._wrap(old)
   return function(self, session, request, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, session, request, ...)
      end
      _c.calls = _c.calls + 1
      if V._decided(self) then
         if V._cell_active then
            _c.cell_ignored = _c.cell_ignored + 1
         else
            _c.ignored = _c.ignored + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1355 DELIVERED #1 a "no" to a Reembark offer that was already answered did nothing') end)
            end
         end
         return
      end
      _c.passed = _c.passed + 1
      return old(self, session, request, ...)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'ReembarkationEncounter missing')
   assert(rawget(C, '_aoc_v1355_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._on_reject)
   assert(ok, '_on_reject is not the game\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1355_installed', true)
   C._on_reject = V._wrap(C._on_reject)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1355_fix', true) == false then
      log:always('PATCH v1355_fix SKIPPED (kill switch mods.aoc.v1355_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.reembarkation_encounter'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1355', _c) end) end
   log:always('PATCH v1355_fix %s', ok and 'INSTALLED (a "no" to an already answered Reembark offer does nothing)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 202321c5
