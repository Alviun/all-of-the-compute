--[[
   V-358 census (P13 green C; gate mods.aoc.v358_shadow, default OFF; read-only, server). A legacy FabricatorComponent
   whose blueprint has remove_blocked_destinations installs its own global water-tight delta trace
   (stonehearth/components/fabricator/fabricator_component.lua:1487-1489, 1494-1508); every delta wakes every such
   fabricator, which translates its whole region and intersects it with the delta (:1500-1504).

   Source fact behind the carrier question: the only first-party producer of remove_blocked_destinations = true is the
   legacy BuildService:_configure_terrain_slab (services/server/build/build_service.lua:1777-1780), reached from the
   legacy restore_terrain_command (:1720-1743) AFTER _create_terrain_slabs has created each slab's fabricator inside
   its command (:1745-1767 -> _create_blueprint :528-558 -> add_fabricator :469-503 -> start_project :268-283 ->
   _initialize_fabricator :368-409, which runs the :1487 test while the flag is still false). A live session therefore
   traces no new slab; the trace exists for a slab re-initialised on load (restore -> game_loaded,
   fabricator_component.lua:75-82) or re-fabricated by add_fabricator after the flag is set. The restore-terrain
   command the UI shows goes to Build2 (data/commands/restore_terrain/restore_terrain.json object
   stonehearth.building; building_service.lua:290-321), which creates no legacy fabricator.

   Census: a counting replica of _trace_terrain (pinned span + body hash) with stock's calls in stock's order,
   including the unread water_tight_region getter (:1496). In the delta callback the three stock statements run first
   and unchanged; the census then reads, under pcall and only read-only getters:
     - per callback: hit/miss, wall time of the stock work, delta and fabricator area/cubes;
     - a bounds prefilter shadow: the bounds of the live untranslated region shifted by the location against the
       bounds of the translated region (bounds_disagree, must stay 0), disjoint-AABB or empty rejections
       (prefilter_reject) and rejections stock would have hit (false_reject, must stay 0);
     - a central-dispatcher shadow: callbacks per distinct delta (game tick, delta bounds, area);
     - live tracing fabricators: a weak registry of fabricators whose _traces still holds the census trace.
   Nothing is skipped, reordered or cached. One owner per seam: v_gron_census's v358_census (the older counting
   replica) or any wrapper on the slot keeps this census out; the census sets the same _sperf_v358 marker so the older
   one stays out after it.
]]

local TXN = require 'lib.txn_install'

local V358 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v358c'))
local _installed = false
local _c = { traced = 0, callbacks = 0, hits = 0, misses = 0, wall_us = 0, wall_max_us = 0,
             delta_area = 0, delta_cubes = 0, fab_area = 0, fab_cubes = 0, fab_cubes_max = 0,
             distinct_deltas = 0, empty_fab = 0, empty_delta = 0, prefilter_reject = 0, false_reject = 0,
             bounds_disagree = 0, obs_err = 0 }
V358.counters = _c

local FAB_SRC = 'components/fabricator/fabricator_component.lua'
local PIN = { FAB_SRC, 1494, 1508, '50c15645:1119' }
V358.PIN = PIN

local _reg = setmetatable({}, { __mode = 'k' })
V358._reg = _reg
local _tick, _seen = nil, {}

function V358.body_hash(fn)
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
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V358.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V358._matches = _matches

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

local function _overlap(a, b)
   return a.min.x < b.max.x and b.min.x < a.max.x
      and a.min.y < b.max.y and b.min.y < a.max.y
      and a.min.z < b.max.z and b.min.z < a.max.z
end
V358._overlap = _overlap

local function _same_cube(a, b)
   return a.min.x == b.min.x and a.min.y == b.min.y and a.min.z == b.min.z
      and a.max.x == b.max.x and a.max.y == b.max.y and a.max.z == b.max.z
end

-- Read-only observation after stock's three statements of the callback.
local function _observe(self, delta_region, location, fabricator_region, hit, t0, t1)
   _c.callbacks = _c.callbacks + 1
   if hit then _c.hits = _c.hits + 1 else _c.misses = _c.misses + 1 end
   if t0 and t1 then
      local w = t1 - t0
      _c.wall_us = _c.wall_us + w
      if w > _c.wall_max_us then _c.wall_max_us = w end
   end
   local da, dc = delta_region:get_area(), delta_region:get_num_rects()
   local fa, fc = fabricator_region:get_area(), fabricator_region:get_num_rects()
   _c.delta_area = _c.delta_area + da
   _c.delta_cubes = _c.delta_cubes + dc
   _c.fab_area = _c.fab_area + fa
   _c.fab_cubes = _c.fab_cubes + fc
   if fc > _c.fab_cubes_max then _c.fab_cubes_max = fc end

   local db = delta_region:get_bounds()
   local reject
   if fa == 0 then
      _c.empty_fab = _c.empty_fab + 1
      reject = true
   elseif da == 0 then
      _c.empty_delta = _c.empty_delta + 1
      reject = true
   else
      -- the bounds a prefilter would read without translating the region
      local fb = fabricator_region:get_bounds()
      local ub = self._fabricator_rcs:get_region():get():get_bounds():translated(location)
      if not _same_cube(ub, fb) then _c.bounds_disagree = _c.bounds_disagree + 1 end
      reject = not _overlap(db, ub)
   end
   if reject then
      _c.prefilter_reject = _c.prefilter_reject + 1
      if hit then
         _c.false_reject = _c.false_reject + 1
         if _c.false_reject <= 3 then
            log:always('V358CENSUS FALSE_REJECT entity=%s delta_area=%d fab_area=%d', tostring(self._entity), da, fa)
         end
      end
   end

   local now = radiant.gamestate.now()
   if now ~= _tick then
      _tick = now
      _seen = {}
   end
   local key = tostring(db.min) .. '>' .. tostring(db.max) .. '#' .. tostring(da)
   if not _seen[key] then
      _seen[key] = true
      _c.distinct_deltas = _c.distinct_deltas + 1
   end
