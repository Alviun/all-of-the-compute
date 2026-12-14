--[[
   V-1102 A mining zone's terrain cut is not rewritten when it has not changed (gate v1102_fix, default on; kill switch
   mods.aoc.v1102_fix=false; client; ACE only).

   ACE's MiningZoneRenderer:_update (monkey_patches/ace_mining_zone_renderer.lua 17-59) rewrote its boxed terrain-cut
   region on every call: in HUD mode with a copy of the designated region (ordinary mining only shrinks the
   destination, so the copy is usually the same), outside HUD mode with a clear (also when already empty). Each write
   is a native change notice that walks the old and new bounds and marks the touched terrain tiles for a new mesh.
   The replica skips the copy when the boxed value has exactly the new structure (the engine's point-set check, then
   the cube list in iteration order with tags) and the clear when the box is already empty; add_terrain_cut, the
   outline nodes, the selection flag and their order are untouched (CR-346: a new registration applies the box's
   current value itself). A comparison that faults counts as different: the region is written as before.
   One bounded receipt the first time an unchanged cut is kept.
]]

local TIG = require 'patches.thought_icon_guard'
local Point3 = _radiant.csg.Point3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1102'))
local _installed = false
local _c = { updates = 0, kept = 0, copied = 0, clear_kept = 0, cleared = 0, faults = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'stonehearth_ace/monkey_patches/ace_mining_zone_renderer.lua', 17, 59, '779678fa:2640' }
local _delivered = false

local function _tag(c)
   local t = 0
   pcall(function() t = c.tag or (c.get_tag and c:get_tag()) or 0 end)
   return t
end

-- the same points, and the same cubes in the same iteration order with the same tags
function V._same(a, b)
   if not a:equals(b) then return false end
   local flat, n = {}, 0
   for c in a:each_cube() do
      local mn, mx = c.min, c.max
      flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6], flat[n + 7] = mn.x, mn.y, mn.z, mx.x, mx.y, mx.z, _tag(c)
      n = n + 7
   end
   local i = 0
   for c in b:each_cube() do
      if i >= n then return false end
      local mn, mx = c.min, c.max
      if flat[i + 1] ~= mn.x or flat[i + 2] ~= mn.y or flat[i + 3] ~= mn.z or flat[i + 4] ~= mx.x or flat[i + 5] ~= mx.y or flat[i + 6] ~= mx.z
            or flat[i + 7] ~= _tag(c) then
         return false
      end
      i = i + 7
   end
   return i == n
end
local function same(a, b)
   local ok, r = pcall(V._same, a, b)
   if not ok then _c.faults = _c.faults + 1 end
   return ok and r == true
end

-- ace_mining_zone_renderer.lua 17-59; only the two marked tests differ
function V._update(orig)
   return function(self)
      _c.updates = _c.updates + 1
      self:_destroy_outline_node()

      if not self:_in_hud_mode() then
         if not self._boxed_region:get():empty() then
            _c.cleared = _c.cleared + 1
            self._boxed_region:modify(function(cursor)
                  cursor:clear()
               end)
         else
            _c.clear_kept = _c.clear_kept + 1
         end
         return
      end

      -- Believe it or not, doing this in the initializer isn't correct, as
      -- apparently the root might not exist (on load!)
      -- This is basically free, though, so just set the cut on every update.
      _radiant.renderer.add_terrain_cut(self._boxed_region)

      local location = radiant.entities.get_world_grid_location(self._entity)
      local data = self._datastore:get_data()
      local working_region = data.region:get():translated(location)
      local completed = radiant.terrain.clip_region(working_region)

      -- V-1102: an unchanged cut is not rewritten (a new registration pushes the current value itself)
      if not same(self._boxed_region:get(), working_region) then
         _c.copied = _c.copied + 1
         self._boxed_region:modify(function(cursor)
               cursor:copy_region(working_region)
            end)
      else
         _c.kept = _c.kept + 1
         if not _delivered and not V._cell_active then
            _delivered = true
            pcall(function() log:always('V1102 DELIVERED #1 a mining zone kept its unchanged terrain cut instead of writing it again') end)
         end
      end

      working_region = stonehearth.subterranean_view:intersect_region_with_visible_volume(working_region)
      working_region = working_region - completed
      working_region:optimize('mining zone renderer')
      working_region = working_region:inflated(Point3(0.001, 0.001, 0.001))  -- Puff it out so there's a floating region.

      working_region:translate(-location)

      local color = self:_get_color(data.enabled)

      local EDGE_COLOR_ALPHA = 24
      local FACE_COLOR_ALPHA = 8
      local render_node = _radiant.client.create_region_outline_node(self._parent_node, working_region, radiant.util.to_color4(color, EDGE_COLOR_ALPHA), radiant.util.to_color4(color, FACE_COLOR_ALPHA), 'materials/transparent_box_nodepth.material.json', 'materials/debug_shape_nodepth.material.json', 0)
      local face_render_node = _radiant.client.create_region_outline_node(RenderRootNode, working_region, radiant.util.to_color4(color, EDGE_COLOR_ALPHA * 8), radiant.util.to_color4(color, FACE_COLOR_ALPHA * 5), 'materials/transparent_box.material.json', 'materials/debug_shape.material.json', 0)
      face_render_node:set_parent(render_node)
      render_node:add_reference_to(face_render_node)
      self._outline_node = render_node

      stonehearth.selection:set_selectable(self._entity, data.selectable)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1102_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1102_fix', true) == false then
      log:always('PATCH v1102_fix SKIPPED (kill switch mods.aoc.v1102_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1102_fix SKIPPED (ACE is not loaded: nothing to change)')
      return
   end
   local ok, err = pcall(function()
      local MZR = radiant.mods.require('stonehearth.renderers.mining_zone.mining_zone_renderer')
      assert(type(MZR) == 'table', 'MiningZoneRenderer missing')
      local orig = rawget(MZR, '_update')
      local a, why = TIG._matches(orig, V.PIN)
      assert(a, 'MiningZoneRenderer._update is not the pinned ACE body: ' .. tostring(why))
      V.orig = orig
      MZR._update = V._update(orig)
   end)
   if ok then
      log:always('PATCH v1102_fix INSTALLED (a mining zone\'s unchanged terrain cut is not written again)')
   else
      log:always('PATCH v1102_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1102', _c) end)
end

-- tests only
function V._reset()
   _installed = false
   V.orig = nil
   _delivered = false
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed9c03e7
