-- Optional A* step-cap experiment. A cap can reject a long but reachable path,
-- so it is an explicit gameplay experiment and remains disabled by default.
-- The exhausted counter includes natural failures and cap stops; it is not a
-- cap-hit counter because the engine callback provides no reason.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('f53exp'))

local F53Experiment = {}

local _c = {
   pathfinders = 0,   -- A* searches created with the cap applied
   exhausted = 0,     -- exhausted searches, including capped searches
   cap_failed = 0,    -- calls where set_max_steps could not be applied
}

function F53Experiment.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Preserve the config caller frame.
   local max_steps = radiant.util.get_config('f53_max_steps', 0)
   if type(max_steps) ~= 'number' or max_steps <= 0 then
      return
   end

   local ok, err = pcall(function()
      local AStarSearch = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
      assert(type(AStarSearch._start_pathfinder) == 'function', '_start_pathfinder missing')
      assert(type(AStarSearch._on_exhausted) == 'function', '_on_exhausted missing')
      assert(rawget(AStarSearch, '_sperf_f53_old__start_pathfinder') == nil, 'already patched')

      -- Apply the cap immediately after the native pathfinder is created.
      AStarSearch._sperf_f53_old__start_pathfinder = AStarSearch._start_pathfinder
      AStarSearch._start_pathfinder = function(self, dest)
         local had = self._pathfinder ~= nil
         local did = self:_sperf_f53_old__start_pathfinder(dest)
         if not had and self._pathfinder then
            local applied = pcall(function()
               self._pathfinder:set_max_steps(max_steps)
            end)
            if applied then
               _c.pathfinders = _c.pathfinders + 1
            else
               _c.cap_failed = _c.cap_failed + 1
            end
         end
         return did
      end

      -- This total combines natural exhaustion and cap termination.
      AStarSearch._sperf_f53_old__on_exhausted = AStarSearch._on_exhausted
      AStarSearch._on_exhausted = function(self, ...)
         _c.exhausted = _c.exhausted + 1
         return self:_sperf_f53_old__on_exhausted(...)
      end
   end)
   if not ok then
      log:always('F53EXP SKIPPED err=%s', tostring(err))
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf f53 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         log:always('F53COUNTERS %s max_steps=%d pathfinders=%d exhausted=%d cap_failed=%d',
            finished and 'FINAL' or 'SUMMARY', max_steps,
            _c.pathfinders, _c.exhausted, _c.cap_failed)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   log:always('F53EXP INSTALLED max_steps=%d (gameplay experiment; disabled by default)', max_steps)
end

return F53Experiment
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 45287c4c
