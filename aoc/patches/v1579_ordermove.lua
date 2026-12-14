--[[
   V-1579 A craft order is not moved into a full queue, and a loaded queue's order cache matches its lists (gate
   v1579_fix, default on; kill switch mods.aoc.v1579_fix=false; server, with ACE; MPGate.latched_for first).

   ACE's toggle_order_priority (ace_craft_order_list.lua:415-427, called from the workshop's priority toggle,
   crafting_call_handler.lua:22-31) moves an order between the primary and the secondary queue without the cap that
   add_order_command (:184-191) keeps (MAX_ORDERS, :5: mods.stonehearth.max_crafter_orders, default 200). The move is
   accepted and shown; at the next load ACE's restore (:16-59) first fills the order cache in _validate_craft_orders
   (:79-125) and then cuts every queue back to MAX_ORDERS, so an order is gone while the game's has_order
   (craft_order_list.lua:267) still answers yes for it and ACE's get_order (:406) finds nothing.

   Fix: a move whose destination queue already holds MAX_ORDERS orders is refused before anything is removed (the
   order stays where it was, as an add over the cap is refused). After ACE's restore, ids in the order cache that are in
   none of the three queues are dropped (a save made before the fix, or another path past the cap). Everything else is
   ACE's. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1579'))
local _installed = false
local _c = { moves = 0, refused = 0, restores = 0, dropped = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PATH = 'stonehearth.components.workshop.craft_order_list'
V.max = nil   -- ACE's MAX_ORDERS, read the same way at install

local function _pin(fn, name, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find('monkey_patches/ace_craft_order_list', 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

-- whether ACE's move of this order would put its destination queue over the cap
function V.over_cap(self, order_id)
   local i, list = self:find_index_of(order_id)
   if not i or type(list) ~= 'table' then return false end
   local order = list[i]
   if not order or order:is_auto_craft_recipe() then return false end
   local dest = rawequal(list, self._sv.orders) and self._sv.secondary_orders or self._sv.orders
   return type(dest) == 'table' and type(V.max) == 'number' and #dest >= V.max
end

-- cache ids that are in none of the queues
function V.prune_cache(self)
   local cache = rawget(self, '_orders_cache')
   if type(cache) ~= 'table' then return 0 end
   local live = {}
   for _, list in ipairs({ self._sv.orders, self._sv.secondary_orders, self._sv.auto_craft_orders }) do
      if type(list) == 'table' then
         for _, order in ipairs(list) do live[order:get_id()] = true end
      end
   end
   local n = 0
   for id in pairs(cache) do
      if not live[id] then
         cache[id] = nil
         n = n + 1
      end
   end
   return n
end

local function _receipt(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1579 DELIVERED #1 %s', what) end)
   end
end

function V._wrap(C)
   if type(C) ~= 'table' then error('CraftOrderList missing', 0) end
   if rawget(C, '_aoc_v1579') ~= nil then error('already patched', 0) end
   local toggle = _pin(C.toggle_order_priority, 'toggle_order_priority', 415, 427)
   local restore = _pin(C.restore, 'restore', 16, 59)
   if type(C.find_index_of) ~= 'function' then error('find_index_of missing', 0) end
   C._aoc_v1579 = true
   C.toggle_order_priority = function(self, order_id, ...)
      if MPGate.latched_for('v1579_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return toggle(self, order_id, ...)
      end
      _c.moves = _c.moves + 1
      local ok, refuse = pcall(V.over_cap, self, order_id)
      if not ok then
         _c.faults = _c.faults + 1
      elseif refuse then
         _c.refused = _c.refused + 1
         _receipt('a craft order was kept out of a full queue')
         return
      end
      return toggle(self, order_id, ...)
   end
   C.restore = function(self, ...)
      local res = { restore(self, ...) }
      if MPGate.latched_for('v1579_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
      else
         _c.restores = _c.restores + 1
         local ok, n = pcall(V.prune_cache, self)
         if not ok then
            _c.faults = _c.faults + 1
         elseif n > 0 then
            _c.dropped = _c.dropped + n
            _receipt('a loaded craft queue dropped cached orders it no longer holds')
         end
      end
      return unpack(res, 1, table.maxn(res))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1579_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1579_fix', true) == false then
      log:always('PATCH v1579_fix SKIPPED (kill switch mods.aoc.v1579_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local constants = radiant.mods.require('stonehearth.constants')
      V.max = radiant.util.get_global_config('mods.stonehearth.max_crafter_orders', constants.crafting.DEFAULT_MAX_CRAFT_ORDERS)
      assert(type(V.max) == 'number', 'MAX_ORDERS unreadable')
      V._wrap(radiant.mods.require(V.PATH))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1579', _c) end) end
   log:always('PATCH v1579_fix %s', ok and ('INSTALLED (a craft order is not moved into a full queue; a loaded queue\'s order cache matches its lists; cap ' .. tostring(V.max) .. '; MP runs ACE\'s)')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f485b0a0
