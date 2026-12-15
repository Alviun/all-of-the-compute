--[[
   V-732 (default ON, kill switch v732_fix=false; MP: MPGate first, stock). A fish trap registers itself twice per
   water body it fishes from: in the trapping service (ace_trapping_service.lua:119-141, the trap entity indexed by
   water id) and as a water-change listener in the water signal service (water_signal_service.lua:213-221, a closure
   over the component). FishTrapComponent (fish_trap_component.lua) releases them only through the CURRENT water
   entity while it is still valid:
     set_water_entity :370-399  A -> B unregisters the trapping entry of A but never A's listener; A -> nil passes the
                                new nil id to unregister_water_change_listener; a dead A (is_valid false) skips both
     destroy :91-104            a dead or replaced water entity skips both
   so every water change, water death or trap removal can leave a callback (and the trap entity) in the services for
   the rest of the session.

   Fix: each component keeps the exact numeric water id it last registered (a plain Lua field, never saved). Before the
   stock body runs a registration change (is_startup, or a new water id), the previously registered id, if it is not
   the new one, is released from both services; the trapping entry only when stock would not release it itself (the
   old entity is no longer the valid current one). The stock body then registers exactly as before, and the field
   follows it. After the stock destroy, a registered id stock did not release (its entity invalid or replaced) is
   released. Releases only clear entries (no key is added during the water signal's iteration) and both unregister
   calls are idempotent no-ops for an absent entry. Geometry, R409, timers, capture, loot and other traps on the same
   water are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V732 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v732'))
local _installed = false
local _c = { changes = 0, released_listener = 0, released_trapping = 0, released_dead = 0, destroy_released = 0, mp_stock = 0,
             err = 0, delivered = 0 }
V732.counters = _c
V732._in_cell = false

local FIELD = '_aoc_v732_water'

local function receipt()
   if V732._in_cell or _c.delivered ~= 0 then return end
   _c.delivered = 1
   log:always('V732 DELIVERED #1 a fish trap released the water registrations of its previous water (stock keeps them)')
end

local function release(entity_id, water_id, trapping)
   if trapping then
      local w = radiant.entities.get_entity(water_id)
      if w and w:is_valid() then
         stonehearth.trapping:unregister_fish_trap(entity_id, water_id)
      else
         -- A dead water: the entry goes without ACE's conflict inform (ace_trapping_service.lua:143-153), which would
         -- recheck the remaining traps against the destroyed water and throw at fish_trap_component.lua:442,
         -- aborting the inform batch of other waters. The removal itself is _remove_water_entity's (:155-167).
         local ts = stonehearth.trapping
         local d = ts._fish_traps and ts._fish_traps[water_id]
         if d then
            d.traps[entity_id] = nil
            if next(d.traps) == nil then ts._fish_traps[water_id] = nil end
            _c.released_dead = _c.released_dead + 1
         end
      end
      _c.released_trapping = _c.released_trapping + 1
   end
   stonehearth_ace.water_signal:unregister_water_change_listener(entity_id, water_id)
   _c.released_listener = _c.released_listener + 1
end

local function _install()
   local FT = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
   assert(type(FT) == 'table', 'FishTrapComponent missing')
   assert(rawget(FT, '_aoc_v732') == nil, 'already patched')
   assert(stonehearth.trapping and type(stonehearth.trapping.unregister_fish_trap) == 'function', 'trapping service missing')
   assert(stonehearth_ace and stonehearth_ace.water_signal
      and type(stonehearth_ace.water_signal.unregister_water_change_listener) == 'function', 'water signal service missing')
   -- the dead-water release removes the entry the way _remove_water_entity does; both ACE bodies are pinned
   for name, span in pairs({ unregister_fish_trap = { 143, 153 }, _remove_water_entity = { 155, 167 } }) do
      local fn = stonehearth.trapping[name]
      assert(type(fn) == 'function', 'trapping ' .. name .. ' missing')
      local dt = debug.getinfo(fn, 'S')
      assert(dt.short_src:find('ace_trapping_service', 1, true) and dt.linedefined == span[1] and dt.lastlinedefined == span[2],
         'trapping ' .. name .. ' is not the ACE body: ' .. tostring(dt.short_src) .. ':' .. tostring(dt.linedefined) .. '-' .. tostring(dt.lastlinedefined))
   end
   local o_set = rawget(FT, 'set_water_entity')
   assert(type(o_set) == 'function', 'set_water_entity missing')
   local d = debug.getinfo(o_set, 'S')
   assert(d.short_src:find('fish_trap_component', 1, true) and ((d.linedefined == 370 and d.lastlinedefined == 399) or (d.linedefined == 373 and d.lastlinedefined == 402)),
      'set_water_entity is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local dkey = type(rawget(FT, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local o_destroy = rawget(FT, dkey)
   assert(type(o_destroy) == 'function', 'destroy missing')
   local dd = debug.getinfo(o_destroy, 'S')
   assert(dd.short_src:find('fish_trap_component', 1, true) and ((dd.linedefined == 91 and dd.lastlinedefined == 104) or (dd.linedefined == 94 and dd.lastlinedefined == 107)),
      'destroy is not the ACE body: ' .. tostring(dd.short_src) .. ':' .. tostring(dd.linedefined) .. '-' .. tostring(dd.lastlinedefined))
   FT._aoc_v732 = true

   FT.set_water_entity = function(self, water, origin, is_startup)
      if MPGate.latched() then _c.mp_stock = _c.mp_stock + 1; return o_set(self, water, origin, is_startup) end
      if radiant.is_server then
         local ok, err = pcall(function()
            local water_id = water and water:get_id()
            local cur = self._sv.water_entity
            local prev_valid_id = cur and cur:is_valid() and cur:get_id()
            if is_startup or water_id ~= prev_valid_id then
               _c.changes = _c.changes + 1
               local owned = rawget(self, FIELD)
               -- the registration the stock body makes next (none for nil water), recorded even if the release throws
               rawset(self, FIELD, water_id or nil)
               if owned and owned ~= water_id then
                  -- stock releases the trapping entry of the old water itself only while it is the valid current one
                  release(self._entity:get_id(), owned, owned ~= prev_valid_id)
                  receipt()
               end
            end
         end)
         if not ok then
            _c.err = _c.err + 1
            log:always('V732 ERROR pre-release failed (%s); stock body runs unchanged', tostring(err))
         end
      end
      return o_set(self, water, origin, is_startup)
   end

   FT[dkey] = function(self, ...)
      if MPGate.latched() then _c.mp_stock = _c.mp_stock + 1; return o_destroy(self, ...) end
      local owned, stock_id, entity_id
      if radiant.is_server then
         pcall(function()
            owned = rawget(self, FIELD)
            local cur = self._sv and self._sv.water_entity
            stock_id = cur and cur:is_valid() and cur:get_id()
            entity_id = self._entity and self._entity:get_id()
         end)
      end
      local r = o_destroy(self, ...)
      if owned and entity_id and owned ~= stock_id then
         local ok, err = pcall(release, entity_id, owned, true)
         if ok then
            _c.destroy_released = _c.destroy_released + 1
            receipt()
         else
            _c.err = _c.err + 1
            log:always('V732 ERROR destroy release failed (%s)', tostring(err))
         end
      end
      rawset(self, FIELD, nil)
      return r
   end
end

function V732.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v732_fix', true) == false then
      log:always('PATCH v732_fix SKIPPED (kill switch mods.aoc.v732_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v732_fix SKIPPED (ACE not present; stock has no fish traps)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v732_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v732_fix INSTALLED (fish traps release the water registrations of a replaced, cleared or dead water; kill switch mods.aoc.v732_fix=false)')
   pcall(function() require('lib.perf_counters').register('v732', _c) end)
end

return V732
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 076f7b5a
