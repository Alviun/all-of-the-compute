--[[
   V-562 client cell (route aoc:drive_v562 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). state reads the live client SignalService (stonehearth.signal): whether its _on_signals_changed is the
   class's (the fix's wrapper on the fix leg), its watermark, the fix's empty-snapshot mark and how many signals are
   being shown (pending render or with live cubemitters; an effect lives 5 s). Nothing is changed.
]]

local CELL = {}
local INS = { calls = 0, last_n = -1, added = 0 }

-- instrument (both legs): an instance-level pass-through on the live service counts _on_signals_changed calls and the
-- client's signal count at each, and _add_signal_to_pending_rendering calls; the class methods run unchanged
function CELL.arm()
   local svc = stonehearth.signal
   assert(svc, 'no client signal service')
   if not rawget(svc, '_aoc_v562_ins') then
      local cls_changed, cls_add = svc._on_signals_changed, svc._add_signal_to_pending_rendering
      rawset(svc, '_aoc_v562_ins', true)
      rawset(svc, '_on_signals_changed', function(self, ...)
         INS.calls = INS.calls + 1
         pcall(function() INS.last_n = #self._chat_service:get_data().signals end)
         return cls_changed(self, ...)
      end)
      rawset(svc, '_add_signal_to_pending_rendering', function(self, ...)
         INS.added = INS.added + 1
         return cls_add(self, ...)
      end)
   end
   return { armed = 1 }
end

function CELL.state()
   local svc = stonehearth.signal
   assert(svc, 'no client signal service')
   local SS = radiant.mods.require('stonehearth.services.client.signal.signal_service')
   local shown = 0
   for _ in pairs(rawget(svc, '_cubemitters') or {}) do shown = shown + 1 end
   for _ in pairs(rawget(svc, '_signals_pending_render') or {}) do shown = shown + 1 end
   local data = svc._chat_service and svc._chat_service:get_data()
   local wm = rawget(svc, '_last_signal_timestamp')
   return {
      live_is_class = (svc._on_signals_changed == SS._on_signals_changed) and 1 or 0,
      patched = (rawget(SS, '_aoc_v562') == true) and 1 or 0,
      shown = shown,
      signals = (data and type(data.signals) == 'table') and #data.signals or -1,
      has_wm = (wm ~= nil) and 1 or 0,
      empty_mark = (rawget(svc, '_aoc_v562_empty') == true) and 1 or 0,
      calls = INS.calls, last_n = INS.last_n, added = INS.added,
   }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v562_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 618040ab
