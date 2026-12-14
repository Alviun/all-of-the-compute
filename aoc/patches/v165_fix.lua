--[[
   V165FIX -- CLOSED as R-165/BOM (G-659, 2026-08-31). Two valid 600 s
   Ottoman pairs (R175 A1/B1 + A3/B3) showed the drain-snapshot form's
   real carrier (172k-196k evals, 127k-223k context hits) does not pay
   for its own replica: no primary meter passed its noise floor in the
   right direction. The experimental fix/shadow code was removed from
   v206_restock.lua; V-206's delivered behavior is untouched. This shim
   installs nothing and answers loudly if stale config points here.
]]

local V165F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v165f'))
local _warned = false

function V165F.install(ctx)
   if ctx ~= 'server' or _warned then
      return
   end
   _warned = true
   if radiant.util.get_config('v165_fix', false) == true
      or radiant.util.get_config('v165_shadow', false) == true then
      log:always('PATCH v165_fix CLOSED (R-165/BOM per G-659; no code is installed)')
   end
end

return V165F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6afbfe06
