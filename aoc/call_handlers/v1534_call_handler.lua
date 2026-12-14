--[[
   V-1534 move orders for every hearthling: the server calls. Every call acts for the calling player only.
     aoc:v1534_status()               { on = toggle on and the module installed }
     aoc:v1534_hold(entity, banner)   hold the player's hearthling without a combat job at one of the player's banners
]]

local V = require 'patches.v1534_civmove'

local Handler = class()

function Handler:v1534_status(session, response)
   response:resolve({ on = V.enabled() == true })
end

-- the cursor's move and rescue for a hearthling without a combat job, answered (V.order)
function Handler:v1534_move(session, response, entity, location_info, banner_info)
   local ok, err = V.order(session, 'move', entity, location_info, banner_info)
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

function Handler:v1534_rescue(session, response, entity, target)
   local ok, err = V.order(session, 'rescue', entity, target)
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

function Handler:v1534_hold(session, response, entity, banner)
   local ok, err = V.hold(session.player_id, entity, banner)
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 29a9cca0
