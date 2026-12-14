-- One-shot runtime probe for AStarPathFinder:set_max_steps.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('f53probe'))

local F53Probe = {}

function F53Probe.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Preserve the config caller frame.
   local enabled = radiant.util.get_config('f53_probe', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(function()
      local AStarSearch = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
      assert(type(AStarSearch._start_pathfinder) == 'function', '_start_pathfinder missing')
      assert(rawget(AStarSearch, '_sperf_probe_old__start_pathfinder') == nil, 'already probed')

      -- Remove the wrapper after the first observation when ownership allows it.
      local original = AStarSearch._start_pathfinder
      AStarSearch._sperf_probe_old__start_pathfinder = original
      -- Compare-and-swap teardown must not remove a wrapper installed above us.
      local answered = false
      local probe_wrapper
      probe_wrapper = function(self, dest)
         local did = self:_sperf_probe_old__start_pathfinder(dest)
         if not answered and self._pathfinder then
            answered = true
            log:always('F53PROBE set_max_steps=%s set_source=%s (sanity); experiment %s',
               type(self._pathfinder.set_max_steps),
               type(self._pathfinder.set_source),
               type(self._pathfinder.set_max_steps) == 'function' and 'AVAILABLE' or 'BLOCKED')
            if AStarSearch._start_pathfinder == probe_wrapper then
               AStarSearch._start_pathfinder = original
               AStarSearch._sperf_probe_old__start_pathfinder = nil
               log:always('F53PROBE UNINSTALLED (first observation complete)')
            else
               log:always('F53PROBE ANSWERED -- retaining pass-through because another wrapper owns the method')
            end
         end
         return did
      end
      AStarSearch._start_pathfinder = probe_wrapper
   end)
   if not ok then
      log:always('F53PROBE SKIPPED err=%s', tostring(err))
      return
   end

   log:always('F53PROBE INSTALLED')
end

return F53Probe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f832c6f7
