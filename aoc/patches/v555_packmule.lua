--[[
   V-555 (P13; blue contract 2026-09-11 with a root pre-GO for releasing only the Pack Mule owned modifier before a
   supported parent removal; default on since its fix/control cells (C720), kill switch mods.aoc.v555_fix=false; SP-only via
   lib.mp_gate): the Pack Mule trait script (data/traits/pack_mule/pack_mule_trait.lua) adds its own speed modifier
   while the citizen carries something (:56-63) and has a release (:65-70) that nothing calls on removal; its destroy
   (:30-40) only drops the two storage listeners. TraitsComponent:remove_trait/clear_all_traits (traits_component.lua
   :19-33) unlink and destroy the trait (ACE ace_trait.lua:19-22 -> trait.lua:74-86 -> script destroy), so the modifier
   stays in AttributesComponent._modifiers.speed (:360-375) for the rest of the session: base 100 with an independent
   x2 modifier stays 250 instead of 200.

   Fix: wrappers on the live TraitsComponent:remove_trait/clear_all_traits release the exact Pack Mule modifier BEFORE
   the original unlinks the trait or reaches the destroy dispatcher:
     - adopted only for an exact Trait with uri stonehearth:traits:pack_mule whose script controller is the exact
       PackMuleTrait class and whose handle is an AttributeModifier on 'speed' of the owner's own attributes
       component; any other trait, controller or handle runs the original untouched
     - retiring + busy are published first; a present handle is destroyed once through its own destroy; a handle that
       left the list during an earlier failed attempt of this module gets the actual _recalculate('speed'); the
       script's handle is cleared only after complete success
     - an error propagates with the trait still owned by its parent (the original never ran); busy is cleared and
       retiring kept; a reentrant removal of the same controller no-ops until the outer one completes
     - then the original runs once
   _update_speed/_add_speed_modifier/_remove_speed_modifier no-op on a retiring controller, so a callback captured
   before the release cannot re-add the modifier or drop a retained handle. clear_all_traits reached from
   TraitsComponent:destroy (the ACE unclasslib dispatcher has set __destroyed: the entity is going away) stays the
   original. MPGate.latched() first -> the captured originals. Nothing is saved; a load rebuilds the modifiers.

   Receipt: one bounded `V555 DELIVERED #1` the first time a real (non-cell) removal released a Pack Mule modifier and
   the original removal returned. Releases under V555._cell_active book cell_released.
]]

local MPGate = require 'lib.mp_gate'

local V555 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v555'))
local _installed = false
local _c = { removals = 0, clears = 0, adopted = 0, released = 0, recalc_retry = 0, empty = 0, faults = 0,
             reentrant_noop = 0, unknown_stock = 0, blocked_update = 0, blocked_add = 0, blocked_remove = 0,
             destroy_stock = 0, delegated_mp = 0, cell_released = 0, delivered = 0 }
V555.counters = _c
V555._cell_active = false
V555.orig = {}

local PACK_URI = 'stonehearth:traits:pack_mule'
local PM = 'data/traits/pack_mule/pack_mule_trait.lua'
local TC = 'components/traits/traits_component.lua'
local TR = 'components/traits/trait.lua'
local ACE_TR = 'monkey_patches/ace_trait.lua'
local AC = 'components/attributes/attributes_component.lua'
local AM = 'components/attributes/attribute_modifier.lua'
local PINS = {
   pm_activate = { PM, 15, 24, '349aec7a:706' },
   pm_post_activate = { PM, 26, 28, '4a7dc394:104' },
   pm_destroy = { PM, 30, 40, '82a6b98d:251' },
   pm_update_speed = { PM, 42, 48, 'b3523cd9:220' },
   pm_is_carrying = { PM, 50, 54, 'dbd1b567:331' },
   pm_add = { PM, 56, 63, '1249869b:389' },
   pm_remove = { PM, 65, 70, 'ceea3186:164' },
   tc_remove_trait = { TC, 19, 26, 'e2db294c:307' },
   tc_clear_all_traits = { TC, 28, 33, 'dbde902d:355' },
   tc_destroy = { TC, 49, 51, 'd020686d:107' },
   ace_trait_destroy = { ACE_TR, 19, 22, 'c97c3ec3:327' },
   trait_destroy = { TR, 74, 86, 'bf0280f7:434' },
   modifier_destroy = { AM, 49, 51, '4ad56238:182' },
   create_modifier = { AC, 360, 375, '4376de3b:644' },
   remove_modifier = { AC, 377, 387, '94250859:527' },
   recalculate = { AC, 421, 517, '021dcde2:2369' },
}
V555.PINS = PINS

