--[[
   V-549 (blue build contract G936; default on since 2026-09-27 under C-720 rule 1 after the cells_fix_20260927_123153 /
   cells_control_20260927_123603 pair, 8/8 each, 0 error blocks; kill switch mods.aoc.v549_fix=false):
   ChooseLocationOutsideTown's candidate loop (stock choose_location_outside_town.lua:140-222; ACE's mixed-in
   monkey_patches/ace_choose_location_outside_town.lua:122-204) yields only inside `if reachability_check_passed`.
   A run of failed topology tests therefore never returns control: ACE's all-unreachable search tests up to 700
   candidates in one resume, stock up to 204.

   Fix (the contract's exact move; the changed scheduling and shared-RNG interleaving were explicitly accepted by
   Alviun and are not claimed lossless): a pinned literal replica of the effective body in which the existing
   `_points_checked % MAX_POINTS_TO_CHECK_PER_LOOP` block and its post-yield destroyed check leave the reachability
   branch but stay after the found/destroyed terminal in the same candidate loop. No new yield between the topology
   test, _try_location and finalize. Every validity, water, underground, territory, callback and total-budget
   condition, and every RNG call and its order, is the shipped body's. No cache, timer, listener or _sv field.

   Guard: MPGate.latched() first delegates to the captured original; own switch; the effective body pinned by file +
   span + body hash (the ACE or the stock form, anything else SKIPPED); ACE's three limits read from the same constants
   with the same defaults and required to be positive integers; WeightedSet, the default RNG and the topology/terrain
   helpers checked before any write. The replica is never called under pcall: it yields from the search coroutine.

   Receipt: the first natural search that yields right after a failed reachability test (a resume the shipped body
   would not have had) logs `V549 DELIVERED #1`; searches while V549._cell_active is set count as cell_new_yields.
]]

local MPGate = require 'lib.mp_gate'

local V549 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v549'))
local _installed = false
local _c = { searches = 0, delegated_mp = 0, yields = 0, new_yields = 0, cell_new_yields = 0, max_per_resume = 0,
   delivered = 0 }
V549.counters = _c
V549._cell_active = false

local CLASS_PATH = 'stonehearth.services.server.game_master.controllers.util.choose_location_outside_town'
-- release-949 choose_location_outside_town.lua 8428B529706713C5C368251026C6E569E70BBD058FAB0756709F2334FCD5D495
-- ACE 0.9.6.22 monkey_patches/ace_choose_location_outside_town.lua 208FD3B2D2CD663508107AEF732AD463E53428897F08797EFBA5CFE5D9E6F376
local PINS = {
   ace = { 'ace_choose_location_outside_town.lua', 122, 204, '8407b89f:4208' },
   stock = { 'choose_location_outside_town.lua', 140, 222, '04afce8f:4134' },
}

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V549.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+%.lua)$') or s
end

-- 'ace' or 'stock' when fn is exactly one of the pinned bodies, nil plus the reason otherwise
function V549.identify(fn)
   if type(fn) ~= 'function' then return nil, '_try_finding_location missing' end
   local d = debug.getinfo(fn, 'S')
   local h, why = V549.body_hash(fn)
   for form, p in pairs(PINS) do
      if _basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] then
         if h == p[4] then return form end
         return nil, form .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4]
      end
   end
   return nil, 'unknown body ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _limit(v, default)
   if v == nil then v = default end
   assert(type(v) == 'number' and v >= 1 and v == math.floor(v), 'location_searcher limit not a positive integer: ' .. tostring(v))
   return v
end

-- The shipped module-level locals the body reads, rebuilt the way the identified module built them.
function V549.limits(form)
   if form == 'stock' then
      return { MAX_POINTS_TO_CHECK = 700, MAX_POINTS_TO_TRY_REACHABLE = 200, MAX_POINTS_TO_CHECK_PER_LOOP = 4 }
   end
   local c = stonehearth.constants.game_master.location_searcher
   assert(type(c) == 'table', 'constants.game_master.location_searcher missing')
   return {
      MAX_POINTS_TO_CHECK = _limit(c.MAX_POINTS_TO_CHECK, 700),
      MAX_POINTS_TO_TRY_REACHABLE = _limit(c.MAX_POINTS_TO_TRY_REACHABLE, 200),
      MAX_POINTS_TO_CHECK_PER_LOOP = _limit(c.MAX_POINTS_TO_CHECK_PER_LOOP, 4),
   }
end

local function _note_yield(reachability_check_passed, since)
   _c.yields = _c.yields + 1
   if since > _c.max_per_resume then _c.max_per_resume = since end
   if reachability_check_passed then return end
   if V549._cell_active then
      _c.cell_new_yields = _c.cell_new_yields + 1
      return
   end
   _c.new_yields = _c.new_yields + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V549 DELIVERED #1 location search paused after a failed reachability test (%d candidates in that resume; the shipped loop would have continued without yielding)', since)
   end
end

