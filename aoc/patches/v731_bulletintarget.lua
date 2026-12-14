--[[
   V-731 (default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch mods.aoc.v731_fix=false;
   blue implementation contract G-1147, 2026-10-12; SP-only via lib.mp_gate): stock
   Bulletin:_listen_for_target_entity_destruction (services/server/bulletin_board/bulletin.lua:112-117) overwrites
   self._entity_death_listener with a new radiant:entity:pre_destroy listener on data.zoom_to_entity without destroying
   the previous one, and a nil target leaves the previous one registered. The native EventManager keeps a registered
   listener's instance and callback strongly until the handle is destroyed or the sender unpublishes; dropping the Lua
   handle does not unregister it (research/REA_NATIVE_OWNERSHIP_2026-10-12.json). ACE re-targets one dialog bulletin
   A -> B -> C through set_data (ace_dialog_tree_encounter.lua:39-40) and listens twice on every tracking bulletin
   (ace_game_master_lib.lua:139-148 through set_data, then mission.lua:176 / ace_wait_for_event_encounter.lua:53 call
   the seam again). An orphaned listener still runs _on_target_destroy when its old target dies: it removes the
   bulletin that by then tracks another target.

   Fix (wraps on the live class; set_data, restore and their V-612 wrapper reach the seam through self and are not
   touched): each bulletin owns one target generation. The seam first retires the current generation -- the generation
   number moves before any release, so a callback of the old one is inert even if its release re-enters -- and releases
   the handle in the owner slot, also when the new target is nil or the same entity. It then binds one listener whose
   callback runs _on_target_destroy only for its own live generation and captured target. _destroy_death_listener
   (destroy, _on_target_destroy, the duration timer) retires the same way, except when it is reached from a callback
   whose generation was superseded while it ran: that cleanup belongs to the old target and never releases the new
   one. A release that throws keeps the exact handle reachable as module-owned debt (one error row and a counter); every
   later retirement tries it again. A bind that throws leaves the slot empty (explicitly unbound) and re-raises.
   Foreign listeners, the sender, modify/mark_data_changed and the bulletin board are untouched.

   MPGate.latched() is the first branch of both wrapped bodies: multiplayer runs the stock bodies. A callback bound
   before the latch first drops a superseded generation (inert in single- and multiplayer alike) and then, once
   latched, runs stock's _on_target_destroy directly for its live generation. One bounded `V731 DELIVERED #1` receipt the
   first time a re-bind releases a live listener that stock would have left registered; cell provenance goes to
   cell_released.
]]

local MPGate = require 'lib.mp_gate'

local V731 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v731'))
local _installed = false
local _c = { binds = 0, nil_targets = 0, retired_rebind = 0, retired_release = 0, same_target = 0, released = 0,
             release_failures = 0, debt_retried = 0, debt_cleared = 0, bind_failures = 0, callbacks = 0, closed = 0,
             stale_callbacks = 0, fenced_cleanups = 0, delegated_mp = 0, delivered = 0, cell_released = 0 }
V731.counters = _c
V731._cell_active = false

local SRC = 'services/server/bulletin_board/bulletin.lua'
local EVENT = 'radiant:entity:pre_destroy'

-- Failed releases: kept strongly (never dropped to the GC, which would not unregister them) and retried.
local _debt = {}
V731.debt = _debt

-- Per bulletin: { gen = n, target = entity, firing = gen or nil } (weak keys; transient, never saved).
local _st = setmetatable({}, { __mode = 'k' })
V731._state = _st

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
   log:error('V731 listener release failed (%s): %s -- kept as owned debt, retried at the next retirement', tostring(why), tostring(err))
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

-- Retires this bulletin's generation, then releases the handle in the owner slot. Returns whether a handle was there
-- and whether its release succeeded (a failed one is debt, not a release).
function V731._retire(self, why)
   local s = _state(self)
   s.gen = s.gen + 1
   s.target = nil
   _retry_debt()
   local h = rawget(self, '_entity_death_listener')
   if h == nil then
      return false, false
   end
   self._entity_death_listener = nil
   return true, _release(h, why)
end

local function _fenced(self, s, gen, target)
   return function(...)
      _c.callbacks = _c.callbacks + 1
      if s.gen ~= gen or not rawequal(s.target, target) then
         _c.stale_callbacks = _c.stale_callbacks + 1
         return
      end
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return self:_on_target_destroy(...)
      end
      local outer = s.firing
      s.firing = gen
      local ok, err = pcall(self._on_target_destroy, self, ...)
      s.firing = outer
      _c.closed = _c.closed + 1
      if not ok then error(err, 0) end
   end
end

function V731._wrap(B)
   assert(type(B) == 'table', 'Bulletin missing')
   assert(rawget(B, '_aoc_v731') == nil, 'already patched')
   local old_listen = _pin(B._listen_for_target_entity_destruction, '_listen_for_target_entity_destruction', 112, 117)
   _pin(B._on_target_destroy, '_on_target_destroy', 120, 126)
   local old_release = _pin(B._destroy_death_listener, '_destroy_death_listener', 128, 133)
   B._aoc_v731 = true

   B._listen_for_target_entity_destruction = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_listen(self, ...)
      end
      local data = self._sv and self._sv.data
      local target = data and data.zoom_to_entity or nil
      local prev = _st[self] and _st[self].target
      local had, released = V731._retire(self, 'rebind')
      if had then
         _c.retired_rebind = _c.retired_rebind + 1
         if prev ~= nil and rawequal(prev, target) then _c.same_target = _c.same_target + 1 end
      end
      if released then
         if V731._cell_active then
            _c.cell_released = _c.cell_released + 1
         elseif _c.delivered == 0 then
            _c.delivered = 1
            log:always('V731 DELIVERED #1 bulletin %s released its previous target listener before %s (stock leaves it registered)',
               tostring(self._sv and self._sv.id), target == nil and 'a nil target' or (rawequal(prev, target) and 'listening on the same target again' or 'a new target'))
         end
      end
      if target == nil then
         _c.nil_targets = _c.nil_targets + 1
         return
      end
      local s = _state(self)
      local gen = s.gen
      local ok, h = pcall(radiant.events.listen, target, EVENT, _fenced(self, s, gen, target))
      if not ok or h == nil then
         _c.bind_failures = _c.bind_failures + 1
         s.gen = s.gen + 1
         error(ok and 'V731 listen returned no handle' or h, 0)
      end
      s.target = target
      self._entity_death_listener = h
      _c.binds = _c.binds + 1
   end

   B._destroy_death_listener = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_release(self, ...)
      end
      local s = _st[self]
      if s and s.firing ~= nil and s.firing ~= s.gen then
         -- reached from an old generation's callback after a re-bind inside it: the slot holds the new target's handle
         _c.fenced_cleanups = _c.fenced_cleanups + 1
         return
      end
      if V731._retire(self, 'release') then _c.retired_release = _c.retired_release + 1 end
   end
end

local function _install()
   V731._wrap(radiant.mods.require('stonehearth.services.server.bulletin_board.bulletin'))
end

function V731.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v731_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v731_fix', true) == false then
      log:always('PATCH v731_fix SKIPPED (kill switch mods.aoc.v731_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v731_fix %s', ok and 'INSTALLED (each bulletin owns one target generation: a re-bind or nil target releases the previous listener; old callbacks are inert; MP runs stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v731', _c) end)
   end
end

return V731
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 54118c26
