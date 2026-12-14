--[[
   Harness only (mods.aoc.drive_rpc): the client VM's side of the batch 3 render cell (tools/cells/batch3_render.ps1).
     aoc:drive_render_client(cmd, arg)   patches/v1045_render.lua's V.cell: arm, state, poke, kick, disarm
   Replies carry numbers and strings only (no Lua booleans, V-446) and never a key named n.
]]

local Handler = class()

function Handler:drive_render_client(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out
   local ok, err = pcall(function()
      local V = require 'patches.v1045_render'   -- not a tail call: env.lua resolves the mod from this frame
      out = V.cell(cmd, arg)
   end)
   if not ok or type(out) ~= 'table' then
      out = { ok_n = 0, err = tostring(err) }
   else
      out.ok_n = 1
   end
   response:resolve(out)
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed01dba2
