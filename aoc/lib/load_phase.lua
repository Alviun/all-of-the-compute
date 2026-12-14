--[[
   Whether radiant:game_loaded has fired in this server session.

   A module that walks every entity when it is switched on, and again at radiant:game_loaded, walks a loaded world
   twice: once at install, where the entities of the save already exist, and once a moment later when the load is
   complete. With this flag the install can leave the walk to the game_loaded handler and still walk at once when
   it is installed after that event. A session without a load (the title screen, a new game) has nothing to walk at
   install; its entities arrive through radiant:entity:post_create.

   Must be required before the event can fire: the modules that use it are required from aoc_server's top level.
]]

local L = {}
local _fired = false

pcall(function()
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _fired = true end)
end)

function L.fired()
   return _fired
end

-- tests
function L._set(v)
   _fired = v == true
end

return L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d81405b6
