--[[
   V-335 (G-335) read-only census: ACE commented out stock's
   `if full_slice then break end` in BOTH mining slice scans
   (ace_mining_zone_component.lua:773-776 side, :819-822 bottom; the
   stock guard lives in mining_zone_component.lua:579-582). Every extra
   loop turn costs Region3 intersect_cube, two get_area calls,
   translate, terrain clip and translate back -- the bottom variant per
   cube. This module measures ONLY: no behavior changes anywhere.

   Exact-body replicas of :749-794 and :797-839, version-locked by
   linedefined asserts, with counters per scan:
     calls, cubes (bottom), iters, fulls (full_slice==true turns) and
     skippable (turns AFTER the first full_slice in the same scan --
     exactly the turns stock's early break would have skipped).
   Optional sub-gate v335_shadow additionally computes the early-break
   variant of destination_blocks and counts region diffs (raw, before
   unsupported removal) -- the instrument for G-335's point 4 matrix.

   Gate: v335_census (default off). ACE-only.
]]

local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3

local V335 = {}

local _installed = false
local _shadow = false
-- R-335/G-348: the former v335_fix true-break branch is STRUCTURALLY
-- REMOVED, not gated. Fix-only froze server Lua in 2 of 3 real save
-- legs (timing race, output proven identical) against a ~0.15 ms/s
-- ceiling; no config may ever re-reach that path. Census/shadow/trace
-- remain default-off diagnostics.
local _trace = false   -- v335_trace: per-call entry/exit breadcrumbs (hang diagnosis)
local _log = nil
local _c = {
   side_calls = 0, side_iters = 0, side_fulls = 0, side_skippable = 0,
   bottom_calls = 0, bottom_cubes = 0, bottom_iters = 0,
   bottom_fulls = 0, bottom_skippable = 0,
   side_wall_us = 0, bottom_wall_us = 0,
   side_shadow_diff = 0, bottom_shadow_diff = 0, shadow_checks = 0,
   err = 0,
}
V335.counters = _c

-- G-343 A/A->A/B digests (gate v335_digest): rolling order-sensitive
-- hashes over the FIRST K destination computations (area of destination
-- and unsupported per call) and the first M mined points, so identical
-- saves loaded under fix off/off/on can be compared exactly. Lua 5.1
-- polynomial hash (no bit ops in the sandbox).
local _dig = { on = false, calls = 0, K = 300, h_dest = 17, h_uns = 17,
               mined = 0, M = 150, h_mine = 17, logged = false }
local function _dig_mix(h, v)
   return (h * 31 + (v % 1000000007)) % 4294967296
end
local function _dig_note(dest_area, uns_area)
   if not _dig.on or _dig.calls >= _dig.K then
      return
   end
   _dig.calls = _dig.calls + 1
   _dig.h_dest = _dig_mix(_dig.h_dest, dest_area)
   _dig.h_uns = _dig_mix(_dig.h_uns, uns_area)
end

local _clock = nil
-- V301-EXEMPT: clock pick failure is loud as clock=none in every
-- V335CENSUS SUMMARY/FINAL line.
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   if type(picked) == 'function' then
      _clock = picked
   end
end)

-- Per-scan accounting: a turn AFTER the first full_slice is exactly a
-- turn stock's early break would have skipped.
local function _mk_scan()
   return { iters = 0, fulls = 0, skippable = 0, seen_full = false }
end
local function _tally(st, full_slice)
   st.iters = st.iters + 1
   if st.seen_full then
      st.skippable = st.skippable + 1
   end
   if full_slice then
      st.seen_full = true
      st.fulls = st.fulls + 1
   end
end

-- Hang breadcrumb (leg-B diagnosis 2026-08-20): the v335ab_b save leg
-- froze server Lua inside a single never-returning call with fix=true.
-- Both replica loops provably terminate, so a guard line every 2^18
-- turns turns "our loop is spinning" into loud log evidence, and
-- SILENCE during a hang points downstream of us. get_area caps a
-- runaway at ~2M turns loud, never silently.
local _GUARD_EVERY = 262144
local function _guard(st, tag, slice)
   if st.iters % _GUARD_EVERY == 0 and _log ~= nil then
      _log:always('V335GUARD %s iters=%d slice=%s', tag, st.iters, tostring(slice))
   end
