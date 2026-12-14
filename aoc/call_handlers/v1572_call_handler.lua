--[[
   V-1572 load guard, server half (page half ui/loadguard/v1572_loadguard.js owns the decision).
     aoc:loadguard_pad(n)   adds n empty regions to the world's saved data; answers how many were added and are kept
   Why: a save whose object count sits just below a growth step of the engine's object table cannot be loaded (the
   engine rebuilds the table while it walks it right after the load). The page counts the objects of every save it
   makes; when one is in that band it asks for enough objects to get past the step and saves again.
   What an added object is: an empty Region3 box from _radiant.sim.alloc_region3(), the cheapest object the engine
   stores (17 bytes in a save). They are kept in the world generation service's _sv._aoc_v1572_ballast: that service
   writes its saved data once, at world creation, the underscore keeps the list off the client, and a list held in
   saved data is what makes the objects stay through a load (objects nothing refers to are dropped by one). Without
   AOC the list simply stays where it is.
   Only the host may ask, n is a whole number from 1 to 65536 and the list never grows past 262144; anything else
   answers ok_n = 0 and changes nothing. Numbers only in the answer (no Lua booleans, V-446).
]]

local LoadGuardHandler = class()

local MAX_CALL, MAX_TOTAL = 65536, 262144
local FIELD = '_aoc_v1572_ballast'

-- the caller is the host: the host id when the engine knows one, else the first player of a single player game
local function _is_host(session)
   local pid = session and session.player_id
   if pid == nil then return false end
   local ok, host = pcall(function() return _radiant.sim.get_host_player_id() end)
   if ok and host ~= nil and host ~= '' then return pid == host end
   return pid == 'player_1'
end

-- testable core: returns added, total (0, total when nothing was added)
function LoadGuardHandler._pad(n, deps)
   deps = deps or {}
   local svc = deps.service or stonehearth.world_generation
   local alloc = deps.alloc or function() return _radiant.sim.alloc_region3() end
   local list = svc._sv[FIELD]
   local total = type(list) == 'table' and #list or 0
   if type(n) ~= 'number' or n ~= math.floor(n) or n < 1 or n > MAX_CALL then return 0, total end
   if total + n > MAX_TOTAL then return 0, total end
   if type(list) ~= 'table' then list = {} end
   for i = 1, n do
      list[total + i] = alloc()
   end
   svc._sv[FIELD] = list
   svc.__saved_variables:mark_changed()
   return n, total + n
end

function LoadGuardHandler:loadguard_pad(session, response, n)
   if radiant.util.get_config('v1572_fix', true) == false or radiant.util.get_config('patches_enabled', true) == false then
      response:resolve({ ok_n = 0, why = 'off' })
      return
   end
   if not _is_host(session) then
      response:resolve({ ok_n = 0, why = 'not the host' })
      return
   end
   local ok, added, total = pcall(LoadGuardHandler._pad, tonumber(n))
   if not ok or not added or added < 1 then
      response:resolve({ ok_n = 0, why = ok and 'refused' or 'fault', total = ok and total or -1 })
      return
   end
   response:resolve({ ok_n = 1, added = added, total = total })
end

return LoadGuardHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e9947d1f
