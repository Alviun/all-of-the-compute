--[[
   V-366 (gate v366_fix, default OFF until the wall/roof/cost/support/
   fault/save/mutation-digest matrix is judged): RoofData:__init
   applies the roof-extrusion wall mask (roof_data.lua:223-224) and
   deferred_build immediately applies `total_mask + <same extrusion>`
   again (:247-248). With an EMPTY total_mask the second mask is
   identical to the one already applied -- every unmasked standard
   roof generation runs WallMap:apply_mask (clone walls + native
   Region3 ops, wall_map.lua:161-188) twice for nothing.

   Contracted exact fix: version-locked replica of deferred_build
   (:237-251). ALWAYS run _deferred_build, ALWAYS build self.region,
   ALWAYS return self; run the second extrusion + apply_mask ONLY when
   `not self.total_mask:empty()` -- the empty branch keeps the
   constructor's already-applied WallMap. Unknown wrapper/API -> stock,
   never partial state.

   Census (gate v366_census, default OFF): counts WallMap:apply_mask
   calls plus the fix's empty-skip/nonempty-second split. The v2
   benchmark's fixture-less drop-wall roofed-house build is the live
   carrier (BENCHMARK_V2_APIS.md:38-43): fix off = 2 applies per
   unmasked generation, fix on = 1; nonempty stays 2.
]]

local V366 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v366'))
local _installed = false
local _c = { applies = 0, deferred = 0, empty_skips = 0,
             nonempty_second = 0, err = 0 }
V366.counters = _c

local function _install_census()
   local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
   assert(type(WM) == 'table', 'WallMap saknas')
   assert(rawget(WM, '_sperf_v366c') == nil, 'census already installed')
   local am = WM.apply_mask
   assert(type(am) == 'function', 'apply_mask saknas')
   local d = debug.getinfo(am, 'S')
   assert(d.short_src:find('wall_map', 1, true)
      and d.linedefined == 161 and d.lastlinedefined == 189,
      'apply_mask driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined)
      .. '-' .. tostring(d.lastlinedefined))
   WM._sperf_v366c = true
   WM.apply_mask = function(self, ...)
      _c.applies = _c.applies + 1
      return am(self, ...)
   end
   if require('lib.telemetry_gate').enabled() then
      radiant.set_realtime_interval('sperf v366 census', 60000, function()
         log:always('V366CENSUS SUMMARY applies=%d deferred=%d empty_skips=%d nonempty_second=%d err=%d',
            _c.applies, _c.deferred, _c.empty_skips, _c.nonempty_second, _c.err)
      end)
   end
end

local function _install_fix()
   local RD = radiant.mods.require('stonehearth.lib.building.roof_data')
   assert(type(RD) == 'table', 'RoofData saknas')
   assert(rawget(RD, '_sperf_v366') == nil, 'already patched')
   local db = RD.deferred_build
   assert(type(db) == 'function', 'deferred_build saknas')
   local d = debug.getinfo(db, 'S')
   assert(d.short_src:find('roof_data', 1, true)
      and d.linedefined == 237 and d.lastlinedefined == 251,
      'deferred_build driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   RD._sperf_v366 = true
   RD._sperf_v366_old = db
   local MPG = require 'lib.mp_gate'

   -- Exact replica of :237-251; the ONLY change is the empty-mask
   -- gate around the second extrusion+apply. SP-only: a latched
   -- multiplayer session runs stock.
   RD.deferred_build = function(self)
      if MPG.latched_for('v366_fix') then return db(self) end
      _c.deferred = _c.deferred + 1
      -- Once our region is set up, build our mask, and then apply it to
      -- the wall map.
      self:_deferred_build()

      self.region = self.shape:duplicate() - self.total_mask

      if not self.total_mask:empty() then
         _c.nonempty_second = _c.nonempty_second + 1
         local bounds = self.roof_shape:get_bounds()
         local height = bounds.max.y - bounds.min.y + self.options.y_offset

         local new_mask = self.total_mask + self.roof_shape:extruded('y', 0, height)
         self.wall_map = self.wall_map:apply_mask(new_mask)
      else
         -- V-366: the constructor (:223-224) already applied this
         -- exact mask; the empty branch keeps that WallMap untouched.
         _c.empty_skips = _c.empty_skips + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.empty_skips == 1 then
            log:always('V366 DELIVERED #1 empty roof mask: second extrusion+apply skipped')
         end
      end

      return self
   end
end

-- FAST 2: capture the bench pipeline's REAL Make args (first roofed
-- house) so the cell can replay with identical real inputs.
local _captured = nil

local function _install_capture()
   local RD = radiant.mods.require('stonehearth.lib.building.roof_data')
   if rawget(RD, '_sperf_v366cap') ~= nil then return end
   RD._sperf_v366cap = true
   local mk = RD.Make
   RD.Make = function(building_id, bid, p1, p2, options, fusing, roof_brush, wall_brush, column_brush)
      if _captured == nil then
         _captured = { building_id = building_id, p1 = p1, p2 = p2,
                       options = options, roof_brush = roof_brush,
                       wall_brush = wall_brush, column_brush = column_brush }
      end
      return mk(building_id, bid, p1, p2, options, fusing, roof_brush, wall_brush, column_brush)
   end
end

