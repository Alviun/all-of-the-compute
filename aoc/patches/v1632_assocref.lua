--[[
   V-1632 A broken link between crafting orders no longer stops an order's cleanup (gate v1632_fix, default on; kill
   switch mods.aoc.v1632_fix=false; server; ACE only; MPGate first).

   ACE links an order with the orders it queued for missing ingredients: every participant keeps its own copy of one
   list of { order, parent_order } entries (ace_craft_order_list.lua:338-354). When an order goes, ACE's
   AceCraftOrder:remove_associated_order (ace_craft_order.lua:649-678, 0.9.6.23b) asks every other entry's order to
   drop its reference (:670). An entry whose order is a table without remove_associated_order_reference raises there
   (field group b91d080c, Codex G-1550): the order is already out of its queue, but ACE's destroy stops before it
   returns the order's remaining reserved ingredients and before the game's own destroy. Two paths reach it: a finished
   order (ace_craft_items_orchestrator.lua:152) and an order whose recipe is gone at load (ace_craft_order_list.lua:145).
   How the players' broken entry came about is not known.

   Fix: when such an entry is in the order's list, ACE's body runs over a copy of the list without it, for that call
   only (the order's own list is put back as it was, also when the body raises). Every valid entry, the child orders,
   the reserved ingredients and the destroy run as ACE runs them; an error inside a valid order's method is raised as
   before. Pinned on ACE's body; any other body keeps ACE's.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1632'))

local CLASS = 'stonehearth.components.workshop.craft_order'
V.PIN = { 'stonehearth_ace/monkey_patches/ace_craft_order.lua', 649, 678, 'edad305b:1335' }

local _installed = false
local _c = { calls = 0, broken_calls = 0, entries_passed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

-- an entry's order that cannot take the call ACE makes at :670 (a table without the method); anything else goes to ACE
function V._broken(entry, self)
   local o = type(entry) == 'table' and entry.order or nil
   if o == nil or rawequal(o, self) or type(o) ~= 'table' then return false end
   local ok, f = pcall(function() return o.remove_associated_order_reference end)
   return ok and f == nil
end

function V._wrap(orig)
   return function(self, remove_children, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, remove_children, ...)
      end
      _c.calls = _c.calls + 1
      local sv = rawget(self, '_sv')
      local list = sv and sv.associated_orders
      if type(list) ~= 'table' then return orig(self, remove_children, ...) end
      local copy, passed = {}, 0
      for _, e in ipairs(list) do
         if V._broken(e, self) then passed = passed + 1 else copy[#copy + 1] = e end
      end
      if passed == 0 then return orig(self, remove_children, ...) end
      _c.broken_calls = _c.broken_calls + 1
      _c.entries_passed = _c.entries_passed + passed
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1632 DELIVERED #1 a crafting order\'s cleanup passed over a broken link to another order (ACE stopped there)') end)
      end
      sv.associated_orders = copy
      local r = { pcall(orig, self, remove_children, ...) }
      sv.associated_orders = list
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
end

function V._install(C)
   assert(type(C) == 'table', 'CraftOrder missing')
   assert(rawget(C, '_aoc_v1632') == nil, 'already patched')
   local fn = rawget(C, 'remove_associated_order')
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'remove_associated_order is not ACE\'s pinned body: ' .. tostring(why))
   C._aoc_v1632 = true
   C.remove_associated_order = V._wrap(fn)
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
      log:always('PATCH v1632_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1632_fix', true) == false then
      log:always('PATCH v1632_fix SKIPPED (kill switch mods.aoc.v1632_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1632_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v1632_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1632', _c) end)
   log:always('PATCH v1632_fix INSTALLED (a crafting order\'s cleanup passes over a broken link to another order; MP runs ACE\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eb2a499e
