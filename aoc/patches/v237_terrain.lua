
local V237 = {}

local _installed = false
local _c = { counts_skipped = 0, region_ticks = 0,
             v289_hits = 0, v289_misses = 0,
             v1253_hits = 0, v1253_misses = 0, v1253_citizens = 0, v1253_cells = 0, v1253_delivered = 0, v1477_moved = 0 }
V237._cell_active = false

-- V-289 dep seam (cellability); defaults are the exact live calls.
V237._dep289 = {
   get_non_npc_populations = function() return stonehearth.population:get_non_npc_populations() end,
   get_world_grid_location = function(e) return radiant.entities.get_world_grid_location(e) end,
}
V237.counters = _c

local function _get_class()
   local TS = radiant.mods.require('stonehearth.services.server.terrain.terrain_service')
   assert(type(TS) == 'table', 'TerrainService saknas')
   return TS
end

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install_v237(TS)
   _guard(TS._update_terrain_counts, 'terrain_service', 466, 470, '_update_terrain_counts')
   V237._stock_counts = TS._update_terrain_counts
   TS._update_terrain_counts = function(self)
      _c.counts_skipped = _c.counts_skipped + 1
   end
end

local function _install_v243(TS)
   local csg_lib = radiant.mods.require('stonehearth.lib.csg.csg_lib')
   local Timer = radiant.mods.require('stonehearth.services.server.world_generation.timer')
   assert(type(csg_lib.are_equivalent_regions) == 'function', 'csg_lib-form okänd')
   assert(type(Timer.measure) == 'function', 'Timer-form okänd')
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('terrain'))

   _guard(TS._update_regions, 'terrain_service', 238, 290, '_update_regions')
   _guard(TS._calculate_visible_region_for_players, 'terrain_service', 337, 349,
      '_calculate_visible_region_for_players')
   _guard(TS._get_terrain_region, 'terrain_service', 293, 302, '_get_terrain_region')
   V237._stock_update_regions = TS._update_regions
   V237._stock_calc_players = TS._calculate_visible_region_for_players

   local Region2 = _radiant.csg.Region2

   -- V-289 (gate v289_fix, default ON via the 2026-08-21 campaign flip;
-- the V-289 post stays open in canon): the unclipped union's full
   -- input is source-bounded -- each entity region depends ONLY on the
   -- citizen's grid location plus the service-global _sight_radius
   -- (terrain_service.lua:_calculate_entity_visible_region: pt +
   -- self._sight_radius against a per-radius template cache). An input
   -- signature over exactly those values therefore proves the union
   -- unchanged; on a hit the cached union is reused read-only and only
   -- the terrain intersection is recomputed (terrain may change
   -- independently). Any signature failure clears the cache and falls
   -- open to the full rebuild.
   local v289_on = radiant.util.get_config('v289_fix', true) == true

   -- G-334 contract form: the signature is an element-wise,
   -- collision-free input VECTOR (per-entity key player_id#entity_id ->
   -- exact grid coords, plus count and sight radius), never a sorted
   -- concatenated string. Equality is field-by-field; the count makes
   -- key-set equality total, and iteration order cannot matter.
   -- G-339: ONE enumeration. The signature vector and the union are
   -- built from the SAME captured first-party list, so a foreign or
   -- unstable iterator can never pair snapshot A with union B (the
   -- next A would then falsely hit B). The capture returns both.
   local function _capture(self)
      local vec = { n = 0, r = self._sight_radius }
      local list = {}
      local pops = V237._dep289.get_non_npc_populations()
      for player_id, pop in pairs(pops) do
         for _, entity in pop:get_citizens():each() do
            local loc = V237._dep289.get_world_grid_location(entity)
            local key = tostring(player_id) .. '#' .. tostring(entity:get_id())
            vec[key] = loc and { x = loc.x, y = loc.y, z = loc.z } or false
            vec.n = vec.n + 1
            list[#list + 1] = entity
         end
      end
      return vec, list
   end
   local function _vec_equal(a, b)
      if type(a) ~= 'table' or type(b) ~= 'table' then
         return false
      end
      if a.n ~= b.n or a.r ~= b.r then
         return false
      end
      for k, v in pairs(a) do
         if k ~= 'n' and k ~= 'r' then
            local w = b[k]
            if w == nil then
               return false
            end
            if v == false or w == false then
               if v ~= w then
                  return false
               end
            elseif v.x ~= w.x or v.y ~= w.y or v.z ~= w.z then
               return false
            end
         end
      end
      return true
   end
   V237._v289_vec_equal = _vec_equal

   -- V-1253 (gate v1253_fix, default on; kill switch mods.aoc.v1253_fix=false). V-289's signature above is every citizen's exact grid position, so in a town where anyone walks the union
   -- is rebuilt at every update from one region per citizen, and the capture makes a table and a key text per
   -- citizen: 1.09 % of the server thread's work on the 105-citizen town (2026-11-20). V-707 measured that a
   -- signature of projected cells hardly ever hits either (Ottoman, 0.95 % of the calls), so this path does not
   -- depend on hits. A citizen's region is one fixed shape per sight radius moved to
   -- pt:project_onto_quantized_xz_plane(VISIBILITY_STEP_SIZE) (terrain_service.lua:390-419): every citizen of one
   -- quantized cell has the same region, and adding a region twice adds nothing. So the union is built from ONE
   -- citizen per occupied cell, the first in stock's own enumeration order, through the pinned stock function. The
   -- cell set (the engine's own quantization, in two tables the service instance keeps and swaps: no table or text
   -- per update) is also the signature for the rare update in which no cell was entered or left. One enumeration
   -- feeds the set and the union (G-339). Measured on the 105-citizen town (2026-11-20): 810 us per call against
   -- 1 066 us through V-289's path, 105 citizens in 80 cells, the same region as the stock function. Off, or when
   -- the pinned body moved: V-289's path.
   -- terrain_service.lua:16 reads the step from stonehearth's own config (mods.stonehearth.visibility_step_size); a
   -- different step here would group citizens the stock function puts in different cells (V-1477)
   local STEP = radiant.util.get_global_config('mods.stonehearth.visibility_step_size', 8)
   local KEY = 4194304
   -- V-1477 (kill switch mods.aoc.v1477_fix, default on): the pinned stock function returns its radius shape moved to
   -- the citizen's quantized cell (:390-419), so a cell's region is the first cell's region moved by the difference of
   -- the two cells the capture already projected; one stock call per rebuild instead of one per cell, without a second
   -- location read and projection per cell. Off: one stock call per cell as before.
   local Point2 = _radiant.csg.Point2
   local v1477_live = radiant.util.get_config('v1477_fix', true) ~= false
   V237._v1477_set = function(on) v1477_live = on == true end
   V237._v1477_live = function() return v1477_live end
   local _qx, _qy = {}, {}
   local v1253_live = false
   V237._v1253 = { on = false, pinned = false, why = 'kill switch' }
   do
      local okPin, errPin = pcall(_guard, TS._calculate_entity_visible_region, 'terrain_service', 390, 419, '_calculate_entity_visible_region')
      V237._v1253.pinned = okPin
      if not okPin then V237._v1253.why = tostring(errPin) end
      if okPin and radiant.util.get_config('v1253_fix', true) == true then
         v1253_live = true
         V237._v1253.on, V237._v1253.why = true, ''
      end
   end
   local _list = {}
   -- fills `cells` with the quantized cells citizens stand in and _list with the first citizen of every cell;
   -- returns the citizens in the world and the cells counted
   local function _capture_cells(cells)
      for k in pairs(cells) do cells[k] = nil end
      local located, count = 0, 0
      local get_location = V237._dep289.get_world_grid_location
      for _, pop in pairs(V237._dep289.get_non_npc_populations()) do
         for _, entity in pop:get_citizens():each() do
            local loc = get_location(entity)
            if loc then
               located = located + 1
               local q = loc:project_onto_quantized_xz_plane(STEP)
               local key = (q.x + 2097152) * KEY + (q.y + 2097152)
               if not cells[key] then
                  cells[key] = true
                  count = count + 1
                  _list[count] = entity
                  _qx[count], _qy[count] = q.x, q.y
               end
            end
         end
      end
      for i = count + 1, #_list do _list[i] = nil end
      return located, count
   end
   -- at run time (the measurement and the cells); never without the pin
   V237._v1253_set = function(on) v1253_live = on == true and V237._v1253.pinned == true end
   V237._v1253_live = function() return v1253_live end

   TS._calculate_visible_region_for_players = function(self)
      if v1253_live then
         -- the instance's own state (rawget: a table that reads through to the live service must not share it)
         local st = rawget(self, '_aoc1253')
         if not st then
            st = { a = {}, b = {} }
            rawset(self, '_aoc1253', st)
         end
         local cur = (st.cells == st.a) and st.b or st.a
         -- V301-EXEMPT: a failed capture forgets the cache and falls to the older paths below
         local okC, n, count = pcall(_capture_cells, cur)
         if okC then
            local prev = st.cells
            local same = st.union ~= nil and prev ~= nil and st.count == count and st.radius == self._sight_radius
            if same then
               for key in pairs(cur) do
                  if not prev[key] then
                     same = false
                     break
                  end
               end
            end
            if same then
               _c.v1253_hits = _c.v1253_hits + 1
               local terrain_region = self:_get_terrain_region()
               return st.union:intersect_region(terrain_region), terrain_region
            end
            local visible_region = Region2()
            if v1477_live and count > 0 then
               local base = self:_calculate_entity_visible_region(_list[1])
               visible_region:add_region(base)
               local x1, y1 = _qx[1], _qy[1]
               for i = 2, count do
                  visible_region:add_region(base:translated(Point2(_qx[i] - x1, _qy[i] - y1)))
               end
               _c.v1477_moved = _c.v1477_moved + count - 1
            else
               for i = 1, count do
                  visible_region:add_region(self:_calculate_entity_visible_region(_list[i]))
               end
            end
            st.cells, st.count, st.radius, st.union = cur, count, self._sight_radius, visible_region
            _c.v1253_misses = _c.v1253_misses + 1
            _c.v1253_citizens = _c.v1253_citizens + n
            _c.v1253_cells = _c.v1253_cells + count
            if count < n and _c.v1253_delivered == 0 and not V237._cell_active then
               _c.v1253_delivered = 1
               local log1253 = require('lib.quiet_log').wrap(radiant.log.create_logger('v1253'))
               log1253:always('V1253 DELIVERED #1 the visible region was built from %d cells of %d blocks for %d citizens', count, STEP, n)
            end
            local terrain_region = self:_get_terrain_region()
            return visible_region:intersect_region(terrain_region), terrain_region
         end
         st.cells, st.union = nil, nil
      end
      if v289_on then
         -- V301-EXEMPT: a failed capture clears the cache and falls
         -- open to the stock rebuild below.
         local okSig, vec, list = pcall(_capture, self)
         if okSig and vec ~= nil and self._sperf_v289_union ~= nil
               and _vec_equal(vec, self._sperf_v289_vec) then
            _c.v289_hits = _c.v289_hits + 1
            local terrain_region = self:_get_terrain_region()
            return self._sperf_v289_union:intersect_region(terrain_region), terrain_region
         end
         if okSig and vec ~= nil and type(list) == 'table' then
            -- Union from the SAME captured list as the signature.
            local visible_region = Region2()
            for _, entity in ipairs(list) do
               visible_region:add_region(self:_calculate_entity_visible_region(entity))
            end
            self._sperf_v289_vec = vec
            self._sperf_v289_union = visible_region
            _c.v289_misses = _c.v289_misses + 1
            local terrain_region = self:_get_terrain_region()
            return visible_region:intersect_region(terrain_region), terrain_region
         end
         -- Capture failed: clear the cache and run pure stock.
         self._sperf_v289_vec = nil
         self._sperf_v289_union = nil
         _c.v289_misses = _c.v289_misses + 1
         local visible_region = Region2()
         local player_pops = stonehearth.population:get_non_npc_populations()
         for _, pop in pairs(player_pops) do
            for _, entity in pop:get_citizens():each() do
               visible_region:add_region(self:_calculate_entity_visible_region(entity))
            end
         end
         local terrain_region = self:_get_terrain_region()
         return visible_region:intersect_region(terrain_region), terrain_region
      end

      local visible_region = Region2()

      local player_pops = stonehearth.population:get_non_npc_populations()
      for player_id, pop in pairs(player_pops) do
         local citizens = pop:get_citizens()
         for _, entity in citizens:each() do
            visible_region:add_region(self:_calculate_entity_visible_region(entity))
         end
      end

      local terrain_region = self:_get_terrain_region()
      return visible_region:intersect_region(terrain_region), terrain_region
   end

   TS._update_regions = function(self)
      _c.region_ticks = _c.region_ticks + 1
      local old_visible_region, new_visible_region
      local explored_region_boxed, explored_region, unexplored_region
      local player_visible_region, terrain_region = self:_calculate_visible_region_for_players()

      for player_id, visible_region_boxed in pairs(self._sv._visible_regions) do
         explored_region_boxed = self:get_explored_region(player_id)
         old_visible_region = visible_region_boxed:get()

         if self._enable_full_vision or not self._sv._fow_enabled[player_id] then
            new_visible_region = terrain_region
         else
            new_visible_region = player_visible_region
         end

         -- are_equivalent_regions asserts that equal-area regions share their first rect's tag; a joining player whose
         -- fog of war ACE turns off switches from the sight union to the terrain bounds (another tag), and on a fully
         -- visible world the areas match, so stock threw here (2026-11-01 MP join). Differing tags mean changed.
         local okEq, same = pcall(csg_lib.are_equivalent_regions, old_visible_region, new_visible_region)
         if not (okEq and same) then
            visible_region_boxed:modify(function(region2)
                  region2:copy_region(new_visible_region)
               end)

            explored_region = explored_region_boxed:get()
            unexplored_region = new_visible_region - explored_region

            if not unexplored_region:empty() then
               explored_region_boxed:modify(function(region2)
                     region2:add_unique_region(unexplored_region)

                     local num_rects_before = region2:get_num_rects()
                     local optimized

                     local seconds = Timer.measure(function()
                           optimized = region2:optimize_by_oct_tree('unexplored region', 64)
                        end)

                     local num_rects_after = region2:get_num_rects()

                     radiant.set_performance_counter('explored_region:num_rects', num_rects_after)

                     if optimized then
                        log:info('%s explored region optimization time: %.3fs, num rects before and after: %d to %d',
                           player_id, seconds, num_rects_before, num_rects_after)

                        -- performance counters standardize on milliseconds
                        radiant.set_performance_counter('explored_region:last_optimization_time', seconds*1000, "time")
                     end
                  end)
            end
         end
      end

      self.__saved_variables:mark_changed()
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v237 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V237COUNTERS %s counts_skipped=%d region_ticks=%d',
         finished and 'FINAL' or 'SUMMARY', _c.counts_skipped, _c.region_ticks)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local TS = _get_class()
   local csg_lib = radiant.mods.require('stonehearth.lib.csg.csg_lib')

   if V237._stock_counts then
      local n = { calls = 0 }
      local fake = setmetatable({
         _terrain_component = { get_tiles = function() n.calls = n.calls + 1; return {} end },
      }, { __index = TS })
      fake:_update_terrain_counts()
      local fixed_calls = n.calls
      V237._stock_counts(fake)
      k.counts_dead = (fixed_calls == 0 and n.calls == 1) and 1 or 0
   end

   if V237._stock_calc_players then
      local svc = stonehearth.terrain
      assert(svc, 'stonehearth.terrain saknas')
      local fake = setmetatable({}, { __index = svc })
      local vis_old = V237._stock_calc_players(fake)
      local vis_new, terr = fake:_calculate_visible_region_for_players()
      k.calc_parity = (csg_lib.are_equivalent_regions(vis_old, vis_new)
         and terr ~= nil
         and csg_lib.are_equivalent_regions(terr, svc:_get_terrain_region())) and 1 or 0

      local n = { fetch = 0 }
      local stock_fetch = svc._get_terrain_region
      local counting = setmetatable({}, { __index = svc })
      counting._get_terrain_region = function(self)
         n.fetch = n.fetch + 1
         return stock_fetch(self)
      end
      counting:_calculate_visible_region_for_players()
      local new_fetches = n.fetch
      n.fetch = 0
      V237._stock_calc_players(counting)
      counting:_get_terrain_region()
      k.single_fetch = (new_fetches == 1 and n.fetch == 2) and 1 or 0
   end
