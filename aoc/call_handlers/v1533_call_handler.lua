--[[
   V-1533 work priorities: the Citizens list's calls (server). Every call acts for the calling player only.
     aoc:v1533_set_rank(citizen_id_or_nil, order, rank)   a hearthling's own rank (nil citizen = the town's);
                                                          rank nil = follow the town (own) or 3 (town)
     aoc:v1533_reset(citizen_id)                          the hearthling follows the town again
     aoc:v1533_set_view(on)                               the player's view switch
]]

local V = require 'patches.v1533_workrank'

local Handler = class()

local function _citizen(player_id, citizen_id)
   local pop = stonehearth.population:get_population(player_id)
   local id = tonumber(citizen_id)
   if not (pop and id) then return nil end
   if pop._sv.citizens and pop._sv.citizens:contains(id) then
      return pop._sv.citizens:get(id)
   end
   return nil
end

function Handler:v1533_set_rank(session, response, citizen_id, order, rank)
   if V.off then response:reject('work priorities are off'); return end
   local ok, err
   if citizen_id == nil or citizen_id == '' or citizen_id == 'town' then
      ok, err = V.set_town(session.player_id, order, rank)
   else
      ok, err = V.set_own(session.player_id, _citizen(session.player_id, citizen_id), order, rank)
   end
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

function Handler:v1533_reset(session, response, citizen_id)
   if V.off then response:reject('work priorities are off'); return end
   local ok, err = V.reset_own(session.player_id, _citizen(session.player_id, citizen_id))
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

function Handler:v1533_set_view(session, response, on)
   if V.off then response:reject('work priorities are off'); return end
   local ok, err = V.set_view(session.player_id, on == true)
   if ok then response:resolve({ ok = true }) else response:reject(err or 'refused') end
end

return Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed797a76
