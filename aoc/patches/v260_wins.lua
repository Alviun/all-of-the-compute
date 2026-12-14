--[[
   Sparse path-solution replay and overview-map fusion.

   Replay preserves entity-ID keys and deterministic order. Wildlife and mineral
   classification share one row-major pass only when call order and coordinates
   match; every other path uses the original implementation.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v260'))

local V260 = {}

local _installed = false
local _c = {
   z1_adds = 0,              -- all add_solved_cb calls
   z1_late_add_nonempty = 0, -- late subscribers with existing solutions
   z1_replayed = 0,          -- solutions offered when replay is enabled
   z1_accepted = 0,          -- solutions accepted by the client
   -- fused == memo_hits proves each saved pass was consumed. A fallback means
   -- mineral classification ran outside the expected call order.
   z3_fused = 0,
   z3_memo_hits = 0,
   z3_fallbacks = 0,
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- Count sparse entity-ID maps; the length operator is invalid for these keys.
local function _count(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

local function _z1_ipf_replay()
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   assert(type(IpfSearch) == 'table', 'IpfSearch class is missing')
   assert(type(IpfSearch.add_solved_cb) == 'function', 'add_solved_cb is missing')
   assert(type(IpfSearch._call_solved_cb) == 'function', '_call_solved_cb is missing')
   assert(type(IpfSearch._start_pathfinder) == 'function', '_start_pathfinder is missing')
   assert(rawget(IpfSearch, '_sperf_z1') == nil, 'already patched')
   IpfSearch._sperf_z1 = true

   -- Bind the config result locally; do not tail-call across the native bridge.
   local enabled = radiant.util.get_config('z1_ipf_replay', false)
   local fix_on = (enabled == true)

   IpfSearch.add_solved_cb = function(self, solved_cb)
      self._log:info("adding solved cb")

      -- Preserve ipf_search.lua:67-73 exactly.
      if not next(self._solved_cbs) and not self._search then
         self:_start_pathfinder()
      end

      self._solved_cbs[solved_cb] = solved_cb
      self._already_solved[solved_cb] = nil
      self._solved_cb_count = self._solved_cb_count + 1
      -- ------------------------------------------------------------------

      -- Record whether the sparse replay bug affected this subscriber.
      _c.z1_adds = _c.z1_adds + 1
      local pending = _count(self._solutions)
      if pending > 0 then
         _c.z1_late_add_nonempty = _c.z1_late_add_nonempty + 1
      end

      if not fix_on then
         -- Preserve the original sparse-map `ipairs` behavior (:75-80).
         for _, solution in ipairs(self._solutions) do
            if self:_call_solved_cb(solved_cb, solution) ~= false then
               self._already_solved[solved_cb] = true
               break
            end
         end
         return
      end

      -- Replay the sparse entity-ID map in deterministic key order.
      if pending > 0 then
         local ids = {}
         for id in pairs(self._solutions) do
            ids[#ids + 1] = id
         end
         table.sort(ids)
         for i = 1, #ids do
            local solution = self._solutions[ids[i]]
            if solution then
               _c.z1_replayed = _c.z1_replayed + 1
               if self:_call_solved_cb(solved_cb, solution) ~= false then
                  _c.z1_accepted = _c.z1_accepted + 1
                  self._already_solved[solved_cb] = true
                  break
               end
            end
         end
      end
   end

   log:always('z1 fix_on=%s (mods.aoc.z1_ipf_replay)', tostring(fix_on))
end

-- =========================================================================
-- Probe for native spatial-cache teardown. Restock search filters capture a
-- per-errand source entity and therefore cannot safely use a stable identity;
-- the cache must instead be retired with the search.
-- =========================================================================
local function _z2_teardown_api_probe()
   local sim = rawget(_radiant, 'sim')
   assert(sim ~= nil, '_radiant.sim is missing')

   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, kind = pcall(function()
      return type(sim.destroy_spatial_cache)
   end)
   local present = (ok and kind == 'function')

   log:always('V047PROBE destroy_spatial_cache present=%s type=%s',
      tostring(present), tostring(ok and kind or 'error'))

   -- Census neighboring functions so an alternate native API name is visible.
   local names = {}
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok2 = pcall(function()
      for k, v in pairs(sim) do
         local ks = tostring(k)
         if ks:find('cache') or ks:find('spatial') or ks:find('destroy') then
            names[#names + 1] = ks .. '=' .. type(v)
         end
      end
   end)
   if ok2 and #names > 0 then
      table.sort(names)
      log:always('V047PROBE simulation candidates: %s', table.concat(names, ' '))
   else
      log:always('V047PROBE could not enumerate _radiant.sim (%s)', tostring(ok2))
   end
end

-- =========================================================================
-- Fuse wildlife and mineral classification for the same overview cell while
-- preserving row-major addition order. Standalone or reordered calls fall back.
-- =========================================================================
local function _z3_overview_single_pass()
   local OverviewMap = radiant.mods.require('stonehearth.services.server.world_generation.overview_map')
   assert(type(OverviewMap) == 'table', 'OverviewMap class is missing')
   assert(type(OverviewMap._get_wildlife_density) == 'function', '_get_wildlife_density is missing')
   assert(type(OverviewMap._get_mineral_density) == 'function', '_get_mineral_density is missing')
   assert(type(OverviewMap._density_to_score) == 'function', '_density_to_score is missing')
   assert(rawget(OverviewMap, '_sperf_z3') == nil, 'already patched')
   OverviewMap._sperf_z3 = true

   local old_mineral = OverviewMap._get_mineral_density

   -- Preserve the mineral lookup table from overview_map.lua:212-216.
   local TERRAIN_VALUE = {
      mountains = 1,
      foothills = 0.4,
      plains = 0.1
   }

   OverviewMap._get_wildlife_density = function(self, i, j, elevation_map)
      local biome = self._biome
      local radius = self._radius
      local length = 2*radius+1
      local start_a, start_b, width, height = elevation_map:bound_block(i-radius, j-radius, length, length)

      local sum_w = 0
      local sum_m = 0
      -- Compute both sums in one row-major pass, preserving original order.
      for b = start_b, start_b+height-1 do
         for a = start_a, start_a+width-1 do
            local elevation = elevation_map:get(a, b)
            local terrain_type = biome:get_terrain_type(elevation)
            -- Wildlife calculation from :170-176.
            if terrain_type ~= 'plains' then
               sum_w = sum_w + 0.1
            end
            if terrain_type ~= 'mountains' then
               sum_w = sum_w + 1
            end
            -- Mineral calculation from :222.
            sum_m = sum_m + TERRAIN_VALUE[terrain_type]
         end
      end

      local cells = width*height
      -- The mineral helper consumes this memo; coordinates verify the pairing.
      rawset(self, '_sperf_z3_memo', { i = i, j = j, score = self:_density_to_score(sum_m / cells) })
      _c.z3_fused = _c.z3_fused + 1

      return self:_density_to_score(sum_w / cells)
   end

   OverviewMap._get_mineral_density = function(self, i, j, elevation_map)
      local memo = rawget(self, '_sperf_z3_memo')
      if memo ~= nil and memo.i == i and memo.j == j then
         rawset(self, '_sperf_z3_memo', nil)
         _c.z3_memo_hits = _c.z3_memo_hits + 1
         return memo.score
      end
      -- Unknown call order falls back to the original implementation.
      _c.z3_fallbacks = _c.z3_fallbacks + 1
      return old_mineral(self, i, j, elevation_map)
   end
end

function V260.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.26.0 bundle installing (%s)', tostring(ctx))
   local tg = require('lib.telemetry_gate').enabled()
   local z1_on = radiant.util.get_config('z1_ipf_replay', false) == true
   if z1_on or tg then
      _fix('z1_ipf_replay', _z1_ipf_replay)
   else
      log:always('PATCH z1_ipf_replay SKIPPED (quiet mode)')
   end
   if tg then
      _fix('z2_teardown_api_probe', _z2_teardown_api_probe)
   else
      log:always('PATCH z2_teardown_api_probe SKIPPED (quiet mode)')
   end
   _fix('z3_overview_single_pass', _z3_overview_single_pass)

   -- Publish this bundle's counters through the shared engine stream.
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v260', _c)
   end)
end

return V260
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b7fc08eb