-- Literal replica of the identified _try_finding_location. K carries the module-level locals of the shipped module
-- (form, limits, WeightedSet, rng); the only change is the V-549 block after the reachability branch.
function V549._search(self, K)
   local Point2 = _radiant.csg.Point2
   local Point3 = _radiant.csg.Point3
   -- Calculate the region covering the area we want to generate in.
   local territory = self._sv.player_id and stonehearth.terrain:get_territory(self._sv.player_id) or stonehearth.terrain:get_total_territory()
   local territory_region = territory:get_region()
   local valid_points_region = territory_region:inflated(Point2(self._sv.max_range, self._sv.max_range)) - territory_region:inflated(Point2(self._sv.min_range, self._sv.min_range))

   -- Set up a timer to measure our perf.
   local perf_timer = radiant.create_perf_timer()
   perf_timer:start()
   local function stop_timer(perf_timer, result, num_points)
      if perf_timer:is_running() then
         local ms = perf_timer:stop()
         if ms > 200 then
            local error_str = string.format('choose_location_outside_town took %dms to complete. Perimeter points searched: %d. Result: %s', ms, num_points, result)
            self._log:always(error_str)
         end
      end
   end

   if not valid_points_region:empty() then
      -- Convert the region into a weighted set of cubes to pick from.
      local valid_cubes = K.WeightedSet(K.rng)
      for cube in valid_points_region:each_cube() do
         valid_cubes:add(cube, cube:get_area())
      end

      local reachability_check_location
      if self._sv.player_id then
         local town = stonehearth.town:get_town(self._sv.player_id)
         reachability_check_location = radiant.terrain.find_placement_point(town:get_landing_location(), 0, 10)
      else
         local hull = territory:get_convex_hull()
         if hull and #hull > 0 then
            reachability_check_location = radiant.terrain.get_point_on_terrain(Point3(hull[1].x, self._max_y, hull[1].y))
            reachability_check_location.y = reachability_check_location.y + 1  -- The point should be *on top* of the terrain.
         end
      end

      local max_points = math.min(valid_points_region:get_area(), K.MAX_POINTS_TO_CHECK)
      local point_with_reachable_check_remaining
      if K.form == 'ace' then
         point_with_reachable_check_remaining = reachability_check_location and (self._sv.ensure_reachable and max_points or K.MAX_POINTS_TO_TRY_REACHABLE) or 0
      else
         point_with_reachable_check_remaining = reachability_check_location and K.MAX_POINTS_TO_TRY_REACHABLE or 0
      end
      local since = 0
      while self._points_checked < max_points do
         self._points_checked = self._points_checked + 1
         since = since + 1

         local cube = valid_cubes:choose_random()
         local point = radiant.terrain.get_point_on_terrain(Point3(K.rng:get_int(cube.min.x, cube.max.x), self._max_y, K.rng:get_int(cube.min.y, cube.max.y)))

         local reachability_check_passed = true
         if point_with_reachable_check_remaining > 0 then
            reachability_check_passed = _radiant.sim.topology.are_strictly_connected(point, reachability_check_location, 0)
            point_with_reachable_check_remaining = point_with_reachable_check_remaining - 1
         end

         if reachability_check_passed then
            local camp_region = self:_get_camp_region(point)
            local found = self:_try_location(point, camp_region)
            if found or self._sv.destroyed then
               stop_timer(perf_timer, 'found a location', self._points_checked)
               self:destroy()
               return
            end
         end

         -- V-549: the pause boundary applies to every candidate, a failed reachability test included
         if self._points_checked % K.MAX_POINTS_TO_CHECK_PER_LOOP == 0 then
            _note_yield(reachability_check_passed, since)
            since = 0
            coroutine.yield()
            if self._sv.destroyed then
               return
            end
         end
      end
   end

   -- If the loop finished without returning, then we couldn't find a valid point.
   self._log:warning('all convex hull points searched. aborting camp placement.')
   stop_timer(perf_timer, 'aborting. all convex hull points searched.', self._points_checked)
   if self._sv.callback then
      self:_invoke_callback('abort')
   end
   self:destroy()
end

-- Wraps the live class (ACE's mixin has already landed on it); exposed for the offline test.
function V549._wrap(C, WeightedSet, rng)
   assert(type(C) == 'table', 'ChooseLocationOutsideTown class missing')
   assert(rawget(C, '_aoc_v549') == nil, 'already patched')
   local old = C._try_finding_location
   local form, why = V549.identify(old)
   assert(form, why)
   local K = V549.limits(form)
   K.form = form
   assert(type(WeightedSet) == 'table' and type(WeightedSet.add) == 'function' and type(WeightedSet.choose_random) == 'function', 'WeightedSet shape')
   assert(rng ~= nil and rng.get_int ~= nil, 'default rng shape')
   assert(type(_radiant.sim.topology.are_strictly_connected) == 'function', 'topology.are_strictly_connected missing')
   assert(type(radiant.terrain.get_point_on_terrain) == 'function' and type(radiant.terrain.find_placement_point) == 'function', 'terrain helpers missing')
   assert(type(radiant.create_perf_timer) == 'function', 'create_perf_timer missing')
   K.WeightedSet = WeightedSet
   K.rng = rng
   C._aoc_v549 = form
   C._try_finding_location = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self)
      end
      _c.searches = _c.searches + 1
      return V549._search(self, K)
   end
   return form, K
end

local function _install()
   local C = radiant.mods.require(CLASS_PATH)
   local WeightedSet = radiant.mods.require('stonehearth.lib.algorithms.weighted_set')
   local form, K = V549._wrap(C, WeightedSet, _radiant.math.get_default_rng())
   return form, K
end

function V549.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v549_fix', true) == false then
      log:always('PATCH v549_fix SKIPPED (kill switch mods.aoc.v549_fix=false)')
      return
   end
   local ok, form, K = pcall(_install)
   if ok then
      log:always('PATCH v549_fix INSTALLED (%s form, limits %d/%d/%d: location searches pause every %d candidates also after failed reachability tests; candidate order and tests unchanged; MP delegates to stock)',
         form, K.MAX_POINTS_TO_CHECK, K.MAX_POINTS_TO_TRY_REACHABLE, K.MAX_POINTS_TO_CHECK_PER_LOOP, K.MAX_POINTS_TO_CHECK_PER_LOOP)
      pcall(function() require('lib.perf_counters').register('v549', _c) end)
   else
      log:always('PATCH v549_fix SKIPPED err=%s', tostring(form))
   end
end

return V549
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fe4a7f0d
