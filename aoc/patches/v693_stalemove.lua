--[[
   V-693 (P11, CPU #34; G1017 source-green; default OFF: gate mods.aoc.v693_fix, kill switch mods.aoc.v693_fix=false;
   read-only census gate mods.aoc.v693_census, default OFF; server, SP-only via lib.mp_gate).

   AIComponent:start (stock ai_component.lua:515-519) routes every mob transform change to
   self:_on_position_changed(). The live body is AOC z20 (v340_wins.lua:280-291, default installed) or stock :703-715:
   with an origin captured it reads the mob's world location, and when both are present it runs distance_to against
   the origin and re-sets stale=true past 64; a missing location sets stale=true. set_entity_state_is_stale(true)
   (z20 :272-277 / stock :691-697) only writes the boolean; only false re-captures the origin. Once
   _entity_state_is_stale is exactly true neither branch can change the flag or the origin, so the distance test
   and the redundant set(true) are dead work until the outer loop's set(false) (stock :548).

   Fix (conservative form named by G1017): a wrapper on the live _on_position_changed. Admitted only when the flag is
   exactly true, an origin is captured and the instance resolves set_entity_state_is_stale to the pinned setter. The
   admitted path keeps the original's mob and get_world_location reads, errors included: z20 form reads its filled
   _sperf_mob_cache slot (an unfilled slot delegates, so z20 does its own lookup and fill); stock form asks the entity
   and a nil mob delegates so the original raises its own error. A present location skips only distance_to and the
   no-op set(true); a missing one calls set(true) as the original does. The location getter may run foreign Lua, so
   the flag, origin and setter identity are checked again after it (G-1036); when any changed, the original's
   remaining tail runs with the value already read and the live origin and setter (counted as reentry). Everything
   else, and every call once MPGate.latched(), runs the captured original exactly once.
   Known telemetry difference: an admitted call does not advance v340's z20_cache_hits/z20_lookups counters.

   Census (only when the fix is off): pass-through wrappers on both live methods split position callbacks into
   stale-true / live / no-origin buckets and the setter into false-resets, true-sets and true-while-true, with the
   wall of the original per bucket. The original always runs; an error propagates and that call's timing is skipped.

   Receipt: one bounded `V693 DELIVERED #1` the first time a natural (non-cell) admitted call skipped the test.
   Calls while V693._cell_active is set book cell_skipped.
]]

local MPGate = require 'lib.mp_gate'

local V693 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v693'))
local _installed = false
local _c = { calls = 0, skipped = 0, nil_loc = 0, delegated = 0, foreign_setter = 0, cold = 0, nil_mob = 0,
             reentry = 0, delegated_mp = 0, cell_skipped = 0, delivered = 0 }
-- ai_component.lua:18 and v340_wins.lua:253; both pinned owner bodies compare against it
local MAX_ROAM_DISTANCE = 64
local _k = { pos_stale = 0, pos_live = 0, pos_nocap = 0, pos_stale_us = 0, pos_live_us = 0, pos_nocap_us = 0,
             set_false = 0, set_true = 0, set_true_while_true = 0, set_true_in_pos = 0, set_false_us = 0, mp = 0,
             clock_pair_us = 0 }
V693.counters = _c
V693.census = _k
V693._cell_active = false
V693.mode = nil          -- 'z20' or 'stock': which pinned owner the wrapper composes over
V693.orig = {}

local AIC_PATH = 'stonehearth.components.ai.ai_component'
local STOCK = 'stonehearth/components/ai/ai_component.lua'
local Z20 = 'aoc/patches/v340_wins.lua'
local PINS = {
   stock_on_pos = { STOCK, 703, 715, 'cea8ccf9:515' },
   stock_set_stale = { STOCK, 691, 697, '9f7e3360:321' },
   z20_on_pos = { Z20, 280, 291, '12ee11cf:471' },
   z20_set_stale = { Z20, 272, 277, 'aa7e3b82:277' },
}
V693.PINS = PINS

function V693.body_hash(fn)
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

