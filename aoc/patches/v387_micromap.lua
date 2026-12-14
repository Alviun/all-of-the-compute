--[[
   V-387 (gate v387_fix, default OFF; cell gate v387_cell): worldgen's
   generate_micro_map sorts the full sample array TWICE -- once for the
   plains percentile (micro_map_generator.lua:169-180 via
   get_percentile_altitude :158-166) and once for the mountains P99
   (:139-155) -- although the intermediate step subtracts the SAME
   constant from every sample, so order is preserved and shifted P99
   equals first-sort P99 minus the shift exactly (constant float
   subtraction is order-preserving and produces the identical float).

   Contracted fix: version-locked replica of generate_micro_map
   (:35-54) with ONE local sort snapshot feeding both percentile
   lookups; the accentuation math itself is reproduced unchanged.
   Residual difference vs stock: the plains path's log:info('altitude
   skew') line is emitted from our logger instead of the generator's
   (info level, non-benchmark output).

   The cell runs OLD and NEW paths on identical synthetic maps and
   requires bit-identical results plus exactly one sort saved.

   Late mixins: Extra Map Options mixes its own _match_plains_percentile
   (canyons/superflat percentile) into the class on radiant:required_loaded.
   When ACE's handler runs first, this install sees the stock bodies and the
   mixin lands afterwards, so the replica would skip the mod's percentile.
   Each call therefore checks the three class slots whose math the replica
   reproduces; when one changed after install, the captured original runs
   (one bounded row per session).

   Addendum 2026-12-11 (Extra Map Options, on at 289 of 353 installs): with
   the mod's handler first the install refused (124 installs), with AOC first
   every call ran the original (the rest of the mod's installs), so the fix
   did nothing for four of five players. The mod's _match_plains_percentile
   is now a listed body (lib/reseat.lua RS.BODIES: file, line span and
   string.dump hash of version 25.1.8). It differs from the game's only in
   the percentile it asks for; it makes one get_percentile_altitude call and
   then shifts every sample by that altitude minus foothills.height_max.
   When the slot holds it, at install or later, the replica runs the mod's
   own body on a stand-in self whose get_percentile_altitude answers from
   the sort snapshot, so the mod picks the percentile and shifts the map
   itself; the mountains step then takes its P99 from the same snapshot as
   before. Any other body in a pinned slot still runs the original;
   mods.aoc.reseat_fix=false treats the listed body as unknown too.
]]

local V387 = {}

local RS = require 'lib.reseat'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v387'))
local _installed = false
local _c = { generates = 0, sorts_saved = 0, err = 0, delegated = 0, listed = 0 }
V387.counters = _c
local _pinned = nil   -- { cls, match, pct, acc, old } captured at install

local EMO_MMG = 'extra_map_options/services/server/world_generation/micro_map_generator.lua'

-- 'stock' for the game's _match_plains_percentile, 'emo' for Extra Map Options' listed copy, false for anything else
-- (kept per function: the listed check hashes a string.dump)
local _kinds = setmetatable({}, { __mode = 'k' })
local function _plains_kind(fn)
   if type(fn) ~= 'function' then return false end
   local k = _kinds[fn]
   if k == nil then
      k = false
      local copy = RS.known_copy(fn)
      if copy ~= nil then
         if copy.src == EMO_MMG then k = 'emo' end
      else
         local d = debug.getinfo(fn, 'S')
         if d.short_src:find('micro_map_generator', 1, true) and d.linedefined == 169 and d.lastlinedefined == 180 then
            k = 'stock'
         end
      end
      _kinds[fn] = k
   end
   return k
end
V387._plains_kind = _plains_kind

local function _locks(MMG)
   local function lock(name, lo, hi)
      local fn = MMG[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('micro_map_generator', 1, true)
         and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      return fn
   end
   -- All four bodies pinned -- the replica reproduces their math.
   -- generate_micro_map may already BE our replica when the fix is on
   -- (boot-8 lesson: the cell then locks against itself), so that slot
   -- accepts either the stock body or v387's own.
   local gm = MMG.generate_micro_map
   local dg = debug.getinfo(gm, 'S')
   assert(dg.short_src:find('micro_map_generator', 1, true)
         and dg.linedefined == 35 and dg.lastlinedefined == 54
      or dg.short_src:find('v387_micromap', 1, true),
      'generate_micro_map okand agare: ' .. tostring(dg.short_src) .. ':' .. tostring(dg.linedefined))
   -- the plains step: the game's body or a listed copy of it
   local match = MMG._match_plains_percentile
   assert(type(match) == 'function', '_match_plains_percentile missing')
   local dm = debug.getinfo(match, 'S')
   assert(_plains_kind(match),
      '_match_plains_percentile is not the game\'s body or a listed copy: ' .. tostring(dm.short_src) .. ':' .. tostring(dm.linedefined))
   return {
      pct = lock('get_percentile_altitude', 158, 166),
      match = match,
      acc = lock('_accentuate_mountains', 139, 155),
   }
end

-- The plains step now in the class: 'stock', 'emo' (the listed copy), or nil when a slot the replica reproduces holds
-- neither its pinned body nor a listed one. Before the install (the cell's direct call) the game's bodies are assumed.
function V387._plains()
   local P = _pinned
   if not P then return 'stock' end
   local cls = P.cls
   if cls.get_percentile_altitude ~= P.pct or cls._accentuate_mountains ~= P.acc then return nil end
   return _plains_kind(cls._match_plains_percentile) or nil
end

-- true when the replica cannot stand in for the bodies now in the class
function V387._drifted()
   return V387._plains() == nil
end

-- The single-sort replica body (exposed for the cell's parity run).
function V387._generate(self, size_x, size_y)
   local kind = V387._plains()
   if kind == nil then
      _c.delegated = _c.delegated + 1
      if _c.delegated == 1 then
         log:always('V387 original path: a plains/percentile/accentuation body changed after install (another mod)')
      end
      return _pinned.old(self, size_x, size_y)
   end
   local micro_map = self:generate_noise_map(size_x, size_y)

   -- ONE sort snapshot serves both percentile lookups.
   local num_samples = micro_map.height * micro_map.width
   local sorted = micro_map:copy_to_1D_array()
   table.sort(sorted)
   local function pct(percentile)
      local idx = radiant.math.round(0.01 * percentile * num_samples)
      if idx < 1 then idx = 1 end
      return sorted[idx]
   end

   -- Plains match (:169-180 semantics, shift constant for the P99 feed).
   local shift = 0
   if kind == 'emo' then
      -- The listed copy runs itself: it picks the percentile, asks the stand-in for that altitude once and shifts
      -- every sample by (altitude - foothills.height_max), the same subtraction as below.
      local asked = nil
      local stand_in = setmetatable({
         get_percentile_altitude = function(_, percentile)
            asked = pct(percentile)
            return asked
         end,
      }, { __index = self, __newindex = self })
      _pinned.cls._match_plains_percentile(stand_in, micro_map)
      if asked ~= nil then
         shift = asked - self._terrain_info.foothills.height_max
      end
      _c.listed = _c.listed + 1
   else
      local percentile = self._terrain_info.plains_percentage
      if percentile ~= nil then
         local max = self._terrain_info.foothills.height_max
         shift = pct(percentile) - max
         log:info('altitude skew(%.2f)', shift)
         micro_map:process(function(value)
            return value - shift
         end)
      end
   end

   -- Accentuation (:139-155 verbatim) fed the exact shifted P99:
   -- post-shift sorted[i99] == pre-shift sorted[i99] - shift.
   local mountains_info = self._terrain_info.mountains
   local mountains_base = mountains_info.height_base
   local raw_mountains_range = (pct(99) - shift) - mountains_base
   local mountains_range = (mountains_info.height_max - 0.5 * mountains_info.step_size - mountains_base)
   raw_mountains_range = 0.25 * raw_mountains_range + 0.75 * mountains_range
   local exponential = math.log(mountains_range) / math.log(raw_mountains_range)
   local accentuation_fn = function(height)
      local result = height
      if height > mountains_base then
         result = mountains_base + ((height - mountains_base)) ^ exponential
      end
      return result
   end
   micro_map:process(accentuation_fn)

   self:_quantize(micro_map)
   self:_postprocess(micro_map)

   local elevation_map = self:_convert_to_elevation_map(micro_map)

   _c.generates = _c.generates + 1
   _c.sorts_saved = _c.sorts_saved + 1
   if _c.generates == 1 then
      log:always('V387 DELIVERED #1 the new map\'s heights were sorted once instead of twice (plains step: %s)',
         kind == 'emo' and 'Extra Map Options\' own' or 'the game\'s')
   end
   return micro_map, elevation_map
end

local function _install()
   local MMG = radiant.mods.require('stonehearth.services.server.world_generation.micro_map_generator')
   assert(type(MMG) == 'table', 'MicroMapGenerator saknas')
   assert(rawget(MMG, '_sperf_v387') == nil, 'already patched')
   local f = _locks(MMG)
   MMG._sperf_v387 = true
   MMG._sperf_v387_old = MMG.generate_micro_map
   _pinned = { cls = MMG, match = f.match, pct = f.pct, acc = f.acc, old = MMG.generate_micro_map }
   MMG.generate_micro_map = V387._generate
   log:always('V387 replica aktiv (en sortering per micromap)')
end

-- Minimal synthetic micro-map honoring the fields the bodies touch.
local function _mk_map(values, w, h)
   local m = { width = w, height = h, _v = values }
   m.copy_to_1D_array = function(self)
      local out = {}
      for i, v in ipairs(self._v) do out[i] = v end
      return out
   end
   m.process = function(self, fn)
      for i, v in ipairs(self._v) do self._v[i] = fn(v) end
   end
   return m
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local MMG = radiant.mods.require('stonehearth.services.server.world_generation.micro_map_generator')
   local ok, err = pcall(function()
      _locks(MMG)
      local old = rawget(MMG, '_sperf_v387_old') or MMG.generate_micro_map

      -- Deterministic sample set (no RNG at cell time).
      local base = {}
      for i = 1, 400 do
         base[i] = ((i * 7919) % 173) + 0.25 * ((i * 104729) % 7)
      end

      local sorts = 0
      local function mk_self(values)
         local map = _mk_map(values, 20, 20)
         return setmetatable({
            _terrain_info = {
               plains_percentage = 30,
               foothills = { height_max = 57 },
               mountains = { height_base = 87, height_max = 197, step_size = 10 },
            },
            generate_noise_map = function() return map end,
            _quantize = function() end,
            _postprocess = function() end,
            _convert_to_elevation_map = function(_, m) return 'elev' end,
            get_percentile_altitude = function(self2, p, m)
               sorts = sorts + 1
               return MMG.get_percentile_altitude(self2, p, m)
            end,
         }, { __index = MMG }), map
      end

      -- OLD path on copy A.
      local a = {}
      for i, v in ipairs(base) do a[i] = v end
      local selfA, mapA = mk_self(a)
      old(selfA, 4, 4)

      -- NEW path on identical copy B.
      local b = {}
      for i, v in ipairs(base) do b[i] = v end
      local selfB, mapB = mk_self(b)
      local s0 = _c.sorts_saved
      V387._generate(selfB, 4, 4)

      -- Arm 1: bit-identical results.
      local identical = true
      for i = 1, #base do
         if mapA._v[i] ~= mapB._v[i] then identical = false break end
      end
      check(identical, 'arm1: gamla och nya vagen ger bitidentiska kartor')
      -- Arm 2: stock sorted twice (via get_percentile_altitude), the
      -- replica zero times through that seam.
      check(sorts == 2, 'arm2: stock=2 sorteringar, replikan=0 genom seamen (sag ' .. sorts .. ')')
      check(_c.sorts_saved == s0 + 1, 'arm2b: sorts_saved raknar')

      -- Arm 3: nil plains_percentage keeps stock semantics (no shift).
      local c1 = {}
      for i, v in ipairs(base) do c1[i] = v end
      local selfC, mapC = mk_self(c1)
      selfC._terrain_info.plains_percentage = nil
      local d1 = {}
      for i, v in ipairs(base) do d1[i] = v end
      local selfD, mapD = mk_self(d1)
      selfD._terrain_info.plains_percentage = nil
      old(selfC, 4, 4)
      V387._generate(selfD, 4, 4)
      local ident2 = true
      for i = 1, #base do
         if mapC._v[i] ~= mapD._v[i] then ident2 = false break end
      end
      check(ident2, 'arm3: nil plains_percentage identisk (skip-grenen)')
   end)
   if not ok then
      log:always('V387CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V387CELL %s arms=4 (bitparitet + sorteringsrakning + nil-gren)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V387.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since R-387/FIX (C-673/G-739): bit/nil parity cell green, 65
   -- live generations with err=0 in the player lane. Explicit false = kill switch.
   local want_fix = radiant.util.get_config('v387_fix', true) == true
   local want_cell = radiant.util.get_config('v387_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v387_fix SKIPPED (gate off)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      local listed = ok and _pinned ~= nil and _plains_kind(_pinned.match) == 'emo'
      log:always('PATCH v387_fix %s%s',
         ok and (listed and 'INSTALLED (one sort snapshot per generate_micro_map; the plains step is the listed copy of extra_map_options)'
            or 'INSTALLED (en sortsnapshot per generate_micro_map)') or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v387', _c)
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v387 cell', 31000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V387CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V387
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 02ca9dd8
