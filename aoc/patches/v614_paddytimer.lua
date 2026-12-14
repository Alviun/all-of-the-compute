--[[
   V-614 (gate v614_fix, default ON since 2026-09-23 after the fix/control cells, G-961; kill switch
   mods.aoc.v614_fix=false). ACE's
   GrowingComponent (ace_growing_component.lua) pauses a paddy when its field dries: set_flooded(false) (:91-102) calls
   _recalculate_duration(true) (:130-145), which books the earned progress and destroys the growth timer -- but the
   destroyed handle stays in _sv._growth_timer (TimerController:destroy only clears the callback, timer_controller.lua
   :26-31). The reflood then runs _start (:188-194), which creates a timer only when the field is EMPTY, so the paddy
   never grows again; the environmental/custom modifier path (:83-89, :114-128) meanwhile recalculates from the dead
   handle and can create a timer while the crop is disabled. R155 (v590_wins.lua:37-52) only replaces
   _set_growth_timer (:163-175) and does not clear this branch.

   Form: five wrappers on the live class (stock GrowingComponent carrying ACE's mixin; _set_growth_timer is either the
   ACE body or the owned R155 body with the _sperf_v155 marker), installed all-or-nothing after every pin holds, for
   paddies only (_require_flooding == true); everything else delegates the captured original. A growth timer is
   handled only when it is a known TimerController (raw _sv table + the pinned method identities); unknown handles
   are left alone and counted.
     _recalculate_duration  a known INACTIVE handle is cleared first (no extra elapsed progress from a dead expiry);
                            after the original, a freshly destroyed handle is cleared and the earned progress
                            published; no rearm under the persisted create-uncertain marker
     _set_growth_timer      refuses ordinary creation while the paddy is disabled or create-uncertain; otherwise
                            persists _aoc_v614_create_uncertain=true under a dirty preflight, runs the captured
                            setter (ACE or R155), and clears the marker only after it returned
     _start                 clears a restored dead handle (saved progress kept) and retires a legacy live timer of a
                            disabled paddy without awarding dry progress; then the original
     set_flooded            publishes the flag change (ACE commented its own mark_changed out) and runs the original
     _grow                  raises V614_GROWTH_TIMER_CREATE_UNCERTAIN before any stage effect while the marker is set
   Receipt: one bounded V614 DELIVERED #1 the first time a crop that was paused (dead handle cleared) and refloaded
   (one timer created) reaches its next real stage change, outside the cell. MPGate is the first branch.
]]

local V614 = {}

-- The engine globals, bound once at load (the module is required after radiant exists).
local radiant = rawget(_G, 'radiant')

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v614fix'))
local _installed = false
local _c = { cleared_dead = 0, cleared_restored = 0, legacy_dry_retired = 0, refused_disabled = 0, refused_uncertain = 0,
   created = 0, uncertain_kept = 0, grow_stopped = 0, flag_published = 0, delegated_mp = 0, nonpaddy = 0,
   unknown_timer = 0, delivered = 0, cell_cleared = 0, cell_created = 0, errors = 0 }
V614.counters = _c
-- Provenance: the cell's disposable paddies go through the live class; counted as cell_*, never the receipt.
V614._in_cell = false

---@type table|nil  lib.mp_gate in the server VM
local _mpg = nil
---@type table|nil  the pinned radiant TimerController class
local _TC = nil

local function _pin(cls, name, file, lo, hi)
   local fn = rawget(cls, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _paddy(self)
   return self._require_flooding == true
end

-- The live TimerController class, certified from the first real handle. radiant.mods.require of a radiant path
-- compiles a SEPARATE copy whose functions never equal the live ones (batch251 2026-09-23: every real growth timer
-- read as unknown_timer), so the install-time copy only guards the file shape.
---@type table|nil
local _TC_live = nil

-- A handle this fix may retire: a raw _sv table and a class carrying the pinned timer_controller bodies.
local function _known_timer(h)
   if type(h) ~= 'table' or type(rawget(h, '_sv')) ~= 'table' then
      return false
   end
   local mt = getmetatable(h)
   local cls = type(mt) == 'table' and (rawget(mt, '__index') or mt) or nil
   if type(cls) ~= 'table' then
      return false
   end
   if _TC_live == nil then
      local ok = pcall(function()
         _pin(cls, 'destroy', 'timer_controller', 26, 31)
         _pin(cls, 'is_active', 'timer_controller', 37, 39)
         _pin(cls, 'get_expire_time', 'timer_controller', 41, 43)
         _pin(cls, 'get_duration', 'timer_controller', 45, 47)
      end)
      if not ok then
         return false
      end
      _TC_live = cls
   end
   return rawequal(cls, _TC_live)
end

-- A growth timer whose datastore was destroyed before the save restores as radiant's destroyed-controller stub
-- (radiant/controllers/destroyed_controller.lua: every method a no-op, restore() marks born_dead). With lifetime
-- tracking off radiant.is_destroyed_controller cannot see it (__type resolves to a no-op function, so is_instance
-- fails); the stub's own raw bookkeeping is exact (batch263 v263e 2026-09-23: the stock-saved paddy read as
-- unknown_timer=3 and never rearmed).
-- batch268 v268f (read-only probe of the stock-saved paddy): with tracking off the engine restores the destroyed timer
-- as the BARE native DataStore (userdata, '[DataStore]', no Lua controller, no _sv). A live growth timer is always a
-- Lua TimerController, so a DataStore in this field is dead by construction; it is only type-checked, never called.
local function _restored_stub(h)
   if type(h) == 'userdata' then
      local ok, is = pcall(function() return radiant.util.is_datastore(h) end)
      return ok and is == true
   end
   if type(h) ~= 'table' then return false end
   local lt = rawget(h, '__lifetime_tracking')
   return type(lt) == 'table' and rawget(lt, 'is_destroyed') == true and rawget(lt, 'born_dead') == true
