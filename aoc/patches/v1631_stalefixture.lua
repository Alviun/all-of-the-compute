--[[
   V-1631 Moving a fixture that the same building's data no longer holds does nothing instead of stopping the edit
   (gate v1631_fix, default on; kill switch mods.aoc.v1631_fix=false; server, MPGate first; with and without ACE).

   BuildingService:displace_fixture_command (the game's services/server/building/building_service.lua:986-993; ACE
   keeps it) reads the fixture with get_data, which asserts 'no data for bid' (:144) when the fixture is gone: two
   players in one building, one removes a lamp while the other drags it (field 9c565174, the 1.0.0 path :990 from
   do_mutation_command :585, a session with two players; Codex G-1543). The command runs inside do_mutation_command's
   transaction (_begin_command at :584), so the error leaves the edit half begun. The game already guards the same race
   for a removal: destroy_structure_command (:448-457) returns when has_data is false ("the MP case where two clients
   try to erase the same object").

   Fix: the same guard for a move: a fixture without data is not moved and the command returns, as the game's removal
   does; anything with data runs the game's body. Pinned to the game's body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1631'))
local _installed = false
local _c = { calls = 0, skipped = 0, cell_skipped = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'services/server/building/building_service.lua', 986, 993, 'e3520e89:539' }

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._wrap(old)
   return function(self, building_id, fixture_bid, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, building_id, fixture_bid, ...)
      end
      _c.calls = _c.calls + 1
      -- the same condition the game's get_data asserts on (:144 asserts has_data(bid))
      if not self:has_data(fixture_bid) then
         if V._cell_active then
            _c.cell_skipped = _c.cell_skipped + 1
         else
            _c.skipped = _c.skipped + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1631 DELIVERED #1 a move of a fixture that was already removed did nothing instead of stopping the edit') end)
            end
         end
         return
      end
      return old(self, building_id, fixture_bid, ...)
   end
end

-- exposed for the offline test
function V._install(BS)
   assert(type(BS) == 'table', 'BuildingService missing')
   assert(rawget(BS, '_aoc_v1631_installed') == nil, 'already patched')
   local ok, why = V._pinned(rawget(BS, 'displace_fixture_command'))
   assert(ok, 'displace_fixture_command is not the game\'s pinned body: ' .. tostring(why))
   assert(type(BS.has_data) == 'function', 'has_data missing')
   rawset(BS, '_aoc_v1631_installed', true)
   BS.displace_fixture_command = V._wrap(BS.displace_fixture_command)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1631_fix', true) == false then
      log:always('PATCH v1631_fix SKIPPED (kill switch mods.aoc.v1631_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.building.building_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1631', _c) end) end
   log:always('PATCH v1631_fix %s', ok and 'INSTALLED (a move of a fixture without data does nothing, as the game\'s removal does)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b5890134
