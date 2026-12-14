--[[
   V-692 (CPU #41, green; G-1034 narrow singleton phase; default ON since its fix/control cells (C-720): gate
   mods.aoc.v692_fix, kill switch mods.aoc.v692_fix=false; server VM, SP only via lib.mp_gate).

   ACE EffectManager:get_resolved_action (monkey_patches/ace_effect_manager.lua:3-15; reached by start_effect
   effect_manager.lua:122-126 and has_effect :170-175, never by start_exact_effect) asks the posture component for
   get_postures (ace_posture_component.lua:3-9), which allocates a new array and copies the live _requested_postures on
   every resolution; _get_posture_mapped_action (:17-36) then walks that copy from #copy down to 1.

   Fix (singleton only): a consumer-specific resolver on the LIVE EffectManager class (read off a throwaway manager's
   metatable, the V-640/V-642 route). It is admitted only when the component is a table that resolves get_postures to
   ACE's getter (certified by span and compiled-body hash once per function object), the manager resolves
   _get_posture_mapped_action to the pinned ACE mapper of the live class, the component's raw
   _requested_postures is a plain table with #list == 1 and a string at [1], the manager's _postures is nil/false or a
   plain table and its row for that label is nil/false or a plain table. For that form the copy is exactly {label}:
   ACE's mapper skips its empty-list insert and reads map[label][action] once. The admitted path reads the label
   without the copy, takes the same truthy map[label][action] (a nil/false entry keeps the action) and then runs ACE's
   unchanged mood mapping, in ACE's order. Every other form -- no list, an empty list, more than one entry (the copy's
   length can differ from the list's when it has holes), a non-string label, a list/map/row with a metatable, a
   foreign getter/mapper or a non-table component -- and every call once MPGate.latched_for('v692_fix') runs the captured ACE
   resolver; nothing before that call writes or calls anything. The public get_postures is untouched and nothing is
   cached across calls.

   Admission (fail-closed, SKIPPED with the reason): ACE present; the live class's get_resolved_action, its
   _get_posture_mapped_action and PostureComponent.get_postures at their pinned spans and compiled-body hashes. A live
   class still running the stock resolver (effect_manager.lua:91-103: ACE's mixin did not reach it) is refused by name:
   nothing copies there, and the premise of this fix does not hold.

   Measure (no gain claim): resolutions, admitted singletons and every delegated class, separately for natural and cell
   traffic, so a run can bind the admitted rate.

   Receipt: one bounded `V692 DELIVERED #1` the first time a natural (non-cell) resolution was served without the
   copy. Resolutions while V692._cell_active is set book cell_* counters.
]]

local MPGate = require 'lib.mp_gate'

local V692 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v692'))
local _installed = false
local _c = { calls = 0, fast = 0, no_posture = 0, foreign = 0, empty = 0, multi = 0, label = 0, form = 0, delegated_mp = 0,
             cell_calls = 0, cell_fast = 0, delivered = 0, receipt_err = 0, throwaway_err = 0 }
V692.counters = _c
V692._cell_active = false
V692.orig = nil

local ACE_EM = 'stonehearth_ace/monkey_patches/ace_effect_manager.lua'
local PINS = {
   ace_get_resolved = { ACE_EM, 3, 15, 'd87ff2e5:541' },
   ace_posture_mapped = { ACE_EM, 17, 36, '8b93c63e:613' },
   ace_get_postures = { 'stonehearth_ace/monkey_patches/ace_posture_component.lua', 3, 9, '584eb175:317' },
   stock_get_resolved = { 'radiant/modules/effects/effect_manager.lua', 91, 103, '644ff0d9:503' },
}
V692.PINS = PINS

function V692.body_hash(fn)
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

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local src, d = _src(fn)
   return src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, name)
   local p = PINS[name]
   if type(fn) ~= 'function' then return false end
   local src, d = _src(fn)
   if not _ends_with_path(src, p[1]) or d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return V692.body_hash(fn) == p[4]
end
V692._matches = _matches

local function _pin(fn, name)
   assert(_matches(fn, name), name .. ' drifted or foreign: ' .. _where(fn) .. ' ' .. tostring(V692.body_hash(fn)))
end

-- A component's get_postures is certified once per function object: the getter pinned at install, or any function at
-- ACE's pinned span with its compiled-body hash (a second compile of the same upvalue-free body behaves the same; the
-- install-time class may be a radiant.mods.require copy rather than the class live components use).
local _cert = setmetatable({}, { __mode = 'k' })
local function _certified_getter(g, getter)
   if type(g) ~= 'function' then return false end
   local ok = _cert[g]
   if ok == nil then
      ok = rawequal(g, getter) or _matches(g, 'ace_get_postures')
      _cert[g] = ok
   end
   return ok
end
V692._certified_getter = _certified_getter

local function _receipt(self, action, label)
   log:always('V692 DELIVERED #1 %s resolved %s through its single posture %s without the get_postures copy',
      tostring(self._entity), tostring(action), tostring(label))
end

