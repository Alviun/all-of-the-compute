--[[
   CR-346 client water census (gate cr346w_census, default off; client; read-only besides one harness-only view event).
   V-1045: after every real WaterRenderer:_update in the ordinary view (clip off, x-ray off), the stock pipeline (local
   region translated to world, Region3 copy through intersect_region_with_visible_volume, optimize, translated back) is
   recomputed beside the local form (one Region3 copy of the local region, optimize) and both are compared on native
   regions: point-set equality and the exact cube list (bounds and tags in iteration order).
   V-1046: around every real WaterfallRenderer:_update_flat_waterfall the outline geometry it builds (bounds, colour,
   parent) and whether its VFX gate was due are recorded; a call whose geometry equals the renderer's previous one while
   the gate was not due and the previous outline is still alive is a skippable rebuild.
   Two minutes after install it triggers stonehearth:visible_volume_changed once so every live water renderer updates.
   The wrappers keep the original calls, returns and errors. One CR346W row per minute.
]]

local CR346W = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346w'))
local Region3 = _radiant.csg.Region3
local _installed = false
local _c = { w_calls = 0, w_normal = 0, w_same_set = 0, w_diff_set = 0, w_same_cubes = 0, w_diff_cubes = 0, w_cubes = 0,
             f_calls = 0, f_built = 0, f_repeat = 0, f_repeat_skippable = 0, f_vfx_due = 0, forced = 0, faults = 0 }
CR346W.counters = _c

local function _cubes(region)
   local parts = {}
   for c in region:each_cube() do
      local tag = 0
      pcall(function() tag = c.tag or (c.get_tag and c:get_tag()) or 0 end)
      parts[#parts + 1] = string.format('%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%s', c.min.x, c.min.y, c.min.z, c.max.x, c.max.y, c.max.z, tostring(tag))
   end
   return table.concat(parts, ';'), #parts
end

local function _install()
   local WR = radiant.mods.require('stonehearth.renderers.water.water_renderer')
   local WF = radiant.mods.require('stonehearth.renderers.waterfall.waterfall_renderer')
   assert(type(WR) == 'table' and type(WR._update) == 'function', 'WaterRenderer._update missing')
   assert(type(WF) == 'table' and type(WF._update_flat_waterfall) == 'function' and type(WF._should_update_vfx) == 'function', 'WaterfallRenderer missing')
   local w_orig = WR._update
   WR._update = function(self, ...)
      local r = { w_orig(self, ...) }
      local ok = pcall(function()
         _c.w_calls = _c.w_calls + 1
         local sv = stonehearth.subterranean_view
         if not sv:is_ready() or sv.clip_enabled or sv.xray_mode then return end
         _c.w_normal = _c.w_normal + 1
         local location = radiant.entities.get_world_grid_location(self._entity)
         local data = self._datastore:get_data()
         local stock = data.region:get():translated(location)
         stock = sv:intersect_region_with_visible_volume(stock)
         stock:optimize('aoc cr346w stock')
         stock:translate(-location)
         local loc = Region3(data.region:get())
         loc:optimize('aoc cr346w local')
         if stock:equals(loc) then _c.w_same_set = _c.w_same_set + 1 else _c.w_diff_set = _c.w_diff_set + 1 end
         local a, n = _cubes(stock)
         local b = _cubes(loc)
         _c.w_cubes = _c.w_cubes + n
         if a == b then _c.w_same_cubes = _c.w_same_cubes + 1 else _c.w_diff_cubes = _c.w_diff_cubes + 1 end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return unpack(r)
   end
   local f_orig, gate_orig = WF._update_flat_waterfall, WF._should_update_vfx
   WF._should_update_vfx = function(self, ...)
      local v = gate_orig(self, ...)
      self._aoc_cr346_due = v
      return v
   end
   WF._update_flat_waterfall = function(self, data, ...)
      local prev_key, prev_node = self._aoc_cr346_key, self._outline_node
      self._aoc_cr346_due = nil
      local key
      local create = _radiant.client.create_region_outline_node
      local spy = function(parent, region, c1, c2, mat, n)
         pcall(function()
            local b = region:get_bounds()
            key = string.format('%s|%.17g,%.17g,%.17g,%.17g,%.17g,%.17g|%s|%s|%s', tostring(parent), b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z,
               tostring(c1), tostring(c2), tostring(mat))
         end)
         return create(parent, region, c1, c2, mat, n)
      end
      -- the spy is only installed when the slot accepts it; otherwise the call runs untouched and records no key
      local swapped = pcall(function() _radiant.client.create_region_outline_node = spy end)
      local r = { pcall(f_orig, self, data, ...) }
      if swapped then pcall(function() _radiant.client.create_region_outline_node = create end) end
      pcall(function()
         _c.f_calls = _c.f_calls + 1
         if self._aoc_cr346_due then _c.f_vfx_due = _c.f_vfx_due + 1 end
         if key then
            _c.f_built = _c.f_built + 1
            if key == prev_key then
               _c.f_repeat = _c.f_repeat + 1
               if not self._aoc_cr346_due and prev_node then _c.f_repeat_skippable = _c.f_repeat_skippable + 1 end
            end
         end
         self._aoc_cr346_key = key
      end)
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
   local t = 0
   radiant.set_realtime_interval('aoc cr346w census', 60000, function()
      t = t + 1
      if t == 2 then
         _c.forced = _c.forced + 1
         pcall(radiant.events.trigger, stonehearth.subterranean_view, 'stonehearth:visible_volume_changed')
      end
      log:always('CR346W w_calls=%d w_normal=%d w_same_set=%d w_diff_set=%d w_same_cubes=%d w_diff_cubes=%d w_cubes=%d f_calls=%d f_built=%d f_repeat=%d f_repeat_skippable=%d f_vfx_due=%d forced=%d faults=%d',
         _c.w_calls, _c.w_normal, _c.w_same_set, _c.w_diff_set, _c.w_same_cubes, _c.w_diff_cubes, _c.w_cubes, _c.f_calls, _c.f_built, _c.f_repeat,
         _c.f_repeat_skippable, _c.f_vfx_due, _c.forced, _c.faults)
   end)
end

function CR346W.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('cr346w_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346w_census %s', ok and 'INSTALLED (read-only: V-1045 water local region parity, V-1046 repeated waterfall outlines)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346W
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5be0a680
