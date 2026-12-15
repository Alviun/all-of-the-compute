--[[
   V-409 (gate v409_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v409_fix=false).

   Every fish trap recomputes its water sub-region on each water pulse
   (fish_trap_component.lua:405-426 -> water_lib.get_contiguous_water_subregion
   :41-52 -> get_contiguous_subregion :55-69). Stock translates the WHOLE lake
   region into world space first (`region:get():translated(location)`, an
   O(lake) copy), then clips the trap's small square out of it and flood-fills.

   Fix (contract): clip locally before translating. The clipper is moved into
   the water's local space, the intersection is taken against the lake's own
   region (no full copy), the contiguous decomposition runs on that small
   intersection, and only the chosen piece is translated back. Translation
   commutes with intersection and contiguity, so the result is identical.
   When the small local intersection and the origin point are identical to the
   trap's previous computation (a height-only pulse), the previous result is
   returned without a second decomposition. K-squared conflict checks, timers,
   description, capture/loot, callback order and update latency stay stock.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local V409 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v409'))
local _installed = false
local _c = { updates = 0, local_clips = 0, reused = 0, no_water = 0, no_region = 0, mp_stock = 0, cell_clips = 0, cell_reused = 0, err = 0 }
V409.counters = _c
V409._in_cell = false

-- Seam (real by default; the cell keeps it real and builds its lakes at the real terrain height).
V409._deps = {
   point_on_terrain = function(p) return radiant.terrain.get_point_on_terrain(p) end,
   contiguous_regions = nil,   -- csg_lib.get_contiguous_regions, bound at install
}

-- Cheap exact signature of a SMALL region: sorted cube list. Two regions with
-- equal signatures decompose identically, so a repeat computation can be
-- skipped without changing the result.
local function _signature(region)
   local parts = {}
   for cube in region:each_cube() do
      parts[#parts + 1] = string.format('%d,%d,%d:%d,%d,%d', cube.min.x, cube.min.y, cube.min.z, cube.max.x, cube.max.y, cube.max.z)
   end
   table.sort(parts)
   return table.concat(parts, ';')
end
V409._signature = _signature

-- The contract's local form of water_lib.get_contiguous_subregion(region_local:translated(location), origin, r):
-- clip in local space, decompose the small piece, translate only the result.
-- `memo` (optional table) carries the previous small input/result for exact reuse.
function V409._local_subregion(region_local, location, origin, square_radius, memo)
   local bounds = region_local:get_bounds()
   local clipper = Region3(Cube3(
      Point3(origin.x - square_radius - location.x, bounds.min.y, origin.z - square_radius - location.z),
      Point3(origin.x + square_radius + 1 - location.x, bounds.max.y, origin.z + square_radius + 1 - location.z)))
   local intersection = region_local:intersect_region(clipper)
   local contained_origin = V409._deps.point_on_terrain(origin)
   local key = string.format('%d,%d,%d|%d,%d,%d|%d|%s', location.x, location.y, location.z,
      contained_origin.x, contained_origin.y, contained_origin.z, square_radius, _signature(intersection))
   if memo ~= nil and memo.key == key then
      memo.reused = (memo.reused or 0) + 1
      return memo.result, true
   end
   local local_origin = contained_origin - location
   local result = nil
   for _, r in ipairs(V409._deps.contiguous_regions(intersection)) do
      if r:contains(local_origin) then
         result = r:translated(location)
         break
      end
   end
   if memo ~= nil then
      memo.key = key
      memo.result = result
   end
   return result, false
end

-- water_lib.get_contiguous_water_subregion :41-52 with the local form.
local function _water_subregion(self)
   local water = self._sv.water_entity
   local water_comp = water:get_component('stonehearth:water')
   if not water_comp then
      return nil
   end
   local location = radiant.entities.get_world_grid_location(water)
   local region = water_comp.get_region and water_comp:get_region() or water_comp:get_data().region
   if location and region then
      local memo = rawget(self, '_aoc_v409_memo')
      if memo == nil then
         memo = {}
         self._aoc_v409_memo = memo
      end
      local result, reused = V409._local_subregion(region:get(), location, self._sv.origin, self._square_radius, memo)
      if V409._in_cell then
         if reused then _c.cell_reused = _c.cell_reused + 1 else _c.cell_clips = _c.cell_clips + 1 end
      else
         if reused then
            _c.reused = _c.reused + 1
         else
            _c.local_clips = _c.local_clips + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.local_clips == 1 then
               log:always('V409 DELIVERED #1 fish trap water region clipped locally before translation (stock translated the whole lake)')
            end
         end
      end
      return result
   end
end

local function _install()
   local FT = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
   assert(type(FT) == 'table', 'FishTrapComponent missing')
   assert(rawget(FT, '_aoc_v409') == nil, 'already patched')
   local old = FT._update_water_region
   assert(type(old) == 'function', '_update_water_region missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('fish_trap_component', 1, true) and ((d.linedefined == 405 and d.lastlinedefined == 426) or (d.linedefined == 408 and d.lastlinedefined == 429)),
      '_update_water_region is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local water_lib = require 'stonehearth_ace.lib.water.water_lib'
   assert(type(water_lib) == 'table', 'water_lib missing')
   for name, span in pairs({ get_contiguous_water_subregion = { 41, 52 }, get_contiguous_subregion = { 55, 69 } }) do
      local fn = water_lib[name]
      assert(type(fn) == 'function', name .. ' missing')
      local dw = debug.getinfo(fn, 'S')
      assert(dw.short_src:find('water_lib', 1, true) and dw.linedefined == span[1] and dw.lastlinedefined == span[2],
         name .. ' is not the ACE body: ' .. tostring(dw.short_src) .. ':' .. tostring(dw.linedefined) .. '-' .. tostring(dw.lastlinedefined))
   end
   local csg_lib = require 'stonehearth.lib.csg.csg_lib'
   assert(type(csg_lib.get_contiguous_regions) == 'function', 'csg_lib.get_contiguous_regions missing')
   V409._deps.contiguous_regions = csg_lib.get_contiguous_regions
   local MPG = require 'lib.mp_gate'
   FT._aoc_v409 = true
   FT._aoc_v409_old = old

   -- Exact replica of :405-426; the ONLY change is the sub-region computation.
   FT._update_water_region = function(self)
      if MPG.latched() then _c.mp_stock = _c.mp_stock + 1; return old(self) end   -- SP-only, stock first
      _c.updates = _c.updates + 1
      if self._sv.water_entity then
         if not self._sv.water_entity:is_valid() then
            self._sv.water_entity = nil
            self:recheck_water_entity()
            return
         end
         self._sv.water_region = _water_subregion(self)
      else
         self._sv.water_region = nil
         self._aoc_v409_memo = nil
      end
      self.__saved_variables:mark_changed()

      if radiant.is_server then
         -- if there's no more water here, just destroy the trap?
         if not self._sv.water_region or self._sv.water_region:empty() then
            radiant.entities.destroy_entity(self._entity)
         else
            self:_recalc_effective_water_volume()
         end
      end
   end
end

-- V409CELL (gate v409_cell): synthetic lakes in local space, the local form
-- against the untouched stock function on the translated region; digest of the
-- resulting cubes must be identical, and a repeated identical input must be
-- served from the memo without a second decomposition.
local function _run_cell()
   local FT = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
   assert(rawget(FT, '_aoc_v409') == true, 'cell requires the fix installed')
   local water_lib = require 'stonehearth_ace.lib.water.water_lib'
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_deps = V409._deps
   V409._in_cell = true
   local ok, err = pcall(function()
      -- Both forms resolve the origin through the REAL terrain lookup (stock
      -- calls radiant.terrain directly), so the synthetic lakes are built at
      -- the real terrain height of the cell's x/z (batch60: lakes at a fixed
      -- y=40 gave stock=nil on every arm).
      local ORIGIN = radiant.terrain.get_point_on_terrain(Point3(17, 0, -11))
      assert(ORIGIN and ORIGIN.x == 17 and ORIGIN.z == -11, 'terrain point for the cell origin')
      local location = Point3(3, 40, -5)
      local ly = ORIGIN.y - location.y   -- local y of the water surface layer
      -- Cubes are given as x, dy, z, x2, dy2, z2 in world x/z and dy relative to ORIGIN.y.
      local function lcube(c)
         return Cube3(Point3(c[1] - location.x, ly + c[2], c[3] - location.z), Point3(c[4] - location.x, ly + c[5], c[6] - location.z))
      end
      local function local_lake(cubes)
         local r = Region3()
         for _, c in ipairs(cubes) do r:add_cube(lcube(c)) end
         return r
      end
      local function digest(region)
         if region == nil then return 'nil' end
         return _signature(region)
      end
      local function stock(region_local, origin, radius)
         return water_lib.get_contiguous_subregion(region_local:translated(location), origin, radius)
      end
      -- Lakes around ORIGIN (17, y, -11) in world x/z; every hole and gap lies
      -- inside the r=2 square (x 15..20, z -13..-8) without covering the origin.
      local lakes = {
         { name = 'flat', cubes = { { 3, 0, -25, 43, 1, 15 } } },
         { name = 'two_layers', cubes = { { 3, -1, -25, 43, 0, 15 }, { 8, 0, -17, 33, 1, 0 } } },
         { name = 'hole', cubes = { { 3, 0, -25, 43, 1, 15 } }, holes = { { 13, 0, -14, 16, 1, -12 } } },
         { name = 'disconnected', cubes = { { 3, 0, -25, 15, 1, 15 }, { 16, 0, -25, 43, 1, 15 } } },
         { name = 'island', cubes = { { 3, 0, -25, 43, 1, 15 } }, holes = { { 19, 0, -14, 21, 1, -12 } } },
      }
      local arms = 0
      for _, L in ipairs(lakes) do
         local r = local_lake(L.cubes)
         if L.holes then for _, h in ipairs(L.holes) do r:subtract_cube(lcube(h)) end end
         for _, radius in ipairs({ 2, 5 }) do
            local s = stock(r, ORIGIN, radius)
            local memo = {}
            local m, reused = V409._local_subregion(r, location, ORIGIN, radius, memo)
            arms = arms + 1
            check(s ~= nil and digest(s) == digest(m) and reused == false,
               string.format('arm%d: %s r=%d local==stock (stock=%s local=%s)', arms, L.name, radius, digest(s):sub(1, 40), digest(m):sub(1, 40)))
         end
      end
      -- Positive control: the flat lake must yield a real region, the disconnected one a region on the origin's side only.
      local flat = local_lake(lakes[1].cubes)
      local fr = V409._local_subregion(flat, location, ORIGIN, 3, {})
      check(fr ~= nil and fr:get_area() == 7 * 7 and fr:contains(ORIGIN), 'ctrl: flat lake r=3 -> 49 voxels containing the origin')
      local disc = local_lake(lakes[4].cubes)
      local dr = V409._local_subregion(disc, location, ORIGIN, 5, {})
      local sd = stock(disc, ORIGIN, 5)
      check(dr ~= nil and sd ~= nil and dr:get_area() == sd:get_area() and dr:get_area() < 11 * 11, 'ctrl: disconnected lake keeps only the origin side, same as stock')
      -- Height-only: identical local input twice -> the second call is served from the memo.
      local memo = {}
      local a1 = V409._local_subregion(flat, location, ORIGIN, 4, memo)
      local a2, reused2 = V409._local_subregion(flat, location, ORIGIN, 4, memo)
      check(a1 == a2 and reused2 == true and memo.reused == 1, 'height-only: identical local input reuses the previous region without decomposition')
      -- Geometry change inside the square -> a new build with a different digest; outside the square -> reuse.
      local changed = local_lake(lakes[1].cubes)
      changed:subtract_cube(lcube({ ORIGIN.x + 1, 0, ORIGIN.z + 1, ORIGIN.x + 2, 1, ORIGIN.z + 2 }))
      local a3, reused3 = V409._local_subregion(changed, location, ORIGIN, 4, memo)
      check(a3 ~= nil and reused3 == false and digest(a3) ~= digest(a1) and digest(a3) == digest(stock(changed, ORIGIN, 4)), 'geometry change inside the square -> rebuilt, equal to stock')
      local far = local_lake(lakes[1].cubes)
      far:subtract_cube(lcube({ 38, 0, 10, 39, 1, 11 }))
      local memo2 = {}
      V409._local_subregion(flat, location, ORIGIN, 4, memo2)
      local a4, reused4 = V409._local_subregion(far, location, ORIGIN, 4, memo2)
      check(a4 ~= nil and reused4 == true and digest(a4) == digest(stock(far, ORIGIN, 4)), 'geometry change outside the square -> reused and still equal to stock')
      -- Origin moved -> new key, new build. A thick slab keeps the neighbouring
      -- terrain point inside the lake even where the ground steps.
      local thick = local_lake({ { 3, -3, -25, 43, 4, 15 } })
      local memo3 = {}
      V409._local_subregion(thick, location, ORIGIN, 4, memo3)
      local origin2 = ORIGIN + Point3(1, 0, 0)
      local a5, reused5 = V409._local_subregion(thick, location, origin2, 4, memo3)
      check(a5 ~= nil and reused5 == false and digest(a5) == digest(stock(thick, origin2, 4)), 'origin change -> rebuilt, equal to stock')
   end)
   V409._deps = saved_deps
   V409._in_cell = false
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V409CELL %s arms=16 cell_clips=%d cell_reused=%d real_clips=%d%s', #fails == 0 and 'PASS' or 'FAIL',
      _c.cell_clips, _c.cell_reused, _c.local_clips, #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- V409PULSE (gate v409_pulse_cell, G-818 GO): a real water event in a
-- disposable correctness world. A small watertight pit is dug into flat
-- terrain and filled through the hydrology service; a real fish trap is placed
-- on the bank facing the water (ACE's own placement resolution finds the water
-- entity; an explicit set_water_entity is the fallback and is reported); then
-- water is added twice. The hydrology tick flags the changed water, the
-- water-signal tick fires the trap's registered change listener and
-- _update_water_region runs through the installed wrapper on a real pulse: a
-- height-only pulse (same block layers) is served from the memo, a
-- layer-adding pulse is rebuilt, and after every update the wrapper's region
-- must equal the untouched stock function on the same water entity. The first
-- real clip here is the bounded V409 DELIVERED #1 receipt; its provenance is
-- an automated correctness world, not play. The world is disposable: the pit
-- and the water stay, the trap is destroyed at the end.
local function _run_pulse_cell()
   local FT = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
   assert(rawget(FT, '_aoc_v409') == true, 'pulse cell requires the fix installed')
   local water_lib = require 'stonehearth_ace.lib.water.water_lib'
   local HY = stonehearth.hydrology
   assert(HY and type(HY.add_water) == 'function', 'hydrology service missing')
   local fails, notes = {}, {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local trap = nil
   local u0, c0, r0 = _c.updates, _c.local_clips, _c.reused
   local function finish()
      if trap and trap:is_valid() then pcall(function() radiant.entities.destroy_entity(trap) end) end
      log:always('V409PULSE %s arms=12 updates=%d clips=%d reused=%d %s%s', #fails == 0 and 'PASS' or 'FAIL',
         _c.updates - u0, _c.local_clips - c0, _c.reused - r0, table.concat(notes, ' '),
         #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   end
   local ok, err = pcall(function()
      local HALF, DEPTH = 3, 3
      local function terrain_y(x, z)
         local okp, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
         return (okp and p) and p.y or nil
      end
      -- Flat footprint (pit plus a two-block ring at one height) without water.
      local function flat_at(cx, cz)
         local y0 = terrain_y(cx, cz)
         if not y0 then return nil end
         for x = cx - HALF - 2, cx + HALF + 2 do
            for z = cz - HALF - 2, cz + HALF + 2 do
               if terrain_y(x, z) ~= y0 then return nil end
            end
         end
         for _, e in pairs(radiant.terrain.get_entities_at_point(Point3(cx, y0, cz)) or {}) do
            if e:get_component('stonehearth:water') then return nil end
         end
         return y0
      end
      local cx, cz, y0 = nil, nil, nil
      for _, off in ipairs({ { 0, 0 }, { 20, 0 }, { -20, 0 }, { 0, 20 }, { 0, -20 }, { 20, 20 }, { -20, -20 }, { 20, -20 }, { -20, 20 }, { 40, 0 }, { -40, 0 }, { 0, 40 }, { 0, -40 } }) do
         local x, z = 17 + off[1], -11 + off[2]
         local y = flat_at(x, z)
         if y then cx, cz, y0 = x, z, y; break end
      end
      assert(cx, 'no flat footprint found around the village')
      -- Dig: the terrain top block is y0-1; remove DEPTH layers below y0.
      local pit = Region3(Cube3(Point3(cx - HALF, y0 - DEPTH, cz - HALF), Point3(cx + HALF + 1, y0, cz + HALF + 1)))
      radiant.terrain.subtract_region(pit)
      check(not radiant.terrain.is_terrain(Point3(cx, y0 - 1, cz)) and radiant.terrain.is_terrain(Point3(cx, y0 - DEPTH - 1, cz)),
         string.format('arm1: pit dug at (%d..%d, %d..%d, %d..%d) with a solid floor', cx - HALF, cx + HALF, y0 - DEPTH, y0 - 1, cz - HALF, cz + HALF))
      notes[#notes + 1] = string.format('pit=%d,%d,%d half=%d depth=%d', cx, y0, cz, HALF, DEPTH)
      -- The fill, the anchor and the pulses run on later realtime ticks: the
      -- water-tight region follows the dig only at the end of a game loop
      -- (batch75: a synchronous fill was refused as bounded), and ACE's anchor
      -- setup resolves the water on its parent trace.
      local fill_pt = Point3(cx, y0 - DEPTH, cz)
      local layer = (2 * HALF + 1) * (2 * HALF + 1)
      local bank = Point3(cx, y0, cz + HALF + 1)   -- south bank; facing 0 looks toward -z, into the pit
      local origin = Point3(cx, y0, cz + HALF)
      local water, wc, ft = nil, nil, nil
      local function sig(r) return r and _signature(r) or 'nil' end
      local function stock_region() return water_lib.get_contiguous_water_subregion(ft._sv.water_entity, ft._sv.origin, ft._square_radius) end
      -- Parity on ONE input: the wrapper recomputes and stock is read in the same
      -- frame. The pit water keeps spreading block by block for a long time after a
      -- pulse (batch77: 53 listener updates in a minute, each a legitimate rebuild),
      -- so a result from the previous tick against the current region is not a
      -- comparison of the same input.
      local function parity(label)
         ft:_update_water_region()
         local mine, theirs = ft._sv.water_region, stock_region()
         check(mine ~= nil and not mine:empty() and sig(mine) == sig(theirs),
            string.format('%s: wrapper region == stock region on the same water state (wrapper=%s stock=%s)', label, sig(mine):sub(1, 60), sig(theirs):sub(1, 60)))
      end
      local step, waited, u_mark = 'fill', 0, 0
      local timer
      timer = radiant.set_realtime_interval('v409 pulse cell', 1000, function()
         waited = waited + 1
         local ok3, err3 = pcall(function()
            if step == 'fill' then
               if waited >= 2 then
                  -- 1.3 layers of the 7x7 floor; the service creates the body at the point.
                  local rest = HY:add_water(layer * 1.3, fill_pt)
                  water = HY:get_water_body_at(fill_pt)
                  wc = water and water:get_component('stonehearth:water')
                  local level = wc and wc:get_water_level() or -1
                  -- The level readout is informational (batch76: hydrology reported the floor
                  -- elevation while the region held every added block); the region is the proof.
                  check(water ~= nil and wc ~= nil and not wc:get_region():get():empty() and (tonumber(rest) or 0) < 1,
                     string.format('arm2: pit filled through hydrology (rest=%s level=%s)', tostring(rest), tostring(level)))
                  notes[#notes + 1] = string.format('water=%s level0=%.2f', tostring(water and water:get_id()), level)
                  if not water then error('no water body after the fill', 0) end
                  step = 'place'; waited = 0
               end
            elseif step == 'place' then
               if waited >= 2 then
                  -- The ANCHOR carries the component json (square_radius, timers, volumes);
                  -- the bare trap model does not (batch75: _json nil). ACE's placement
                  -- adds the component to the anchor exactly like this.
                  trap = radiant.entities.create_entity('stonehearth_ace:trapper:fish_trap_anchor', { owner = 'player_1' })
                  radiant.terrain.place_entity_at_exact_location(trap, bank, { force_iconic = false, facing = 0 })
                  ft = trap:get_component('stonehearth_ace:fish_trap') or trap:add_component('stonehearth_ace:fish_trap')
                  assert(ft and ft._sv, 'fish trap component (with saved variables) missing on the placed anchor')
                  notes[#notes + 1] = string.format('anchor=%d radius=%s', trap:get_id(), tostring(ft._square_radius))
                  step = 'water'; waited = 0
               end
            elseif step == 'water' then
               if not trap:is_valid() or ft._sv == nil then error('anchor destroyed during its setup (updates=' .. (_c.updates - u0) .. ')', 0) end
               if ft._sv.water_entity ~= nil or waited >= 6 then
                  local how = 'placement'
                  if ft._sv.water_entity == nil then
                     how = 'explicit'
                     ft:set_water_entity(water, origin, true)
                  end
                  notes[#notes + 1] = 'water_resolved=' .. how
                  check(ft._sv.water_entity == water, 'arm3: the trap resolved the pit water entity (' .. how .. ')')
                  step = 'first'; waited = 0
               end
            elseif step == 'first' then
               if _c.updates >= u0 + 1 or waited >= 10 then
                  check(_c.updates >= u0 + 1 and _c.local_clips >= c0 + 1 and ft._sv.water_region ~= nil and not ft._sv.water_region:empty(),
                     string.format('arm4: the first _update_water_region ran through the wrapper on the placed trap (updates=%d clips=%d)', _c.updates - u0, _c.local_clips - c0))
                  parity('arm5')
                  check(c0 == 0 and _c.local_clips >= 1, string.format('arm10: V409 DELIVERED #1 emitted by this boot (real clips before the cell=%d)', c0))
                  u_mark = _c.updates
                  HY:add_water(layer * 0.4, fill_pt, water)   -- +0.4 layer
                  step = 'pulseA'; waited = 0
               end
            elseif step == 'pulseA' or step == 'pulseB' then
               -- Judged 5 s after the pulse: the listener path must have run at least
               -- once (the spreading water never goes quiet within the window).
               if waited >= 5 then
                  local label = step == 'pulseA' and 'arm6: pulse A' or 'arm8: pulse B'
                  check(_c.updates > u_mark, string.format('%s reached the wrapper through the water-signal listener (updates=%d clips=%d reused=%d, %d s)',
                     label, _c.updates - u_mark, _c.local_clips - c0, _c.reused - r0, waited))
                  parity(step == 'pulseA' and 'arm7' or 'arm9')
                  if step == 'pulseA' then
                     u_mark = _c.updates
                     HY:add_water(layer * 0.8, fill_pt, water)   -- +0.8 layer
                     step = 'pulseB'; waited = 0
                  else
                     -- Identical repeated input in the same frame (no tick between): the
                     -- wrapper must serve it from the memo, no second decomposition.
                     local r1, cl1 = _c.reused, _c.local_clips
                     ft:_update_water_region()
                     check(_c.reused == r1 + 1 and _c.local_clips == cl1,
                        string.format('arm11: an identical repeated update is served from the memo (reused=%d clips=%d)', _c.reused - r0, _c.local_clips - c0))
                     parity('arm12')
                     notes[#notes + 1] = string.format('level_end=%.2f', wc:get_water_level())
                     step = 'done'
                  end
               end
            end
         end)
         if not ok3 then fails[#fails + 1] = 'kast: ' .. tostring(err3); step = 'done' end
         if step == 'done' then
            timer:destroy()
            finish()
         end
      end)
   end)
   if not ok then
      fails[#fails + 1] = 'kast: ' .. tostring(err)
      finish()
   end
end

function V409.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v409_fix', true) ~= true then
      log:always('PATCH v409_fix SKIPPED (kill switch mods.aoc.v409_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v409_fix SKIPPED (ACE not present; stock has no fish traps)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v409_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v409_fix INSTALLED (fish trap water region: local clip before translation, exact reuse on unchanged local input; K-squared/timers/loot stock)')
   pcall(function() require('lib.perf_counters').register('v409', _c) end)
   local want_cell = radiant.util.get_config('v409_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V409CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
   local want_pulse = radiant.util.get_config('v409_pulse_cell', false)
   if want_pulse == true or want_pulse == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_pulse_cell); if not okc then log:always('V409PULSE FAIL arms=12 err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V409
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 486c376f
