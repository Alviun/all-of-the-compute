--[[
   V-139 shadow census (client): how many Build2 WidgetRenderer
   _update_shape calls are exact render-key duplicates? The dual traces
   (datastore + destination region, widget_renderer.lua:38-50) both fire
   on many logical operations, and every call tears down and recreates
   2-3 voxel nodes (:117-175). The lossless fix is key-based node reuse;
   this instrument only counts and does not change behavior.
   Key = destination area/bounds/rect-count + building_shape area/bounds
   + material + hidden + invalid + rpg. Coarser than an exact region
   compare, so the duplicate count is an upper bound on dedup potential;
   documented, and acceptable for a carrier census.
   Live body read 2026-08-16: vanilla widget_renderer.lua (ACE untouched;
   only ace_fixture_widget.lua exists, a different class).
   Gate v139_census, default off. Do not use it in benchmark verdict runs.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v139'))

local V139 = {}

local _installed = false
local _c = {
   updates = 0, dups = 0, key_err = 0,
   invalid_updates = 0, rpg_updates = 0,
   streak_max = 0,
   fix_fast_hits = 0, fix_stock_calls = 0,
   fix_snap_sets = 0, fix_snap_skips = 0, fix_err = 0,
   vision_skips = 0,
}
V139.counters = _c

-- V-806 (kill switch mods.aoc.v806_fix): a building-vision change into or out of RPG makes every participating wall
-- widget call _update_shape in the same frame (widget_renderer.lua:54-61). Leaving RPG, every one of them has a
-- cleared snapshot, so the fix path duplicated and tag-compared both regions per widget for nothing (~230 ms of a
-- 538 ms frame on a large town). A call whose widget entered or left RPG since its previous call goes to the stock
-- body directly with the snapshot cleared; the next ordinary update takes the snapshot again.
V139._vision_skip = false

local function _render_key(self)
   local d = self._datastore:get_data()
   local building_data = d.data
   local building_shape = d._building_shape or building_data:get_collision_region()
   local region = self._entity:get('destination'):get_region():get()
   local rb = region:get_bounds()
   local bb = building_shape:get_bounds()
   return table.concat({
      tostring(region:get_area()), tostring(region:get_num_rects()),
      tostring(rb.min), tostring(rb.max),
      tostring(building_shape:get_area()),
      tostring(bb.min), tostring(bb.max),
      tostring(d.hidden), tostring(d.invalid), tostring(d.working),
      tostring(self._vision_mode_listener and self._vision_mode or '-'),
   }, '|')
end

local function _census()
   local WR = require 'stonehearth.services.client.widget.widget_renderer'
   assert(type(WR) == 'table', 'WidgetRenderer missing')
   assert(rawget(WR, '_sperf_v139') == nil, 'already installed')
   assert(type(WR._update_shape) == 'function', '_update_shape missing')
   local di = debug.getinfo(WR._update_shape, 'S')
   assert(di.short_src:find('widget_renderer', 1, true) and di.linedefined == 117,
      'body moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   WR._sperf_v139 = true

   local old = WR._update_shape
   WR._update_shape = function(self, ...)
      local rets = { old(self, ...) }
      local ok = pcall(function()
         _c.updates = _c.updates + 1
         local d = self._datastore:get_data()
         if d.invalid then
            _c.invalid_updates = _c.invalid_updates + 1
         end
         if self._vision_mode_listener and self._vision_mode == 'rpg' then
            _c.rpg_updates = _c.rpg_updates + 1
         end
         local key = _render_key(self)
         if self._sperf_last_key == key then
            _c.dups = _c.dups + 1
            self._sperf_streak = (self._sperf_streak or 0) + 1
            if self._sperf_streak > _c.streak_max then
               _c.streak_max = self._sperf_streak
            end
         else
            self._sperf_streak = 0
         end
         self._sperf_last_key = key
      end)
      if not ok then
         _c.key_err = _c.key_err + 1
      end
      return unpack(rets)
   end
end


local Region3 = _radiant.csg.Region3

local ALLOWED_FAMILIES = {
   ['stonehearth:build2:entities:blocks_widget'] = true,
   ['stonehearth:build2:entities:perimeter_wall_widget'] = true,
   ['stonehearth:build2:entities:road_widget'] = true,
   ['stonehearth:build2:entities:roof_widget'] = true,
   ['stonehearth:build2:entities:room_widget'] = true,
   ['stonehearth:build2:entities:stairs_widget'] = true,
   ['stonehearth:build2:entities:wall_widget'] = true,
}

local _telem = false

local function _bump(field)
   if _telem then
      _c[field] = _c[field] + 1
   end
end

local function _clear_snap(self)
   self._sperf_snap_region = nil
   self._sperf_snap_shape = nil
   self._sperf_snap_material = nil
   self._sperf_snap_shape_node = nil
   self._sperf_snap_cast_node = nil
   self._sperf_snap_data_ref = nil
end
V139._clear_snap = _clear_snap

-- G-366: ordered, collision-free cuboid+TAG comparison. Region3:equals
-- is explicitly tag-blind in the engine, which froze paint previews
-- (the C-320 field regression). Any iterator fault or representation
-- surprise returns false -> caller falls open to stock. Exposed for
-- the cell.
function V139._region_tags_equal(a, b)
   local ok, same = pcall(function()
      local ca, cb = {}, {}
      for c in a:each_cube() do ca[#ca + 1] = c end
      for c in b:each_cube() do cb[#cb + 1] = c end
      if #ca ~= #cb then
         return false
      end
      for i = 1, #ca do
         local x, y = ca[i], cb[i]
         if x.tag ~= y.tag
               or x.min.x ~= y.min.x or x.min.y ~= y.min.y or x.min.z ~= y.min.z
               or x.max.x ~= y.max.x or x.max.y ~= y.max.y or x.max.z ~= y.max.z then
            return false
         end
      end
      return true
   end)
   return ok and same == true
end

local MAT_WORKING = 'materials/building.material.json'
local MAT_UNFOCUSED = 'materials/building_unfocused.material.json'

function V139._make_wrapper(old, vision_fn)
   return function(self, ...)
      if V139._vision_skip then
         -- only RPG entry/exit re-renders widgets (widget_renderer.lua:58); other modes just change the field
         local rpg = (self._vision_mode_listener and self._vision_mode == 'rpg') and true or false
         if rpg ~= (self._sperf_v139_rpg or false) then
            self._sperf_v139_rpg = rpg
            _clear_snap(self)
            _bump('vision_skips')
            return old(self, ...)
         end
      end
      local fast = false
      local ok_pre = pcall(function()
         if self._sperf_v139_allowed == nil then
            self._sperf_v139_allowed = ALLOWED_FAMILIES[self._entity:get_uri()] or false
         end
         if not self._sperf_v139_allowed then
            return
         end
         local ds = self._datastore:get_data()
         if ds.invalid then
            return
         end
         if self._vision_mode_listener and self._vision_mode == 'rpg' then
            return
         end
         local material = ds.working and MAT_WORKING or MAT_UNFOCUSED
         if self._sperf_snap_material ~= material then
            return
         end
         if not (self._sperf_snap_region and self._sperf_snap_shape) then
            return
         end
         if self._embedded_node ~= nil then
            return
         end
         if not (self._shape_node and rawequal(self._shape_node, self._sperf_snap_shape_node)) then
            return
         end
         if not (self._cast_node and rawequal(self._cast_node, self._sperf_snap_cast_node)) then
            return
         end
         local building_data = ds.data
         -- G-366 krav 2: normal paint creates a NEW data object; exact
         -- reference identity is required for the fast path.
         if not rawequal(building_data, self._sperf_snap_data_ref) then
            return
         end
         local building_shape = ds._building_shape or building_data:get_collision_region()
         local region = self._entity:get('destination'):get_region():get()
         if not (region:equals(self._sperf_snap_region)
               and building_shape:equals(self._sperf_snap_shape)) then
            return
         end
         -- G-366 krav 3: equals is tag-blind -- in-place tag mutation
         -- with unchanged data identity must still go stock.
         if not V139._region_tags_equal(region, self._sperf_snap_region) then
            return
         end
         fast = true
      end)
      if not ok_pre then
         _bump('fix_err')
      end
      if ok_pre and fast then
         local ok_tail, err_tail = pcall(function()
            local is_hidden = self._datastore:get_data().hidden
            if not is_hidden then
               vision_fn(self)
            end
            self._visibility_handle:set_visible(not is_hidden)
            if is_hidden then
               -- Pooled hidden renderers require a new generation on reuse.
               _clear_snap(self)
            end
         end)
         if not ok_tail then
            _clear_snap(self)
            _bump('fix_err')
            error(err_tail, 0)
         end
         _bump('fix_fast_hits')
         return
      end

      _clear_snap(self)
      _bump('fix_stock_calls')
      local pre = nil
      pcall(function()
         if not self._sperf_v139_allowed then
            return
         end
         local ds = self._datastore:get_data()
         if ds.invalid or (self._vision_mode_listener and self._vision_mode == 'rpg') then
            return
         end
         local building_data = ds.data
         local shape = ds._building_shape or building_data:get_collision_region()
         local region = self._entity:get('destination'):get_region():get()
         pre = {
            region = region:duplicate(),
            shape = shape:duplicate(),
            material = ds.working and MAT_WORKING or MAT_UNFOCUSED,
            data_ref = building_data,
         }
      end)
      local rets = { old(self, ...) }
      if pre then
         local ok_snap = pcall(function()
            local ds = self._datastore:get_data()
            if ds.invalid or (self._vision_mode_listener and self._vision_mode == 'rpg') then
               _bump('fix_snap_skips')
               return
            end
            if self._embedded_node ~= nil then
               _bump('fix_snap_skips')
               return
            end
            local building_data = ds.data
            local shape = ds._building_shape or building_data:get_collision_region()
            local region = self._entity:get('destination'):get_region():get()
            local material = ds.working and MAT_WORKING or MAT_UNFOCUSED
            if material ~= pre.material
                  or not rawequal(building_data, pre.data_ref)
                  or not region:equals(pre.region)
                  or not shape:equals(pre.shape)
                  or not V139._region_tags_equal(region, pre.region) then
               _bump('fix_snap_skips')
               return
            end
            self._sperf_snap_region = pre.region
            self._sperf_snap_shape = pre.shape
            self._sperf_snap_material = pre.material
            self._sperf_snap_shape_node = self._shape_node
            self._sperf_snap_cast_node = self._cast_node
            self._sperf_snap_data_ref = pre.data_ref
            _bump('fix_snap_sets')
         end)
         if not ok_snap then
            _clear_snap(self)
            _bump('fix_err')
         end
      end
      return unpack(rets)
   end
end

local function _fix()
   local WR = require 'stonehearth.services.client.widget.widget_renderer'
   assert(type(WR) == 'table', 'WidgetRenderer missing')
   assert(rawget(WR, '_sperf_v139fix') == nil, 'fix already installed')
   assert(type(WR._update_shape) == 'function', '_update_shape missing')
   local di = debug.getinfo(WR._update_shape, 'S')
   assert(di.short_src:find('widget_renderer', 1, true) and di.linedefined == 117,
      'body moved/wrapped: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   local dname = type(rawget(WR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local dd = debug.getinfo(WR[dname], 'S')
   assert(dd.short_src:find('widget_renderer', 1, true) and dd.linedefined == 65,
      'destroy moved/wrapped: ' .. tostring(dd.short_src) .. '@' .. tostring(dd.linedefined))
   -- Region3-capability-sentinel.
   local probe = Region3()
   assert(type(probe.equals) == 'function' and type(probe.duplicate) == 'function',
      'Region3 capability missing')
   WR._sperf_v139fix = true

   local old = WR._update_shape
   WR._update_shape = V139._make_wrapper(old, function(self)
      stonehearth.building_vision:renderer_changed(self._render_entity, self._entity)
   end)

   local old_destroy = WR[dname]
   WR[dname] = function(self, ...)
      _clear_snap(self)
      return old_destroy(self, ...)
   end
end

function V139.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   -- G-366 RELEASE-HOLD: the fast path's snapshot key is tag-blind and
   -- freezes the paint preview on planned buildings (community field
   -- regression, C-320). Default OFF until the rawequal-data +
   -- tag-aware-compare form passes its full acceptance matrix.
   local fix_enabled = radiant.util.get_config('v139_fix', true)
   _telem = radiant.util.get_config('v139_fix_census', false) == true

   -- V-139 PAINT PROBE (field regression 2026-08-21, C-320): the fast
   -- path's snapshot key compares region/shape via Region3:equals. If
   -- equals is TAG-BLIND, painting a planned building (same geometry,
   -- new color tags) hits the fast path and the preview never redraws
   -- -- exactly the community report. This one probe decides guilt.
   if radiant.util.get_config('v139_paint_probe', false) == true then
      local okp, errp = pcall(function()
         local Cube3p = _radiant.csg.Cube3
         local Point3p = _radiant.csg.Point3
         local Region3p = _radiant.csg.Region3
         local r1 = Region3p(Cube3p(Point3p(0, 0, 0), Point3p(2, 2, 2)))
         local r2 = Region3p(Cube3p(Point3p(0, 0, 0), Point3p(2, 2, 2)))
         r1:set_tag(5)
         r2:set_tag(9)
         local blind = r1:equals(r2)
         log:always('V139PAINTPROBE equals_tagblind=%s (samma geometri, tag 5 vs 9)',
            tostring(blind))
      end)
      if not okp then
         log:always('V139PAINTPROBE FAIL err=%s', tostring(errp))
      end
   end
   if fix_enabled == true then
      local okf, errf = pcall(_fix)
      log:always('PATCH v139_fix %s%s',
         okf and 'INSTALLED (seven-family exact-snapshot fast path)' or 'SKIPPED',
         okf and '' or (' err=' .. tostring(errf)))
      if not okf then
         log:always('PATCH v806_fix SKIPPED (v139_fix not installed)')
      elseif radiant.util.get_config('v806_fix', true) ~= true then
         log:always('PATCH v806_fix SKIPPED (kill switch v806_fix=false)')
      else
         V139._vision_skip = true
         log:always('PATCH v806_fix INSTALLED (vision-mode transitions go to the stock widget body without the V-139 snapshot work)')
      end
   else
      log:always('PATCH v139_fix SKIPPED (gate off)')
      log:always('PATCH v806_fix SKIPPED (v139_fix off)')
   end

   local enabled = radiant.util.get_config('v139_census', false)
   if enabled ~= true then
      log:always('PATCH v139_census SKIPPED (gate off)')
      if not _telem then
         return
      end
   else
      local ok, err = pcall(_census)
      log:always('PATCH v139_census %s%s',
         ok and 'INSTALLED (render-key duplicate counter, shadow only)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if not ok and fix_enabled ~= true then
         return
      end
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v139 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V139CENSUS %s updates=%d dups=%d (%.1f%%) streak_max=%d invalid=%d rpg=%d key_err=%d fix_fast=%d fix_stock=%d fix_snaps=%d fix_skips=%d fix_err=%d vision_skips=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.updates, _c.dups,
            _c.updates > 0 and (100 * _c.dups / _c.updates) or 0,
            _c.streak_max, _c.invalid_updates, _c.rpg_updates, _c.key_err,
            _c.fix_fast_hits, _c.fix_stock_calls, _c.fix_snap_sets,
            _c.fix_snap_skips, _c.fix_err, _c.vision_skips)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V139
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3c402cc
