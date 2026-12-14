--[[
   V-137 read-only census (gate v137_census, default OFF; client; no product change, no receipt).

   ACE's heatmap probe (_on_mouse_event, heatmap_service.lua:197-232) runs _update_tiles (:257-334) for every new
   brick: the whole (2r+1)^2 window, an entity cube query per cache miss in entity mode (:275-278, via
   _get_surrounding_items :411-424), a location sample per cache miss (:279-281; the ore map reads up to depth+1
   blocks per sample, ore_heatmap.lua:89-111), a min/max scan over all saved tiles (:260, :381-391), one
   current_probe_value write + mark per call (:284-287 / :319-322), quads and buffers; entity mode then highlights
   (:394-409). V-137's delivered phase (patches/v137_heatmap.lua, default on) owns seven of these slots; this census
   wraps NONE of them. It wraps only:
     - HeatmapService._update_tiles (scope, per-probe wall histogram, saved-tile growth, probe-value equality),
     - HeatmapService._is_entity_relevant and _get_location_heat_value (per-item relevance, location samples),
     - radiant.terrain.get_entities_in_cube (terrain.lua:232-244; counted inside the _update_tiles scope as tile
       queries and, outside it while a heatmap is shown, as other queries -- the highlight query plus anything
       else the client asks meanwhile),
     - V137._dep.hilight/unhilight (the delivered phase's highlight seam; counted while shown).
   Derived per probe from the same reads (labelled derived): min/max visits (0 when the delivered phase skips
   them for a builtin map), Region3 allocations (one per query when the delivered phase shares it, one per
   relevant item in stock), quads (window cells passing the shape test), ore block reads (exact for unsaturated
   samples, an upper bound for saturated ones), the stock highlight list length.
   Nothing writes the service, its settings, its saved tiles, its datastore or the render node.
]]

local V137C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v137c'))
local _installed = false

local H_FILE = 'services/client/heatmap/heatmap_service.lua'
local PINS = {
   _update_tiles = { H_FILE, 257, 334, '40e04b33:3622' },
   _is_entity_relevant = { H_FILE, 426, 441, '2ac66ea4:596' },
   _get_location_heat_value = { H_FILE, 455, 457, 'fb4ed54f:241' },
   get_entities_in_cube = { 'modules/terrain.lua', 232, 244, '2f4e1a7e:575' },
}
V137C.PINS = PINS
local WALL_EDGES_US = { 1000, 2000, 4000, 8000, 16000, 33000 }   -- buckets <1, <2, <4, <8, <16, <33, >=33 ms
V137C.WALL_EDGES_US = WALL_EDGES_US

local _c = { probes = 0, probes_entity = 0, probes_location = 0, probes_checker = 0, probes_builtin = 0,
             probes_circle = 0, tile_queries = 0, other_queries_shown = 0, samples = 0, sample_wall_us = 0,
             relevant_calls_tile = 0, relevant_true_tile = 0, relevant_calls_shown = 0, relevant_true_shown = 0,
             saved_before_sum = 0, saved_max = 0, new_tiles = 0, minmax_visits = 0, minmax_visits_hl_derived = 0,
             region3_allocs = 0, quads = 0,
             ore_samples = 0, ore_saturated = 0, ore_block_reads_min = 0, ore_block_reads_max = 0,
             probe_value_first = 0, probe_value_same = 0, probe_value_changed = 0,
             hilights = 0, unhilights = 0, hl_list_len_sum = 0, tiles_entered = 0, tiles_exited = 0,
             wall_us = 0, wall_max_us = 0, timed = 0,
             wall_b1 = 0, wall_b2 = 0, wall_b4 = 0, wall_b8 = 0, wall_b16 = 0, wall_b33 = 0, wall_bmax = 0, err = 0 }
V137C.counters = _c
local BUCKET_KEYS = { 'wall_b1', 'wall_b2', 'wall_b4', 'wall_b8', 'wall_b16', 'wall_b33', 'wall_bmax' }

local _st = { armed = false, depth = 0, builtin = false, owners = {}, ore_depth = nil }
V137C._st = _st

function V137C.body_hash(fn)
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

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:find('aoc/patches/', 1, true) then return 'aoc' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V137C.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V137C.body_hash(fn))
end
V137C._owner = _owner

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

