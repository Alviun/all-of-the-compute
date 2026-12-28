--[[
   V-1733 how long food keeps, for the page (server).
     aoc:v1733_times()   { on, days = { [uri] = days } }; on follows the host's choice, days comes only with it (0: never spoils)
]]

local V = require 'patches.v1733_foodtimes'

local Handler = class()

function Handler:v1733_times(session, response)
   local on = V.wanted()
   response:resolve({ on = on, days = on and V.days() or nil })
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ec9a6826
