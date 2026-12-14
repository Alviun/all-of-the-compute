--[[
   V-616 delivery fixture route (SERVER endpoint aoc:drive_v616_gm; gated by mods.aoc.drive_rpc; harness only). The
   V-616 cell route aoc:drive_v616 is a CLIENT endpoint, but the GameMaster music registry lives on the server, so the
   delivery fixture (patches/v616_gm_cell.lua) needs this second route. Same contract as cell_dispatch_handler.lua: a
   fault is a resolved reply with ok_n = 0 and err, never a crash; booleans become 1/0; the key `n` is refused.
]]

local V616GmHandler = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v616_gm'))

function V616GmHandler:drive_v616_gm(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { id = 'V-616', cmd = tostring(cmd), err = '' }
   local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
   local ok, err = pcall(function()
      -- plain call inside a Lua closure (not `pcall(require, ...)`, not a tail call): env.lua resolves the owning mod
      local CELL = require('patches.v616_gm_cell')
      assert(type(CELL) == 'table' and type(CELL.drive) == 'function', 'patches.v616_gm_cell has no drive(cmd, arg)')
      local r = CELL.drive(cmd, arg, player_id)
      if type(r) == 'table' then
         for k, v in pairs(r) do
            assert(k ~= 'n', "response key 'n' is not serializable; use count")
            if type(v) == 'boolean' then v = v and 1 or 0 end
            out[k] = v
         end
      end
   end)
   out.ok_n = ok and 1 or 0
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v616_gm %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

return V616GmHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 069aa61d
