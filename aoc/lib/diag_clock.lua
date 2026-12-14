--[[
   Voluntary diagnostics: the server's realtime clock when this server VM started (required first thing in
   aoc_server.lua), reported by aoc:diag_world as boot and up_s (call_handlers/diag_names_call_handler.lua).
   Not a load time: the server's realtime is the save's own play time, restored by a load, so after a load t0 is the
   save's stored value and up_s only counts from the moment the loaded world started to tick (measured 2026-11-13,
   tools/cells/diagmeas.ps1). The load time is measured by the page (ui/diag/aoc_diag.js).
]]

local DiagClock = {}

DiagClock.t0 = 0
pcall(function() DiagClock.t0 = radiant.get_realtime() end)

return DiagClock
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 213da42b
