--[[
   V-745 bulletin cell (route aoc:drive_v745 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Posts ordinary player_1 bulletins with the stock generic dialog and removes them through the stock
   service (bulletin_board_service.lua:66-80, :101-129), so the client board sees the same datastore update an expiry
   gives. The closed callback names a method the page intercepts; no callback instance is set.
     post {count}   that many bulletins; returns their ids
     remove {id}    stonehearth.bulletin_board:remove_bulletin(id)
     cleanup        every posted bulletin still on the board is removed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v745_cell'))
local fx = { ids = {} }

function CELL.post(arg)
   local n = tonumber(arg and arg.count) or 2
   local out = { ok_n = 1, ids = {} }
   for i = 1, n do
      local b = stonehearth.bulletin_board:post_bulletin('player_1')
      b:set_ui_view('StonehearthGenericBulletinDialog')
      b:set_data({ title = 'AOC V-745 cell ' .. i, message = 'AOC V-745 cell bulletin', closed_callback = 'aoc_v745_closed' })
      local id = b:get_id()
      fx.ids[#fx.ids + 1] = id
      out.ids[i] = id
   end
   log:always('V745CELL post n=%d ids=%s', n, table.concat(out.ids, ','))
   return out
end

function CELL.remove(arg)
   local id = tonumber(arg and arg.id)
   assert(id, 'remove needs an id')
   stonehearth.bulletin_board:remove_bulletin(id)
   log:always('V745CELL remove id=%d', id)
   return { ok_n = 1, removed_id = id }
end

function CELL.cleanup()
   local n = 0
   for _, id in ipairs(fx.ids) do
      if stonehearth.bulletin_board:get_player_id_for_bulletin(id) then
         stonehearth.bulletin_board:remove_bulletin(id)
         n = n + 1
      end
   end
   fx.ids = {}
   log:always('V745CELL cleanup removed=%d', n)
   return { ok_n = 1, removed_n = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v745_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file de9d081e
