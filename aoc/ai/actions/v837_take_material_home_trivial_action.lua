--[[
   V-837: the no-op of the step AOC adds before a hauling citizen's eat and sleep plans (aoc/patches/v837_takehome.lua).
   Always ready. While the take-home action of the same step has a plan, it waits up to V837.WAIT_MS real time so that
   plan can finish thinking and win on priority; a plan that cannot finish thinking never holds the meal or the bed.
   _aoc_v837 is set by the patch at install; without it the no-op is ready at once.
]]

local V837TakeMaterialHomeTrivial = radiant.class()

V837TakeMaterialHomeTrivial.name = 'aoc nothing to take home'
V837TakeMaterialHomeTrivial.does = 'aoc:v837:take_material_home'
V837TakeMaterialHomeTrivial.args = {}
V837TakeMaterialHomeTrivial.priority = 0

function V837TakeMaterialHomeTrivial:start_thinking(ai, entity, args)
   local api = V837TakeMaterialHomeTrivial._aoc_v837
   local ok, wait = pcall(function() return api and api.trivial_wait_ms(ai, entity) or 0 end)
   if not ok or type(wait) ~= 'number' or wait <= 0 then
      ai:set_think_output()
      return
   end
   self._timer = radiant.set_realtime_timer('aoc v837 take home wait', wait, function()
      self._timer = nil
      ai:set_think_output()
   end)
end

function V837TakeMaterialHomeTrivial:stop_thinking(ai, entity, args)
   if self._timer then
      self._timer:destroy()
      self._timer = nil
   end
end

return V837TakeMaterialHomeTrivial
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 09ae069b
