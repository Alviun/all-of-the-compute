--[[
   V-838 (core; gate mods.aoc.v838_fix, default on since its fix/control pair in Alviun's town, kill switch
   mods.aoc.v838_fix=false; SP-only via lib.mp_gate).

   fill_storage_from_backpack (stock and ACE, loop "empty backpack") plans one iteration per item in the backpack while
   it thinks: pick the item out of the backpack, walk to the storage, put it in. After the first iteration every
   further one must finish thinking within break_timeout, 2000 ms real time (loop_action.lua:112-115, 277-287); a slower
   one ends the plan and only the planned iterations run. The rest stays in the backpack, and the next restock errand
   starts by dropping the backpack on the ground (execute_restock_errand_action.lua:197-198), usually next to the
   storage just filled. In Alviun's town 381 of 556 plans of that loop ended on the timer and 43 % of restock errands
   finished with items left, with the storage neither full nor refusing them (CR-91). A path think that waits out the
   stock FindPathToEntity backoff (find_path_to_entity.lua:45-56, up to 30 s real) is enough to pass 2 s.

   Fix: LooperAction.get_break_timeout answers BREAK_MS for a loop named "empty backpack" and the original value for
   every other loop. The plan then includes every item the worker can put into the storage; the timer still ends a plan
   whose next iteration cannot finish thinking at all (a storage that filled up). MP and unknown shapes keep stock.
   Pair (CR-92): restock errands finishing with leftovers 0 of 41 vs 20 of 59; the planned iterations that took 2-5 s
   to think (342) completed; none took longer than 5 s.
]]

local MPGate = require 'lib.mp_gate'

local V838 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v838'))
local _installed = false
local _c = { raised = 0, mp = 0 }
V838.counters = _c
V838.BREAK_MS = 30000
V838.LOOP_NAME = 'empty backpack'

local function _install()
   local LA = radiant.mods.require('stonehearth.ai.actions.loop_action')
   assert(type(LA) == 'table' and type(LA.get_break_timeout) == 'function', 'LooperAction.get_break_timeout missing')
   assert(rawget(LA, '_aoc_v838') == nil, 'already patched')
   local d = debug.getinfo(LA.get_break_timeout, 'S')
   assert(tostring(d.short_src):find('loop_action', 1, true) and d.linedefined == 134 and d.lastlinedefined == 137,
      'get_break_timeout is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local orig = LA.get_break_timeout
   LA._aoc_v838 = true
   LA.get_break_timeout = function(self, ...)
      local t = orig(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return t
      end
      local args = rawget(self, '_args')
      if args and args.name == V838.LOOP_NAME and type(t) == 'number' and t < V838.BREAK_MS then
         _c.raised = _c.raised + 1
         return V838.BREAK_MS
      end
      return t
   end
end

function V838.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v838_fix', true) == false then
      log:always('PATCH v838_fix SKIPPED (kill switch mods.aoc.v838_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v838_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v838', _c) end)
   log:always('PATCH v838_fix INSTALLED (the "empty backpack" loop of fill_storage_from_backpack waits up to %d ms per planned item instead of 2000; MP keeps stock)', V838.BREAK_MS)
end

return V838
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 31a8ffc6
