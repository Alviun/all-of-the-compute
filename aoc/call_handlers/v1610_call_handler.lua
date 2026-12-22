-- V-1610: the client's selection (patches/v1610_farrest.lua, client half), so a selected poyo stays awake.
--   aoc:v1610_selected(id)   id 0 clears it
local V1610CallHandler = class()

function V1610CallHandler:v1610_selected(session, response, id)
   -- not pcall(require, ...) and not a tail call: radiant's require resolves the mod from the calling frame
   local ok, V = pcall(function() local m = require 'patches.v1610_farrest'; return m end)
   if not ok or type(V) ~= 'table' then return { ok_n = 0 } end
   local sel = V.select(tonumber(id))
   return { ok_n = 1, selected = sel or 0 }
end

return V1610CallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3906a8a9
