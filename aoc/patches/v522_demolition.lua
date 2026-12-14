--[[
   V-522 (gate v522_fix, default OFF until the fix/control cells pass; G-859 narrow
   source pre-GO): demolition misses craft orders that were moved to the Secondary
   list. ACE's AceCraftOrderList:remove_craft_orders_for_building
   (ace_craft_order_list.lua:847-857) collects matching orders from _sv.orders only;
   toggle_order_priority (:415-427) moves a building order into _sv.secondary_orders
   with its building_id intact, so a demolition (AceBuildingService:blow_up_building
   :18-23 -> AcePlayerJobsController:237-241 -> AceJobInfoController:120-124 ->
   this body) leaves that order alive and get_next_order can still pick it.

   Fix: exact stock shape, both lists collected BEFORE the first removal, then the
   existing remove_order per id (its associated-order cleanup, dirty index, events
   and mark_changed are reused; a child removed by its parent's cleanup makes its
   own remove_order a false no-op, as the source cell modeled). Manual orders with
   no building and auto-craft orders are untouched (their lists are not read).
   MPGate.latched() is the first branch (stock in MP). Foreign body, missing
   secondary list or a non-function remove_order keeps stock. V522._cell_active marks
   the cell's fixture window (cell_* counters, never the receipt; G-849). One bounded
   `V522 DELIVERED #1` receipt on the first natural demolition that retired a
   Secondary order.
]]

local MPGate = require 'lib.mp_gate'

local V522 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v522'))
local _installed = false
local _c = { calls = 0, primary_collected = 0, secondary_collected = 0, removed = 0,
             cell_calls = 0, cell_secondary = 0, delivered = 0, err = 0 }
V522.counters = _c
V522._cell_active = false

local function _install()
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   assert(type(COL) == 'table', 'CraftOrderList class missing')
   assert(rawget(COL, '_aoc_v522') == nil, 'already patched')
   local fn = COL.remove_craft_orders_for_building
   assert(type(fn) == 'function', 'remove_craft_orders_for_building missing')
   local d = debug.getinfo(fn, 'S')
   -- short_src is truncated to a "...<tail>" form for long paths (batch121 v121a:
   -- "...nehearth_ace/monkey_patches/ace_craft_order_list.lua"), so the owner is
   -- matched on the file name and the exact line span.
   assert(d.short_src:find('monkey_patches/ace_craft_order_list', 1, true)
      and d.linedefined == 847 and d.lastlinedefined == 857,
      'remove_craft_orders_for_building drifted/foreign: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(COL.remove_order) == 'function' and type(COL.find_index_of) == 'function', 'ACE list chain missing')
   COL._aoc_v522 = true
   COL._aoc_v522_old = fn

   COL.remove_craft_orders_for_building = function(self, bid)
      if MPGate.latched() then
         return fn(self, bid)
      end
      local orders, secondary = self._sv and self._sv.orders, self._sv and self._sv.secondary_orders
      if type(orders) ~= 'table' or type(secondary) ~= 'table' then
         -- Unknown list shape: the stock body decides.
         return fn(self, bid)
      end
      local cell = V522._cell_active
      if cell then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      -- Stock shape (:848-853) over both lists, collected before the first removal.
      local to_remove = {}
      local n_primary, n_secondary = 0, 0
      for i, order in ipairs(orders) do
         if order:get_building_id() == bid then
            table.insert(to_remove, order:get_id())
            n_primary = n_primary + 1
         end
      end
      for i, order in ipairs(secondary) do
         if order:get_building_id() == bid then
            table.insert(to_remove, order:get_id())
            n_secondary = n_secondary + 1
         end
      end
      if cell then
         _c.cell_secondary = _c.cell_secondary + n_secondary
      else
         _c.primary_collected = _c.primary_collected + n_primary
         _c.secondary_collected = _c.secondary_collected + n_secondary
         if n_secondary > 0 and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V522 DELIVERED #1 (demolition of building %s retired %d Secondary craft order(s) besides %d Primary)', tostring(bid), n_secondary, n_primary)
         end
      end
      for _, order_id in ipairs(to_remove) do
         if self:remove_order(order_id) then _c.removed = _c.removed + 1 end
      end
   end
end

function V522.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- Default ON since 2026-09-11 (approved fix-closure path: fix and control cells green in
   -- batch121b/batch123a, automated-direct-fixture delivery indexed); kill switch v522_fix=false.
   if radiant.util.get_config('v522_fix', true) ~= true then
      log:always('PATCH v522_fix SKIPPED (kill switch mods.aoc.v522_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v522_fix %s', ok and 'INSTALLED (demolition collects Primary + Secondary building orders before removal; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v522', _c)
      end)
   end
end

return V522
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file febffb7f
