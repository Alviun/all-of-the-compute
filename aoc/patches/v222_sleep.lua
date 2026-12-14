--[[
   V-222 empty-list sleep (gate mods.aoc.v222_sleep, default ON since
   R-222/FIX, G-722; explicit false is the kill switch).

   Stock CraftOrderList:post_activate installs three player-inventory
   listeners per list whether or not the list has orders
   (craft_order_list.lua:40-47); every inventory mutation then invalidates
   every list. In the village/mega benchmarks 11/12 and 25/26 lists are empty,
   which is roughly 0.28-0.60 ms/s of pure fan-out (research/
   V222_EMPTY_LIST_SLEEP_2026-09-01.md).

   Form (the contract's "minsta säkra produktform"):
     * stock/ACE post_activate creates its three handles; afterwards the
       instance is marked post-active and reconciled once;
     * _on_order_list_changed runs the existing body FIRST, then reconciles.
       ACE inserts before the event (0->1 attaches before the next inventory
       mutation) and full removal reaches the event synchronously through
       CraftOrder:destroy (1->0 delivers the removal event, then detaches);
     * awake = orders OR secondary_orders OR auto_craft_orders nonempty;
       an unknown table form is fail-open awake;
     * a destroying token is set before the original destroy so reconcile
       never recreates handles during destroy, restore or before post_activate;
     * no reporter, timer, saved state or router in normal release.

   Composition: the listeners are re-created exactly like stock, through the
   class' current _on_inventory_changed, so V-130's memo wrapper (and any later
   wrapper) is honoured on wake. The older V-222 router must be OFF; a foreign
   body on any wrapped seam is a loud SKIP that leaves stock behaviour intact.
]]

local V222Sleep = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v222s'))
local _installed = false

V222Sleep.counters = {
   lists_seen = 0,        -- post_activate wraps observed
   attach = 0,            -- listener triples created by reconcile (wake)
   detach = 0,            -- listener triples destroyed by reconcile (sleep)
   reconciles = 0,        -- reconcile passes after post_activate
   awake_now = 0,         -- lists currently attached (post-active, not destroyed)
   asleep_now = 0,        -- lists currently detached
   fail_open_awake = 0,   -- unknown table forms treated as awake
   cell_events = 0,       -- v222_cell only: inventory mutation events seen
   cell_suppressed = 0,   -- v222_cell only: sum over events of sleeping lists
}

local STOCK_SRC = 'stonehearth/components/workshop/craft_order_list'
local ACE_SRC = 'stonehearth_ace/monkey_patches/ace_craft_order_list'

local function _src_of(fn)
   local info = debug.getinfo(fn, 'S')
   -- Full normalized source (short_src truncates long paths with '...').
   return (tostring(info and info.source):gsub('^@', ''):gsub('\\', '/'))
end

local function _owned_by_stock_or_ace(fn)
   local src = _src_of(fn)
   return src:find(STOCK_SRC, 1, true) ~= nil or src:find(ACE_SRC, 1, true) ~= nil, src
end

-- A list table is "nonempty" when its array part holds an order. ACE stores
-- `n = 0` on its arrays for the remoter, so a bare next() would misread it.
-- Any other shape (map form, non-table) is fail-open awake.
local function _nonempty(t)
   if type(t) ~= 'table' then
      V222Sleep.counters.fail_open_awake = V222Sleep.counters.fail_open_awake + 1
      return true
   end
   if #t > 0 then
      return true
   end
   for k in pairs(t) do
      if k ~= 'n' then
         V222Sleep.counters.fail_open_awake = V222Sleep.counters.fail_open_awake + 1
         return true
      end
   end
   return false
end

local function _is_awake(self)
   local sv = self._sv
   if type(sv) ~= 'table' then
      return true
   end
   -- Stock has only `orders`; ACE adds the other two (nil on vanilla = empty).
   if _nonempty(sv.orders) then return true end
   if sv.secondary_orders ~= nil and _nonempty(sv.secondary_orders) then return true end
   if sv.auto_craft_orders ~= nil and _nonempty(sv.auto_craft_orders) then return true end
   return false
end

local function _has_handles(self)
   return self._item_added_listener ~= nil or self._item_changed_listener ~= nil
      or self._item_removed_listener ~= nil
end

-- Exactly stock's post_activate body (craft_order_list.lua:40-47).
local function _attach(self)
   local inventory = stonehearth.inventory:get_inventory(self._sv._player_id)
   self._item_added_listener = radiant.events.listen(inventory, 'stonehearth:inventory:item_added', self, self._on_inventory_changed)
   self._item_changed_listener = radiant.events.listen(inventory, 'stonehearth:inventory:item_updated', self, self._on_inventory_changed)
   self._item_removed_listener = radiant.events.listen(inventory, 'stonehearth:inventory:item_removed', self, self._on_inventory_changed)
end

-- Exactly stock's destroy order (craft_order_list.lua:49-62).
local function _detach(self)
   if self._item_removed_listener then
      self._item_removed_listener:destroy()
      self._item_removed_listener = nil
   end
   if self._item_added_listener then
      self._item_added_listener:destroy()
      self._item_added_listener = nil
   end
   if self._item_changed_listener then
      self._item_changed_listener:destroy()
      self._item_changed_listener = nil
   end
end

local function _reconcile(self)
   if not self._aoc_v222_active or self._aoc_v222_destroying then
      return
   end
   local c = V222Sleep.counters
   c.reconciles = c.reconciles + 1
   local awake = _is_awake(self)
   local attached = _has_handles(self)
   if awake and not attached then
      _attach(self)
      c.attach = c.attach + 1
      c.asleep_now = c.asleep_now - 1
      c.awake_now = c.awake_now + 1
   elseif (not awake) and attached then
      _detach(self)
      c.detach = c.detach + 1
      c.awake_now = c.awake_now - 1
      c.asleep_now = c.asleep_now + 1
   end
end

function V222Sleep.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON (R-222/FIX, G-722); explicit false is the kill switch.
   if radiant.util.get_config('v222_sleep', true) ~= true then
      return
   end
   local ok, err = pcall(function()
      if radiant.util.get_config('v222_router', false) == true then
         error('v222_router is on -- the shared router and the sleep form must not compose')
      end
      local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
      assert(type(COL) == 'table', 'CraftOrderList class is missing')
      assert(rawget(COL, '_aoc_v222_sleep') == nil, 'already patched')
      assert(type(COL.post_activate) == 'function', 'post_activate missing')
      assert(type(COL._on_order_list_changed) == 'function', '_on_order_list_changed missing')
      assert(type(COL._on_inventory_changed) == 'function', '_on_inventory_changed missing')
      -- Unclasslib renames the user destroy to __user_destroy; ACE chains it.
      local destroy_key = (rawget(COL, '__user_destroy') ~= nil) and '__user_destroy' or 'destroy'
      assert(type(COL[destroy_key]) == 'function', 'destroy missing')
      for _, name in ipairs({ 'post_activate', '_on_order_list_changed', destroy_key }) do
         local owned, src = _owned_by_stock_or_ace(COL[name])
         if not owned then
            error(name .. ' is owned by a foreign body (' .. tostring(src) .. ')')
         end
      end

      local old_post_activate = COL.post_activate
      local old_changed = COL._on_order_list_changed
      local old_destroy = COL[destroy_key]
      COL._aoc_v222_sleep = true

      COL.post_activate = function(self, ...)
         local r = old_post_activate(self, ...)
         V222Sleep.counters.lists_seen = V222Sleep.counters.lists_seen + 1
         self._aoc_v222_active = true
         if _has_handles(self) then
            V222Sleep.counters.awake_now = V222Sleep.counters.awake_now + 1
         else
            V222Sleep.counters.asleep_now = V222Sleep.counters.asleep_now + 1
         end
         _reconcile(self)
         return r
      end

      COL._on_order_list_changed = function(self, ...)
         -- Existing body first: the 0->1 wake and the 1->0 removal event are
         -- delivered exactly like stock before any handle changes.
         local r = old_changed(self, ...)
         _reconcile(self)
         return r
      end

      COL[destroy_key] = function(self, ...)
         self._aoc_v222_destroying = true
         if self._aoc_v222_active then
            if _has_handles(self) then
               V222Sleep.counters.awake_now = V222Sleep.counters.awake_now - 1
            else
               V222Sleep.counters.asleep_now = V222Sleep.counters.asleep_now - 1
            end
            self._aoc_v222_active = false
         end
         return old_destroy(self, ...)
      end
   end)
   if ok then
      log:always('PATCH v222_sleep INSTALLED (empty CraftOrderLists drop their three inventory listeners; wake on the list-change seam)')
      -- Benchmark-only FINAL row; a normal session registers nothing.
      if radiant.util.get_config('benchmark', false) == true then
         pcall(function()
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() V222Sleep.report() end)
         end)
      end
   else
      log:always('PATCH v222_sleep SKIPPED err=%s', tostring(err))
   end
end

function V222Sleep.report()
   local c = V222Sleep.counters
   log:always('V222SLEEP SUMMARY lists=%d awake=%d asleep=%d attach=%d detach=%d reconciles=%d fail_open=%d cell_events=%d cell_suppressed=%d',
      c.lists_seen, c.awake_now, c.asleep_now, c.attach, c.detach, c.reconciles, c.fail_open_awake,
      c.cell_events, c.cell_suppressed)
end

-- Exposed for the offline test and the live cell.
V222Sleep._is_awake = _is_awake
V222Sleep._reconcile = _reconcile

return V222Sleep
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file adb65798
