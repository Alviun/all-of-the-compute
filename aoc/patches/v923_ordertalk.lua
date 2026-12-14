--[[
   V-923 (gate v923_fix, default on after its cells; kill switch mods.aoc.v923_fix=false; SP only via lib.mp_gate; Alviun
   2026-10-31 reported it, and confirmed the rule with the 0.96 scope on 2026-11-01). A soldier holding a position runs
   stonehearth:idle in a loop (unit_wait_at_location_action.lua:16-19), so ConversationComponent:is_available
   (conversation_component.lua:130-143) counts it as free to talk; ACE's conversation group (stonehearth:top 0.205)
   outranks defend orders (work 0.1-0.2), and a partner walks to or after a soldier on an attack order with
   ignore_leash (conversation_move_into_position_action.lua:25-30).
   Fix: a pass-through wrapper on ConversationService:can_talk_to_entity (conversation_service.lua:92-119, used both
   when a partner is chosen, social_component.lua:131, and when the talk starts, conversation_initiate_action.lua:83):
   after the stock answer, false when either side has an active army order, read from the service's own registry of
   commanded units (combat_server_commands_service.lua:178-207, cleared on completion and cancel :531-624). Soldiers
   on patrol without an order talk as before. A missing registry keeps the stock answer.
]]

local MPGate = require 'lib.mp_gate'

local V923 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v923'))
local _installed = false
local _c = { calls = 0, refused = 0, mp = 0, delivered = 0 }
V923.counters = _c
V923._cell_active = false   -- set by patches/v1960_cell.lua for its call: the receipt stays unspent

local PIN = { file = 'services/server/conversation/conversation_service', first = 92, last = 119 }

V923._deps = {
   orders = function()
      local svc = stonehearth.combat_server_commands
      local t = type(svc) == 'table' and rawget(svc, '_tasks_by_entity') or nil
      return type(t) == 'table' and t or nil
   end,
}

local function _has_order(orders, e)
   if not (e and e.is_valid and e:is_valid()) then return false end
   return orders[e:get_id()] ~= nil
end
V923._has_order = _has_order

function V923._wrap(C)
   local old = rawget(C, 'can_talk_to_entity')
   assert(type(old) == 'function', 'can_talk_to_entity missing')
   assert(rawget(C, '_aoc_v923') == nil, 'already patched')
   local d = debug.getinfo(old, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(PIN.file, 1, true) and d.linedefined == PIN.first and d.lastlinedefined == PIN.last,
      'can_talk_to_entity is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   rawset(C, '_aoc_v923', true)
   rawset(C, 'can_talk_to_entity', function(self, entity, target, ...)
      local r = old(self, entity, target, ...)
      if not r then return r end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      _c.calls = _c.calls + 1
      local ok, refuse = pcall(function()
         local orders = V923._deps.orders()
         return orders ~= nil and (_has_order(orders, entity) or _has_order(orders, target))
      end)
      if ok and refuse then
         _c.refused = _c.refused + 1
         if _c.delivered == 0 and not V923._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V923 DELIVERED #1 a conversation with a hearthling under an army order was not started') end)
         end
         return false
      end
      return r
   end)
end

function V923.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v923_fix', true) == false then
      log:always('PATCH v923_fix SKIPPED (kill switch mods.aoc.v923_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V923._wrap(radiant.mods.require('stonehearth.services.server.conversation.conversation_service'))
   end)
   if not ok then
      log:always('PATCH v923_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v923', _c) end)
   log:always('PATCH v923_fix INSTALLED (no conversation with or by a hearthling under an active army order; patrols unchanged; MP keeps stock)')
end

return V923
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7104adb0