function V692._make(old, mapper, getter)
   return function(self, action, ...)
      if MPGate.latched_for('v692_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, action, ...)
      end
      local cell = V692._cell_active
      if cell then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      local pc = self._posture_component
      if pc then
         if type(pc) ~= 'table' or not _certified_getter(pc.get_postures, getter) or not rawequal(self._get_posture_mapped_action, mapper) then
            _c.foreign = _c.foreign + 1
            return old(self, action, ...)
         end
         local list = rawget(pc, '_requested_postures')
         if type(list) ~= 'table' or getmetatable(list) ~= nil then
            _c.form = _c.form + 1
            return old(self, action, ...)
         end
         local n = #list
         if n ~= 1 then
            if n == 0 then _c.empty = _c.empty + 1 else _c.multi = _c.multi + 1 end
            return old(self, action, ...)
         end
         local label = list[1]
         if type(label) ~= 'string' then
            _c.label = _c.label + 1
            return old(self, action, ...)
         end
         local map = self._postures
         if map and (type(map) ~= 'table' or getmetatable(map) ~= nil) then
            _c.form = _c.form + 1
            return old(self, action, ...)
         end
         local row = map and map[label]
         if row and (type(row) ~= 'table' or getmetatable(row) ~= nil) then
            _c.form = _c.form + 1
            return old(self, action, ...)
         end
         -- ACE's mapper over the copy {label}: no empty-list insert, one row read, the truthy entry or the action
         local resolved = row and row[action]
         if resolved then
            action = resolved
         end
         if cell then
            _c.cell_fast = _c.cell_fast + 1
         else
            _c.fast = _c.fast + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               if not pcall(_receipt, self, action, label) then _c.receipt_err = _c.receipt_err + 1 end
            end
         end
      else
         _c.no_posture = _c.no_posture + 1
      end

      if self._happiness_component then
         local mood = self._happiness_component:get_animation_mood()
         action = self:_get_mapped_action(action, self._moods, mood)
      end

      return action
   end
end

-- The live EffectManager class: radiant.effects keeps it in a local and requiring the file compiles a second copy,
-- so it is read off a throwaway manager's metatable. The throwaway is released with a bounded retry on the SAME
-- entity until it is confirmed invalid; one that stays valid is kept owned in V692.held and the fix is NOT armed
-- (G-1077): a discovery that leaked an entity never turns into an installed patch.
V692.RELEASE_TRIES = 3
V692.held = nil

local function _release(e)
   local why = nil
   for _ = 1, V692.RELEASE_TRIES do
      local okd, errd = pcall(radiant.entities.destroy_entity, e)
      if not okd then why = errd end
      local okv, valid = pcall(function() return e:is_valid() end)
      if okv and valid == false then return true end
      if not okv then why = why or valid end
   end
   return false, why
end

local function _live_class()
   local e = radiant.entities.create_entity('stonehearth:object:transient')
   local ok, C = pcall(function()
      local mgr = radiant.effects.get_effect_mgr(e)
      local cls = getmetatable(mgr)
      assert(type(cls) == 'table' and rawequal(cls.__index, cls) and type(rawget(cls, 'get_resolved_action')) == 'function',
         'EffectManager class not reachable through the instance')
      return cls
   end)
   local released, why = _release(e)
   if not released then
      V692.held = e
      _c.throwaway_err = _c.throwaway_err + 1
      log:always('V692 throwaway transient entity %s not confirmed released after %d tries (%s); kept owned, not armed',
         tostring(e), V692.RELEASE_TRIES, tostring(why))
      error('discovery transient not confirmed released; not armed', 0)
   end
   if not ok then error(C, 0) end
   return C
end

-- deps = { manager_class, posture_class }
function V692.arm(deps)
   local C, PC = deps.manager_class, deps.posture_class
   assert(type(C) == 'table', 'EffectManager class missing')
   assert(rawget(C, '_aoc_v692') == nil, 'already patched')
   local res = rawget(C, 'get_resolved_action')
   if _matches(res, 'stock_get_resolved') then
      error('the live EffectManager runs the stock get_resolved_action (ACE resolver not on the live class; nothing copies)', 0)
   end
   _pin(res, 'ace_get_resolved')
   local mapper = rawget(C, '_get_posture_mapped_action')
   _pin(mapper, 'ace_posture_mapped')
   assert(type(PC) == 'table', 'PostureComponent missing')
   local getter = rawget(PC, 'get_postures')
   _pin(getter, 'ace_get_postures')
   -- every check above precedes the first class write
   local fixed = V692._make(res, mapper, getter)
   V692.orig = res
   rawset(C, '_aoc_v692', 'fix')
   C.get_resolved_action = fixed
   V692.fixed = fixed
   return fixed
end

function V692.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v692_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v692_fix', true) == false then
      log:always('PATCH v692_fix SKIPPED (kill switch mods.aoc.v692_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE not present (vanilla mode)')
      V692.arm({
         manager_class = _live_class(),
         posture_class = radiant.mods.require('stonehearth.components.posture.posture_component'),
      })
   end)
   log:always('PATCH v692_fix %s', ok and 'INSTALLED (a single-posture resolution reads the live label without the get_postures copy; every other form and MP run ACE)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v692', _c) end)
   end
end

return V692
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file be703db6