local function _count(t)
   local k = 0
   if type(t) == 'table' then for _ in pairs(t) do k = k + 1 end end
   return k
end

-- The live service: shown while its render node exists (show :99, hide :129-132).
local function _shown()
   local ace = rawget(_G, 'stonehearth_ace')
   local svc = type(ace) == 'table' and rawget(ace, 'heatmap') or nil
   return type(svc) == 'table' and rawget(svc, '_heatmap_node') ~= nil
end
V137C._shown = _shown

-- Cells of the (2r+1)^2 window that pass the shape test (:269-270 and :304-305 together cover every cell once).
function V137C.window_cells(radius, shape)
   radius = tonumber(radius) or 0
   if shape ~= 'circle' then return (2 * radius + 1) * (2 * radius + 1) end
   local k = 0
   for dx = -radius, radius do
      for dz = -radius, radius do
         if math.sqrt(dx * dx + dz * dz) <= radius then k = k + 1 end
      end
   end
   return k
end

local function _ore_depth(settings)
   local depth = tonumber(rawget(settings, '_base_depth') or settings._base_depth)
   if not depth then return nil end
   local ok, bonus = pcall(function()
      return settings._town and settings._town:get_data().town_bonuses['stonehearth_ace:town_bonus:ore_detection']
   end)
   if ok and bonus then depth = depth * 2 end
   return depth
end