end
V335._mk_scan = _mk_scan
V335._tally = _tally

local function _regions_differ(a, b)
   local ok, diff = pcall(function()
      if a:get_area() ~= b:get_area() then
         return true
      end
      local d1 = a - b
      if not d1:empty() then
         return true
      end
      local d2 = b - a
      return not d2:empty()
   end)
   if not ok then
      _c.err = _c.err + 1
      return false
   end
   return diff
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local csg_lib = require 'stonehearth.lib.csg.csg_lib'
   local MZ = require 'stonehearth.components.mining_zone.mining_zone_component'
   assert(type(MZ) == 'table', 'MiningZoneComponent missing')
   assert(rawget(MZ, '_sperf_v335') == nil, 'already patched')

   local side_fn = MZ._add_side_facing_blocks
   local bottom_fn = MZ._add_bottom_facing_blocks
   assert(type(side_fn) == 'function', '_add_side_facing_blocks missing')
   assert(type(bottom_fn) == 'function', '_add_bottom_facing_blocks missing')
   local ds = debug.getinfo(side_fn, 'S')
   assert(ds.short_src:find('ace_mining_zone_component', 1, true)
      and ds.linedefined == 749 and ds.lastlinedefined == 794,
      'side body moved: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))
   local db = debug.getinfo(bottom_fn, 'S')
   assert(db.short_src:find('ace_mining_zone_component', 1, true)
      and db.linedefined == 797 and db.lastlinedefined == 839,
      'bottom body moved: ' .. tostring(db.short_src)
      .. '@' .. tostring(db.linedefined) .. '-' .. tostring(db.lastlinedefined))
   MZ._sperf_v335 = true

   -- Exact replica of ace_mining_zone_component.lua:749-794 plus
   -- counters and (shadow-gated) early-break comparison.
   MZ._add_side_facing_blocks = function(self, destination_region, zone_location, working_region, working_bounds, unsupported_region)
      _c.side_calls = _c.side_calls + 1
      if _trace then
         _log:always('V335TRACE side#%d IN zone=%s bounds=%s', _c.side_calls, tostring(self._entity), tostring(working_bounds))
      end
      local t0 = _clock and _clock() or nil
      local up = Point3.unit_y
      local down = -up
      local destination_blocks = Region3()
      local shadow_blocks = _shadow and Region3() or nil

      local get_exposed_blocks = function(slice, direction, working_region)
         local blocks = working_region:intersect_cube(slice)
         local full_slice = blocks:get_area() == slice:get_area()
         blocks:translate(direction)
         blocks = radiant.terrain.clip_region(blocks)
         blocks:translate(-direction)
         return blocks, full_slice
      end

      for _, direction in ipairs(csg_lib.XZ_DIRECTIONS) do
         local slice = working_bounds:get_face(direction)
         local st = _mk_scan()
         local shadow_done = false

         while true do
            local exposed_blocks, full_slice = get_exposed_blocks(slice, direction, working_region)
            _tally(st, full_slice)
            _guard(st, 'side', slice)
            if not exposed_blocks:empty() then
               destination_blocks:add_region(exposed_blocks)
               if shadow_blocks and not shadow_done then
                  shadow_blocks:add_region(exposed_blocks)
               end
               break
            end

            -- ACE keeps scanning past a fully occupied slice
            -- (:773-776 commented out); the shadow variant stops here.
            if full_slice and shadow_blocks then
               shadow_done = true
            end

            slice:translate(-direction)

            if not slice:intersects(working_bounds) then
               break
            end
         end

         _c.side_iters = _c.side_iters + st.iters
         _c.side_fulls = _c.side_fulls + st.fulls
         _c.side_skippable = _c.side_skippable + st.skippable
      end

      if shadow_blocks then
         _c.shadow_checks = _c.shadow_checks + 1
         if _regions_differ(destination_blocks, shadow_blocks) then
            _c.side_shadow_diff = _c.side_shadow_diff + 1
            -- Characterize the divergence for the fix verdict (C-277):
            -- which blocks does full-ACE find that early-break misses?
            -- V301-EXEMPT: only the DETAIL line is lost on failure; the
            -- side_shadow_diff counter above already fired.
            pcall(function()
               if _log == nil then
                  return
               end
               local extra = destination_blocks - shadow_blocks
               local missing = shadow_blocks - destination_blocks
               _log:always('V335DIFF side zone=%s ace_area=%d break_area=%d ace_extra=%d break_extra=%d bounds=%s',
                  tostring(self._entity), destination_blocks:get_area(),
                  shadow_blocks:get_area(), extra:get_area(),
                  missing:get_area(), tostring(working_bounds))
            end)
         end
      end
      if t0 then
         _c.side_wall_us = _c.side_wall_us + math.floor((_clock() - t0) * 1000000 + 0.5)
      end

      if _trace then
         _log:always('V335TRACE side#%d SCANDONE area=%d', _c.side_calls, destination_blocks:get_area())
      end
      local unsupported_blocks = self:_remove_unsupported_blocks(destination_blocks, zone_location)
      -- V301-EXEMPT: digest-only; loss is observable as calls<K in the
      -- V335DIGEST line.
      pcall(_dig_note, destination_blocks:get_area(), unsupported_blocks:get_area())
      destination_blocks:translate(-zone_location)
      destination_region:add_region(destination_blocks)
      unsupported_region:add_region(unsupported_blocks)
      if _trace then
         _log:always('V335TRACE side#%d OUT uns=%d', _c.side_calls, unsupported_blocks:get_area())
      end
   end

   -- Exact replica of ace_mining_zone_component.lua:797-839 plus
   -- counters and (shadow-gated) early-break comparison.
   MZ._add_bottom_facing_blocks = function(self, destination_region, zone_location, working_region, working_bounds, unsupported_region)
      _c.bottom_calls = _c.bottom_calls + 1
      if _trace then
         _log:always('V335TRACE bottom#%d IN zone=%s bounds=%s', _c.bottom_calls, tostring(self._entity), tostring(working_bounds))
      end
      local t0 = _clock and _clock() or nil
      local direction = -Point3.unit_y
      local get_bottom_facing = function(slice, working_region)
         local blocks = working_region:intersect_cube(slice)
         local full_slice = blocks:get_area() == slice:get_area()
         blocks:translate(direction)
         blocks = radiant.terrain.clip_region(blocks)
         blocks:translate(-direction)
         return blocks, full_slice
      end

      local destination_blocks = Region3()
      local shadow_blocks = _shadow and Region3() or nil
      for cube in working_region:each_cube() do
         local slice = cube:get_face(direction)
         local st = _mk_scan()
         local shadow_done = false
         _c.bottom_cubes = _c.bottom_cubes + 1

         while true do
            local bottom_facing, full_slice = get_bottom_facing(slice, working_region)
            _tally(st, full_slice)
            _guard(st, 'bottom', slice)
            if not bottom_facing:empty() then
               destination_blocks:add_region(bottom_facing)
               if shadow_blocks and not shadow_done then
                  shadow_blocks:add_region(bottom_facing)
               end
               break
            end

            if full_slice then
               -- shadow_done marks stock's early-out point
               -- (mining_zone_component.lua:579-582) so the SHADOW can
               -- measure the break-form. TOMBSTONE (R-335/G-348): a
               -- production break here is permanently forbidden --
               -- fix-only froze server Lua 2/3 on real saves
               -- (savepair_v335ab_b/b2) despite proven-identical
               -- output. Main ALWAYS iterates the full ACE form.
               shadow_done = true
            end

            slice:translate(-direction)

            if not slice:intersects(working_bounds) then
               break
            end
         end

         _c.bottom_iters = _c.bottom_iters + st.iters
         _c.bottom_fulls = _c.bottom_fulls + st.fulls
         _c.bottom_skippable = _c.bottom_skippable + st.skippable
      end

      if shadow_blocks then
         _c.shadow_checks = _c.shadow_checks + 1
         if _regions_differ(destination_blocks, shadow_blocks) then
            _c.bottom_shadow_diff = _c.bottom_shadow_diff + 1
         end
      end
      if t0 then
         _c.bottom_wall_us = _c.bottom_wall_us + math.floor((_clock() - t0) * 1000000 + 0.5)
      end

      if _trace then
         _log:always('V335TRACE bottom#%d SCANDONE area=%d', _c.bottom_calls, destination_blocks:get_area())
      end
      local unsupported_blocks = self:_remove_unsupported_blocks(destination_blocks, zone_location)
      -- V301-EXEMPT: digest-only; loss is observable as calls<K in the
      -- V335DIGEST line.
      pcall(_dig_note, destination_blocks:get_area(), unsupported_blocks:get_area())
      destination_blocks:translate(-zone_location)
      destination_region:add_region(destination_blocks)
      unsupported_region:add_region(unsupported_blocks)
      if _trace then
         _log:always('V335TRACE bottom#%d OUT uns=%d', _c.bottom_calls, unsupported_blocks:get_area())
      end
   end

   -- G-343: mined-point ORDER digest -- read-only wrap of the real
   -- mine_point (mining_service.lua:773-775); the first M mined points
   -- hash order-sensitively, so A/A must reproduce and A/B must match
   -- for exact mining-order equivalence.
   if _dig.on then
      local MS = radiant.mods.require('stonehearth.services.server.mining.mining_service')
      assert(type(MS) == 'table' and type(MS.mine_point) == 'function', 'mine_point saknas')
      if rawget(MS, '_sperf_v335dig') == nil then
         MS._sperf_v335dig = true
         local old_mine = MS.mine_point
         MS.mine_point = function(self, point)
            -- V301-EXEMPT: digest-only; loss is observable as mined<M i
            -- the V335DIGEST row.
            pcall(function()
               if _dig.mined < _dig.M and point ~= nil then
                  _dig.mined = _dig.mined + 1
                  _dig.h_mine = _dig_mix(_dig.h_mine, point.x + 4096)
                  _dig.h_mine = _dig_mix(_dig.h_mine, point.y + 4096)
                  _dig.h_mine = _dig_mix(_dig.h_mine, point.z + 4096)
               end
            end)
            return old_mine(self, point)
         end
      end
   end
end

-- FINDINGS section 54 control of the accounting logic. The dangerous
-- direction is a fabricated saving: a scan with no full slice must
-- report skippable=0.
local function _run_control(log)
   local fails = {}
   local function check(cond, label)
      if not cond then
         fails[#fails + 1] = label
      end
   end
   local st = _mk_scan()
   _tally(st, false)
   _tally(st, true)
   _tally(st, false)
   _tally(st, false)
   check(st.iters == 4, 'iters_counted')
   check(st.fulls == 1, 'fulls_counted')
   check(st.skippable == 2, 'skippable_after_full')
   local st2 = _mk_scan()
   _tally(st2, false)
   _tally(st2, false)
   check(st2.skippable == 0, 'no_fabricated_saving')
   local st3 = _mk_scan()
   _tally(st3, true)
   check(st3.skippable == 0 and st3.fulls == 1, 'full_on_first_turn')
   log:always('V335CONTROL %s legs=5%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

local function _start_telemetry(log)
   -- 5 s tick, SUMMARY every 12th, FINAL within 5 s of benchmark_done.
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v335 census', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      if _dig.on and ((not _dig.logged and _dig.calls >= _dig.K and _dig.mined >= _dig.M) or finished) then
         _dig.logged = true
         log:always('V335DIGEST %s calls=%d dest=%08x uns=%08x mined=%d order=%08x fix=removed',
            finished and 'FINAL' or 'READY',
            _dig.calls, _dig.h_dest, _dig.h_uns, _dig.mined, _dig.h_mine)
      end
      log:always('V335CENSUS %s side_calls=%d side_iters=%d side_fulls=%d side_skippable=%d side_us=%d bottom_calls=%d bottom_cubes=%d bottom_iters=%d bottom_fulls=%d bottom_skippable=%d bottom_us=%d shadow_checks=%d side_diff=%d bottom_diff=%d clock=%s err=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.side_calls, _c.side_iters, _c.side_fulls, _c.side_skippable,
         _c.side_wall_us,
         _c.bottom_calls, _c.bottom_cubes, _c.bottom_iters,
         _c.bottom_fulls, _c.bottom_skippable, _c.bottom_wall_us,
         _c.shadow_checks, _c.side_shadow_diff, _c.bottom_shadow_diff,
         _clock and 'hi' or 'none', _c.err)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

--[[
   V-335 zone matrix (gate v335_matrix; requires v335_census, shadow
   recommended). Creates the G-337/G-339 bottom-matrix zone types in
   the microworld through the REAL mining service
   (stonehearth.mining:dig_region, same call as the benchmark's own
   dig scenario, village_setup.lua:103-111) and logs per-zone census
   deltas: full box, hollow box (enclosed cavity = non-convex), deep
   ladderless shaft, 1x1 ladder column and a two-dig merge. Zones are
   placed away from the village dig (x 40..58) and each zone gets two
   settle ticks before its delta is read. Save/load remains a separate
   leg (v324-matrix machinery). Read-only census; digging zones is
   normal harness behavior in the benchmark world, never in real play.
]]
local function _matrix_snapshot()
   return {
      sc = _c.side_calls, si = _c.side_iters, sf = _c.side_fulls,
      ss = _c.side_skippable, sd = _c.side_shadow_diff, su = _c.side_wall_us,
      bc = _c.bottom_calls, bi = _c.bottom_iters, bf = _c.bottom_fulls,
      bs = _c.bottom_skippable, bd = _c.bottom_shadow_diff, bu = _c.bottom_wall_us,
   }
end

local function _start_matrix(log)
   local Cube3 = _radiant.csg.Cube3
   local PLAYER = 'player_1'
   local zones = {
      { name = 'full', build = function(y)
           return Region3(Cube3(Point3(-60, y - 6, 30), Point3(-52, y, 38)))
        end },
      { name = 'hollow', build = function(y)
           local r = Region3(Cube3(Point3(-46, y - 6, 30), Point3(-38, y, 38)))
           return r - Region3(Cube3(Point3(-44, y - 5, 32), Point3(-40, y - 1, 36)))
        end },
      { name = 'shaft', build = function(y)
           return Region3(Cube3(Point3(-34, y - 12, 30), Point3(-32, y, 32)))
        end },
      { name = 'column', build = function(y)
           return Region3(Cube3(Point3(-28, y - 12, 30), Point3(-27, y, 31)))
        end },
      { name = 'cavern', build = function(y)
           -- G-341: REAL pre-dug terrain air, not a subtracted mining
           -- region. The pocket is removed from the terrain itself and
           -- the zone encloses it, so the working region is non-convex
           -- against genuine air. Placed inside proven terrain bounds
           -- (first placement at x-74/z62 clipped to empty -> nil zone).
           local air = Region3(Cube3(Point3(-44, y - 5, 46), Point3(-40, y - 2, 50)))
           radiant.terrain.subtract_region(air)
           return Region3(Cube3(Point3(-46, y - 7, 44), Point3(-38, y, 52)))
        end },
      { name = 'merge_a', build = function(y)
           return Region3(Cube3(Point3(-60, y - 5, 44), Point3(-54, y, 50)))
        end },
      { name = 'merge_b', build = function(y)
           return Region3(Cube3(Point3(-54, y - 5, 44), Point3(-48, y, 50)))
        end },
   }
   local idx = 0
   local settle = 0
   local snap = nil
   local pending_zone = nil
   local interval = nil
   interval = radiant.set_realtime_interval('v335 matrix', 5000, function()
      -- V301-EXEMPT: matrix progress is reported through its own lines.
      local ok = pcall(function()
         if settle > 0 then
            settle = settle - 1
            if settle == 0 and snap ~= nil then
               local now = _matrix_snapshot()
               local z = zones[idx]
               -- G-341 ladder/ladderless control: read the zone's OWN
               -- ladder state (ACE auto-adds ladders per
               -- should_build_ladder_at) so every delta row carries the
               -- real ladder attribution.
               local ladders = 'na'
               local ladder_area = -1
               -- V301-EXEMPT: attribution-only; failure is loud as
               -- ladders=na in the V335MATRIX row.
               pcall(function()
                  local mz = pending_zone and pending_zone:is_valid()
                     and pending_zone:get('stonehearth:mining_zone')
                  if mz and type(mz.has_ladders) == 'function' then
                     ladders = tostring(mz:has_ladders())
                  end
                  if mz and type(mz.get_ladders_region) == 'function' then
                     local lr = mz:get_ladders_region(nil)
                     if lr ~= nil then
                        ladder_area = lr:get_area()
                     end
                  end
               end)
               log:always('V335MATRIX zone=%s ladders=%s ladder_area=%d side_calls=%d side_iters=%d side_fulls=%d side_skippable=%d side_diff=%d side_us=%d bottom_calls=%d bottom_cubes_iters=%d bottom_fulls=%d bottom_skippable=%d bottom_diff=%d bottom_us=%d',
                  z.name, ladders, ladder_area,
                  now.sc - snap.sc, now.si - snap.si, now.sf - snap.sf,
                  now.ss - snap.ss, now.sd - snap.sd, now.su - snap.su,
                  now.bc - snap.bc, now.bi - snap.bi, now.bf - snap.bf,
                  now.bs - snap.bs, now.bd - snap.bd, now.bu - snap.bu)
               snap = nil
               pending_zone = nil
            end
            return
         end
         if idx >= #zones then
            log:always('V335MATRIX DONE zones=%d', #zones)
            if interval then
               interval:destroy()
               interval = nil
            end
            return
         end
         local mining = stonehearth.mining
         if mining == nil then
            return
         end
         local okp, pt = pcall(function()
            return radiant.terrain.get_point_on_terrain(Point3(-60, 0, 30))
         end)
         if not okp or type(pt) ~= 'userdata' then
            return
         end
         idx = idx + 1
         local z = zones[idx]
         snap = _matrix_snapshot()
         local region = z.build(pt.y)
         local zone = mining:dig_region(PLAYER, region)
         if zone == nil then
            -- Region clipped to empty (outside terrain bounds): the
            -- zone never existed and its delta would only carry other
            -- zones' recompute -- mark INVALID and skip the snapshot.
            log:always('V335MATRIX zone=%s INVALID (dig_region=nil, region klippt tom)', z.name)
            snap = nil
            settle = 0
            return
         end
         log:always('V335MATRIX dug zone=%s entity=%s', z.name, tostring(zone))
         pending_zone = zone
         settle = 2
      end)
      if not ok then
         _c.err = _c.err + 1
      end
   end)
end

function V335.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v335'))

   -- R-335/G-348: the v335_fix gate is REMOVED -- the config key is
   -- inert and the true-break branch no longer exists in this file.
   _dig.on = radiant.util.get_config('v335_digest', false) == true
   local census_on = radiant.util.get_config('v335_census', false) == true
   if not census_on then
      log:always('PATCH v335_census SKIPPED (gate off)')
      return
   end
   _shadow = radiant.util.get_config('v335_shadow', false) == true
   _trace = radiant.util.get_config('v335_trace', false) == true
   _log = log

   local okc = pcall(_run_control, log)
   if not okc then
      log:always('V335CONTROL FAIL err=pcall')
   end

   local ok, err = pcall(_install)
   log:always('PATCH v335_census %s%s',
      ok and ('INSTALLED (mining full-slice census'
         .. (_shadow and ' + shadow' or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   if census_on then
      _start_telemetry(log)
   end
   if radiant.util.get_config('v335_matrix', false) == true then
      local okm = pcall(_start_matrix, log)
      if not okm then
         log:always('V335MATRIX start FAIL')
      else
         log:always('V335MATRIX armed (7 zoner efter terrangready)')
      end
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v335', _c)
   end)
end

return V335
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e96de7e0
