--[[
   V-1026 client half's word (server; patches/v1023_quests.lua owns the server half).
     aoc:v1026_client_ready()   this session's player has a delivery quest dialog that refreshes its net worth and placed
                                item rows itself (aoc/ui/perf_probe/v1026_dq_observers.js); from then on the server
                                may leave an unchanged answer of that player's quests unpublished
   Replies carry numbers only (no Lua booleans, V-446).
]]

local V1023 = require 'patches.v1023_quests'

local V1026Handler = class()

function V1026Handler:v1026_client_ready(session, response)
   local ok, n = pcall(V1023.client_ready, session and session.player_id)
   response:resolve({ ok_n = ok and 1 or 0, players = ok and tonumber(n) or 0 })
end

return V1026Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f8876e84
