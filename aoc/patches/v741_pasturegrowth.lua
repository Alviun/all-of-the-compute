--[[
   V-741 (default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch mods.aoc.v741_fix=false;
   blue implementation contract G-1147, 2026-10-12; SP-only via lib.mp_gate): the pasture tag's ShepherdedAnimalComponent
   (stonehearth components/shepherd_pasture/shepherded_animal_component.lua) listens for stonehearth:on_evolved on a
   young animal in _on_attached_to_animal (:102-142, bind at :135), but free_animal (:31-90) and destroy (:23-29, the
   unclasslib slot __user_destroy) never release that listener. The native EventManager keeps the tag instance and
   callback registered on the surviving animal until the handle is destroyed or the animal unpublishes
   (research/REA_NATIVE_OWNERSHIP_2026-10-12.json). ACE's _on_growth_event is a no-op
   (ace_shepherded_animal_component.lua:19-21), so the registration only stays, it does nothing.

   Fix (wraps on the live class): one idempotent retirement -- the attachment generation moves first, then the handle in
   the owner slot is released -- runs before the original free_animal and destroy bodies (free_animal unequips the tag
   before clearing _sv.animal, which can re-enter destroy/free) and before each re-attach. After the original
   _on_attached_to_animal the listener it bound for a young animal is exchanged for one bound to the same animal and
   event whose callback reaches _on_growth_event only for its own live generation; adult animals and a nil animal get
   none. A release that throws keeps the exact handle reachable as module-owned debt (one error row and a counter),
   retried at every later retirement; the callback of a retired generation is inert. Growth, XP, equipment, the
   animal's publisher, foreign listeners and ACE's no-op are untouched.

   MPGate.latched() is the first branch of every wrapped body (multiplayer runs the stock bodies). The exchanged
   callback has no MPGate branch: it only drops a retired generation and otherwise calls the same _on_growth_event
   stock's listener calls. One bounded `V741 DELIVERED #1` receipt the first time free/destroy releases a growth listener stock would have left
   registered on the animal; cell provenance goes to cell_released.
]]

local MPGate = require 'lib.mp_gate'

local V741 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v741'))
local _installed = false
local _c = { attaches = 0, binds = 0, exchanged = 0, retired_attach = 0, retired_free = 0, retired_destroy = 0,
             released = 0, release_failures = 0, debt_retried = 0, debt_cleared = 0, bind_failures = 0, callbacks = 0,
             stale_callbacks = 0, delegated_mp = 0, delivered = 0, cell_released = 0 }
V741.counters = _c
V741._cell_active = false

local SRC = 'components/shepherd_pasture/shepherded_animal_component.lua'
local EVENT = 'stonehearth:on_evolved'

local _debt = {}
V741.debt = _debt
local _st = setmetatable({}, { __mode = 'k' })   -- tag component -> { gen = n }
V741._state = _st

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#SRC) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _state(self)
   local s = _st[self]
   if s == nil then
      s = { gen = 0 }
      _st[self] = s
   end
   return s
end

local function _release(h, why)
   local ok, err = pcall(function() h:destroy() end)
   if ok then
      _c.released = _c.released + 1
      return true
   end
   _c.release_failures = _c.release_failures + 1
   _debt[#_debt + 1] = { handle = h, why = why, err = tostring(err) }
   log:error('V741 growth listener release failed (%s): %s -- kept as owned debt, retried at the next retirement', tostring(why), tostring(err))
   return false
end

local function _retry_debt()
   local n = #_debt
   if n == 0 then return end
   local keep = {}
   for i = 1, n do
      local d = _debt[i]
      _c.debt_retried = _c.debt_retried + 1
      if pcall(function() d.handle:destroy() end) then
         _c.debt_cleared = _c.debt_cleared + 1
      else
         keep[#keep + 1] = d
      end
   end
   for i = 1, n do _debt[i] = nil end
   for i = 1, #keep do _debt[i] = keep[i] end
end

-- Idempotent: moves the generation, retries debt, releases the handle in the slot. Returns whether a handle was there
-- and whether its release succeeded (a failed one is debt, not a release).
function V741._retire(self, why)
   local s = _state(self)
   s.gen = s.gen + 1
   _retry_debt()
   local h = self._resource_rate_changed_listener
   if h == nil then
      return false, false
   end
   self._resource_rate_changed_listener = nil
   return true, _release(h, why)
end

local function _receipt(self, path)
   if V741._cell_active then
      _c.cell_released = _c.cell_released + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      local e = self._entity
      log:always('V741 DELIVERED #1 pasture tag %s released its growth listener on %s (stock leaves it registered on the animal)',
         tostring(e and e.get_id and e:get_id()), path)
   end
end

function V741._wrap(C)
   assert(type(C) == 'table', 'ShepherdedAnimalComponent missing')
   assert(rawget(C, '_aoc_v741') == nil, 'already patched')
   local old_attach = _pin(C._on_attached_to_animal, '_on_attached_to_animal', 102, 142)
   local old_free = _pin(C.free_animal, 'free_animal', 31, 90)
   local old_destroy = _pin(C.__user_destroy, '__user_destroy', 23, 29)
   assert(type(C._on_growth_event) == 'function', '_on_growth_event missing')
   C._aoc_v741 = true

   C._on_attached_to_animal = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_attach(self, ...)
      end
      _c.attaches = _c.attaches + 1
      if V741._retire(self, 'attach') then _c.retired_attach = _c.retired_attach + 1 end
      local r = old_attach(self, ...)
      local stock = self._resource_rate_changed_listener
      local animal = self._sv and self._sv.animal
      if stock ~= nil and animal ~= nil then
         -- the original bound this young animal's listener with the method pair; exchange it for a fenced one
         self._resource_rate_changed_listener = nil
         _release(stock, 'exchange')
         _c.exchanged = _c.exchanged + 1
         local s = _state(self)
         local gen = s.gen
         local ok, h = pcall(radiant.events.listen, animal, EVENT, function(e)
            _c.callbacks = _c.callbacks + 1
            if s.gen ~= gen then
               _c.stale_callbacks = _c.stale_callbacks + 1
               return
            end
            return self:_on_growth_event(e)
         end)
         if not ok or h == nil then
            _c.bind_failures = _c.bind_failures + 1
            s.gen = s.gen + 1
            error(ok and 'V741 listen returned no handle' or h, 0)
         end
         self._resource_rate_changed_listener = h
         _c.binds = _c.binds + 1
      end
      return r
   end

   C.free_animal = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_free(self, ...)
      end
      local had, released = V741._retire(self, 'free')
      if had then _c.retired_free = _c.retired_free + 1 end
      if released then _receipt(self, 'free') end
      return old_free(self, ...)
   end

   C.__user_destroy = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_destroy(self, ...)
      end
      local had, released = V741._retire(self, 'destroy')
      if had then _c.retired_destroy = _c.retired_destroy + 1 end
      if released then _receipt(self, 'destroy') end
      return old_destroy(self, ...)
   end
end

local function _install()
   V741._wrap(radiant.mods.require('stonehearth.components.shepherd_pasture.shepherded_animal_component'))
end

function V741.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v741_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v741_fix', true) == false then
      log:always('PATCH v741_fix SKIPPED (kill switch mods.aoc.v741_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v741_fix %s', ok and 'INSTALLED (the pasture tag retires its growth listener before free/destroy/re-attach; old callbacks are inert; MP runs stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v741', _c) end)
   end
end

return V741
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b7dead5d
