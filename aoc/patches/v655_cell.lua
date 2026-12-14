--[[
   V-655 host cell on demand (route aoc:drive_v655 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). Reads ACE's live catalog: every entry whose
   icon ends with rc_herbalist_hood/<png> is reported with its icon, so the fix leg shows
   rc_herbalist_hood.png and the control leg the shipped rc_herbalist_helm.png. Read-only;
   the fix's own receipt fired at install and is never consumed here.
     state   entries=[uri=icon ...] wrong_n right_n counters
]]

local CELL = {}

local WRONG_TAIL = 'rc_herbalist_hood/rc_herbalist_helm.png'
local RIGHT_TAIL = 'rc_herbalist_hood/rc_herbalist_hood.png'

local function _ends(s, tail)
   return type(s) == 'string' and #s >= #tail and s:sub(-#tail) == tail
end

function CELL.state()
   local catalog = stonehearth.catalog:get_catalog()
   local rows, wrong_n, right_n, total, key_hits = {}, 0, 0, 0, {}
   for uri, data in pairs(catalog) do
      total = total + 1
      -- The catalog only lists manifest aliases (catalog_lib.load_catalog:77); the hood is equipped
      -- through file(rc_herbalist_outfit/rc_herbalist_hood) and may have no entry at all.
      if type(uri) == 'string' and uri:find('rc_herbalist', 1, true) then key_hits[#key_hits + 1] = uri end
      if type(data) == 'table' and type(data.icon) == 'string' and data.icon:find('rc_herbalist_hood/', 1, true) then
         rows[#rows + 1] = tostring(uri) .. '=' .. data.icon
         if _ends(data.icon, WRONG_TAIL) then wrong_n = wrong_n + 1 end
         if _ends(data.icon, RIGHT_TAIL) then right_n = right_n + 1 end
      end
   end
   local V = require 'patches.v655_catalogicon'
   local c = V.counters or {}
   return { ok = true, ok_n = 1, total = total, entries = table.concat(rows, ' ; '), wrong_n = wrong_n, right_n = right_n,
            key_hits = table.concat(key_hits, ' ; '), key_hits_n = #key_hits,
            scanned = c.scanned or 0, corrected = c.corrected or 0, delivered = c.delivered or 0, fix_err = c.err or 0 }
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4cb3d0a7
