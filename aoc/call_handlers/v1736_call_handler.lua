--[[
   V-1736 has today's weather already changed? For the clock's picture of today (server).
     aoc:v1736_today()   { changed, uri }
]]

local V = require 'patches.v1736_weathershelter'

local Handler = class()

function Handler:v1736_today(session, response)
   return V.changed_today()
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3cb0e1a3