local function _where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower() .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- True when fn is exactly the pinned body: path suffix on a directory boundary, span and dump hash.
local function _matches(fn, name)
   local p = PINS[name]
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return V693.body_hash(fn) == p[4]
end
V693._matches = _matches

-- The live owner pair: both z20 bodies under z20's mark, or both stock bodies without it.
local function _form(C)
   local on_pos = rawget(C, '_on_position_changed')
   local setter = rawget(C, 'set_entity_state_is_stale')
   if rawget(C, '_sperf_z20') == true and _matches(on_pos, 'z20_on_pos') and _matches(setter, 'z20_set_stale') then
      return 'z20', on_pos, setter
   end
   if rawget(C, '_sperf_z20') == nil and _matches(on_pos, 'stock_on_pos') and _matches(setter, 'stock_set_stale') then
      return 'stock', on_pos, setter
   end
   error('unknown _on_position_changed/set_entity_state_is_stale owner: ' .. _where(on_pos) .. ' / ' .. _where(setter)
      .. ' z20=' .. tostring(rawget(C, '_sperf_z20')), 0)
end

local function _book_skip(self)
   if V693._cell_active then
      _c.cell_skipped = _c.cell_skipped + 1
      return
   end
   _c.skipped = _c.skipped + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V693 DELIVERED #1 %s stale-true position callback kept its flag and origin without the distance test (the original ran distance_to and could only re-set true)', tostring(self._entity))
   end
end

function V693._make_fix(old, setter, form)
   local z20 = form == 'z20'
   return function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      _c.calls = _c.calls + 1
      if not rawequal(self._entity_state_is_stale, true) or not self._last_captured_location then
         _c.delegated = _c.delegated + 1
         return old(self, ...)
      end
      if not rawequal(self.set_entity_state_is_stale, setter) then
         _c.foreign_setter = _c.foreign_setter + 1
         return old(self, ...)
      end
      -- The original's mob: z20's filled cache slot, or the entity's component in the stock form.
      local mob
      if z20 then
         mob = rawget(self, '_sperf_mob_cache')
         if mob == nil then
            -- an unfilled cache: z20 looks the mob up and fills the slot itself (and raises for a mob-less entity)
            _c.cold = _c.cold + 1
            return old(self, ...)
         end
      else
         mob = self._entity:get_component('mob')
         if mob == nil then
            -- the original raises its own error for a mob-less entity (one repeated component query on that path)
            _c.nil_mob = _c.nil_mob + 1
            return old(self, ...)
         end
      end
      local entity_world_location = mob:get_world_location()
      -- The getter can run foreign Lua (G-1036): the skip holds only while the flag, the origin and the setter are
      -- still exactly what admitted it. Otherwise stock's remaining tail runs with the value already read and the
      -- live origin and setter (the getter is not called a second time).
      if rawequal(self._entity_state_is_stale, true) and self._last_captured_location and rawequal(self.set_entity_state_is_stale, setter) then
         if entity_world_location then
            _book_skip(self)
            return
         end
         _c.nil_loc = _c.nil_loc + 1
         self:set_entity_state_is_stale(true)
         return
      end
      _c.reentry = _c.reentry + 1
      local origin = self._last_captured_location
      if entity_world_location and origin then
         if entity_world_location:distance_to(origin) > MAX_ROAM_DISTANCE then
            self:set_entity_state_is_stale(true)
         end
      else
         self:set_entity_state_is_stale(true)
      end
   end
end

local function _install_fix()
   local C = radiant.mods.require(AIC_PATH)
   assert(type(C) == 'table', 'AIComponent missing')
   assert(rawget(C, '_aoc_v693') == nil, 'already patched')
   local form, on_pos, setter = _form(C)
   V693.mode = form
   V693.orig = { on_pos = on_pos, set_stale = setter }
   C._aoc_v693 = 'fix'
   C._on_position_changed = V693._make_fix(on_pos, setter, form)
end

