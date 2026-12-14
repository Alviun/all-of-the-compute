--[[
   V-1526 ACE's build item placement keeps one restart timer (gate v1526_fix, default on; kill switch
   mods.aoc.v1526_fix=false; server, with ACE; MPGate first).

   When BuildItemTypeOnStructure has run through the town's requested build placements, _try_next_entry
   (build_item_type_on_structure.lua:117-181) arms a 2000 ms restart timer and leaves _item_type_cursor nil (:126-134).
   A change of the town's build items while that timer waits reaches _on_items_changed (:183-190), which calls
   _try_next_entry again; if the list is exhausted or empty by then, a second timer is written over the first, which
   is left running with nothing pointing at it. V-450 removes the new timer when the list is empty (the change event
   wakes the action), and stop/stop_thinking (:205-237) remove only the one _restart_timer names; the first then fires,
   finds _restart_timer nil and fails at :129 before it would call _try_next_entry on an action that has stopped
   (diagnostics 19520642: 4 errors at 3 installs to 0.99.0).

   Fix: an outermost wrapper on the class's _try_next_entry (over ACE's body and V-450's, V-933's and V-1108's
   wrappers): when the cursor is nil and a restart timer is pending, that timer is removed before the call, since the
   call is the restart it waited for. Only _on_items_changed reaches _try_next_entry in that state (the timer's own
   callback clears _restart_timer first; start_thinking follows a stop_thinking that removed it). MP runs the chain.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1526'))
local _installed = false
local _c = { calls = 0, timers_replaced = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'BuildItemTypeOnStructure', '_on_items_changed', { 'stonehearth_ace/ai/actions/build_item_type_on_structure.lua' }, 183, 190, 'df7017e6:211' }

function V._make(old)
   return function(self, ai, entity, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, ...)
      end
      _c.calls = _c.calls + 1
      local pending = rawget(self, '_restart_timer')
      if pending ~= nil and rawget(self, '_item_type_cursor') == nil then
         self._restart_timer = nil
         pending:destroy()
         _c.timers_replaced = _c.timers_replaced + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1526 DELIVERED #1 a waiting restart timer was removed before a build item placement restarted')
         end
      end
      return old(self, ai, entity, ...)
   end
end

function V._install(A, matches)
   if type(A) ~= 'table' then error('BuildItemTypeOnStructure missing', 0) end
   if rawget(A, '_aoc_v1526') ~= nil then error('already patched', 0) end
   local ok, got = matches(rawget(A, '_on_items_changed'), V.PIN)
   if not ok then error('_on_items_changed is not ACE\'s pinned body: ' .. tostring(got), 0) end
   local old = rawget(A, '_try_next_entry')
   if type(old) ~= 'function' then error('_try_next_entry missing', 0) end
   rawset(A, '_aoc_v1526', true)
   rawset(A, '_try_next_entry', V._make(old))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1526_fix', true) == false then
      log:always('PATCH v1526_fix SKIPPED (kill switch mods.aoc.v1526_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local factory = radiant.mods.require('stonehearth_ace.ai.actions.build_item_type_on_structure')
      V._install(type(factory) == 'table' and (factory._base_action or factory) or nil, require('patches.v098_lazy_matmap').matches)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1526', _c) end) end
   log:always('PATCH v1526_fix %s', ok and 'INSTALLED (a build item placement keeps one restart timer; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file da3fc859
