--[[
   V-1085 and V-1086 (server; Alviun 2026-11-25: "om arbetet spelet gör är obv fel fixar vi det", "få båda lösta").
   Same gold totals and the same scores as the game; the work that repeats the same answer goes.

   V-1085 (kill switch mods.aoc.v1085_fix): every gold trace's filter (Inventory:trace_gold, inventory.lua:948-962)
   calls Inventory:get_gold_count (828-844) on every change of the base inventory tracker, and get_gold_count sums the
   stacks of every gold pile, also when the change was for another item. The total is now kept per inventory with the
   generation it was summed at and the gold entry it read: while no writer of a gold total ran and the entry is the same
   table, the kept total is returned. The writers (CR-346, bound in source): BasicInventoryTracker
   add_entity_to_tracking_data / remove_entity_from_tracking_data (basic_inventory_tracker_controller.lua 32-57,
   70-100) on the gold entry; StacksComponent initialize and create (stacks_component.lua 7-20, ACE's create) on a
   gold pile; set_stacks (32-41) on components with the trigger flag, which in the game and ACE is gold alone. The
   tracker's key is the entity's uri (ACE's create_key_for_entity), so only gold piles sit in the gold entry. A new gold
   entry (the first pile, or a rebuilt tracker) is a new table: the kept entry differs and the total is summed (the kept
   reference keeps the old table alive, so its identity cannot be reused). The generation counter steps BEFORE each
   writer runs, and a total is kept only if the generation did not move while it was summed. The engine's string map
   returns the table it stored, so the entry's identity is stable until the tracker replaces it. First fix cell
   (cells_fix_20261125_085841): every stack created anywhere stepped the counter, 378 steps in 3 minutes without a gold
   change and 4 kept answers of 53; the steps are now limited to gold piles. Offline: tools/tests/underlag/v1085_goldtotal.test.lua (3 000
   seeded inventories x 50 operations against the game's real functions) and tools/tests/v1085_gold.test.lua.

   V-1086 (kill switch mods.aoc.v1086_fix): a gold stack change triggers 'radiant:item:stacks_changed' once
   (StacksComponent:set_stacks), and ACE's listener of every inventory, players' and NPCs' alike, scores the same item
   identically (ace_inventory.lua 37-39 and 43-79 read only the item and route by its owner, never by the listening
   inventory; the score writes only PlayerScoreData state and arms its coalesced timer). Each set_stacks that triggers
   the event now opens a dispatch; the first completed evaluation of that item in that dispatch serves the other
   inventories' listeners (an evaluation that raises leaves it open, so the next listener evaluates and reports again as
   the game does). Only a dispatch started by set_stacks is shared: an event triggered anywhere else is scored by every
   listener as the game does. The check sits on Inventory:_update_score_for_item, so the listeners of inventories that existed
   before the install reach it too. Offline: tools/tests/underlag/v1086_scorefanout.test.lua.

   Measured before building (cells_fix_20261125_083210, Ottoman, 4 real minutes): 91 gold totals (10 us each), no gold
   stack change; small in that town, the work grows with storage churn and with the number of inventories.
   MP: MPGate.latched_for first (on in MP with mp_all_fixes).
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1085'))

local V = {}
local GOLD_URI = 'stonehearth:loot:gold'
local _c = { hits = 0, sums = 0, kept = 0, bumps = 0, unknown_owner = 0, score_skips = 0, score_runs = 0, faults = 0, delivered85 = 0, delivered86 = 0,
   full_same = 0 }
V.counters = _c
V._cell_active = false
V.on85 = false
V.on86 = false
local _gen = 0
local _dispatch = 0          -- serial of the stacks_changed dispatch in progress (V-1086)
local _ss_depth = 0          -- set_stacks calls with the trigger flag in progress: only their own dispatch is shared
local _scored = nil          -- { dispatch, item } of the last completed evaluation
local _installed = false
V.orig = {}
-- V-704 (addendum CR-889 under v1085_fix; diagnosis bit mods.aoc.v704_full=false steps the generation as before):
-- ACE's add_gold sets every full pile it passes to its maximum again (ace_inventory.lua 399-429). On the pinned stock
-- set_stacks a request equal to the maximum, on a pile that already holds it, writes the same count, so no gold total
-- changes and the kept totals stay. Any other request, an unpinned set_stacks or a pile whose count cannot be read
-- steps the generation as before.
V.SET_STACKS_PIN = { 'stonehearth/components/stacks/stacks_component.lua', 32, 41, 'b65d79d1:518' }
V.full_same = false
V._deps = { body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end }

local function _bump() _gen = _gen + 1; _c.bumps = _c.bumps + 1 end
V._bump = _bump
function V.gen() return _gen end

-- V-1085 -------------------------------------------------------------------------------------------------------------
local function _gold_count(self, ...)
   local orig = V.orig.get_gold_count
   if not V.on85 or MPGate.latched_for('v1085_fix') then return orig(self, ...) end
   local okg, gold_items = pcall(self.get_items_of_type, self, GOLD_URI)
   if not okg then
      _c.faults = _c.faults + 1
      return orig(self, ...)
   end
   local gen = _gen
   local c = rawget(self, '_aoc_gold_total')
   if c and c[1] == gen and c[2] == gold_items then
      _c.hits = _c.hits + 1
      if _c.delivered85 == 0 and not V._cell_active then
         _c.delivered85 = 1
         pcall(function() log:always('V1085 DELIVERED #1 a gold total was answered from the kept sum: no gold changed since it was counted') end)
      end
      return c[3]
   end
   local total = orig(self, ...)
   _c.sums = _c.sums + 1
   if _gen == gen and type(total) == 'number' then
      if not c then
         c = {}
         rawset(self, '_aoc_gold_total', c)
      end
      c[1], c[2], c[3] = gen, gold_items, total
      _c.kept = _c.kept + 1
   end
   return total
end
V._gold_count = _gold_count

-- the writers, the counter stepped before each runs
local function _wrap_add(orig)
   return function(self, entity, tracking_data, ...)
      if type(tracking_data) == 'table' and tracking_data.uri == GOLD_URI then _bump() end
      return orig(self, entity, tracking_data, ...)
   end
end
local function _wrap_remove(orig)
   return function(self, entity_id, tracking_data, ...)
      if type(tracking_data) == 'table' and tracking_data.uri == GOLD_URI then _bump() end
      return orig(self, entity_id, tracking_data, ...)
   end
end
-- a stacks component of a gold pile (an entity whose uri cannot be read counts as gold)
local function _wrap_gold_stacks(orig)
   return function(self, ...)
      local e = rawget(self, '_entity')
      local ok, uri = false, nil
      if e ~= nil then ok, uri = pcall(e.get_uri, e) end
      if not ok then
         _c.unknown_owner = _c.unknown_owner + 1
         _bump()
      elseif uri == GOLD_URI then
         _bump()
      end
      return orig(self, ...)
   end
end
local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- V-704: the request is the pile's maximum and the pile already holds it
local function _full_same(self, value)
   if type(value) ~= 'number' or value ~= rawget(self, '_max_stacks') then return false end
   local sv = self._sv
   return type(sv) == 'table' and sv.stacks == value
end
V._full_same = _full_same

-- set_stacks: a component with the trigger flag (gold) changes a total and starts a stacks_changed dispatch; the
-- listeners run inside it (the engine's dispatch is synchronous), and an event triggered anywhere else is never shared
local function _wrap_set_stacks(orig)
   return function(self, ...)
      if not rawget(self, '_trigger_stacks_changed_event') then
         return orig(self, ...)
      end
      if V.full_same and V.on85 and _full_same(self, ...) then
         _c.full_same = _c.full_same + 1
      else
         _bump()
      end
      _dispatch = _dispatch + 1
      _ss_depth = _ss_depth + 1
      local ok, a, b = pcall(orig, self, ...)
      _ss_depth = _ss_depth - 1
      if not ok then error(a, 0) end
      return a, b
   end
end

-- V-1086 -------------------------------------------------------------------------------------------------------------
local function _score(self, item, stacks_changed, ...)
   local orig = V.orig._update_score_for_item
   if not stacks_changed or not V.on86 or MPGate.latched_for('v1086_fix') then
      return orig(self, item, stacks_changed, ...)
   end
   local s = _scored
   if _ss_depth > 0 and s and s[1] == _dispatch and s[2] == item then
      _c.score_skips = _c.score_skips + 1
      if _c.delivered86 == 0 and not V._cell_active then
         _c.delivered86 = 1
         pcall(function() log:always('V1086 DELIVERED #1 a gold stack change was scored once for every inventory listening') end)
      end
      return
   end
   local d = _dispatch
   local a, b = orig(self, item, stacks_changed, ...)
   _c.score_runs = _c.score_runs + 1
   _scored = { d, item }
   return a, b
end
V._score = _score

function V.state()
   local out = { on85 = V.on85 and 1 or 0, on86 = V.on86 and 1 or 0, gen = _gen, installed = _installed and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

local function _installed_row(key, on, text)
   log:always('PATCH %s %s', key, on and ('INSTALLED (' .. text .. ')') or 'SKIPPED (kill switch mods.aoc.' .. key .. '=false)')
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1085_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1086_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local want85 = radiant.util.get_config('v1085_fix', true) ~= false
   local want86 = radiant.util.get_config('v1086_fix', true) ~= false
   local want704 = radiant.util.get_config('v704_full', true) ~= false
   local why704 = nil
   local ok, err = pcall(function()
      local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      local BIT = radiant.mods.require('stonehearth.services.server.inventory.basic_inventory_tracker_controller')
      local SC = radiant.mods.require('stonehearth.components.stacks.stacks_component')
      assert(type(Inv) == 'table' and type(BIT) == 'table' and type(SC) == 'table', 'a class is missing')
      local g = rawget(Inv, 'get_gold_count')
      local u = rawget(Inv, '_update_score_for_item')
      local add, rem = rawget(BIT, 'add_entity_to_tracking_data'), rawget(BIT, 'remove_entity_from_tracking_data')
      local ini, cre, set = rawget(SC, 'initialize'), rawget(SC, 'create'), rawget(SC, 'set_stacks')
      for name, f in pairs({ get_gold_count = g, add = add, remove = rem, initialize = ini, create = cre, set_stacks = set }) do
         assert(type(f) == 'function', name .. ' missing')
      end
      if want86 then assert(type(u) == 'function', "_update_score_for_item missing (ACE's inventory)") end
      -- all or nothing: every check before the first field set
      if want85 or want86 then
         V.orig.set_stacks = set
         SC.set_stacks = _wrap_set_stacks(set)
      end
      if want85 then
         V.orig.get_gold_count, V.orig.add, V.orig.remove, V.orig.initialize, V.orig.create = g, add, rem, ini, cre
         BIT.add_entity_to_tracking_data = _wrap_add(add)
         BIT.remove_entity_from_tracking_data = _wrap_remove(rem)
         SC.initialize = _wrap_gold_stacks(ini)
         SC.create = _wrap_gold_stacks(cre)
         Inv.get_gold_count = _gold_count
         V.on85 = true
      end
      if want85 and want704 then
         local okp, why = _pinned(set, V.SET_STACKS_PIN)
         V.full_same = okp
         why704 = okp and nil or ('set_stacks is not the pinned body: ' .. tostring(why))
      end
      if want86 then
         V.orig._update_score_for_item = u
         Inv._update_score_for_item = _score
         V.on86 = true
      end
   end)
   if not ok then
      V.on85, V.on86, V.full_same = false, false, false
      log:always('PATCH v1085_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1086_fix SKIPPED err=%s', tostring(err))
      return
   end
   _installed_row('v1085_fix', want85, 'the gold total of an inventory is kept while no gold changed; same totals')
   _installed_row('v1086_fix', want86, 'a gold stack change is scored once, not once per listening inventory; same scores')
   log:always('PATCH v704_full %s', V.full_same and 'INSTALLED (a full gold pile set to its maximum again keeps the gold totals)'
      or not want85 and 'SKIPPED (v1085_fix is off)'
      or not want704 and 'SKIPPED (diagnosis bit mods.aoc.v704_full=false: every gold set_stacks steps the generation)'
      or ('SKIPPED (' .. tostring(why704) .. ')'))
   pcall(function() require('lib.perf_counters').register('v1085', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 335f48d8
