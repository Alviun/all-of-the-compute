--[[
   Remove merchants that die outside the normal departure flow. The only
   removal from the player controller's
   saved state is the depart AI action (depart_action.lua:18 ->
   mercantile_service.lua:202-209 -> player_mercantile_controller.lua:
   140-145) -- MerchantComponent:destroy() (merchant_component.lua:36)
   never touches the service, so a killed/destroyed merchant leaves dead
   entity refs in _sv.active_merchants and possibly in the
   _sv._merchants_to_depart queue, where the depart timer (:184-192) and
   _get_all_undeparted_merchants (:165-179) call get_id() on them.
   Fix: an idempotent removal hooked on the component's destroy --
   player_id/entity_id captured BEFORE the original body runs, then the
   active post, the departing id and any queue posts for this id are
   deleted and the controller is dirty-marked ONCE. A normal depart has
   already removed everything -> the hook is a no-op there (counted).
   Live bodies read 2026-08-16. Gate v057_fix, default ON (kill switch).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v057'))

local V057 = {}

local _installed = false
local RF = require 'lib.runtime_fault'
local _c = {
   destroys = 0, removed_active = 0, removed_departing = 0,
   removed_queue = 0, noop = 0, no_controller = 0, err = 0,
}

local function _scrub(player_id, entity_id)
   local svc = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile
   if not svc or not svc.get_player_controller then
      _c.no_controller = _c.no_controller + 1
      return
   end
   local pm = svc:get_player_controller(player_id)
   local sv = pm and pm._sv
   if not sv then
      _c.no_controller = _c.no_controller + 1
      return
   end
   local dirty = false
   if sv.active_merchants and sv.active_merchants[entity_id] ~= nil then
      sv.active_merchants[entity_id] = nil
      _c.removed_active = _c.removed_active + 1
      dirty = true
   end
   if sv._departing_merchant_ids and sv._departing_merchant_ids[entity_id] ~= nil then
      sv._departing_merchant_ids[entity_id] = nil
      _c.removed_departing = _c.removed_departing + 1
      dirty = true
   end
   local queue = sv._merchants_to_depart
   if type(queue) == 'table' then
      for i = #queue, 1, -1 do
         local entry = queue[i]
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok, qid = pcall(function() return entry:get_id() end)
         if ok and qid == entity_id then
            table.remove(queue, i)
            _c.removed_queue = _c.removed_queue + 1
            dirty = true
         end
      end
   end
   if dirty then
      pm.__saved_variables:mark_changed()
   else
      _c.noop = _c.noop + 1
   end
end

local function _fix()
   local MC = require 'stonehearth_ace.components.merchant.merchant_component'
   assert(type(MC) == 'table', 'MerchantComponent missing')
   assert(rawget(MC, '_sperf_v057') == nil, 'already installed')

   -- unclasslib renames destroy -> __user_destroy on registered
   -- component classes; accept either slot (same pattern as v113).
   local dname = '__user_destroy'
   if type(rawget(MC, dname)) ~= 'function' then
      dname = 'destroy'
   end
   local fn = MC[dname]
   assert(type(fn) == 'function', 'destroy slot missing')
   local di = debug.getinfo(fn, 'S')
   assert(di.short_src:find('merchant_component', 1, true) and di.linedefined == 36,
      'destroy moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))

   -- Version-lock the controller structure the scrub relies on.
   local PM = require 'stonehearth_ace.services.server.mercantile.player_mercantile_controller'
   for name, want in pairs({ remove_merchant = 140,
                             _get_all_undeparted_merchants = 165 }) do
      local pfn = PM[name]
      assert(type(pfn) == 'function', name .. ' missing')
      local dp = debug.getinfo(pfn, 'S')
      assert(dp.short_src:find('player_mercantile_controller', 1, true)
         and dp.linedefined == want,
         name .. ' moved: ' .. tostring(dp.short_src) .. '@' .. tostring(dp.linedefined))
   end
   MC._sperf_v057 = true

   local old_destroy = MC[dname]
   MC[dname] = function(self, ...)
      _c.destroys = _c.destroys + 1
      -- Capture these values before the original body; both live in
      -- self._sv/self._entity and must be read while still intact.
      local player_id, entity_id
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         player_id = self._sv and self._sv.player_id
         entity_id = self._entity and self._entity:get_id()
      end)
      local rets = { old_destroy(self, ...) }
      if player_id and entity_id then
         local ok, serr = pcall(_scrub, player_id, entity_id)
         if not ok then
            _c.err = _c.err + 1
            RF.once('v057.scrub', serr)
         end
      end
      return unpack(rets)
   end
end

function V057.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v057_fix', true) == true
   if not enabled then
      log:always('PATCH v057_fix SKIPPED (kill switch)')
      return
   end

   local ok, err = pcall(_fix)
   log:always('PATCH v057_fix %s%s',
      ok and 'INSTALLED (merchant death scrubs mercantile state)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v057 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks == 1 or ticks % 12 == 0 then
         log:always('V057FIX %s destroys=%d active=%d departing=%d queue=%d noop=%d no_ctrl=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.destroys, _c.removed_active, _c.removed_departing,
            _c.removed_queue, _c.noop, _c.no_controller, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V057
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 107c3b91
