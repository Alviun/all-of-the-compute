--[[
   V-1711 A hearthling's Gather choice stays with the town it was made for (gate v1711_fix, default on; kill switch
   mods.aoc.v1711_fix=false; server; MPGate first; ACE only).

   When a hearthling is lent to another player's town, or comes home, the game keeps its work choices per town
   (WorkOrderComponent:_update_work_order_player_id, work_order_component.lua:143-196). It walks the names in
   constants.work_order.USER_CONFIGURABLE: haul, build, mine and job. ACE's own Gather is not in that list, so a Gather
   switched off or on while the hearthling is lent also holds at home, and the other way round.

   Fix: the name is in the list while that body runs. A save made without the fix has no Gather among the saved choices;
   the choice then stays as it is the first time, as before. Which town's trees are gathered is not touched: ACE's
   gather actions ask that themselves.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1711'))
local _installed = false
local _c = { moves = 0, changed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.NAME = 'gather'

-- list: constants.work_order.USER_CONFIGURABLE, the table the game's body walks (its file takes constants.work_order at load)
function V._install(C, list)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1711') == nil, 'WorkOrderComponent missing or already patched')
   local orig = C._update_work_order_player_id
   assert(type(orig) == 'function', '_update_work_order_player_id missing')
   assert(type(list) == 'table' and list.haul == 'haul' and list.job == 'job', 'the list of work choices was not found')
   assert(list[V.NAME] == nil, 'the game keeps Gather per town itself')
   rawset(C, '_aoc_v1711', true)
   C._update_work_order_player_id = function(self, player_id, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         list[V.NAME] = nil
         return orig(self, player_id, ...)
      end
      if self._sv.working_for == player_id then return orig(self, player_id, ...) end
      list[V.NAME] = V.NAME
      _c.moves = _c.moves + 1
      local was = self._sv.work_order_statuses[V.NAME] or 'enabled'
      orig(self, player_id, ...)
      local now = self._sv.work_order_statuses[V.NAME] or 'enabled'
      if now ~= was then
         _c.changed = _c.changed + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1711 DELIVERED #1 %s works for %s: Gather is %s there, it was %s', tostring(self._entity), tostring(player_id), now, was) end)
         end
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1711_fix', true) == false then
      log:always('PATCH v1711_fix SKIPPED (kill switch mods.aoc.v1711_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.components.work_order.work_order_component'), stonehearth.constants.work_order.USER_CONFIGURABLE) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1711', _c) end) end
   log:always('PATCH v1711_fix %s', ok and 'INSTALLED (a hearthling\'s Gather choice is kept for each town it works for)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3d045bf0