-- live classes, bound at install
local _Trait, _PM, _AM = nil, nil, nil
-- per script controller (weak keys: the controller owns its lifetime)
local _retiring = setmetatable({}, { __mode = 'k' })
local _busy = setmetatable({}, { __mode = 'k' })
local _owed = setmetatable({}, { __mode = 'k' })   -- controller -> its handle that left the list in a failed attempt

function V555.is_retiring(s) return _retiring[s] == true end

function V555.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V555.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- unclasslib keeps a user destroy as raw __user_destroy behind its dispatcher; radiant.class keeps it raw as destroy
local function _destroy_slot(C)
   return type(rawget(C, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
end

local function _present(attrs, m)
   local list = attrs._modifiers and attrs._modifiers.speed
   if type(list) ~= 'table' then return false end
   for _, v in ipairs(list) do
      if rawequal(v, m) then return true end
   end
   return false
end

-- 'other' (not a Pack Mule trait) | 'unknown' (Pack Mule uri, unsupported shape: original only) | 'busy' (this
-- controller is being released) | 'empty' | 'present' | 'owed'
local function _classify(tc, trait)
   if type(trait) ~= 'table' then return 'other' end
   local sv = trait._sv
   if type(sv) ~= 'table' or sv.uri ~= PACK_URI then return 'other' end
   if not rawequal(trait.__class, _Trait) or rawget(trait, '__destroyed') then return 'unknown' end
   local s = sv._script_controller
   if type(s) ~= 'table' or not rawequal(s.__class, _PM) or rawget(s, '__destroyed') then return 'unknown' end
   if _busy[s] then return 'busy', s end
   local m = s._speed_modifier
   if m == nil then return 'empty', s end
   local entity = tc._entity
   local attrs = entity and entity:get_component('stonehearth:attributes')
   if type(m) ~= 'table' or attrs == nil or not rawequal(m.__class, _AM) or m._attribute ~= 'speed'
         or not rawequal(m._attributes_component, attrs) then
      return 'unknown'
   end
   if _present(attrs, m) then return 'present', s, attrs, m end
   if rawequal(_owed[s], m) then return 'owed', s, attrs, m end
   return 'unknown'
end

local function _release(s, attrs, m, mode)
   if mode == 'present' then
      local ok, err = pcall(m.destroy, m)
      if not ok then
         -- unlinked before the fault: the recalculation is still owed, the handle stays as its reference
         if not _present(attrs, m) then _owed[s] = m end
         error(err, 0)
      end
   elseif mode == 'owed' then
      attrs:_recalculate('speed')
   end
   s._speed_modifier = nil
   _owed[s] = nil
end

-- proceed (the original may run), release record to book after the original returned
local function _preclean(tc, trait, path)
   local okC, mode, s, attrs, m = pcall(_classify, tc, trait)
   if not okC or mode == 'unknown' then
      _c.unknown_stock = _c.unknown_stock + 1
      return true
   end
   if mode == 'other' then return true end
   if mode == 'busy' then
      _c.reentrant_noop = _c.reentrant_noop + 1
      return false
   end
   _c.adopted = _c.adopted + 1
   _busy[s] = true
   _retiring[s] = true
   local before
   if attrs then pcall(function() before = attrs:get_attribute('speed') end) end
   local ok, err = pcall(_release, s, attrs, m, mode)
   _busy[s] = nil
   if not ok then
      _c.faults = _c.faults + 1
      error(err, 0)
   end
   if mode == 'empty' then
      _c.empty = _c.empty + 1
      return true
   end
   if V555._cell_active then
      _c.cell_released = _c.cell_released + 1
      return true
   end
   if mode == 'owed' then _c.recalc_retry = _c.recalc_retry + 1 else _c.released = _c.released + 1 end
   return true, { attrs = attrs, before = before, mode = mode, path = path }
end

local function _book(rel)
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   local after, n = nil, -1
   pcall(function()
      after = rel.attrs:get_attribute('speed')
      n = #(rel.attrs._modifiers.speed or {})
   end)
   log:always('V555 DELIVERED #1 %s %s released the Pack Mule speed modifier (%s) before the trait left: speed %s -> %s, %d other speed modifier(s) kept',
      tostring(rel.attrs._entity), rel.path, rel.mode, tostring(rel.before), tostring(after), n)
end

local function _wrap_pack(P)
   local old_update = rawget(P, '_update_speed')
   local old_add = rawget(P, '_add_speed_modifier')
   local old_remove = rawget(P, '_remove_speed_modifier')
   V555.orig._update_speed, V555.orig._add_speed_modifier, V555.orig._remove_speed_modifier = old_update, old_add, old_remove
   P._update_speed = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_update(self, ...)
      end
      if _retiring[self] then
         _c.blocked_update = _c.blocked_update + 1
         return
      end
      return old_update(self, ...)
   end
   P._add_speed_modifier = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_add(self, ...)
      end
      if _retiring[self] then
         _c.blocked_add = _c.blocked_add + 1
         return
      end
      return old_add(self, ...)
   end
   P._remove_speed_modifier = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_remove(self, ...)
      end
      if _retiring[self] then
         _c.blocked_remove = _c.blocked_remove + 1
         return
      end
      return old_remove(self, ...)
   end
end

local function _wrap_traits(C)
   local old_remove = rawget(C, 'remove_trait')
   local old_clear = rawget(C, 'clear_all_traits')
   V555.orig.remove_trait, V555.orig.clear_all_traits = old_remove, old_clear
   C.remove_trait = function(self, uri)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_remove(self, uri)
      end
      _c.removals = _c.removals + 1
      local proceed, rel = _preclean(self, self._sv.traits[uri], 'remove_trait')
      if not proceed then return end
      old_remove(self, uri)
      if rel then _book(rel) end
   end
   C.clear_all_traits = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_clear(self)
      end
      if rawget(self, '__destroyed') then
         -- reached from TraitsComponent:destroy: the entity is going away, the original only
         _c.destroy_stock = _c.destroy_stock + 1
         return old_clear(self)
      end
      _c.clears = _c.clears + 1
      local traits = {}
      for _, trait in pairs(self._sv.traits) do traits[#traits + 1] = trait end
      local rels = {}
      for _, trait in ipairs(traits) do
         local proceed, rel = _preclean(self, trait, 'clear_all_traits')
         if not proceed then return end
         rels[#rels + 1] = rel
      end
      old_clear(self)
      for _, rel in ipairs(rels) do _book(rel) end
   end
end

local function _install()
   local P = radiant.mods.require('stonehearth.data.traits.pack_mule.pack_mule_trait')
   local T = radiant.mods.require('stonehearth.components.traits.trait')
   local C = radiant.mods.require('stonehearth.components.traits.traits_component')
   local A = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   local M = radiant.mods.require('stonehearth.components.attributes.attribute_modifier')
   assert(type(P) == 'table' and type(T) == 'table' and type(C) == 'table' and type(A) == 'table' and type(M) == 'table',
      'trait or attribute classes missing')
   assert(rawget(P, '_aoc_v555') == nil and rawget(C, '_aoc_v555') == nil, 'already patched')
   assert(rawequal(rawget(P, '__class'), P) and rawequal(rawget(T, '__class'), T) and rawequal(rawget(M, '__class'), M),
      'class identity missing')
   _pin(rawget(P, 'activate'), 'pm_activate')
   _pin(rawget(P, 'post_activate'), 'pm_post_activate')
   _pin(rawget(P, _destroy_slot(P)), 'pm_destroy')
   _pin(rawget(P, '_update_speed'), 'pm_update_speed')
   _pin(rawget(P, '_is_carrying'), 'pm_is_carrying')
   _pin(rawget(P, '_add_speed_modifier'), 'pm_add')
   _pin(rawget(P, '_remove_speed_modifier'), 'pm_remove')
   _pin(rawget(C, 'remove_trait'), 'tc_remove_trait')
   _pin(rawget(C, 'clear_all_traits'), 'tc_clear_all_traits')
   _pin(rawget(C, _destroy_slot(C)), 'tc_destroy')
   _pin(rawget(T, _destroy_slot(T)), 'ace_trait_destroy')
   _pin(rawget(T, '_ace_old_destroy'), 'trait_destroy')
   _pin(rawget(M, _destroy_slot(M)), 'modifier_destroy')
   _pin(rawget(A, '_create_modifier'), 'create_modifier')
   _pin(rawget(A, '_remove_modifier'), 'remove_modifier')
   -- V565Fix's replica owns _recalculate when installed (it pins the same stock body); either one is called live
   if rawget(A, '_aoc_v565') ~= true then _pin(rawget(A, '_recalculate'), 'recalculate') end
   _Trait, _PM, _AM = T, P, M
   P._aoc_v555 = true
   C._aoc_v555 = true
   _wrap_pack(P)
   _wrap_traits(C)
end

function V555.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v555_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v555_fix', true) == false then
      log:always('PATCH v555_fix SKIPPED (kill switch mods.aoc.v555_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v555_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v555_fix %s', ok and 'INSTALLED (Pack Mule releases its own speed modifier before remove_trait/clear_all_traits unlinks the trait; other traits, handles and component destroy stay stock; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v555', _c) end)
   end
end

return V555
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 987e5152