local function _bucket(us)
   for i, edge in ipairs(WALL_EDGES_US) do
      if us < edge then return BUCKET_KEYS[i] end
   end
   return BUCKET_KEYS[#BUCKET_KEYS]
end

local function _tiles_post(self, pre, t0, ...)
   local t1 = t0 and _now_us() or nil
   _st.depth = 0
   _st.builtin = false
   _c.tiles_exited = _c.tiles_exited + 1
   local ok = pcall(function()
      if t1 then
         local us = t1 - t0
         _c.timed = _c.timed + 1
         _c.wall_us = _c.wall_us + us
         if us > _c.wall_max_us then _c.wall_max_us = us end
         local b = _bucket(us)
         _c[b] = _c[b] + 1
      end
      local after = _count(rawget(self, '_saved_tiles'))
      _c.new_tiles = _c.new_tiles + math.max(0, after - pre.before)
      if after > _c.saved_max then _c.saved_max = after end
      -- min/max: :260 scans the tiles present at entry (observed size). The entity-mode highlight pass that
      -- _on_mouse_event runs next (:226-228) scans again at :400; its size is booked separately as derived.
      if not pre.minmax_skipped then
         _c.minmax_visits = _c.minmax_visits + pre.before
         if pre.entity then _c.minmax_visits_hl_derived = _c.minmax_visits_hl_derived + after end
      end
      local v1 = self._sv and self._sv.current_probe_value
      if pre.value0 == nil then _c.probe_value_first = _c.probe_value_first + 1
      elseif v1 == pre.value0 then _c.probe_value_same = _c.probe_value_same + 1
      else _c.probe_value_changed = _c.probe_value_changed + 1 end
   end)
   if not ok then _c.err = _c.err + 1 end
   return ...
end

-- The delivered phase shares one Region3 per _get_surrounding_items call for builtin maps
-- (v137_heatmap.lua:186-195); stock allocates one per relevant item (:420).
local function _builtin_now(self)
   if _st.depth > 0 then return _st.builtin end
   local svc = self
   if svc == nil then
      local ace = rawget(_G, 'stonehearth_ace')
      svc = type(ace) == 'table' and rawget(ace, 'heatmap') or nil
   end
   return type(svc) == 'table' and rawget(svc, '_sperf_v137_builtin') ~= nil
end

local function _wrap_tiles(f)
   return function(self, origin, ...)
      local pre = { before = 0 }
      local ok = pcall(function()
         local s = self._settings or {}
         pre.entity = s.valuation_mode == 'entity'
         pre.builtin = rawget(self, '_sperf_v137_builtin') ~= nil
         pre.minmax_skipped = pre.builtin   -- v137_heatmap.lua:140-146 returns nil,nil for builtin maps
         pre.before = _count(rawget(self, '_saved_tiles'))
         pre.value0 = self._sv and self._sv.current_probe_value
         _c.probes = _c.probes + 1
         if pre.entity then _c.probes_entity = _c.probes_entity + 1 else _c.probes_location = _c.probes_location + 1 end
         if s.checkerboard then _c.probes_checker = _c.probes_checker + 1 end
         if s.shape == 'circle' then _c.probes_circle = _c.probes_circle + 1 end
         if pre.builtin then _c.probes_builtin = _c.probes_builtin + 1 end
         _c.saved_before_sum = _c.saved_before_sum + pre.before
         _c.quads = _c.quads + V137C.window_cells(s.radius, s.shape)
         _c.hl_list_len_sum = _c.hl_list_len_sum + _count(rawget(self, '_hilighted_item_ids'))
         _st.ore_depth = (s.name == 'ore_heatmap') and _ore_depth(s) or nil
      end)
      if not ok then _c.err = _c.err + 1 end
      -- _update_tiles does not nest; set (not increment) so a thrown original cannot leave the scope open
      -- beyond the next probe (tiles_entered - tiles_exited records such calls)
      _st.depth = 1
      _st.builtin = pre.builtin == true
      _c.tiles_entered = _c.tiles_entered + 1
      return _tiles_post(self, pre, _now_us(), f(self, origin, ...))
   end
end

local function _sample_post(t0, ...)
   local t1 = t0 and _now_us() or nil
   local ok = pcall(function(...)
      _c.samples = _c.samples + 1
      if t1 then _c.sample_wall_us = _c.sample_wall_us + (t1 - t0) end
      local depth = _st.ore_depth
      if depth then
         _c.ore_samples = _c.ore_samples + 1
         local v = tonumber((...))
         -- ore_heatmap.lua:98-111: the loop runs depth+1 reads unless the count saturates at 3 (early break)
         if v and v >= 3 then
            _c.ore_saturated = _c.ore_saturated + 1
            _c.ore_block_reads_min = _c.ore_block_reads_min + 1
         else
            _c.ore_block_reads_min = _c.ore_block_reads_min + depth + 1
         end
         _c.ore_block_reads_max = _c.ore_block_reads_max + depth + 1
      end
   end, ...)
   if not ok then _c.err = _c.err + 1 end
   return ...
end

local function _wrap_sample(f)
   return function(self, item, ...)
      if _st.depth == 0 then return f(self, item, ...) end
      return _sample_post(_now_us(), f(self, item, ...))
   end
end

local function _relevant_post(tile, builtin, ...)
   if tile then
      _c.relevant_calls_tile = _c.relevant_calls_tile + 1
      if (...) then _c.relevant_true_tile = _c.relevant_true_tile + 1 end
   else
      _c.relevant_calls_shown = _c.relevant_calls_shown + 1
      if (...) then _c.relevant_true_shown = _c.relevant_true_shown + 1 end
   end
   if (...) and not builtin then _c.region3_allocs = _c.region3_allocs + 1 end
   return ...
end

local function _wrap_relevant(f)
   return function(self, item, raycast_origin, ...)
      if _st.depth > 0 then return _relevant_post(true, _st.builtin, f(self, item, raycast_origin, ...)) end
      if _shown() then return _relevant_post(false, _builtin_now(self), f(self, item, raycast_origin, ...)) end
      return f(self, item, raycast_origin, ...)
   end
end

local function _wrap_query(f)
   return function(cube, filter_fn, nav_grid_index, ...)
      local counted = false
      if _st.depth > 0 then
         _c.tile_queries = _c.tile_queries + 1
         counted = true
      elseif _shown() then
         _c.other_queries_shown = _c.other_queries_shown + 1
         counted = true
      end
      if counted and _builtin_now(nil) then _c.region3_allocs = _c.region3_allocs + 1 end
      return f(cube, filter_fn, nav_grid_index, ...)
   end
end

local function _wrap_hl(f, key)
   return function(...)
      if _shown() then _c[key] = _c[key] + 1 end
      return f(...)
   end
end

-- H: the live HeatmapService class; T: radiant.terrain; dep: V137._dep or nil (delivered phase absent).
function V137C.arm(H, T, dep)
   assert(type(H) == 'table', 'HeatmapService missing')
   assert(type(T) == 'table', 'radiant.terrain missing')
   assert(rawget(H, '_aoc_v137c') == nil, 'already installed')
   local slots = {
      { H, '_update_tiles', _wrap_tiles },
      { H, '_is_entity_relevant', _wrap_relevant },
      { H, '_get_location_heat_value', _wrap_sample },
      { T, 'get_entities_in_cube', _wrap_query },
   }
   for _, s in ipairs(slots) do
      local o, w = _owner(s[1][s[2]], PINS[s[2]])
      assert(o, s[2] .. ' foreign: ' .. tostring(w))
      _st.owners[s[2]] = o
   end
   local dep_ok = type(dep) == 'table' and type(dep.hilight) == 'function' and type(dep.unhilight) == 'function'
   rawset(H, '_aoc_v137c', true)
   for _, s in ipairs(slots) do
      s[1][s[2]] = s[3](s[1][s[2]])
   end
   if dep_ok then
      dep.hilight = _wrap_hl(dep.hilight, 'hilights')
      dep.unhilight = _wrap_hl(dep.unhilight, 'unhilights')
   end
   _st.owners.dep = dep_ok and 'v137' or 'absent'
   _st.armed = true
   return _st.owners
end

function V137C.is_armed() return _st.armed end

local function _summary(tag)
   log:always('V137CENSUS %s probes[all=%d entity=%d location=%d checker=%d circle=%d builtin=%d] queries[tile=%d other_shown=%d] samples[n=%d wall_us=%d ore=%d saturated=%d reads_min=%d reads_max=%d] relevant[tile=%d/%d shown=%d/%d] saved[before_sum=%d max=%d new=%d] minmax[tiles=%d hl_derived=%d] derived[region3=%d quads=%d] value[first=%d same=%d changed=%d] hl[on=%d off=%d list_sum=%d] wall_us[sum=%d max=%d timed=%d b1=%d b2=%d b4=%d b8=%d b16=%d b33=%d bmax=%d] tiles[in=%d out=%d] err=%d',
      tag, _c.probes, _c.probes_entity, _c.probes_location, _c.probes_checker, _c.probes_circle, _c.probes_builtin,
      _c.tile_queries, _c.other_queries_shown, _c.samples, _c.sample_wall_us, _c.ore_samples, _c.ore_saturated,
      _c.ore_block_reads_min, _c.ore_block_reads_max, _c.relevant_true_tile, _c.relevant_calls_tile,
      _c.relevant_true_shown, _c.relevant_calls_shown, _c.saved_before_sum, _c.saved_max, _c.new_tiles,
      _c.minmax_visits, _c.minmax_visits_hl_derived, _c.region3_allocs, _c.quads, _c.probe_value_first, _c.probe_value_same,
      _c.probe_value_changed, _c.hilights, _c.unhilights, _c.hl_list_len_sum, _c.wall_us, _c.wall_max_us, _c.timed,
      _c.wall_b1, _c.wall_b2, _c.wall_b4, _c.wall_b8, _c.wall_b16, _c.wall_b33, _c.wall_bmax, _c.tiles_entered,
      _c.tiles_exited, _c.err)
end
V137C._summary = _summary

function V137C.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v137_census', false) ~= true then
      log:always('PATCH v137_census SKIPPED (default off; census only)')
      return
   end
   local owners = {}
   local ok, err = pcall(function()
      local H = radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service')
      local V137 = require 'patches.v137_heatmap'
      local dep = rawget(H, '_sperf_v137') == true and V137._dep or nil
      owners = V137C.arm(H, radiant.terrain, dep)
   end)
   local parts = {}
   for k, v in pairs(owners) do parts[#parts + 1] = k .. '=' .. tostring(v) end
   table.sort(parts)
   log:always('PATCH v137_census %s', ok and ('INSTALLED (read-only: probes, tile/other queries, samples, relevance, saved-tile growth, derived min/max/Region3/quads/ore reads, probe-value equality, highlights, per-probe wall; ' .. table.concat(parts, ' ') .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v137c', _c) end)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v137 census summary', 60000, function()
      if done then return end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _summary(finished and 'FINAL' or 'SUMMARY')
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V137C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 68debc0a
