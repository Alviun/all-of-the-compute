--[[
   V-858 endpoint (server): aoc:v858_figure_ids(since) -> { version, same_n, count, ids } from patches/v858_figures.lua.
   Replies carry numbers and strings only.
]]

local V858Handler = class()

function V858Handler:v858_figure_ids(session, response, since)
   local ok, out = pcall(function()
      local V = require 'patches.v858_figures'   -- not a tail call: env.lua resolves the mod from this frame
      return V.figure_ids(since)
   end)
   if not ok then
      response:resolve({ ok_n = 0, err = tostring(out) })
      return
   end
   out.ok_n = 1
   response:resolve(out)
end

return V858Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1ce05bdb
