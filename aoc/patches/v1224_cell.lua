--[[
   V-1224 cell on demand (route aoc:drive_v1224 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The real player_1 inventory's DesiresTracker:
     probe   unrequest_item and unrequest_material of a uri and a material nobody requested, each under pcall, as a
             caller in the game would reach them: ok, error text, and the module's warning count
   A control leg runs with v1224_fix=false: both raise "attempt to call method 'warn' (a nil value)".
]]

local CELL = {}

local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v1224_logwarn')
      return m
   end)
   return ok and M or nil
end

function CELL.probe()
   local M = _module()
   if M then M._cell_active = true end
   local d = stonehearth.inventory:get_inventory('player_1'):get_desires()
   assert(d, 'no desires tracker for player_1')
   local ok1, e1 = pcall(d.unrequest_item, d, 'aoc:v1224:never_requested', 1)
   local ok2, e2 = pcall(d.unrequest_material, d, 'aoc_v1224_never_requested', 1)
   if M then M._cell_active = false end
   return { item_ok_n = ok1 and 1 or 0, item_err = ok1 and '' or tostring(e1):sub(1, 200),
            material_ok_n = ok2 and 1 or 0, material_err = ok2 and '' or tostring(e2):sub(1, 200),
            warnings = M and M.counters.warnings or -1, installed = M and M.state().installed or -1 }
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 04f5011e
