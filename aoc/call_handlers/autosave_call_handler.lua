--[[
   V-1290 autosave skip, server half (page half ui/autosave/aoc_autosave_idle.js owns the decision).
     aoc:autosave_clock()   the game clock in game seconds and whether anyone but the host could have acted
   The page skips an autosave only when this clock is the same as at the last save and the player has pressed no
   key or mouse button since; this call adds the one thing the page cannot see: other players. others_n is 1 when
   the save is open to remote players or more than one client is connected, and whenever that cannot be read
   (fail-open: the autosave then runs as the game's does). Numbers only (no Lua booleans, V-446).
]]

local AutosaveHandler = class()

local function _others()
   local ok, yes = pcall(function()
      if _radiant.sim.get_authenticated_client_count() > 1 then return true end
      if _radiant.sim.is_game_open_to_remote_players() then return true end
      local ss = stonehearth.session_server
      return ss ~= nil and ss._sv ~= nil and ss._sv.remote_connections_enabled == true
   end)
   return (not ok) or yes == true
end

function AutosaveHandler:autosave_clock(session, response)
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   if not ok or type(t) ~= 'number' then
      response:resolve({ ok_n = 0 })
      return
   end
   response:resolve({ ok_n = 1, t = t, others_n = _others() and 1 or 0 })
end

return AutosaveHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e31e10ee