end
V614._restored_stub = _restored_stub

local function _publish(self)
   local sv = rawget(self, '__saved_variables')
   if sv and sv.mark_changed then sv:mark_changed() end
end

-- Clears the component's own field when it holds a known handle that is no longer active. Returns true when cleared.
local function _clear_dead(self, counter)
   local h = self._sv._growth_timer
   if h == nil then return false end
   if _restored_stub(h) then
      -- dead by construction; the engine's own advice is to drop such a field (the saved progress stays)
      self._sv._growth_timer = nil
      _publish(self)
      if V614._in_cell then _c.cell_cleared = _c.cell_cleared + 1 else _c[counter] = _c[counter] + 1 end
      return true
   end
   if not _known_timer(h) then
      _c.unknown_timer = _c.unknown_timer + 1
      return false
   end
   if h:is_active() then return false end
   self._sv._growth_timer = nil
   _publish(self)
   if V614._in_cell then _c.cell_cleared = _c.cell_cleared + 1 else _c[counter] = _c[counter] + 1 end
   return true
end

local function _receipt(self)
   if V614._in_cell or _c.delivered ~= 0 then return end
   if rawget(self, '_aoc_v614_repaired') then
      _c.delivered = 1
      log:always('V614 DELIVERED #1 a paddy paused by a dry field and refloaded grew to its next stage on the one growth timer the reflood created (stock kept the destroyed handle and never rearmed)')
   end
end

-- Wraps the live class; exposed for the offline suite. old = { set_flooded, recalc, setter, start, grow }.
function V614._wrap(GC, old)
   assert(type(GC) == 'table', 'GrowingComponent missing')
   assert(rawget(GC, '_aoc_v614') == nil, 'already patched')
   assert(_TC ~= nil, 'timer controller not bound')
   GC._aoc_v614 = true
   GC._aoc_v614_old = old

   GC.set_flooded = function(self, flooded)
      if _mpg ~= nil and _mpg.latched() then _c.delegated_mp = _c.delegated_mp + 1; return old.set_flooded(self, flooded) end
      if not _paddy(self) then _c.nonpaddy = _c.nonpaddy + 1; return old.set_flooded(self, flooded) end
      -- the original changes _is_flooded/_enabled with its mark_changed commented out: publish the change
      _publish(self)
      _c.flag_published = _c.flag_published + 1
      return old.set_flooded(self, flooded)
   end

   GC._recalculate_duration = function(self, skip_creation)
      if _mpg ~= nil and _mpg.latched() then _c.delegated_mp = _c.delegated_mp + 1; return old.recalc(self, skip_creation) end
      if not _paddy(self) then _c.nonpaddy = _c.nonpaddy + 1; return old.recalc(self, skip_creation) end
      -- a stale dead handle (an earlier pause, a restored save) must not feed the elapsed-progress formula
      _clear_dead(self, 'cleared_dead')
      local skip = skip_creation
      if self._sv._aoc_v614_create_uncertain then skip = true end
      local r = old.recalc(self, skip)
      -- the pause path destroys the live handle and leaves it in the field: clear it, the earned progress is published
      _clear_dead(self, 'cleared_dead')
      return r
   end

   GC._set_growth_timer = function(self)
      if _mpg ~= nil and _mpg.latched() then _c.delegated_mp = _c.delegated_mp + 1; return old.setter(self) end
      if not _paddy(self) then _c.nonpaddy = _c.nonpaddy + 1; return old.setter(self) end
      if not self._sv._enabled then
         -- a disabled paddy never gets an ordinary new timer (the modifier/climate paths reach here while dry)
         _clear_dead(self, 'cleared_dead')
         _c.refused_disabled = _c.refused_disabled + 1
         return
      end
      if self._sv._aoc_v614_create_uncertain then
         _c.refused_uncertain = _c.refused_uncertain + 1
         return
      end
      -- the captured setter allocates a persistent native timer: persist the uncertainty first, clear it only after
      -- the setter returned; an exception keeps the marker and any handle it may have armed
      self._sv._aoc_v614_create_uncertain = true
      _publish(self)
      local was_repair = rawget(self, '_aoc_v614_paused') == true
      local ok, err = pcall(old.setter, self)
      if not ok then
         _c.uncertain_kept = _c.uncertain_kept + 1
         _c.errors = _c.errors + 1
         error(err, 0)
      end
      self._sv._aoc_v614_create_uncertain = nil
      _publish(self)
      if self._sv._growth_timer ~= nil then
         if V614._in_cell then _c.cell_created = _c.cell_created + 1 else _c.created = _c.created + 1 end
         if was_repair then
            rawset(self, '_aoc_v614_repaired', true)
            rawset(self, '_aoc_v614_paused', nil)
         end
      end
   end

   GC._start = function(self)
      if _mpg ~= nil and _mpg.latched() then _c.delegated_mp = _c.delegated_mp + 1; return old.start(self) end
      if not _paddy(self) then _c.nonpaddy = _c.nonpaddy + 1; return old.start(self) end
      local h = self._sv._growth_timer
      if h ~= nil and _restored_stub(h) then
         -- a stub restored from a stock save: cleared, saved progress kept, the reflood repairs it
         if _clear_dead(self, 'cleared_restored') then rawset(self, '_aoc_v614_paused', true) end
      elseif h ~= nil and _known_timer(h) then
         if not h:is_active() then
            -- a restored dead handle: clear the field, keep the saved earned progress
            if _clear_dead(self, 'cleared_restored') then rawset(self, '_aoc_v614_paused', true) end
         elseif not self._sv._enabled then
            -- a legacy live timer on a disabled paddy: retire it without awarding dry progress
            h:destroy()
            self._sv._growth_timer = nil
            _publish(self)
            _c.legacy_dry_retired = _c.legacy_dry_retired + 1
         end
      elseif h ~= nil then
         _c.unknown_timer = _c.unknown_timer + 1
      end
      return old.start(self)
   end

   GC._grow = function(self)
      if _mpg ~= nil and _mpg.latched() then _c.delegated_mp = _c.delegated_mp + 1; return old.grow(self) end
      if not _paddy(self) then _c.nonpaddy = _c.nonpaddy + 1; return old.grow(self) end
      if self._sv._aoc_v614_create_uncertain then
         -- an after-arm orphan callback must not grow, reward or rearm: a visible safe stop
         _c.grow_stopped = _c.grow_stopped + 1
         error('V614_GROWTH_TIMER_CREATE_UNCERTAIN: growth timer creation for ' .. tostring(self._entity) .. ' did not confirm; the crop stays stopped until reviewed', 0)
      end
      local r = old.grow(self)
      _receipt(self)   -- after the real stage change
      return r
   end
