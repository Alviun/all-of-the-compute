--[[
   V-1192 (gate v1192_fix, default on; kill switch mods.aoc.v1192_fix=false; server, with ACE; MPGate.latched_for
   first): gold lying on a workbench as a crafting ingredient is not counted or spent.

   A crafter puts its gold ingredient into the workbench (drop_crafting_ingredients.lua:103 ->
   drop_carrying_into_entity_adjacent.lua:33 -> radiant.entities.put_carrying_into_entity -> add_child; ACE's
   ace_drop_crafting_ingredients.lua:75 adds the rest directly) and the inventory still lists it as gold:
   Inventory:get_gold_count (inventory.lua:828-844) counts it and ACE's _subtract_gold_from (ace_inventory.lua:526-556,
   through subtract_gold :490-524) takes from it, so a purchase (shop.lua:292-337) can be paid with the coins on the
   bench and ACE's production completes the recipe with what is left (benchgold, cells_fix_20261204_083117).

   Composed with V-1085 (parked CR-825): V-1085 keeps an inventory's gold total while no gold changed, and gold moving
   into a bench is no such change, so the bench is not filtered inside the sum. A gold pile that
   radiant.entities.add_child puts into an entity with a stonehearth:workshop component is recorded (id -> entity).
   The count (the installed get_gold_count: the game's or V-1085's) subtracts the recorded piles this inventory lists
   that still lie on a workbench, and ACE's subtraction walk skips the same piles: one predicate for both, so a
   purchase the count allows is always paid in full. Without a record the game's and ACE's answers stand at the cost
   of one next(). Gold already on a bench in a save from before the fix is not recorded (the game's behaviour until
   the recipe uses it).
]]
local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1192'))
local GOLD = 'stonehearth:loot:gold'
local _installed = false
local _c = { recorded = 0, forgotten = 0, counted_out = 0, walk_filtered = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false
V._bench = {}   -- entity id -> gold pile put into a workbench
V.PIN_ADD = { 'radiant/modules/entities.lua', 175, 198, 'fb6dcf94:691' }
V.PIN_COUNT = { 'services/server/inventory/inventory.lua', 828, 844, '26deb193:628' }
V.PIN_FROM = { 'monkey_patches/ace_inventory.lua', 526, 556, 'd5ca1888:1044' }

local function _bench_of(item)
   local parent = radiant.entities.get_parent(item)
   return parent ~= nil and parent:get_component('stonehearth:workshop') ~= nil
end

-- the recorded pile still lies on a workbench (a pile that left it or was used is forgotten)
local function _on_bench(id, item)
   local ok, yes = pcall(function() return item:is_valid() and _bench_of(item) end)
   if ok and yes then return true end
   if not ok then _c.faults = _c.faults + 1 end
   V._bench[id] = nil
   _c.forgotten = _c.forgotten + 1
   return false
end
V._on_bench = _on_bench

local function _delivered(what)
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1192 DELIVERED #1 %s', what) end)
   end
end

function V._wrap_add(orig)
   return function(parent, child, ...)
      local a, b = orig(parent, child, ...)
      local ok, err = pcall(function()
         if child:get_uri() == GOLD and parent:get_component('stonehearth:workshop') ~= nil then
            V._bench[child:get_id()] = child
            _c.recorded = _c.recorded + 1
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return a, b
   end
end

function V._wrap_count(orig)
   return function(self, ...)
      local total = orig(self, ...)
      if next(V._bench) == nil or type(total) ~= 'number' or MPGate.latched_for('v1192_fix') then return total end
      local gold = self:get_items_of_type(GOLD)
      local items = gold and gold.items
      if not items then return total end
      for id, item in pairs(V._bench) do
         if items[id] == item and _on_bench(id, item) then
            local stacks = item:get_component('stonehearth:stacks')
            if stacks then
               total = total - stacks:get_stacks()
               _c.counted_out = _c.counted_out + 1
            end
         end
      end
      return total
   end
end

function V._wrap_from(orig)
   return function(self, stacks_to_remove, items, ...)
      if next(V._bench) == nil or type(items) ~= 'table' then return orig(self, stacks_to_remove, items, ...) end
      if MPGate.latched_for('v1192_fix') then
         _c.mp = _c.mp + 1
         return orig(self, stacks_to_remove, items, ...)
      end
      local kept, dropped = {}, 0
      for id, item in pairs(items) do
         if V._bench[id] == item and _on_bench(id, item) then dropped = dropped + 1 else kept[id] = item end
      end
      if dropped == 0 then return orig(self, stacks_to_remove, items, ...) end
      _c.walk_filtered = _c.walk_filtered + 1
      _delivered('gold lying on a workbench was not spent')
      return orig(self, stacks_to_remove, kept, ...)
   end
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   local n = 0
   for _ in pairs(V._bench) do n = n + 1 end
   out.bench = n
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1192_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1192_fix', true) == false then
      log:always('PATCH v1192_fix SKIPPED (kill switch mods.aoc.v1192_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local E = rawget(radiant, 'entities')
      local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      assert(type(E) == 'table' and type(Inv) == 'table', 'radiant.entities or Inventory missing')
      local add, count, from = rawget(E, 'add_child'), Inv.get_gold_count, Inv._subtract_gold_from
      local okA, whyA = TIG._matches(add, V.PIN_ADD)
      assert(okA, 'radiant.entities.add_child is not the pinned body: ' .. tostring(whyA))
      local okF, whyF = TIG._matches(from, V.PIN_FROM)
      assert(okF, "ACE's _subtract_gold_from is not the pinned body: " .. tostring(whyF))
      -- the count: the game's body, or V-1085's kept total over it
      local okC, whyC = TIG._matches(count, V.PIN_COUNT)
      if not okC then
         local okv, v85 = pcall(function() local m = require 'patches.v1085_gold'; return m end)
         assert(okv and type(v85) == 'table' and v85.on85 and count == v85._gold_count,
            'Inventory.get_gold_count is neither the pinned body nor V-1085\'s: ' .. tostring(whyC))
      end
      -- all checks first, then the fields
      E.add_child = V._wrap_add(add)
      Inv.get_gold_count = V._wrap_count(count)
      Inv._subtract_gold_from = V._wrap_from(from)
      V.on = true
   end)
   if not ok then
      log:always('PATCH v1192_fix SKIPPED (%s)', tostring(err))
      return
   end
   log:always('PATCH v1192_fix INSTALLED (gold put into a workbench as an ingredient is not counted or spent; with V-1085)')
   pcall(function() require('lib.perf_counters').register('v1192', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f4393561