end

--[[
   V289CELL (gate v289_cell; requires v243_fix + v289_fix on), G-334
   hardened form: fake populations through the dep seam, REAL Region2
   objects, DISTINCT region per citizen and EXACT region equality via
   two-way subtraction (never area alone). Legs: 0/1/50/100 citizens,
   reversed iteration order still hits, nil-location round-trip, move/
   radius miss, terrain change under a hit tracks exactly, player-ID
   separation, vector mutant (a one-coordinate diff must break
   equality) and throwing dep fail-open. FoW/2P/load/F5 remain matrix
   residuals per G-334.
]]
local function _run_v289_cell(TS, clog)
   assert(type(TS._calculate_visible_region_for_players) == 'function', 'v243 saknas')
   local Region2 = _radiant.csg.Region2
   local Rect2 = _radiant.csg.Rect2
   local Point2 = _radiant.csg.Point2
   local fails = {}
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end
   local function regions_exact(a, b)
      local same = false
      local okr = pcall(function()
         local d1 = a - b
         local d2 = b - a
         same = d1:empty() and d2:empty()
      end)
      return okr and same
   end
   local saved_pop = V237._dep289.get_non_npc_populations
   local saved_loc = V237._dep289.get_world_grid_location
   local ok, err = pcall(function()
      local builds = 0
      local locs = {}
      local citizens = {}
      local reversed = false
      local function set_citizens(n)
         citizens = {}
         locs = {}
         for i = 1, n do
            local id = 100 + i
            citizens[i] = { get_id = function() return id end }
            locs[id] = { x = i, y = 0, z = 2 * i }
         end
      end
      -- G-339 instability mutant state: when alt_mode is on, every
      -- each() invocation flips between citizen set A and set B.
      local alt_mode = false
      local alt_calls = 0
      local altA = {}
      local altB = {}
      local fake_pop = { get_citizens = function()
         return { each = function()
            local src = citizens
            if alt_mode then
               alt_calls = alt_calls + 1
               src = (alt_calls % 2 == 1) and altA or altB
            end
            local order = {}
            for i = 1, #src do
               order[i] = reversed and src[#src - i + 1] or src[i]
            end
            local i = 0
            return function()
               i = i + 1
               if order[i] then return i, order[i] end
            end
         end }
      end }
      local pops = { p1 = fake_pop }
      V237._dep289.get_non_npc_populations = function() return pops end
      V237._dep289.get_world_grid_location = function(e) return locs[e:get_id()] end

      -- Terrain must CONTAIN the citizen rects (ids 101.. map to
      -- x 10..1004): empty intersections would make every equality leg
      -- trivially true (first smoke caught exactly that).
      local terrain = Region2()
      terrain:add_cube(Rect2(Point2(-500, -500), Point2(1200, 500)))
      local fake = {
         _sight_radius = 8,
         _get_terrain_region = function() return terrain end,
         -- Distinct region per citizen (G-334): a dropped or duplicated
         -- member changes the union GEOMETRY, not only its area.
         _calculate_entity_visible_region = function(_, e)
            builds = builds + 1
            local id = e:get_id() - 100
            local r = Region2()
            r:add_cube(Rect2(Point2(id * 10, 0), Point2(id * 10 + 4, 4)))
            return r
         end,
      }
      local live = TS._calculate_visible_region_for_players

      -- LEG GROUP: 0/1/50/100 citizens -- miss then exact-equal hit.
      for _, n in ipairs({ 0, 1, 50, 100 }) do
         set_citizens(n)
         fake._sperf_v289_vec = nil
         fake._sperf_v289_union = nil
         builds = 0
         local m0 = _c.v289_misses
         local r1 = live(fake)
         check(builds == n and _c.v289_misses == m0 + 1, n .. ':miss_bygger_' .. n)
         local h0 = _c.v289_hits
         local r2 = live(fake)
         check(builds == n and _c.v289_hits == h0 + 1, n .. ':hit_0_builds')
         check(regions_exact(r1, r2), n .. ':exakt_regionslikhet')
      end

      -- Reversed iteration order must still HIT (order-free vector).
      set_citizens(50)
      fake._sperf_v289_vec = nil
      fake._sperf_v289_union = nil
      live(fake)
      reversed = true
      local h1 = _c.v289_hits
      live(fake)
      check(_c.v289_hits == h1 + 1, 'omordning:hit')
      reversed = false

      -- nil location: nil==nil hits; an appearing location misses.
      set_citizens(2)
      locs[101] = nil
      fake._sperf_v289_vec = nil
      fake._sperf_v289_union = nil
      live(fake)
      local h2 = _c.v289_hits
      live(fake)
      check(_c.v289_hits == h2 + 1, 'nil_loc:hit_pa_nil')
      locs[101] = { x = 9, y = 0, z = 9 }
      local m1 = _c.v289_misses
      live(fake)
      check(_c.v289_misses == m1 + 1, 'nil_loc:dyker_upp_missar')

      -- Move/teleport and radius miss.
      locs[102] = { x = 77, y = 0, z = 77 }
      local m2 = _c.v289_misses
      live(fake)
      check(_c.v289_misses == m2 + 1, 'flytt:rebuild')
      fake._sight_radius = 9
      local m3 = _c.v289_misses
      live(fake)
      check(_c.v289_misses == m3 + 1, 'radie:rebuild')

      -- Terrain change UNDER a hit: identical citizen input still hits
      -- while the result tracks the NEW terrain exactly. The shrunken
      -- terrain clips citizen 1's rect (x 10..14) to x 10..12 while
      -- citizen 2's vanishes -- a real geometric difference.
      local hA = _c.v289_hits
      local rA = live(fake)
      check(_c.v289_hits == hA + 1, 'terrain:pre_hit')
      check(rA:get_area() > 0, 'terrain:pre_resultat_ickTomt')
      terrain = Region2()
      terrain:add_cube(Rect2(Point2(10, 0), Point2(13, 3)))
      local hB = _c.v289_hits
      local rB = live(fake)
      check(_c.v289_hits == hB + 1, 'terrain:hit_trots_terrangbyte')
      check(not regions_exact(rA, rB), 'terrain:resultat_foljer_terrangen')

      -- Player-ID separation: same citizens under ANOTHER player key
      -- must MISS (collision-free key includes the player id).
      terrain = Region2()
      terrain:add_cube(Rect2(Point2(-500, -500), Point2(1200, 500)))
      set_citizens(2)
      fake._sperf_v289_vec = nil
      fake._sperf_v289_union = nil
      live(fake)
      pops = { p2 = fake_pop }
      local m4 = _c.v289_misses
      live(fake)
      check(_c.v289_misses == m4 + 1, 'playerid:annan_agare_missar')
      pops = { p1 = fake_pop }

      -- G-339 mutant: alternating A/B iterator. With single-capture the
      -- signature can never pair with ANOTHER enumeration's union, so
      -- instability yields zero false hits and the A-result reproduces
      -- exactly. (The old double-enumeration form would have cached
      -- vec(A)/union(B) and false-hit on the next A.)
      set_citizens(0)
      locs[101] = { x = 1, y = 0, z = 2 }
      locs[102] = { x = 2, y = 0, z = 4 }
      local ca = { get_id = function() return 101 end }
      local cb = { get_id = function() return 102 end }
      altA = { ca }
      altB = { cb }
      fake._sperf_v289_vec = nil
      fake._sperf_v289_union = nil
      alt_mode = true
      alt_calls = 0
      local hAlt = _c.v289_hits
      local mAlt = _c.v289_misses
      local ra1 = live(fake)
      local rb1 = live(fake)
      local ra2 = live(fake)
      alt_mode = false
      check(_c.v289_hits == hAlt and _c.v289_misses == mAlt + 3,
         'instabil_iterator:noll_falska_hits')
      check(regions_exact(ra1, ra2), 'instabil_iterator:A_reproduceras_exakt')
      check(not regions_exact(ra1, rb1), 'instabil_iterator:A_och_B_skiljer')

      -- Vector mutant: one changed coordinate MUST break equality
      -- (false-positive equality is the dangerous direction).
      local va = { n = 1, r = 8, ['p1#101'] = { x = 1, y = 0, z = 2 } }
      local vb = { n = 1, r = 8, ['p1#101'] = { x = 1, y = 0, z = 3 } }
      local vc = { n = 1, r = 8, ['p1#101'] = { x = 1, y = 0, z = 2 } }
      check(V237._v289_vec_equal(va, vc) and not V237._v289_vec_equal(va, vb),
         'mutant:koordinatdiff_bryter_likhet')

      -- Throwing dep fails open and clears the cache. Citizens must be
      -- non-empty or the throwing lookup is never reached (the alt legs
      -- left an empty list -- first run caught exactly that).
      set_citizens(2)
      V237._dep289.get_world_grid_location = function() error('boom') end
      local m5 = _c.v289_misses
      live(fake)
      check(_c.v289_misses == m5 + 1 and fake._sperf_v289_vec == nil,
         'depfel:fail-open_cache_rensad')
   end)
   V237._dep289.get_non_npc_populations = saved_pop
   V237._dep289.get_world_grid_location = saved_loc
   if not ok then error(err) end
   clog:always('V289CELL %s legs=%d mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL', legs,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V237.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v237'))
   local TS_ok, TS = pcall(_get_class)
   if not TS_ok then
      log:always('PATCH v237_fix SKIPPED err=%s', tostring(TS))
      return
   end

   if radiant.util.get_config('v237_fix', true) == true then
      local ok, err = pcall(_install_v237, TS)
      log:always('PATCH v237_fix %s%s',
         ok and 'INSTALLED (dead tile-count tick removed)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v237_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v243_fix', true) == true then
      local ok, err = pcall(_install_v243, TS)
      log:always('PATCH v243_fix %s%s',
         ok and 'INSTALLED (terrain region reused per FOW tick)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v243_fix SKIPPED (kill switch)')
   end

   -- V-1253 lives inside v243's replica of _calculate_visible_region_for_players
   if radiant.util.get_config('v1253_fix', true) ~= true then
      log:always('PATCH v1253_fix SKIPPED (kill switch mods.aoc.v1253_fix=false)')
   elseif type(V237._v1253) == 'table' and V237._v1253.on == true then
      log:always('PATCH v1253_fix INSTALLED (inside v243: the visible region is built from one citizen per occupied cell of 8 blocks)')
   else
      log:always('PATCH v1253_fix SKIPPED err=%s', type(V237._v1253) == 'table' and tostring(V237._v1253.why) or 'v243 is not installed')
   end
   -- V-1477 lives inside V-1253's rebuild
   if radiant.util.get_config('v1477_fix', true) == false then
      log:always('PATCH v1477_fix SKIPPED (kill switch mods.aoc.v1477_fix=false)')
   elseif type(V237._v1253) == 'table' and V237._v1253.on == true then
      log:always('PATCH v1477_fix INSTALLED (inside v1253: one stock region per rebuild, the other cells moved from it)')
      -- the live switch (lib/live_switch.lua) drives V-1477's own run-time flag
      if type(V237._v1477_set) == 'function' then
         pcall(function() require('lib.live_switch').register('v1477_fix', V237._v1477_live(), V237._v1477_set) end)
      end
   else
      log:always('PATCH v1477_fix SKIPPED (needs v1253_fix)')
   end

   if radiant.util.get_config('v237_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v289_cell', false) == true then
      -- the cell measures V-289's own signature path, which V-1253 stands in front of
      if V237._v1253_set then V237._v1253_set(false) end
      local okc, errc = pcall(_run_v289_cell, TS, log)
      if V237._v1253_set then V237._v1253_set(true) end
      if not okc then
         log:always('V289CELL FAIL err=%s', tostring(errc))
      end
   end

   if radiant.util.get_config('v237_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v237_nonce', 'none'))
      radiant.set_realtime_timer('v237 cell start', 25000, function()
         local k = { counts_dead = -1, calc_parity = -1, single_fetch = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V237CELL korfel: %s', tostring(errc))
         end
         log:always('V237CELL RESULT nonce=%s schema=1 counts_dead=%d calc_parity=%d single_fetch=%d err=%d',
            nonce, k.counts_dead, k.calc_parity, k.single_fetch, k.err)
      end)
   end
end

return V237
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cb5c5bcf
