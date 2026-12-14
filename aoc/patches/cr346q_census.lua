--[[
   CR-346 delivery-quest bulletin census for V-1026 (gate cr346q_census, default off; server; read-only).
   Around every real DeliveryQuest:_on_recalculate_requirements (stock delivery_quest_encounter.lua 54-61; ACE's quest
   storage listener reaches it too) it records:
     calls / rpc / other     calls, those carrying a UI session (the dialog's bulletin callback) and the rest
     first / same / changed  requirements_met before the call: nil (first readiness), unchanged, changed
     alias                   the bulletin's data table is the quest's bulletin_data table before the call (set_data
                             republishes the same table)
     published               calls that reached Bulletin:set_data
   The wrapper keeps the original call, arguments, returns and errors. One CR346Q row per minute.
]]

local CR346Q = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346q'))
local _installed = false
local _c = { calls = 0, rpc = 0, other = 0, first = 0, same = 0, changed = 0, alias = 0, published = 0, quests = 0, faults = 0 }
CR346Q.counters = _c

local function _install()
   local DQ = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.delivery_quest_encounter')
   assert(type(DQ) == 'table' and type(DQ._on_recalculate_requirements) == 'function', 'DeliveryQuest._on_recalculate_requirements missing')
   local Bulletin = radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin')
   assert(type(Bulletin) == 'table' and type(Bulletin.set_data) == 'function', 'Bulletin.set_data missing')
   local inside = 0
   local o_set = Bulletin.set_data
   Bulletin.set_data = function(self, ...)
      if inside > 0 then pcall(function() _c.published = _c.published + 1 end) end
      return o_set(self, ...)
   end
   local seen = setmetatable({}, { __mode = 'k' })
   local orig = DQ._on_recalculate_requirements
   DQ._on_recalculate_requirements = function(self, session, request, ...)
      local before, alias
      pcall(function()
         local sv = self._sv
         before = sv.bulletin_data and sv.bulletin_data.requirements_met
         alias = sv.bulletin and rawequal(sv.bulletin:get_data(), sv.bulletin_data)
         if not seen[self] then seen[self] = true; _c.quests = _c.quests + 1 end
      end)
      inside = inside + 1
      local r = { pcall(orig, self, session, request, ...) }
      inside = inside - 1
      local ok = pcall(function()
         _c.calls = _c.calls + 1
         -- the engine's session is userdata: no type check
         if session ~= nil and session.player_id ~= nil then _c.rpc = _c.rpc + 1 else _c.other = _c.other + 1 end
         if alias then _c.alias = _c.alias + 1 end
         local after = self._sv.bulletin_data and self._sv.bulletin_data.requirements_met
         if before == nil then _c.first = _c.first + 1
         elseif before == after then _c.same = _c.same + 1
         else _c.changed = _c.changed + 1 end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
   radiant.set_realtime_interval('aoc cr346q census', 60000, function()
      log:always('CR346Q calls=%d rpc=%d other=%d first=%d same=%d changed=%d alias=%d published=%d quests=%d faults=%d',
         _c.calls, _c.rpc, _c.other, _c.first, _c.same, _c.changed, _c.alias, _c.published, _c.quests, _c.faults)
   end)
end

function CR346Q.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('cr346q_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346q_census %s', ok and 'INSTALLED (read-only: V-1026 delivery-quest bulletin republishing)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346Q
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2aa58b2e
