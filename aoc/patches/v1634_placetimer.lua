--[[
   V-1634 The placement actions keep one restart timer (gate v1634_fix, default on; kill switch mods.aoc.v1634_fix=false;
   server; MPGate first).

   When a place action has run through the town's requested placements, _try_next_entry arms a 2000 ms restart timer
   with the cursor at nil; its callback destroys _restart_timer and starts again (the destroy: ACE
   place_item_type_on_structure_2.lua:130, place_item_type_tag_on_structure :136, build_item_type_tag_on_structure :134;
   the game's own place_item_type_on_structure_2 :95 without ACE). A change of the list while that timer waits reaches
   _on_items_changed, which calls _try_next_entry again; if the list is still exhausted a second timer is written over
   the first, which is left running with nothing pointing at it. stop/stop_thinking or V-450 remove the second; the
   first then fires and destroys a _restart_timer that is nil (field group 3414d38a, ACE Place :130, Codex G-1555).
   ACE 0.9.6.23b closed this in BuildItemTypeOnStructure by destroying the waiting timer before a restart
   (build_item_type_on_structure.lua:126-129); the other three keep the old shape.

   Fix: ACE's own Build rule on the three (and on the game's Place without ACE): an outermost wrapper on the class's
   _try_next_entry removes a waiting restart timer before the call, since the call is the restart it waited for. A
   timer waits only with the cursor at nil (offering a request destroys it), and only _on_items_changed reaches
   _try_next_entry while one waits (the timer's own callback clears _restart_timer first; start_thinking follows a
   stop_thinking that removed it). Each class is pinned on its own
   _on_items_changed; a class whose pin does not hold keeps its body. MP runs the chain.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1634'))
local _installed = false
local _c = { calls = 0, timers_replaced = 0, mp = 0, delivered = 0, classes = 0 }
V.counters = _c
V._cell_active = false
V.on = false

-- module path, then the pins of _on_items_changed this module accepts there (ACE's file overrides the game's path)
V.TARGETS = {
   { name = 'place', mod = 'stonehearth.ai.actions.place_item_type_on_structure_2', pins = {
      { 'stonehearth_ace/ai/actions/place_item_type_on_structure_2.lua', 184, 191, '416d71f1:211' },
      { 'stonehearth/ai/actions/place_item_type_on_structure_2.lua', 143, 150, '8fda062e:211' } } },
   { name = 'place_tag', mod = 'stonehearth_ace.ai.actions.place_item_type_tag_on_structure', ace = true, pins = {
      { 'stonehearth_ace/ai/actions/place_item_type_tag_on_structure.lua', 190, 197, '8d5d8e33:211' } } },
   { name = 'build_tag', mod = 'stonehearth_ace.ai.actions.build_item_type_tag_on_structure', ace = true, pins = {
      { 'stonehearth_ace/ai/actions/build_item_type_tag_on_structure.lua', 188, 195, 'c962da1d:211' } } },
}

function V._make(old)
   return function(self, ai, entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ai, entity, ...)
      end
      _c.calls = _c.calls + 1
      local pending = rawget(self, '_restart_timer')
      if pending ~= nil then
         self._restart_timer = nil
         pending:destroy()
         _c.timers_replaced = _c.timers_replaced + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1634 DELIVERED #1 a waiting restart timer was removed before a placement action restarted') end)
         end
      end
      return old(self, ai, entity, ...)
   end
end

-- one class: refuses a second install, a pin that does not hold or a missing _try_next_entry
function V._install(A, pins)
   assert(type(A) == 'table', 'action class missing')
   assert(rawget(A, '_aoc_v1634') == nil, 'already patched')
   local fn, ok, why = rawget(A, '_on_items_changed'), false, nil
   for _, p in ipairs(pins) do
      ok, why = TIG._matches(fn, p)
      if ok then break end
   end
   assert(ok, '_on_items_changed is not the pinned body: ' .. tostring(why))
   local old = A._try_next_entry
   assert(type(old) == 'function', '_try_next_entry missing')
   rawset(A, '_aoc_v1634', true)
   rawset(A, '_try_next_entry', V._make(old))
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1634_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1634_fix', true) == false then
      log:always('PATCH v1634_fix SKIPPED (kill switch mods.aoc.v1634_fix=false)')
      return
   end
   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   local done, skipped = {}, {}
   for _, t in ipairs(V.TARGETS) do
      if ace or not t.ace then
         local ok, err = pcall(function()
            local factory = radiant.mods.require(t.mod)
            V._install(type(factory) == 'table' and (factory._base_action or factory) or nil, t.pins)
         end)
         if ok then done[#done + 1] = t.name else skipped[#skipped + 1] = t.name .. ': ' .. tostring(err) end
      end
   end
   _c.classes = #done
   if #done == 0 then
      log:always('PATCH v1634_fix SKIPPED (%s)', table.concat(skipped, '; '))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1634', _c) end)
   log:always('PATCH v1634_fix INSTALLED (the placement actions keep one restart timer: %s%s; MP runs the chain)',
      table.concat(done, ', '), #skipped > 0 and ('; kept: ' .. table.concat(skipped, '; ')) or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83fa2389
