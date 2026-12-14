--[[
   V-1524 (built 2026-12-04 as a ready fix outside the mod; shipped in 0.99.6 on Alviun's word 2026-12-09 «gör några av våra idn lösta»).
   A held crafting order stays held until its own retry timer (gate v1524_fix, default on; kill switch
   mods.aoc.v1524_fix=false; server, with ACE; MPGate first).

   A crafter that gives up collecting an order's ingredients holds the order (ACE's collect_ingredients_orchestrator
   :183 -> AceCraftOrderList:register_stuck_order, ace_craft_order_list.lua:704-708). The next ask that finds no order
   calls AceCraftOrderList:_create_stuck_timer (:815-834), which empties the whole hold table at once and only then sets
   the 30m+5m timer meant to make the crafters reconsider the held orders. Any wake before that timer (a new order, an
   inventory change) offers the held order again: the cell stuckorder (cells_control_20261205_184440) saw the mason
   take the order with the only bone on an unreachable pillar again 45 game seconds after the clear, with the timer
   pending, and a second order added meanwhile waited 3 088 game seconds.

   Fix: _create_stuck_timer is replaced on the class (pinned body). It still drops the periodic check and does nothing
   without holds. With holds and no timer pending it keeps the table, notes the ids held now and sets ACE's timer; when
   the timer fires it releases exactly those ids, re-arms ACE's periodic check (_ensure_periodic_stuck_timer,
   2h+10m) for holds that came in while it was pending, and sends stonehearth:order_list_changed as ACE does. With a
   timer already pending it returns: newer holds wait for it. The explicit reconsideration (reconsider_category
   :836-845), an order's removal, its move in the list (change_order_position :434-478) and the periodic timer
   (:710-718) are ACE's. An id released by one of those and held again before the timer fires is released by that timer
   (as ACE's clear would). MP runs ACE's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1524'))
local _installed = false
local _c = { timers = 0, kept_waiting = 0, released = 0, rearmed = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'CraftOrderList', '_create_stuck_timer', { 'stonehearth_ace/monkey_patches/ace_craft_order_list.lua' }, 815, 834, '2722a241:756' }

local function delivered(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1524 DELIVERED #1 %s', what)
   end
end

function V._make(orig, constants)
   return function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, ...)
      end
      self:_destroy_periodic_stuck_timer()
      if not self:has_stuck_orders() then return end
      if self._stuck_timer then
         _c.kept_waiting = _c.kept_waiting + 1
         delivered('a held crafting order stayed held until its retry timer')
         return
      end
      local held = {}
      for id in pairs(self._stuck_orders) do held[id] = true end
      _c.timers = _c.timers + 1
      self._stuck_timer = stonehearth.calendar:set_timer('reconsider stuck orders', constants.crafting.RECONSIDER_ORDERS_COOLDOWN,
         function()
            self._stuck_timer = nil
            local stuck = self._stuck_orders
            for id in pairs(held) do
               if stuck[id] then
                  stuck[id] = nil
                  _c.released = _c.released + 1
               end
            end
            if next(stuck) ~= nil then
               _c.rearmed = _c.rearmed + 1
               self:_ensure_periodic_stuck_timer()
            end
            radiant.events.trigger(self, 'stonehearth:order_list_changed')
         end)
   end
end

function V._install(C, matches, constants)
   if type(C) ~= 'table' then error('CraftOrderList missing', 0) end
   if rawget(C, '_aoc_v1524') ~= nil then error('already patched', 0) end
   local fn = rawget(C, '_create_stuck_timer')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('_create_stuck_timer is not ACE\'s pinned body: ' .. tostring(got), 0) end
   for _, name in ipairs({ '_destroy_periodic_stuck_timer', '_ensure_periodic_stuck_timer', 'has_stuck_orders' }) do
      if type(rawget(C, name)) ~= 'function' then error(name .. ' missing', 0) end
   end
   if not (constants and constants.crafting and constants.crafting.RECONSIDER_ORDERS_COOLDOWN) then
      error('RECONSIDER_ORDERS_COOLDOWN missing', 0)
   end
   C._aoc_v1524 = true
   C._create_stuck_timer = V._make(fn, constants)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1524_fix', true) == false then
      log:always('PATCH v1524_fix SKIPPED (kill switch mods.aoc.v1524_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.workshop.craft_order_list'),
         require('patches.v098_lazy_matmap').matches, radiant.mods.require('stonehearth.constants'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1524', _c) end) end
   log:always('PATCH v1524_fix %s', ok and 'INSTALLED (a held crafting order stays held until its retry timer; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1417b052
