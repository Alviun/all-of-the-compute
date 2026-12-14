--[[
   V-1252 (gate v1252_fix, default on; kill switch mods.aoc.v1252_fix=false; server). The static scenario service
   reveals the map around every citizen once a real second (static_scenario_service.lua:69-80): a Region2 with one
   rectangle per citizen, clipped to the terrain, converted to the biome's feature grid, minus the region already
   revealed, and then an unconditional mark_changed(). AOC's V-150 (u3) already returns from reveal_region when that
   difference is empty, which spares the add and the mark; the region, the clipping, the conversion and the
   subtraction are still made every second. With V-150 on, the whole chain was 0.92 % of the server thread's work on
   the 105-citizen town (2026-11-20), nearly always to find nothing new.

   The revealed region only grows (reveal_region :117; clear_all_scenarios :129 empties it). The feature cells one
   citizen can reveal are an axis-aligned box that follows from its grid position alone: the rectangle
   [x - d, x + 1 + d) x [z - d, z + 1 + d) clipped to the terrain bounds, floor of the minimum and ceiling of the
   maximum over the feature size (biome.lua:158-174). The union stock converts is the union of those boxes, however
   its Region2 splits the rectangles. So once a stock round has run with a citizen in a box, that box is revealed for
   good, and a round in which every citizen stands in such a box reveals nothing: it is skipped before any region is
   built (stock's mark_changed of such a round hands the clients nothing new, and no client reads this datastore).
   Any citizen in a new box sends the round to stock, which is then remembered. Scenarios added later to cells
   already revealed stay dormant in stock too (only newly revealed cells are activated).

   The box arithmetic is checked against the game's own conversion on the first round of every service instance (a
   mismatch switches the module off for the session), the bodies it relies on are pinned, and the memory is dropped
   when the revealed region object, the biome, the reveal distance or the feature size changes. MP runs stock.
   One bounded `V1252 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1252'))
local _installed = false
local _on = false
local _c = { rounds = 0, skipped = 0, stock = 0, boxes = 0, resets = 0, off = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min
local BASE = 1048576      -- 2^20: two cell indices per key, each offset into 0..BASE-1
local OFFSET = 524288

-- service instance -> { region, biome, d, fs, covered = { [xkey] = { [zkey] = true } }, checked, off }
local _state = setmetatable({}, { __mode = 'k' })

local function _guard(fn, file, from, to, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- the feature box of a citizen at grid (x, z): fx0, fx1, fz0, fz1 (maxima exclusive), or nil when the clipped
-- rectangle is empty (it then reveals nothing)
function V.box(x, z, d, fs, bx0, bz0, bx1, bz1)
   local ax0, ax1 = max(x - d, bx0), min(x + 1 + d, bx1)
   local az0, az1 = max(z - d, bz0), min(z + 1 + d, bz1)
   if ax0 >= ax1 or az0 >= az1 then return nil end
   return floor(ax0 / fs), ceil(ax1 / fs), floor(az0 / fs), ceil(az1 / fs)
end

-- the same box through the game's own objects (the first-round check and the cell)
function V.game_box(service, x, z)
   local Point2, Rect2, Region2 = _radiant.csg.Point2, _radiant.csg.Rect2, _radiant.csg.Region2
   local region = Region2()
   region:add_cube(Rect2(Point2(x, z)):inflated(Point2(service._reveal_distance, service._reveal_distance)))
   local feature = service._biome:region_to_feature_space(service:_bound_region_by_terrain(region))
   if feature:empty() then return nil end
   local b = feature:get_bounds()
   return b.min.x, b.max.x, b.min.y, b.max.y
end

local function _terrain_bounds(service)
   local tc = service._terrain_component
   if tc:is_empty() then return nil end
   local b = tc:get_bounds()
   return b.min.x, b.min.z, b.max.x, b.max.z
end

local function _fresh(service, st, fs)
   st.region = service._sv._revealed_region
   st.biome = service._biome
   st.d = service._reveal_distance
   st.fs = fs
   st.covered = {}
end

-- the arithmetic against the game's conversion around one real position; false switches the module off
local function _self_check(service, st, x, z, fs, bx0, bz0, bx1, bz1)
   local d = service._reveal_distance
   for _, o in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { -1, -1 }, { fs - 1, 0 }, { 0, fs - 1 }, { -fs, fs }, { 7, -9 }, { bx0 - x, bz0 - z }, { bx1 - 1 - x, bz1 - 1 - z } }) do
      local px, pz = x + o[1], z + o[2]
      local a0, a1, a2, a3 = V.box(px, pz, d, fs, bx0, bz0, bx1, bz1)
      local g0, g1, g2, g3 = V.game_box(service, px, pz)
      if a0 ~= g0 or a1 ~= g1 or a2 ~= g2 or a3 ~= g3 then
         return false, string.format('at (%d, %d): %s,%s,%s,%s against the game\'s %s,%s,%s,%s', px, pz,
            tostring(a0), tostring(a1), tostring(a2), tostring(a3), tostring(g0), tostring(g1), tostring(g2), tostring(g3))
      end
   end
   return true
end

local _xs, _zs = {}, {}      -- the keys of the citizens of one round, reused

-- true when every citizen of the player stands in a box a stock round has already revealed
local function _all_covered(service, st, player_id)
   local population = stonehearth.population:get_population(player_id)
   if not population then return nil end
   local fs = service._biome:get_feature_block_size()
   if not rawequal(st.region, service._sv._revealed_region) or st.biome ~= service._biome
         or st.d ~= service._reveal_distance or st.fs ~= fs then
      if st.region ~= nil then _c.resets = _c.resets + 1 end
      _fresh(service, st, fs)
   end
   local bx0, bz0, bx1, bz1 = _terrain_bounds(service)
   if bx0 == nil then return nil end
   local d, covered = st.d, st.covered
   local n, all = 0, true
   local get_location = radiant.entities.get_world_grid_location
   for _, entity in population:get_citizens():each() do
      local location = get_location(entity)
      if location then
         local x, z = location.x, location.z
         if not st.checked then
            local ok, why = _self_check(service, st, x, z, fs, bx0, bz0, bx1, bz1)
            if not ok then
               st.off = true
               _c.off = _c.off + 1
               log:always('V1252 OFF for this session: the feature box does not match the game\'s %s', tostring(why))
               return nil
            end
            st.checked = true
         end
         local fx0, fx1, fz0, fz1 = V.box(x, z, d, fs, bx0, bz0, bx1, bz1)
         if fx0 ~= nil then
            local xk, zk = (fx0 + OFFSET) * BASE + fx1 + OFFSET, (fz0 + OFFSET) * BASE + fz1 + OFFSET
            n = n + 1
            _xs[n], _zs[n] = xk, zk
            local row = covered[xk]
            if not (row and row[zk]) then all = false end
         end
      end
   end
   for i = n + 1, #_xs do _xs[i], _zs[i] = nil, nil end
   return all, n
end

local function _remember(st, n)
   local covered = st.covered
   for i = 1, n do
      local row = covered[_xs[i]]
      if not row then
         row = {}
         covered[_xs[i]] = row
      end
      if not row[_zs[i]] then
         row[_zs[i]] = true
         _c.boxes = _c.boxes + 1
      end
   end
end

function V.set(on) _on = on == true end
function V.is_on() return _on end

function V.state()
   return { on = _on and 1 or 0, rounds = _c.rounds, skipped = _c.skipped, stock = _c.stock, boxes = _c.boxes,
            resets = _c.resets, off = _c.off, delivered = _c.delivered }
end

-- the cell's and the test's handle on one service's memory
function V._forget(service)
   _state[service] = nil
end

function V._reset()
   _installed, _on = false, false
   _state = setmetatable({}, { __mode = 'k' })
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1252_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1252_fix', true) == false then
      log:always('PATCH v1252_fix SKIPPED (kill switch mods.aoc.v1252_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local S = radiant.mods.require('stonehearth.services.server.static_scenario.static_scenario_service')
      local B = radiant.mods.require('stonehearth.services.server.world_generation.biome')
      assert(type(S) == 'table' and type(B) == 'table', 'the service or the biome class is missing')
      assert(rawget(S, '_aoc_v1252') == nil, 'already installed')
      _guard(S._reveal_around_entities, 'static_scenario_service', 144, 166, '_reveal_around_entities')
      -- reveal_region: the stock body, or AOC's own V-150 wrapper over it (its empty-delta return changes nothing here)
      local v150_stock = rawget(S, '_sperf_old_reveal_region')
      _guard(v150_stock or S.reveal_region, 'static_scenario_service', 83, 127, 'reveal_region')
      if v150_stock ~= nil then
         local d = debug.getinfo(S.reveal_region, 'S')
         assert(d.short_src:find('v150_wins', 1, true), 'reveal_region is wrapped by something else than V-150: ' .. tostring(d.short_src))
      end
      _guard(S._bound_region_by_terrain, 'static_scenario_service', 230, 233, '_bound_region_by_terrain')
      _guard(S._get_terrain_bounds, 'static_scenario_service', 236, 243, '_get_terrain_bounds')
      _guard(S.clear_all_scenarios, 'static_scenario_service', 129, 135, 'clear_all_scenarios')
      _guard(B.rect_to_feature_space, 'biome', 158, 174, 'rect_to_feature_space')
      _guard(B.region_to_feature_space, 'biome', 146, 156, 'region_to_feature_space')
      assert(type(B.get_feature_block_size) == 'function', 'get_feature_block_size missing')

      local stock_round, stock_clear = S._reveal_around_entities, S.clear_all_scenarios
      S._aoc_v1252 = { round = stock_round, clear = stock_clear }
      S._reveal_around_entities = function(self, player_id)
         if MPGate.latched() or not _on then
            return stock_round(self, player_id)
         end
         local st = _state[self]
         if not st then
            st = {}
            _state[self] = st
         end
         if st.off then
            return stock_round(self, player_id)
         end
         _c.rounds = _c.rounds + 1
         -- V301-EXEMPT: a failed read of the citizens sends the round to stock, which reports its own errors
         local okc, all, n = pcall(_all_covered, self, st, player_id)
         if okc and all == true then
            _c.skipped = _c.skipped + 1
            if _c.delivered == 0 and not V._cell_active and n > 0 then
               _c.delivered = 1
               log:always('V1252 DELIVERED #1 a scenario reveal round was skipped: all %d citizens stand where the map is already revealed', n)
            end
            return
         end
         _c.stock = _c.stock + 1
         stock_round(self, player_id)
         -- the round ran to its end: every box read above is revealed now
         if okc and all == false and not st.off then
            _remember(st, n)
         end
      end
      S.clear_all_scenarios = function(self)
         _state[self] = nil
         return stock_clear(self)
      end
   end)
   if not ok then
      log:always('PATCH v1252_fix SKIPPED err=%s', tostring(err))
      return
   end
   _on = true
   pcall(function() require('lib.perf_counters').register('v1252', _c) end)
   log:always('PATCH v1252_fix INSTALLED (a scenario reveal round is skipped when every citizen stands where the map is already revealed; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8daf72ff