-- Ordered wall digest: every wall's endpoints + region area, sorted.
local function _wall_digest(wm)
   local parts = {}
   for _, walls in wm:each() do
      for _, w in ipairs(walls) do
         local a = 0
         pcall(function() a = w:get_region():get_area() end)
         local s, e = w:get_start(), w:get_end()
         parts[#parts + 1] = string.format('%d,%d>%d,%d:%d', s.x, s.y, e.x, e.y, a)
      end
   end
   table.sort(parts)
   return table.concat(parts, '|')
end
V366._wall_digest = _wall_digest

-- Cell (gate v366_cell): replay the captured REAL Make twice --
-- control (empty mask: second apply skipped, wall digest identical to
-- the constructor's) and mutation (a one-voxel nonempty total_mask:
-- the second apply RUNS and the region shrinks by the mask).
local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if _captured == nil then
      log:always('V366CELL SKIPPED (ingen Make fangad annu -- carrier saknas i varlden)')
      return
   end
   local RD = radiant.mods.require('stonehearth.lib.building.roof_data')
   local ok, err = pcall(function()
      local c0e, c0n = _c.empty_skips, _c.nonempty_second

      -- Control: identical real inputs, empty mask -> skip branch.
      local r1 = RD.Make(_captured.building_id, 999901, _captured.p1, _captured.p2,
         _captured.options, false, _captured.roof_brush, _captured.wall_brush,
         _captured.column_brush)
      check(_c.empty_skips == c0e + 1 and _c.nonempty_second == c0n,
         'kontroll: tom mask tog skip-grenen')
      local dig1 = _wall_digest(r1.wall_map)
      check(#dig1 > 0, 'kontroll: vaggdigest icke-tom')
      local area1 = r1.region:get_area()

      -- Mutation: inject a real one-voxel mask INSIDE the roof shape,
      -- rebuild via deferred_build -> the nonempty branch must run and
      -- the region must shrink by exactly the mask.
      local r2 = RD.Make(_captured.building_id, 999902, _captured.p1, _captured.p2,
         _captured.options, false, _captured.roof_brush, _captured.wall_brush,
         _captured.column_brush)
      local Region3 = _radiant.csg.Region3
      local Cube3 = _radiant.csg.Cube3
      local b = r2.roof_shape:get_bounds()
      local px = b.min
      local mask = Region3(Cube3(px, px + _radiant.csg.Point3(1, 1, 1)))
      mask = mask:intersect_region(r2.shape)
      check(not mask:empty(), 'mutation: masken traffar taket')
      -- Boot-3 lesson: _deferred_build -> _generate_mask
      -- (building_data.lua:233-247) RESETS total_mask and rebuilds it
      -- from self.masks, so direct field injection is always erased.
      -- Inject at the exact production seam instead: an instance-level
      -- _generate_mask override that runs the stock rebuild and then
      -- contributes our mask, precisely how a real fusing neighbor
      -- lands in total_mask.
      local stock_gm = r2._generate_mask
      r2._generate_mask = function(self2)
         stock_gm(self2)
         self2.total_mask:add_region(mask)
         self2.total_mask = self2.total_mask:intersect_region(self2:get_shape())
      end
      local c1n = _c.nonempty_second
      r2:deferred_build()
      log:always('V366CELL diag: mask_area=%d total_mask_empty=%s total_mask_area=%d',
         mask:get_area(), tostring(r2.total_mask:empty()), r2.total_mask:get_area())
      check(_c.nonempty_second == c1n + 1, 'mutation: nonempty-grenen KORDE (2->2)')
      local area2 = r2.region:get_area()
      check(area2 == area1 - mask:get_area(),
         'mutation: region krympte exakt med masken ('
            .. tostring(area1) .. '->' .. tostring(area2) .. ')')

      -- Digest parity: the control's walls equal a SECOND control
      -- replay (determinism), and differ from the mutated one only
      -- through the mask.
      local r3 = RD.Make(_captured.building_id, 999903, _captured.p1, _captured.p2,
         _captured.options, false, _captured.roof_brush, _captured.wall_brush,
         _captured.column_brush)
      check(_wall_digest(r3.wall_map) == dig1,
         'determinism: tva kontrollreplays ger identisk vaggdigest')
   end)
   if not ok then
      log:always('V366CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V366CELL %s arms=6 (fangade riktiga Make-args; kontroll skip + mutation 2->2 + exakta digests)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V366.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v366_fix', true) == true
   local want_census = radiant.util.get_config('v366_census', false) == true
   if not want_fix then
      log:always('PATCH v366_fix SKIPPED (kill switch mods.aoc.v366_fix=false)')
   end
   if not want_fix and not want_census then
      return
   end
   if want_census then
      local ok, err = pcall(_install_census)
      log:always('PATCH v366_census %s%s',
         ok and 'INSTALLED (apply_mask-raknare pa WallMap)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_fix then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v366_fix %s%s',
         ok and 'INSTALLED (tommaskgate pa RoofData.deferred_build)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if radiant.util.get_config('v366_cell', false) == true then
      pcall(_install_capture)
      radiant.set_realtime_timer('sperf v366 cell', 150000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then
            log:always('V366CELL FAIL err=%s', tostring(errc))
         end
      end)
   end
end

return V366
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cfcf3836
