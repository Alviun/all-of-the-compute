--[[
   V-408 (P6 green, G1016 next gate; default OFF, mods.aoc.v408_fix=true; kill switch false; SP only via lib.mp_gate):
   every height pulse of a pumped water rebuilds unchanged geometry for its water_volume signals. ACE check_changed
   (ace_water_component.lua:111-118) clears the volume-info cache on height-only changes too, so get_volume_info
   (:120-134) translates the top layer and the region and subtracts them again, and every volume signal then
   intersects its world region with both results and takes two areas (water_signal.lua:260-270), although only the
   fractional top height moved.

   Fix, with no saved state and no native handle of its own:
     * geometry epoch per WaterComponent. A full get_volume_info build (the original's body, verbatim) opens an
       epoch. A later rebuild keeps the epoch only when nothing can have changed the geometry since that build; it
       then hands the SAME base/top Region3 objects (still held by the original's _calculated_volume_info) to a new
       info table with the live top_height.
     * per WaterSignal x water: the two scalar intersection areas, kept for the epoch they were computed on and for
       the signal's current world-region object. The volume is base_area + top_area * live top_height, the
       original's expression and evaluation order. Entries retire when the signal's region is replaced and when
       set_water_volume no longer sees the water.
   The next rebuild is the original's full build after: entry to or return from one of the ACE geometry writers
   (set_region, _raise_layer, add_to_region, _add_to_top_layer, _remove_from_region_impl, _move_to_new_origin,
   _recalculate_top_layer: that water; _merge_regions: every water); _region_changed seen by check_changed or at the
   rebuild; any writer still running (a writer that threw leaves this raised: stock for the session); a replaced
   boxed region or top layer; a moved location; a region or top layer that no longer equals (point for point,
   native csg equals against value copies taken at the epoch's build) the epoch's although no known writer ran --
   an unknown writer, same area or not (G-1131 R1): the fix stops caching for the session and logs once.

   Admission (fail-closed, stock kept): ACE 0.9.6.22; the ten WaterComponent slots and the two WaterSignal slots at
   their pinned spans and compiled-body hashes (set_region may be V-168's pinned chunk-index wrapper); the V-408
   census neither requested nor installed (it wraps check_changed). Slots V-617 pins (WaterSignalService _on_tick,
   _get_chunks, _update_signal_region; WaterSignal _get_water) are not touched, so V-617 composes in either order.
   Published through lib.txn_install.

   Receipt: one bounded `V408 DELIVERED #1` the first time a real (non-cell) volume read reuses both areas.
   Reuses while V408._cell_active is set book cell_hits.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'
local Region3 = _radiant.csg.Region3

local V408 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v408'))
-- The replica's debug row keeps the original's category.
local slog = require('lib.quiet_log').wrap(radiant.log.create_logger('water_signal'))
local _installed = false
local _c = { calls = 0, hits = 0, cell_hits = 0, misses = 0, uncached = 0, vi_full = 0, vi_reused = 0,
             retired = 0, tripwire = 0, record_err = 0, delegated_mp = 0, delivered = 0, receipt_err = 0 }
V408.counters = _c
V408._cell_active = false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local WATER = 'stonehearth.components.water.water_component'
local SIGNAL = 'stonehearth_ace.components.signals.water_signal'
local AWC = 'stonehearth_ace/monkey_patches/ace_water_component.lua'
local AWS = 'stonehearth_ace/components/signals/water_signal.lua'
local WC_PINS = {
   get_volume_info = { AWC, 120, 134, 'ddea3ca8:666' },
   check_changed = { AWC, 111, 118, 'aa2e582a:483' },
   set_region = { AWC, 137, 145, '774bca94:449' },
   _raise_layer = { AWC, 181, 228, 'e1197143:1974' },
   _merge_regions = { AWC, 347, 432, 'dbd7c548:3124' },
   add_to_region = { AWC, 436, 462, '79d96a8a:858' },
   _add_to_top_layer = { AWC, 465, 485, 'fea29687:894' },
   _remove_from_region_impl = { AWC, 489, 538, 'efdc8d34:2191' },
   _move_to_new_origin = { AWC, 540, 586, 'd5062a0a:2000' },
   _recalculate_top_layer = { AWC, 602, 613, '0f92929d:488' },
}
local W_PINS = {
   _get_intersection_volume = { AWS, 260, 270, '51465d7b:671' },
   set_water_volume = { AWS, 243, 258, '0d548d17:700' },
}
-- V-168 (default on, installed earlier) wraps set_region for its chunk index; that exact wrapper is accepted.
local ALT = { set_region = { 'aoc/patches/v168_gate.lua', 220, 238, '8db24ccd:1271' } }   -- span and line info moved with V-1306
local WRITERS = { 'set_region', '_raise_layer', 'add_to_region', '_add_to_top_layer', '_remove_from_region_impl',
                  '_move_to_new_origin', '_recalculate_top_layer' }
V408.WC_PINS, V408.W_PINS, V408.ALT, V408.WRITERS = WC_PINS, W_PINS, ALT, WRITERS

-- Same digest as V-617: the compiled body after the dump header and source name.
function V408.body_hash(fn)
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

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V408.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

local function _pin(fn, name, pins)
   assert(type(fn) == 'function', name .. ' missing')
   local ok, why = _matches(fn, pins[name])
   if ok then return end
   local alt = ALT[name]
   if alt and _matches(fn, alt) then return end
   error(name .. ' drifted: ' .. tostring(why), 0)
end

---------------------------------------------------------------------------------------------------------------------
-- epoch state (transient; weak tables never keep a component, signal, region or info table alive)
local WEAK_K = { __mode = 'k' }
local WEAK_V = { __mode = 'v' }
local _ep = 0          -- last epoch handed out
local _gen = 0         -- moved by every _merge_regions entry/return: it writes another component's geometry
local _depth = 0       -- geometry writers currently running, any water
local _poison = false  -- an unknown geometry writer was seen
local _geo = setmetatable({}, WEAK_K)                 -- WaterComponent -> epoch record (numbers and flags)
local _owner = setmetatable({}, { __mode = 'kv' })    -- boxed region / top layer -> component whose record names it
local _vi_ep = setmetatable({}, WEAK_K)               -- volume-info table -> epoch of the regions it carries
local _pairs = setmetatable({}, WEAK_K)               -- WaterSignal -> { s = weak {world region}, w = weak {water -> entry} }

function V408.state()
   return { ep = _ep, gen = _gen, depth = _depth, poison = _poison }
end

local function _mark(wc)
   local r = _geo[wc]
   if r then r.dirty = true end
end

local function _areas(sv)
   return sv.region:get():get_area(), sv._top_layer:get():get_area()
end

local function _poisoned(wc)
   log:always('V408 POISON water %s: region/top-layer area changed with no known writer; volume caching off for the session',
      tostring(wc._entity))
end

-- Every condition is a plain field read except the area tripwire.
local function _clean(self, rec, old_vi)
   if _poison or _depth ~= 0 or rec.dirty or rec.gen ~= _gen or self._region_changed then return false end
   if old_vi == nil or _vi_ep[old_vi] ~= rec.ep then return false end
   local sv = self._sv
   local region, top = sv.region, sv._top_layer
   if region == nil or top == nil or not rawequal(_owner[region], self) or not rawequal(_owner[top], self) then return false end
   local loc = self._location
   if loc == nil or loc.x ~= rec.x or loc.y ~= rec.y or loc.z ~= rec.z then return false end
   local ok, ar, at = pcall(_areas, sv)
   if not ok then return false end
   -- G-1131: the area tripwire alone missed an unflagged same-area reshape (RESIDUAL R1); the region and the top
   -- layer must still equal the copies taken at the epoch's build, point for point (native csg equals)
   local same = ar == rec.ar and at == rec.at
   if same then
      local okE, eq = pcall(function()
         return sv.region:get():equals(rec.rcopy) and sv._top_layer:get():equals(rec.tcopy)
      end)
      if not okE then return false end
      same = eq == true
   end
   if not same then
      _poison = true
      _c.tripwire = _c.tripwire + 1
      pcall(_poisoned, self)
      return false
   end
   return true
end

local function _record(self, vi)
   if _poison then
      _geo[self] = nil
      return
   end
   local sv = self._sv
   local loc = self._location
   local ar, at = _areas(sv)
   _ep = _ep + 1
   local rec = _geo[self]
   if rec == nil then
      rec = {}
      _geo[self] = rec
   end
   rec.ep, rec.gen, rec.dirty = _ep, _gen, _depth ~= 0
   rec.x, rec.y, rec.z = loc.x, loc.y, loc.z
   rec.ar, rec.at = ar, at
   -- value copies (no handle of their own) for the exact content check in _clean
   rec.rcopy = Region3(sv.region:get())
   rec.tcopy = Region3(sv._top_layer:get())
   _owner[sv.region] = self
   _owner[sv._top_layer] = self
   _vi_ep[vi] = _ep
end

-- ace_water_component.lua:120-134 with the epoch reuse in front of the original's full build.
local function _make_volume_info(old)
   return function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self)
      end
      if not self._calculated_up_to_date then
         local rec = _geo[self]
         local old_vi = self._calculated_volume_info
         if rec ~= nil and _clean(self, rec, old_vi) then
            local vi = {
               base_region = old_vi.base_region,
               top_region = old_vi.top_region,
               top_height = self._sv.height % 1
            }
            self._calculated_volume_info = vi
            self._calculated_up_to_date = true
            _vi_ep[vi] = rec.ep
            _c.vi_reused = _c.vi_reused + 1
         else
            local location = self._location
            local top_region = self._sv._top_layer:get():translated(location)
            local top_height = self._sv.height % 1
            local base_region = self._sv.region:get():translated(location) - top_region
            self._calculated_volume_info = {
               base_region = base_region,
               top_region = top_region,
               top_height = top_height
            }
            self._calculated_up_to_date = true
            _c.vi_full = _c.vi_full + 1
            if not pcall(_record, self, self._calculated_volume_info) then
               _geo[self] = nil
               _c.record_err = _c.record_err + 1
            end
         end
      end
      return self._calculated_volume_info
   end
end

local function _make_check(old)
   return function(self, override_check)
      if MPGate.latched() then return old(self, override_check) end
      -- read before the original's _reset_changed_on_tick clears it
      if self._region_changed then _mark(self) end
      return old(self, override_check)
   end
end

local function _leave(wc, ...)
   _depth = _depth - 1
   _mark(wc)
   return ...
end

local function _make_writer(old)
   return function(self, ...)
      if MPGate.latched() then return old(self, ...) end
      _depth = _depth + 1
      _mark(self)
      return _leave(self, old(self, ...))
   end
end

local function _leave_merge(...)
   _depth = _depth - 1
   _gen = _gen + 1
   return ...
end

local function _make_merge(old)
   return function(self, ...)
      if MPGate.latched() then return old(self, ...) end
      _depth = _depth + 1
      _gen = _gen + 1
      return _leave_merge(old(self, ...))
   end
end

local function _receipt(self, wc, ep)
   log:always('V408 DELIVERED #1 signal %s reused both intersection areas of water %s at geometry epoch %d (the original intersects again)',
      tostring(self._sv and self._sv.id), tostring(wc._entity), ep)
end

local function _hit(self, wc, ep)
   if V408._cell_active then
      _c.cell_hits = _c.cell_hits + 1
      return
   end
   _c.hits = _c.hits + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(_receipt, self, wc, ep) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

local function _store(self, S, wc, ep, ab, at)
   local p = _pairs[self]
   if p == nil or not rawequal(p.s[1], S) then
      if p ~= nil then _c.retired = _c.retired + 1 end
      p = { s = setmetatable({ S }, WEAK_V), w = setmetatable({}, WEAK_K) }
      _pairs[self] = p
   end
   local e = p.w[wc]
   if e == nil then
      e = {}
      p.w[wc] = e
   end
   e.ep, e.ab, e.at = ep, ab, at
end

-- water_signal.lua:260-270; the two areas come from the pair entry when its epoch and region still hold.
local function _make_area(old)
   return function(self, water_comp)
      if MPGate.latched() then return old(self, water_comp) end
      _c.calls = _c.calls + 1
      local volume_info = water_comp:get_volume_info()
      local S = self._sv._world_signal_region
      local ep = _vi_ep[volume_info]
      local p = ep ~= nil and S ~= nil and _pairs[self]
      local e = p and rawequal(p.s[1], S) and p.w[water_comp]
      local base_area, top_area
      if e and e.ep == ep then
         base_area, top_area = e.ab, e.at
         _hit(self, water_comp, ep)
      else
         local base_intersection = self._sv._world_signal_region:intersect_region(volume_info.base_region)
         local top_intersection = self._sv._world_signal_region:intersect_region(volume_info.top_region)
         base_area = base_intersection:get_area()
         top_area = top_intersection:get_area()
         _c.misses = _c.misses + 1
         if ep ~= nil and S ~= nil then
            _store(self, S, water_comp, ep, base_area, top_area)
         else
            _c.uncached = _c.uncached + 1
         end
      end
      local volume = base_area + top_area * volume_info.top_height
      slog:debug('water entity %s volume: %s', water_comp._entity, volume)
      return volume
   end
end

-- water_signal.lua:243-258 runs untouched; afterwards pair entries for waters it no longer sums retire.
local function _make_setvol(old)
   return function(self, water_components)
      if MPGate.latched() then return old(self, water_components) end
      local changed = old(self, water_components)
      local p = _pairs[self]
      if p ~= nil then
         for wc in pairs(p.w) do
            local live = false
            for _, w in pairs(water_components) do
               if rawequal(w, wc) then
                  live = true
                  break
               end
            end
            if not live then
               p.w[wc] = nil
               _c.retired = _c.retired + 1
            end
         end
      end
      return changed
   end
end

V408._make = { volume_info = _make_volume_info, check = _make_check, writer = _make_writer, merge = _make_merge,
               area = _make_area, setvol = _make_setvol }

-- deps = { water_class, signal_class, version, fault_arm }
function V408.arm(deps)
   return TXN.run('v408_fix', function(t)
      local WC, W = deps.water_class, deps.signal_class
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v408_pairarea'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(WC) == 'table', 'WaterComponent class missing')
         assert(type(W) == 'table', 'WaterSignal class missing')
         assert(rawget(WC, '_sperf_v408') == nil, 'V-408 census wrappers present on WaterComponent')
         assert(rawget(WC, '_aoc_v408') == nil and rawget(W, '_aoc_v408') == nil, 'already patched')
         for name in pairs(WC_PINS) do _pin(rawget(WC, name), name, WC_PINS) end
         for name in pairs(W_PINS) do _pin(rawget(W, name), name, W_PINS) end
      end)
      t:mut(WC, 'get_volume_info', _make_volume_info(rawget(WC, 'get_volume_info')))
      t:mut(WC, 'check_changed', _make_check(rawget(WC, 'check_changed')))
      for _, name in ipairs(WRITERS) do
         t:mut(WC, name, _make_writer(rawget(WC, name)))
      end
      t:mut(WC, '_merge_regions', _make_merge(rawget(WC, '_merge_regions')))
      t:fault('after_water')
      t:mut(W, '_get_intersection_volume', _make_area(rawget(W, '_get_intersection_volume')))
      t:mut(W, 'set_water_volume', _make_setvol(rawget(W, 'set_water_volume')))
      t:sentinel(WC, '_aoc_v408', true)
      t:sentinel(W, '_aoc_v408', true)
      t:commit()
   end, deps.fault_arm)
end

function V408.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v408_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v408_fix', 'unset')
   if gate == false then
      log:always('PATCH v408_fix SKIPPED (kill switch mods.aoc.v408_fix=false)')
      return
   end
   if gate ~= true then
      log:always('PATCH v408_fix SKIPPED (default off; mods.aoc.v408_fix=true enables)')
      return
   end
   if radiant.util.get_config('v408_census', false) == true then
      log:always('PATCH v408_fix SKIPPED (v408_census requested: the census wraps check_changed)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V408.arm({
         water_class = radiant.mods.require(WATER),
         signal_class = radiant.mods.require(SIGNAL),
         version = info and tostring(info.version),
      })
      assert(okA, errA)
   end)
   log:always('PATCH v408_fix %s', ok and 'INSTALLED (height-only pulses reuse water geometry and signal intersection areas per epoch; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v408fix', _c) end)
   end
end

return V408
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c1b66ccc
