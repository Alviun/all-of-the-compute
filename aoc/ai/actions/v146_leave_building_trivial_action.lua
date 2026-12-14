--[[
   V-146: the no-op of the step AOC adds before sleeping on the ground (aoc/patches/v146_sleepground.lua). Always ready.
   While the walk-off of the same step has a plan, it waits up to V146.WAIT_MS real time so that plan can finish thinking
   and win on priority; a plan that cannot finish thinking never keeps the citizen awake. _aoc_v146 is set by the patch
   at install; without it the no-op is ready at once.
]]

local V146LeaveBuildingTrivial = radiant.class()

V146LeaveBuildingTrivial.name = 'aoc sleep where you stand'
V146LeaveBuildingTrivial.does = 'aoc:v146:leave_building'
V146LeaveBuildingTrivial.args = {}
V146LeaveBuildingTrivial.priority = 0

function V146LeaveBuildingTrivial:start_thinking(ai, entity, args)
   local api = V146LeaveBuildingTrivial._aoc_v146
   local ok, wait = pcall(function() return api and api.trivial_wait_ms(ai, entity) or 0 end)
   if not ok or type(wait) ~= 'number' or wait <= 0 then
      ai:set_think_output()
      return
   end
   self._timer = radiant.set_realtime_timer('aoc v146 leave building wait', wait, function()
      self._timer = nil
      ai:set_think_output()
   end)
end

function V146LeaveBuildingTrivial:stop_thinking(ai, entity, args)
   if self._timer then
      self._timer:destroy()
      self._timer = nil
   end
end

return V146LeaveBuildingTrivial
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b04512a