-- ---- census --------------------------------------------------------------------------------------------------------
-- Bucket walls come from the certified host clock (V-701); without it, or once it fails, they are -1 and timing_ok is 0.
-- The clock reads never throw, so the originals always run.
local Clock = require 'lib.host_clock'
local _pos_self = nil   -- the instance whose position callback is running (classifies nested setter calls)

local function _untimed()
   _k.timing_ok = 0
   _k.pos_stale_us, _k.pos_live_us, _k.pos_nocap_us, _k.set_false_us, _k.clock_pair_us = -1, -1, -1, -1, -1
end

local function _install_census()
   local timed = Clock.certify()
   _k.timing_ok = timed and 1 or 0
   _k.clock_res_us = Clock.resolution_us()
   local C = radiant.mods.require(AIC_PATH)
   assert(type(C) == 'table', 'AIComponent missing')
   assert(rawget(C, '_aoc_v693') == nil, 'already patched')
   local form, on_pos, setter = _form(C)
   V693.mode = form
   V693.orig = { on_pos = on_pos, set_stale = setter }
   if timed then
      local t0 = Clock.now_us()
      for _ = 1, 1000 do Clock.now_us() end
      local d = Clock.elapsed_us(t0)
      if d then _k.clock_pair_us = d / 500 else _untimed() end
   else
      _untimed()
   end
   C._aoc_v693 = 'census'
   C._on_position_changed = function(self, ...)
      if MPGate.latched() then
         _k.mp = _k.mp + 1
         return on_pos(self, ...)
      end
      local bucket
      if not self._last_captured_location then
         bucket = 'pos_nocap'
      elseif rawequal(self._entity_state_is_stale, true) then
         bucket = 'pos_stale'
      else
         bucket = 'pos_live'
      end
      _k[bucket] = _k[bucket] + 1
      local prev = _pos_self
      _pos_self = self
      if _k.timing_ok == 1 then
         local t = Clock.now_us()
         on_pos(self, ...)
         local d = Clock.elapsed_us(t)
         if d then _k[bucket .. '_us'] = _k[bucket .. '_us'] + d else _untimed() end
      else
         on_pos(self, ...)
      end
      _pos_self = prev
   end
   C.set_entity_state_is_stale = function(self, value, ...)
      if MPGate.latched() then
         _k.mp = _k.mp + 1
         return setter(self, value, ...)
      end
      if value then
         _k.set_true = _k.set_true + 1
         if rawequal(self._entity_state_is_stale, true) then _k.set_true_while_true = _k.set_true_while_true + 1 end
         if rawequal(_pos_self, self) then _k.set_true_in_pos = _k.set_true_in_pos + 1 end
         return setter(self, value, ...)
      end
      _k.set_false = _k.set_false + 1
      if _k.timing_ok ~= 1 then return setter(self, value, ...) end
      local t = Clock.now_us()
      setter(self, value, ...)
      local d = Clock.elapsed_us(t)
      if d then _k.set_false_us = _k.set_false_us + d else _untimed() end
   end
end

function V693.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v693_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local fix = radiant.util.get_config('v693_fix', nil)
   local census = radiant.util.get_config('v693_census', false) == true
   if fix ~= true then
      log:always('PATCH v693_fix SKIPPED (%s)', fix == false and 'kill switch mods.aoc.v693_fix=false' or 'default off')
      if census then
         local okc, errc = pcall(_install_census)
         log:always('PATCH v693_census %s', okc and ('INSTALLED (' .. V693.mode .. ' form; pass-through bucket census, the original always runs)') or ('SKIPPED err=' .. tostring(errc)))
         if okc then
            pcall(function() require('lib.perf_counters').register('v693_census', _k) end)
         end
      end
      return
   end
   if census then
      log:always('PATCH v693_census SKIPPED (the fix owns the seam in this boot)')
   end
   local ok, err = pcall(_install_fix)
   log:always('PATCH v693_fix %s', ok and ('INSTALLED (' .. V693.mode .. ' form; a stale-true position callback keeps its mob and location read and skips only the distance test; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v693', _c) end)
   end
end

return V693
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e152a39b
