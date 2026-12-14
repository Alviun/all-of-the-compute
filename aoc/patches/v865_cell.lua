--[[
   V-865 cell (route aoc:drive_v865 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). ACE's own restock director watchdog (ace_inventory.lua:180-186) reboots a director that has items queued and
   no success for 3 game hours; the cell makes player_1's directors report exactly that (instance overrides of
   has_items_in_queue / get_last_success_time on the live directors), so the watchdog's real body destroys each and
   builds a new one on the same inventory. state reads the directors' identities and R-832's pool counters.
     state    directors (type and identity), V832 counters (created, by_inventory, by_director, shared, searches)
     reboot   arm every current director of player_1 for the watchdog's next interval
]]

local CELL = {}

local function _inventory()
   return assert(stonehearth.inventory:get_inventory('player_1'), 'no player_1 inventory')
end

function CELL.state()
   local inv = _inventory()
   local ids, n = {}, 0
   for t, d in pairs(rawget(inv, '_restock_directors') or {}) do
      n = n + 1
      ids[#ids + 1] = tostring(t) .. '=' .. tostring(d):gsub('^table: ', '')
   end
   table.sort(ids)
   local V = require 'patches.v832_sharedground'
   local c = V.counters
   return { ok_n = 1, directors = n, ids = table.concat(ids, ','), created = c.created, by_inventory = c.by_inventory or -1,
            by_director = c.by_director or -1, shared = c.shared, searches = c.searches,
            elapsed = stonehearth.calendar:get_elapsed_time() }
end

function CELL.reboot()
   local inv = _inventory()
   local n = 0
   for _, d in pairs(rawget(inv, '_restock_directors') or {}) do
      rawset(d, 'has_items_in_queue', function() return true end)
      rawset(d, 'get_last_success_time', function() return -1e12 end)
      n = n + 1
   end
   return { ok_n = 1, armed = n }
end

function CELL.drive(cmd, arg)
   local f = ({ state = CELL.state, reboot = CELL.reboot })[tostring(cmd)]
   assert(f, 'v865_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ceaa312
