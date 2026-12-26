--[[
   V-1677 the difficulty of a running town (server).
     aoc:v1677_modes()     { may, now, modes = { { uri, name, description }, .. } }; may is false in a town that others play or have played in
     aoc:v1677_set(uri)    changes it, under the same rule
]]

local V = require 'patches.v1677_difficulty'
local validator = radiant.validator

local Handler = class()

function Handler:v1677_modes(session, response)
   response:resolve({ may = V.may_change(session.player_id), now = V._deps.creation():get_game_mode(), modes = V.modes() })
end

function Handler:v1677_set(session, response, uri)
   validator.expect_argument_types({ 'string' }, uri)
   if not V.may_change(session.player_id) then
      response:reject('only the host changes the difficulty')
      return
   end
   local ok, why = V.set(uri)
   if ok then response:resolve({ now = V._deps.creation():get_game_mode() }) else response:reject(why) end
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c90d1a1
