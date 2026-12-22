--[[
   V-1636 A worker outside the world gets no restock errand instead of an error (gate v1636_fix, default on; kill switch
   mods.aoc.v1636_fix=false; server; ACE only; MPGate first).

   ACE's ExecuteRestockErrand checks that its worker is in the world only in start_thinking; the listener it leaves on
   the director's errand_available (execute_restock_errand_action.lua:66-71) asks take_errand_to_consider again later,
   also after the worker has left the world. The ask takes get_world_location(entity) (restock_director.lua:153,
   0.9.6.23b), and the first valid, reachable errand is rated from that place (:994,
   entity_location:distance_to_squared): nil raises inside the event (field group d4c85f8b, Codex G-1555). V-1481's
   replica of the ask does the same.

   Fix: an outermost wrapper on the live take_errand_to_consider (ACE's body or V-1481's replica): a worker without a
   world location gets no errand for that ask (nil, as when no errand fits) after ACE's own stamp of the ask (23b :151);
   no errand is leased, failed or dropped, and the listener stays, so the next errand_available asks again. A worker in
   the world goes to the chain unchanged. Installed only while ACE's pinned rating function is live.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1636'))

local CLASS = 'stonehearth_ace.services.server.inventory.restock_director'
local SRC = 'stonehearth_ace/services/server/inventory/restock_director.lua'
-- _rate_errand_for_entity_location, where the nil place raises: 0.9.6.23b (with the ask stamp) and 0.9.6.22b-0.9.6.23
V.PINS = {
   { SRC, 992, 999, 'a29636a9:627', stamp = true },
   { SRC, 972, 979, 'bb07a251:627', stamp = false },
}

local _installed = false
local _c = { calls = 0, no_location = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._stamp = false
V.on = false

function V._wrap(orig)
   return function(self, entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, entity, ...)
      end
      _c.calls = _c.calls + 1
      if entity == nil or radiant.entities.get_world_location(entity) ~= nil then
         return orig(self, entity, ...)
      end
      _c.no_location = _c.no_location + 1
      if V._stamp then self._last_consider_time = stonehearth.calendar:get_elapsed_time() end
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1636 DELIVERED #1 a worker outside the world got no restock errand (ACE raised at restock_director.lua:994)') end)
      end
      return nil
   end
end

function V._install(C)
   assert(type(C) == 'table', 'RestockDirector missing')
   assert(rawget(C, '_aoc_v1636') == nil, 'already patched')
   local rate, pin = C._rate_errand_for_entity_location, nil
   for _, p in ipairs(V.PINS) do
      if TIG._matches(rate, p) then pin = p break end
   end
   assert(pin, '_rate_errand_for_entity_location is not ACE\'s pinned body')
   local take = C.take_errand_to_consider
   assert(type(take) == 'function', 'take_errand_to_consider missing')
   V._stamp = pin.stamp
   rawset(C, '_aoc_v1636', true)
   C.take_errand_to_consider = V._wrap(take)
end

function V.state()
   local out = { on = V.on and 1 or 0, stamp = V._stamp and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1636_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1636_fix', true) == false then
      log:always('PATCH v1636_fix SKIPPED (kill switch mods.aoc.v1636_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1636_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v1636_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1636', _c) end)
   log:always('PATCH v1636_fix INSTALLED (a worker outside the world gets no restock errand instead of an error; MP runs ACE\'s)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 27f4f567
