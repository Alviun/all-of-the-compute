--[[
   V-821: exhaustion backoff per destination. Stock FindPathToEntity (find_path_to_entity.lua:46-48, reset only on a
   solved path :67) and V-784's FindPathToReachableEntity replica keep ONE exhausted-search count per action instance,
   and instances are reused across thinks; failures against one unreachable item therefore delay every later search of
   that instance, toward any destination, for the rest of the session (up to 30 s real time). swap() keeps the count
   per destination instead: before a think toward dst it banks the instance's count field for the previous destination
   and loads dst's own count, so the stock increment (exhausted) and reset (solved) apply to the destination searched.
]]
local M = {}
local CAP = 64        -- banked destinations per instance; past it the bank restarts (counts only shorten waits)
local _on = false
M.counters = { swaps = 0, lowered = 0, banked_max = 0, resets = 0 }

function M.set_on(v) _on = v == true end
function M.on() return _on end

-- Returns the count loaded for dst and the count the field held before.
function M.swap(self, field, dst)
   local c = M.counters
   local per = rawget(self, '_aoc_v821_bank')
   if not per then
      per = {}
      rawset(self, '_aoc_v821_bank', per)
      rawset(self, '_aoc_v821_n', 0)
   end
   local before = rawget(self, field) or 0
   local prev = rawget(self, '_aoc_v821_prev')
   if prev ~= nil then
      local n = rawget(self, '_aoc_v821_n')
      if before > 0 then
         if per[prev] == nil then n = n + 1 end
         per[prev] = before
      elseif per[prev] ~= nil then
         per[prev] = nil
         n = n - 1
      end
      if n > CAP then
         per = {}
         rawset(self, '_aoc_v821_bank', per)
         n = 0
         c.resets = c.resets + 1
      end
      rawset(self, '_aoc_v821_n', n)
      if n > c.banked_max then c.banked_max = n end
   end
   local id = nil
   if dst ~= nil and dst:is_valid() then id = dst:get_id() end
   rawset(self, '_aoc_v821_prev', id)
   local load = (id ~= nil and per[id]) or 0
   rawset(self, field, load)
   c.swaps = c.swaps + 1
   if load < before then c.lowered = c.lowered + 1 end
   return load, before
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file badd7a44
