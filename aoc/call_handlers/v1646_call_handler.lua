-- V-1646 aoc:v1646_building(open): the page's building editor opened (true) or closed (false); the setting build_speed
-- decides whether the game's speed follows (patches/v1646_fightspeed.lua).
local V = require 'patches.v1646_fightspeed'

local Handler = class()

function Handler:v1646_building(session, response, open)
   response:resolve({ changed = V._live == true and V.building(open == true) })
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dbb62d97