end

-- Marks the pause so the reflood's creation can be recognised as the repair (called from the recalc post-clear).
do
   local base_clear = _clear_dead
   _clear_dead = function(self, counter)
      local cleared = base_clear(self, counter)
      if cleared and not self._sv._enabled then rawset(self, '_aoc_v614_paused', true) end
      return cleared
   end
end

local function _install()
   local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
   assert(type(GC) == 'table', 'GrowingComponent missing')
   assert(rawget(GC, '_aoc_v614') == nil, 'already patched')
   _TC = radiant.mods.require('radiant.controllers.timer_controller')
   assert(type(_TC) == 'table', 'TimerController missing')
   _pin(_TC, 'destroy', 'timer_controller', 26, 31)
   _pin(_TC, 'is_active', 'timer_controller', 37, 39)
   _pin(_TC, 'get_expire_time', 'timer_controller', 41, 43)
   _pin(_TC, 'get_duration', 'timer_controller', 45, 47)
   local old = {}
   old.set_flooded = _pin(GC, 'set_flooded', 'ace_growing_component', 91, 102)
   old.recalc = _pin(GC, '_recalculate_duration', 'ace_growing_component', 130, 145)
   old.start = _pin(GC, '_start', 'ace_growing_component', 188, 194)
   old.grow = _pin(GC, '_grow', 'ace_growing_component', 177, 185)
   _pin(GC, '_calculate_growth_period', 'ace_growing_component', 147, 161)
   local base = _pin(GC, '_get_base_growth_period', 'growing_component', 96, 102)
   assert(not debug.getinfo(base, 'S').short_src:find('ace_growing_component', 1, true), '_get_base_growth_period is not the stock body')
   if rawget(GC, '_sperf_v155') == true then
      old.setter = _pin(GC, '_set_growth_timer', 'v590_wins', 37, 52)
      old.setter_kind = 'r155'
   else
      old.setter = _pin(GC, '_set_growth_timer', 'ace_growing_component', 163, 174)
      old.setter_kind = 'ace'
   end
   V614._wrap(GC, old)
   return old.setter_kind
end

function V614.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v614_fix', true) == false then
      log:always('PATCH v614_fix SKIPPED (kill switch v614_fix=false)')
      return
   end
   _mpg = require 'lib.mp_gate'
   local ok, kind = pcall(_install)
   if not ok then
      log:always('PATCH v614_fix SKIPPED err=%s', tostring(kind))
      return
   end
   log:always('PATCH v614_fix INSTALLED (paddy pause clears its destroyed growth timer and the reflood rearms once; no creation while disabled or create-uncertain; setter=%s)', tostring(kind))
   pcall(function()
      require('lib.perf_counters').register('v614', _c)
   end)
end

return V614
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c7a0d68d
