-- V-949 seasonal events panel: read the world's choices and the caller's story state; the host sets a choice.
local V949 = require 'patches.v949_seasonal'

local SeasonalHandler = class()

function SeasonalHandler:v949_seasonal_state(session, response)
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, r = pcall(V949.state, session.player_id, session)
   if not ok then
      response:resolve({ ok = false, reason = tostring(r) })
      return
   end
   response:resolve(r)
end

function SeasonalHandler:v949_seasonal_set(session, response, key, mode)
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, r = pcall(V949.set, session, key, mode)
   if not ok then
      response:resolve({ ok = false, reason = tostring(r) })
      return
   end
   response:resolve(r)
end

return SeasonalHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dd4c8ae8
