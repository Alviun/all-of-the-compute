--[[
   V-1743 A placement step never searches on from a request that is gone (gate v1743_fix, default on; kill switch
   mods.aoc.v1743_fix=false; server; MPGate first).

   The two TYPE placement steps walk the town's requested placements with a cursor that outlives a reject:
   _try_next_entry calls next(item_types, self._item_type_cursor) (the game's place_item_type_on_structure_2.lua:90 and
   place_summon_stone_type_action.lua:73). When the request under the cursor has been withdrawn in between, the key is no
   longer in the table and next raises "invalid key to 'next'". The step is thought over again by the engine itself after
   a reject, with no script below it, so before V-1714 the error closed the game; with V-1714 it is reported and the
   step stays silent (field group 8f779135, 1.2.0, a player without ACE).
   ACE closed this in its own four copies (place_item_type_on_structure_2.lua:124: the cursor counts only while the table
   holds it) but not in its copy of the summon stone step. With ACE its geomancer no longer has that step; only the
   artificer of the mountain folk does, a kingdom ACE has not opened to players. So the error is met without ACE, and only
   for items with a placement limit (traps, turrets, golem stones): the game withdraws no other request
   (ghost_form_component.lua:140-148).

   Fix: ACE's own rule before the call, on the summon stone step (the game's and ACE's file) and, without ACE, on the
   game's Place: a cursor whose request is gone is dropped, and the walk starts from the first request. Outermost
   wrapper, so V-450 and V-1634 on Place keep their places. Each class is pinned; one whose pin does not hold keeps its
   body.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1743'))
local _installed = false
local _c = { calls = 0, kept = 0, dropped = 0, mp = 0, delivered = 0, classes = 0 }
V.counters = _c
V._cell_active = false   -- holds the receipt while a game test drives the step
V.originals = {}         -- the wrapped method per step, for a test's control part
V.on = false

-- module path, the pinned method and the bodies accepted there (ACE's file overrides the game's path)
V.TARGETS = {
   { name = 'summon_stone', mod = 'stonehearth.ai.actions.place_summon_stone_type_action', method = '_try_next_entry', pins = {
      { 'stonehearth_ace/ai/actions/place_summon_stone_type_action.lua', 67, 113, '543657d7:2220' },
      { 'stonehearth/ai/actions/place_summon_stone_type_action.lua', 67, 110, 'd5acc547:2224' } } },
   -- V-450 and V-1634 wrap _try_next_entry here: pinned on the listener that calls it, as V-1634 does
   { name = 'place', mod = 'stonehearth.ai.actions.place_item_type_on_structure_2', no_ace = true, method = '_on_items_changed', pins = {
      { 'stonehearth/ai/actions/place_item_type_on_structure_2.lua', 143, 150, '8fda062e:211' } } },
}

-- the table the step is about to walk
local function _requests(self)
   local town = stonehearth.town:get_town(radiant.entities.get_work_player_id(self._entity))
   return town and town:get_requested_placement_tasks() or nil
end

function V._make(old)
   return function(self, ai, entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ai, entity, ...)
      end
      _c.calls = _c.calls + 1
      local cursor = self._item_type_cursor
      if cursor ~= nil then
         local list = _requests(self)
         if list and list[cursor] == nil then
            self._item_type_cursor = nil
            _c.dropped = _c.dropped + 1
            if not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1743 DELIVERED #1 a placement step let go of a request that was withdrawn') end)
            end
         else
            _c.kept = _c.kept + 1
         end
      end
      return old(self, ai, entity, ...)
   end
end

-- one class: refuses a second install, a pin that does not hold or a missing _try_next_entry
function V._install(A, target)
   assert(type(A) == 'table', 'action class missing')
   assert(rawget(A, '_aoc_v1743') == nil, 'already patched')
   local fn, ok, why = rawget(A, target.method), false, nil
   for _, p in ipairs(target.pins) do
      ok, why = TIG._matches(fn, p)
      if ok then break end
   end
   assert(ok, target.method .. ' is not the pinned body: ' .. tostring(why))
   local old = A._try_next_entry
   assert(type(old) == 'function', '_try_next_entry missing')
   rawset(A, '_aoc_v1743', true)
   rawset(A, '_try_next_entry', V._make(old))
   V.originals[target.name] = old
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1743_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1743_fix', true) == false then
      log:always('PATCH v1743_fix SKIPPED (kill switch mods.aoc.v1743_fix=false)')
      return
   end
   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   local done, skipped = {}, {}
   for _, t in ipairs(V.TARGETS) do
      if not (ace and t.no_ace) then
         local ok, err = pcall(function()
            local factory = radiant.mods.require(t.mod)
            V._install(type(factory) == 'table' and (factory._base_action or factory) or nil, t)
         end)
         if ok then done[#done + 1] = t.name else skipped[#skipped + 1] = t.name .. ': ' .. tostring(err) end
      end
   end
   _c.classes = #done
   if #done == 0 then
      log:always('PATCH v1743_fix SKIPPED (%s)', table.concat(skipped, '; '))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1743', _c) end)
   log:always('PATCH v1743_fix INSTALLED (a placement step lets go of a request that is gone: %s%s; MP runs the chain)',
      table.concat(done, ', '), #skipped > 0 and ('; kept: ' .. table.concat(skipped, '; ')) or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2d92aa75
