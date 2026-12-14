--[[
   V-770: owner for listener/trace handles whose destroy threw. A handle that fails to release stays strongly held here
   (deduplicated) until a later destroy succeeds; the next teardown that releases any handle retries the retired ones
   first, so nothing polls. Callers detach the handle from their own slot before releasing it, so a re-entrant install
   during destroy keeps its new handle. Counters are honest: released counts only confirmed destroys.
]]

local RF = require 'lib.runtime_fault'

local RH = {}
local _retired = {}   -- handle -> tag
local _c = { released = 0, failed = 0, retried = 0, held = 0 }
RH.counters = _c
RH.retired = _retired

local function _destroy(h)
   return pcall(function() h:destroy() end)
end

function RH.retry()
   if next(_retired) == nil then return 0 end
   local done = {}
   for h in pairs(_retired) do
      if _destroy(h) then done[#done + 1] = h end
   end
   for i = 1, #done do
      _retired[done[i]] = nil
      _c.retried = _c.retried + 1
      _c.released = _c.released + 1
      _c.held = _c.held - 1
   end
   return #done
end

-- Returns true only when this destroy succeeded; a failed handle is kept for the next retry.
function RH.release(h, tag)
   if h == nil then return true end
   RH.retry()
   local ok, err = _destroy(h)
   if ok then
      if _retired[h] ~= nil then
         _retired[h] = nil
         _c.held = _c.held - 1
      end
      _c.released = _c.released + 1
      return true
   end
   if _retired[h] == nil then
      _retired[h] = tag or 'handle'
      _c.held = _c.held + 1
      _c.failed = _c.failed + 1
      RF.once('v770.release', err)
   end
   return false
end

return RH
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6d71189
