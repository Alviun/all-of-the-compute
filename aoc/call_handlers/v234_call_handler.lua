--[[
   V-234 host endpoint (manifest function drive_v234). Kept out of the shared
   cell dispatcher, whose ID set is fixed by C-711 and pinned by
   tools/tests/cell_dispatch.test.lua. Forwards to patches.v234_cell.drive;
   gated by mods.aoc.drive_rpc; every fault is a resolved error.
]]

local V234Handler = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v234rpc'))

function V234Handler:drive_v234(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, id = 'V-234', cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      -- plain call in a Lua closure (not a tail call): env.lua resolves the owning mod from this frame
      local CELL = require('patches.v234_cell')
      assert(type(CELL) == 'table' and type(CELL.drive) == 'function', 'patches.v234_cell has no drive(cmd, arg)')
      local r = CELL.drive(cmd, arg)
      if type(r) == 'table' then
         for k, v in pairs(r) do
            assert(k ~= 'n', "response key 'n' is not serializable; use count")
            out[k] = v
         end
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v234 %s FAILED err=%s', tostring(cmd), out.err)
   end
   -- V-360 class: booleans can reach the client as null; mirror every boolean as <key>_n.
   local keys = {}
   for k, v in pairs(out) do
      if type(v) == 'boolean' and type(k) == 'string' then keys[#keys + 1] = k end
   end
   for _, k in ipairs(keys) do out[k .. '_n'] = out[k] and 1 or 0 end
   response:resolve(out)
end

return V234Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 141c40eb