end
V358._observe = _observe

-- fabricator_component.lua:1494-1508; the additions are the counters, the clock reads and the registry entry.
local function _trace_terrain(self)
   _c.traced = _c.traced + 1
   local terrain_component = radiant.terrain.get_terrain_component()
   local water_tight_region = terrain_component:get_water_tight_region()

   local terrain_changed_trace = terrain_component:trace_water_tight_region_delta('hydrology service')
      :on_changed(function(delta_region)
            local t0 = _now_us()
            local location = radiant.entities.get_world_grid_location(self._entity)
            local fabricator_region = self._fabricator_rcs:get_region():get():translated(location)
            local hit = delta_region:intersects_region(fabricator_region)
            local t1 = _now_us()
            if not pcall(_observe, self, delta_region, location, fabricator_region, hit, t0, t1) then
               _c.obs_err = _c.obs_err + 1
            end
            if hit then
               self:_update_all_material_proxy_regions()
            end
         end)

   table.insert(self._traces, terrain_changed_trace)
   _reg[self] = terrain_changed_trace
end
V358.trace_terrain = _trace_terrain

-- Fabricators whose trace list still holds the census trace (FabricatorComponent:destroy sets _traces = nil,
-- clear_blueprint replaces it with {}; fabricator_component.lua:143-148, 307-310).
function V358.live()
   local n = 0
   for fab, trace in pairs(_reg) do
      local traces = rawget(fab, '_traces')
      if type(traces) == 'table' then
         for _, t in ipairs(traces) do
            if rawequal(t, trace) then n = n + 1; break end
         end
      end
   end
   return n
end

local function _install()
   return TXN.run('v358_shadow', function(t)
      local FC
      t:preflight(function()
         FC = radiant.mods.require('stonehearth.components.fabricator.fabricator_component')
         assert(type(FC) == 'table', 'FabricatorComponent missing')
         assert(rawget(FC, '_aoc_v358') == nil, 'already installed')
         assert(rawget(FC, '_sperf_v358') == nil, 'v_gron_census v358_census owns FabricatorComponent._trace_terrain; one owner per seam')
         local ok, why = _matches(rawget(FC, '_trace_terrain'), PIN)
         assert(ok, '_trace_terrain is not the pinned stock body: ' .. tostring(why))
         assert(type(FC._update_all_material_proxy_regions) == 'function', '_update_all_material_proxy_regions missing')
         assert(type(radiant.terrain.get_terrain_component) == 'function', 'radiant.terrain.get_terrain_component missing')
      end)
      t:mut(FC, '_trace_terrain', _trace_terrain)
      t:fault('after_trace_terrain')
      t:sentinel(FC, '_aoc_v358', true)
      t:sentinel(FC, '_sperf_v358', true)
      t:commit()
   end)
end

function V358.summary()
   return string.format('V358CENSUS SUMMARY traced=%d live=%d callbacks=%d distinct_deltas=%d hits=%d misses=%d wall_us=%d wall_max_us=%d delta_area=%d delta_cubes=%d fab_area=%d fab_cubes=%d fab_cubes_max=%d prefilter_reject=%d false_reject=%d bounds_disagree=%d empty_fab=%d empty_delta=%d obs_err=%d',
      _c.traced, V358.live(), _c.callbacks, _c.distinct_deltas, _c.hits, _c.misses, math.floor(_c.wall_us + 0.5), math.floor(_c.wall_max_us + 0.5),
      _c.delta_area, _c.delta_cubes, _c.fab_area, _c.fab_cubes, _c.fab_cubes_max, _c.prefilter_reject, _c.false_reject,
      _c.bounds_disagree, _c.empty_fab, _c.empty_delta, _c.obs_err)
end

function V358.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v358_shadow', false) ~= true then
      log:always('PATCH v358_shadow SKIPPED (default off; mods.aoc.v358_shadow=true enables the read-only census)')
      return
   end
   local ok, err = _install()
   if not ok then
      log:always('PATCH v358_shadow SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v358_shadow INSTALLED (read-only counting replica of FabricatorComponent._trace_terrain: live tracers, callbacks, hits, area/cubes, wall, bounds-prefilter and dispatcher shadows)')
   pcall(function() require('lib.perf_counters').register('v358c', _c) end)
   radiant.set_realtime_interval('aoc v358 census', 60000, function()
      if _c.traced > 0 then log:always('%s', V358.summary()) end
   end)
end

return V358
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fce5bcd8
