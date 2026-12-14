--[[
   Client renderer batch, 2026-11-25 (batch 3 render; Codex G-1290..G-1293 CLIENT-2 and G-1351 SHELF). Three
   behaviour-identical savings in the client VM, each with its own kill switch (default on), one INSTALLED/SKIPPED row
   and one bounded receipt (never while V._cell_active). Client-local, so no MPGate. Each replica is the reference body
   with the edits named here, pinned by file, line span and body hash (offline: tools/tests/v1045_render.test.lua runs
   every replica against the real body and checks its text against the reference lines).
   V-1045 (v1045_fix) WaterRenderer:_update (water_renderer.lua 51-86) moved the water's local region to the world,
     copied it through intersect_region_with_visible_volume and moved it back on every update. In the ordinary view
     (clip off, x-ray off and the pinned stock intersect, subterranean_view_service.lua 222-250, whose two else branches
     are a plain Region3 copy) the local region is now copied once and optimized. The water region is whole blocks at a
     grid location (water_component.lua builds it from block layers and integer offsets), so the round trip it saves is
     exact; CR-346's engine census found the same point set and cube list with tags in 178 of 178 updates. A clipped or
     x-ray view, another intersect or a missing location runs the stock lines.
   V-1046 (v1046_fix) WaterfallRenderer:_update_flat_waterfall (waterfall_renderer.lua 78-246) destroyed and rebuilt
     its outline node on every callback. The node is built from its arguments only (CR-346: create_region_outline_node
     reads no view or clip state). Before the outline part its inputs are worked out with the body's own expressions
     (the cube's six bounds and the colour's four channels; location.y is the body's own line-80 value, the location
     cannot move inside the call) and compared with those of the outline the renderer built last. When the effect update
     is not due, that node is still the renderer's _outline_node, the parent is the same and every input is the same
     number, the call returns. A failing read, a value that is not a number or any other case runs the stock destroy and
     rebuild. The effect setters and their timing are untouched.
     Addendum 2026-12-11 (error review, diagnostics 68e7d67f): an update whose data has no waterfall_bottom yet returns
     before any work; the body (and so the copy) stopped with an error at :89. The game's body itself keeps that error
     with v1046_fix off.
   V-1346 (v1346_fix) the storage renderer's _update (ACE's ace_storage_renderer.lua 17-87, or stock's
     storage_renderer.lua 62-87 without ACE) fills empty ATTITEM bones by searching the items for one without a render
     entity. After one search finds none, every later empty bone repeats the same failed search: nothing changes either
     table in between. The fill loop now stops after the first search without a candidate. Only that loop: ACE's
     reverse fill pass after it still runs, and removal, shift, item order and the late-bones retry are the body's own.

   Cell (harness only, aoc:drive_render_client with mods.aoc.drive_rpc): V.cell('arm'|'state'|'poke'|'kick'|'disarm').
   While armed the receipts stay unspent, every V-1045 local form is compared with the stock pipeline on the same native
   regions, and storage renderers whose fill loop stopped early are remembered for 'kick', which runs the live slot and
   then the pinned original on each and compares their bone assignments.
]]
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1045'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local Color4 = _radiant.csg.Color4

local NO_COLOR = Color4(0, 0, 0, 0)

local V = {}
local _installed = false
local _c = { w_local = 0, w_stock = 0, w_parity_same = 0, w_parity_diff = 0, w_parity_cubes = 0, w_parity_faults = 0,
             f_calls = 0, f_kept = 0, f_built = 0, f_unkeyed = 0, f_no_bottom = 0,
             s_breaks = 0, s_bones_cut = 0, s_cell_searches_saved = 0, s_cell_visits_saved = 0, s_faults = 0,
             delivered_v1045 = 0, delivered_v1046 = 0, delivered_v1346 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local _intersect = nil   -- the pinned stock intersect_region_with_visible_volume, bound at install
local _tracked = nil     -- cell only: storage renderers whose fill loop stopped early (weak keys)

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

-- a function's chunk source (the full path: short_src is cut at 60 characters) ends with the pinned path
local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d and (d.source or d.short_src) or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return d, s
end
local function _ends(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end
local function _pin(fn, suffix, first, last)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d, src = _src(fn)
   if not _ends(src, suffix) or d.linedefined ~= first or d.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   return true
end

-- Lua 5.1 dump minus the chunk name (V-282's body hash): code, constants, line info and nested closures
function V.body_hash(fn)
   if type(fn) ~= 'function' then return nil, 'not a function' end
   local ok, d = pcall(function()
      local BD = require('lib.body_dump')
      local s = BD.dump(fn)
      return s
   end)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local b = d:sub(12 + sizet + len + 1)
   if #b == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #b do h = (h * 33 + b:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #b)
end

-------------------------------------------------------------------------------------------------- V-1045
local function _ordinary_view()
   local sv = stonehearth.subterranean_view
   return not sv.clip_enabled and not sv.xray_mode and sv.intersect_region_with_visible_volume == _intersect
end

-- the exact cube list: bounds and tags in iteration order
local function _cubes(region)
   local parts, n = {}, 0
   for c in region:each_cube() do
      n = n + 1
      local tag = 0
      pcall(function() tag = c.tag or (c.get_tag and c:get_tag()) or 0 end)
      parts[n] = string.format('%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%s', c.min.x, c.min.y, c.min.z, c.max.x, c.max.y, c.max.z, tostring(tag))
   end
   return table.concat(parts, ';'), n
end

-- cell only: the stock pipeline on the same native regions, beside the local form
local function _parity(location, data, local_region)
   local sv = stonehearth.subterranean_view
   local stock = data.region:get():translated(location)
   stock = sv:intersect_region_with_visible_volume(stock)
   stock:optimize('water renderer')
   stock:translate(-location)
   local a, n = _cubes(stock)
   local b = _cubes(local_region)
   _c.w_parity_cubes = _c.w_parity_cubes + n
   if stock:equals(local_region) and a == b then
      _c.w_parity_same = _c.w_parity_same + 1
   else
      _c.w_parity_diff = _c.w_parity_diff + 1
   end
end

local function _local_form(location, data, region)
   _c.w_local = _c.w_local + 1
   if V._cell_active then
      if not pcall(_parity, location, data, region) then _c.w_parity_faults = _c.w_parity_faults + 1 end
      return
   end
   if _c.delivered_v1045 == 0 then
      _receipt('v1045', 'a body of water was drawn from its own region without moving it to the world and back')
   end
end

-- V-1045: water_renderer.lua 51-86, the ordinary view's local form
local function R1045(self)
   if not stonehearth.subterranean_view:is_ready() then
      -- the trace on stonehearth:visible_volume_changed will trigger the update
      return
   end

   self:_destroy_outline_node()

   local location = radiant.entities.get_world_grid_location(self._entity)
   local data = self._datastore:get_data()
   local height = data.height
   local working_region
   -- V-1045: in the ordinary view the visible volume is a plain Region3 copy (subterranean_view_service.lua 241-243)
   -- and the whole-block region moved by a grid point and back is exact, so the local region is copied once
   if location ~= nil and _ordinary_view() then
      working_region = Region3(data.region:get())
      working_region:optimize('water renderer')
      _local_form(location, data, working_region)
   else
      _c.w_stock = _c.w_stock + 1
      working_region = data.region:get():translated(location)

      working_region = stonehearth.subterranean_view:intersect_region_with_visible_volume(working_region)
      working_region:optimize('water renderer')
      working_region:translate(-location)
   end

   local render_region = Region3()

   for working_cube in working_region:each_cube() do
      local render_cube = Cube3(working_cube)
      if render_cube.max.y > height then
         render_cube.max.y = height

         -- cube must have non-zero thickness for the outline node to generate geometry
         if height - render_cube.min.y < 0.001 then
            render_cube.min.y = height - 0.001
         end
      end

      render_region:add_cube(render_cube)
   end

   self._outline_node = _radiant.client.create_region_outline_node(self._parent_node, render_region, NO_COLOR, data.color, 'materials/water.material.json', 1)
                                          :set_casts_shadows(false)
end

-------------------------------------------------------------------------------------------------- V-1046
local KEY46 = '_aoc_v1046'

-- the outline's inputs by waterfall_renderer.lua 205-245's own expressions (elevation is the body's location.y)
local function _outline_inputs(data, elevation, rate)
   local y1 = data.waterfall_bottom.y - elevation
   local y2 = math.min(data.source_water_level - elevation, 1)
   local dir = data.direction
   local dir_x, dir_z = dir.x, dir.z
   local x1, x2, z1, z2
   local thickness = rate/200
   if dir_x ~= 0 then
      x1 = dir_x * 0.5
      x2 = dir_x * (0.5 + thickness)
      z1 = -0.5
      z2 =  0.5
   elseif dir_z ~= 0 then
      z1 = dir_z * 0.5
      z2 = dir_z * (0.5 + thickness)
      x1 = -0.5
      x2 =  0.5
   else
      x1 = -0.5
      x2 =  0.5
      z1 = -0.5
      z2 =  0.5
   end
   x1, x2 = x1+0.5, x2+0.5
   z1, z2 = z1+0.5, z2+0.5
   local c = data.color
   return math.min(x1, x2), y1, math.min(z1, z2), math.max(x1, x2), y2, math.max(z1, z2), c.r, c.g, c.b, c.a
end

local function _numbers(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10)
   local n = 'number'
   return type(a1) == n and type(a2) == n and type(a3) == n and type(a4) == n and type(a5) == n and type(a6) == n
      and type(a7) == n and type(a8) == n and type(a9) == n and type(a10) == n
end

-- true: keep the outline and return; a table: the inputs of the outline about to be built; nil: not keyable
local function _keep_outline(self, data, rate, due, elevation)
   _c.f_calls = _c.f_calls + 1
   local k = rawget(self, KEY46)
   local node = nil
   if k ~= nil then node, k.node = k.node, nil end
   if data.volume == 0 then return nil end
   local ok, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10 = pcall(_outline_inputs, data, elevation, rate)
   if not ok or not _numbers(a1, a2, a3, a4, a5, a6, a7, a8, a9, a10) then
      _c.f_unkeyed = _c.f_unkeyed + 1
      return nil
   end
   if k == nil then
      k = {}
      rawset(self, KEY46, k)
   end
   local parent = self._parent_node
   local same = node ~= nil and k[1] == a1 and k[2] == a2 and k[3] == a3 and k[4] == a4 and k[5] == a5 and k[6] == a6
      and k[7] == a7 and k[8] == a8 and k[9] == a9 and k[10] == a10 and rawequal(k.parent, parent)
   k[1], k[2], k[3], k[4], k[5], k[6], k[7], k[8], k[9], k[10], k.parent = a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, parent
   if same and not due and rawequal(self._outline_node, node) then
      k.node = node
      _c.f_kept = _c.f_kept + 1
      _receipt('v1046', 'a waterfall kept its unchanged outline instead of destroying and rebuilding it')
      return true
   end
   return k
end

local function _outline_built(self, k)
   _c.f_built = _c.f_built + 1
   if type(k) == 'table' then k.node = self._outline_node end
end

-- V-1046: waterfall_renderer.lua 78-246, the outline kept while unchanged
local function R1046(self, data)
   -- V-1046 addendum (2026-12-11): an update before the waterfall has a bottom changes nothing (the body stops at :89)
   if data.waterfall_bottom == nil then
      _c.f_no_bottom = _c.f_no_bottom + 1
      return
   end
   local volume = data.volume
   local waterfall_elevation = radiant.entities.get_world_grid_location(self._entity).y
   local delta = data.source_water_level - waterfall_elevation
   local thickness = radiant.math.bound(delta, 0, 1)
   local direction = data.direction

   -- Empirically, these values look nice.
   local speed = 0
   speed = radiant.math.bound(4*volume, 0.5, 4)

   local target_water_level = data.waterfall_bottom.y
   local waterfall_height = (waterfall_elevation - target_water_level)
   local acceleration = 25 -- this must be accurate in files to keep 't' accurate
   -- Just s = 1/2 at^2 + v(i)t
   -- Solving for t = time to hit the surface of the target water body
   -- x1000 to convert t to milliseconds
   local t = math.sqrt(2*waterfall_height / acceleration) * 1000

   -- Cubemitter is currently limited to 100 on screen cubes at a time
   local rate = 0
   if volume > 0 then
      rate = 100*volume
      if rate > 100 then
         rate = 100
      end
   end

   local aoc_due = self:_should_update_vfx(rate)
   if aoc_due then
      self:_mark_update_vfx(rate)

      -- for original and sparkles:
      --    TODO: Would like for acceleration for x & z to be random between values, starting at near 0 and ending at a value which puts them out a couple voxels on each side.
      --    which is larger/smaller based on waterfall_height & rate
      --    Acceleration's random_between appears to be broken (for all vfx), if its fixed, remove the velocity curves from the cubemitters and play with the commented out sections below.

      -- Spread out base cubemitter so impacts look like they are splashing in an area
      local base_xOffset = xOffset(direction)
      local base_zOffset = zOffset(direction)
      local base_xThickness = rate/100+1
      local base_zThickness = rate/100+1
      if base_xOffset > 0 then 
         base_xOffset = base_xOffset + rate/100/2
         base_zThickness = base_zThickness*1.5
      elseif base_xOffset < 0 then 
         base_xOffset = base_xOffset - rate/100/2
         base_zThickness = base_zThickness*1.5
      end
      if base_zOffset > 0 then 
         base_zOffset = base_zOffset + rate/100/2
         base_xThickness = base_xThickness*1.5
      elseif base_zOffset < 0 then 
         base_zOffset = base_zOffset - rate/100/2
         base_xThickness = base_xThickness*1.5
      end

      -- **************
      -- original waterfall - blue stripe particles
      local particle_data = self._cubemitter:get_particle_data()
      particle_data:get_lifetime():set_start():as_constant(t)
      -- particle_data:get_speed_curve():set_start():as_random_between(speed/2,speed)
      -- particle_data:get_acceleration_curve():set_lifetime_y():as_constant(-acceleration) -- this must be true

      -- For tall waterfalls, reduce the rate so that we only need 100 cubes at a time
      -- Otherwise the waterfall will flow in chunks
      local cubemitter_rate = rate/10
      if t > 1000 then
         cubemitter_rate = rate/(t/1000)
      end

      local emission_data = self._cubemitter:get_emission_data()
      emission_data:set_rate():as_constant(cubemitter_rate)
      emission_data:set_origin():as_rectangle(1, rate/200)

      self._cubemitter:set_transform(base_xOffset, -0.5, base_zOffset, -90+toXAxisAngle(direction), toYAxisAngle(direction), 0, 1, 1, 1)

      -- **************
      -- light sparkles off waterfall - glowing near white particles
      local particle_data_sparkles = self._cubemitter_sparkles:get_particle_data()
      particle_data_sparkles:get_lifetime():set_start():as_random_between(t/4+t/4*rate/100,t/2+t/2*rate/100)
      particle_data_sparkles:get_speed_curve():set_start():as_random_between(speed/2,speed)
      -- Being overridden in file, but should bring back alpha based on rate if we can later
      -- particle_data_sparkles:get_color():set_start():as_color(0.518, 0.841, 0.965, rate*0.75/100)

      local emission_data_sparkles = self._cubemitter_sparkles:get_emission_data()
      emission_data_sparkles:set_rate():as_random_between(rate/4,rate/2)
      emission_data_sparkles:set_origin():as_rectangle(1, rate/100)

      -- **************
      -- splashes bouncing up off the ground/water surface below
      local base_speed = radiant.math.bound(speed, 2.5, 10)
      local particle_data_base = self._cubemitter_base:get_particle_data()
      particle_data_base:get_lifetime():set_start():as_constant(t/1.5)
      particle_data_base:get_speed_curve():set_start():as_random_between(base_speed*1.5,base_speed*3)

      local emission_data_base = self._cubemitter_base:get_emission_data()
      emission_data_base:set_rate():as_constant(rate)
      emission_data_base:set_origin():as_rectangle(base_xThickness, base_zThickness)

      -- **************
      -- ripples coming out from water impact
      local particle_data_base_ripples = self._cubemitter_base_ripples:get_particle_data()
      particle_data_base_ripples:get_lifetime():set_start():as_constant(t)

      local emission_data_base_ripples = self._cubemitter_base_ripples:get_emission_data()
      emission_data_base_ripples:set_rate():as_constant(rate/5)
      emission_data_base_ripples:set_origin():as_rectangle(0, 0)

      -- **************
      -- Set transforms of all cubemitters
      self._cubemitter_base:set_transform(base_xOffset, -waterfall_height, base_zOffset, 90+toXAxisAngle(direction), toYAxisAngle(direction), 0, 1, 1, 1)
      self._cubemitter_base_ripples:set_transform(base_xOffset, -waterfall_height+0.25, base_zOffset, 90+toXAxisAngle(direction), toYAxisAngle(direction), 0, 1, 1, 1)
      self._cubemitter_sparkles:set_transform(base_xOffset, 0, base_zOffset, 90+toXAxisAngle(direction), toYAxisAngle(direction), 0, 1, 1, 1)
   end

   -- ************************************************************************************
   -- New Flat Waterfall Stuff
   -- ************************************************************************************

   -- V-1046: an outline whose geometry, colour, parent and node are unchanged is kept while the effect update is not due
   local aoc_key = _keep_outline(self, data, rate, aoc_due, waterfall_elevation)
   if aoc_key == true then
      return
   end
   self:_destroy_outline_node()

   local volume = data.volume
   if volume == 0 then
      return
   end

   local location = radiant.entities.get_world_grid_location(self._entity)
   local y1 = data.waterfall_bottom.y - location.y
   local y2 = math.min(data.source_water_level - location.y, 1)

   if y2 < y1 then
      return
   end

   local dir = data.direction
   local dir_x, dir_z = dir.x, dir.z
   local x1, x2, z1, z2
   local thickness = rate/200

   -- using local coordinates where x,z origin is at center of cell
   if dir_x ~= 0 then
      x1 = dir_x * 0.5
      x2 = dir_x * (0.5 + thickness)
      z1 = -0.5
      z2 =  0.5
   elseif dir_z ~= 0 then
      z1 = dir_z * 0.5
      z2 = dir_z * (0.5 + thickness)
      x1 = -0.5
      x2 =  0.5
   else
      -- vertical waterfall
      x1 = -0.5
      x2 =  0.5
      z1 = -0.5
      z2 =  0.5
   end

   -- convert to grid coordinates (add the 0.5, 0.5 origin back)
   x1, x2 = x1+0.5, x2+0.5
   z1, z2 = z1+0.5, z2+0.5

   local p1 = Point3(math.min(x1, x2), y1, math.min(z1, z2))
   local p2 = Point3(math.max(x1, x2), y2, math.max(z1, z2))
   local cube = Cube3(p1, p2)
   local region = Region3(cube)

   self._outline_node = _radiant.client.create_region_outline_node(self._parent_node, region, NO_COLOR, data.color, 'materials/water.material.json', 1)
   _outline_built(self, aoc_key)
end

-------------------------------------------------------------------------------------------------- V-1346
local function _later_empty(self, bones, i)
   local n = 0
   for j = i + 1, #bones do
      if not self._bone_to_item[bones[j]] then n = n + 1 end
   end
   return n
end

local function _count_exhausted(self, i, items)
   _c.s_breaks = _c.s_breaks + 1
   local bones = rawget(self, '_bones_cache')
   if type(bones) ~= 'table' or #bones <= i then return end
   _c.s_bones_cut = _c.s_bones_cut + (#bones - i)
   if V._cell_active then
      local empty, k = _later_empty(self, bones, i), 0
      for _ in pairs(items) do k = k + 1 end
      _c.s_cell_searches_saved = _c.s_cell_searches_saved + empty
      _c.s_cell_visits_saved = _c.s_cell_visits_saved + empty * k
      if _tracked then _tracked[self] = true end
      return
   end
   if _c.delivered_v1346 == 0 and _later_empty(self, bones, i) > 0 then
      _receipt('v1346', 'a display furniture stopped searching its items for further empty slots after one search found every item shown')
   end
end

-- counters only; a fault here must not reach the body
local function _exhausted(self, i, items)
   if not pcall(_count_exhausted, self, i, items) then _c.s_faults = _c.s_faults + 1 end
end

-- ace_storage_renderer.lua 5-6
local REPOSITION_FILL = 'fill'
local REPOSITION_SHIFT = 'shift'

-- V-1346: ace_storage_renderer.lua 17-87, the fill loop stopped after its first search without a candidate
local function R1346_ace(self)
   local data = self._datastore:get_data()
   local items = data.items
   local reposition_items = data.reposition_items
   self._render_root_items = data.render_root_items
   
   -- Remove any items that no longer exist.
   for bone, item_id in pairs(self._bone_to_item) do
      if not items[item_id] then
         self._bone_to_item[bone] = nil
         self._item_render_entities[item_id]:destroy()
         self._item_render_entities[item_id] = nil
      end
   end

   -- if we want to shift items when some are removed, do that immediately
   if reposition_items == REPOSITION_SHIFT then
      local bones = self:_get_bones()
      for i, bone in ipairs(bones) do
         if not self._bone_to_item[bone] then
            local found_bone
            for j = i + 1, #bones do
               if self._bone_to_item[bones[j]] then
                  -- we found one; shift it to position i
                  self:_move_item_renderer(bones[j], bone)
                  found_bone = true
                  break
               end
            end
            if not found_bone then
               break
            end
         end
      end
   end

   -- Fill empty bones with any existing items.
   local bone_index = 1
   for aoc_i, bone in ipairs(self:_get_bones()) do
      if not self._bone_to_item[bone] then
         -- Could avoid the O(n^2) here, but N is in practice too low to bother.
         local aoc_found = false
         for item_id, item in pairs(items) do
            if not self._item_render_entities[item_id] then
               aoc_found = true
               self:_render_item(item, bone)
               break
            end
         end
         -- V-1346: every item already has a render entity and nothing changed since, so each later empty bone misses too
         if not aoc_found then
            _exhausted(self, aoc_i, items)
            break
         end
      end
   end

   -- if we just want to fill in early spots with items from later spots, wait until the end to do that
   if reposition_items == REPOSITION_FILL then
      local bones = self:_get_bones()
      for i, bone in ipairs(bones) do
         if not self._bone_to_item[bone] then
            local found_bone
            for j = #bones, i + 1, -1 do
               if self._bone_to_item[bones[j]] then
                  -- we found one; shift it to position i
                  self:_move_item_renderer(bones[j], bone)
                  found_bone = true
                  break
               end
            end
            if not found_bone then
               break
            end
         end
      end
   end
end

-- V-1346: storage_renderer.lua 62-87 (no ACE), the same edit
local function R1346_stock(self)
   local items = self._datastore:get_data().items
   
   -- Remove any items that no longer exist.
   for bone, item_id in pairs(self._bone_to_item) do
      if not items[item_id] then
         self._bone_to_item[bone] = nil
         self._item_render_entities[item_id]:destroy()
         self._item_render_entities[item_id] = nil
      end
   end

   -- Fill empty bones with any existing items.
   local bone_index = 1
   for aoc_i, bone in ipairs(self:_get_bones()) do
      if not self._bone_to_item[bone] then
         -- Could avoid the O(n^2) here, but N is in practice too low to bother.
         local aoc_found = false
         for item_id, item in pairs(items) do
            if not self._item_render_entities[item_id] then
               aoc_found = true
               self:_render_item(item, bone)
               break
            end
         end
         -- V-1346: every item already has a render entity and nothing changed since, so each later empty bone misses too
         if not aoc_found then
            _exhausted(self, aoc_i, items)
            break
         end
      end
   end
end

-------------------------------------------------------------------------------------------------- install
V.PINS = {
   v1045 = { 'stonehearth.renderers.water.water_renderer', '_update', 'renderers/water/water_renderer.lua', 51, 86, '3be71ca6:1685' },
   v1045_view = { 'stonehearth.services.client.subterranean_view.subterranean_view_service', 'intersect_region_with_visible_volume',
                  'services/client/subterranean_view/subterranean_view_service.lua', 222, 250, 'a507f4a9:700' },
   v1046 = { 'stonehearth.renderers.waterfall.waterfall_renderer', '_update_flat_waterfall', 'renderers/waterfall/waterfall_renderer.lua', 78, 246, '91b23f5f:5500' },
   v1346_ace = { 'stonehearth.renderers.storage.storage_renderer', '_update', 'monkey_patches/ace_storage_renderer.lua', 17, 87, 'e738922e:2468' },
   v1346_stock = { 'stonehearth.renderers.storage.storage_renderer', '_update', 'renderers/storage/storage_renderer.lua', 62, 87, 'b0d3db8b:1104' },
}
-- the file's global helpers the waterfall body calls (waterfall_renderer.lua 13-49)
V.GLOBALS46 = { 'toYAxisAngle', 'toXAxisAngle', 'xOffset', 'zOffset' }

local TEXT = {
   v1045_fix = 'a body of water in the ordinary view copies its own region once instead of moving it to the world and back; the same outline',
   v1046_fix = 'a waterfall keeps its outline while the outline\'s geometry and colour are unchanged and the effect update is not due',
   v1346_fix = 'a display furniture stops filling empty slots after one search finds every item shown (%s body)',
}

-- the class and the pinned function, or nil and why
local function _slot(P)
   local C = radiant.mods.require(P[1])
   if type(C) ~= 'table' then return nil, nil, P[1] .. ' missing' end
   local f = rawget(C, P[2])
   local ok, why = _pin(f, P[3], P[4], P[5])
   if not ok then return nil, nil, P[2] .. ' is not ' .. P[3] .. ':' .. P[4] .. '-' .. P[5] .. ' (read ' .. tostring(why) .. ')' end
   local h, e = V.body_hash(f)
   if h ~= P[6] then return nil, nil, P[2] .. ' body differs: read ' .. tostring(h or e) .. ' pinned ' .. P[6] end
   return C, f
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local keys = { 'v1045_fix', 'v1046_fix', 'v1346_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err, text = {}, {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1045_fix then
      local C, f, why = _slot(V.PINS.v1045)
      local _, fi, why_v = _slot(V.PINS.v1045_view)
      if not C then err.v1045_fix = why
      elseif not fi then err.v1045_fix = why_v
      else
         V.orig.water, _intersect = f, fi
         C._update = R1045
         V.on.v1045_fix = true
      end
   end
   if want.v1046_fix then
      local C, f, why = _slot(V.PINS.v1046)
      if C then
         for _, g in ipairs(V.GLOBALS46) do
            local gf = rawget(_G, g)
            local src = type(gf) == 'function' and select(2, _src(gf)) or ''
            if not _ends(src, V.PINS.v1046[3]) then
               C, why = nil, 'global ' .. g .. ' is not waterfall_renderer.lua\'s (read ' .. src .. ')'
               break
            end
         end
      end
      if not C then err.v1046_fix = why
      else
         V.orig.waterfall = f
         C._update_flat_waterfall = R1046
         V.on.v1046_fix = true
      end
   end
   if want.v1346_fix then
      local C, f, why = _slot(V.PINS.v1346_ace)
      local R, variant = R1346_ace, 'ACE'
      if not C then
         local why_s
         C, f, why_s = _slot(V.PINS.v1346_stock)
         R, variant = R1346_stock, 'stock'
         if not C then why = 'neither ACE\'s nor stock\'s _update: ' .. tostring(why) .. '; ' .. tostring(why_s) end
      end
      if not C then err.v1346_fix = why
      else
         V.orig.storage, V.storage_body = f, variant
         C._update = R
         V.on.v1346_fix = true
         text.v1346_fix = string.format(TEXT.v1346_fix, variant)
      end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, text[k] or TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1045render', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1045_fix', 'v1046_fix', 'v1346_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   o.storage_body = V.storage_body or ''
   o.armed = V._cell_active and 1 or 0
   return o
end

-------------------------------------------------------------------------------------------------- cell (harness only)
-- a storage renderer's bone assignments and the identity of each item's render entity
local function _snap(r)
   local parts = {}
   for i, bone in ipairs(rawget(r, '_bones_cache') or {}) do
      local id = r._bone_to_item[bone]
      parts[i] = tostring(bone) .. '=' .. tostring(id) .. ':' .. tostring(id ~= nil and r._item_render_entities[id] or nil)
   end
   local n = 0
   for _ in pairs(r._item_render_entities) do n = n + 1 end
   return table.concat(parts, ',') .. '#' .. n
end

function V.cell(cmd, arg)
   cmd = tostring(cmd or 'state')
   if cmd == 'arm' then
      V._cell_active = true
      _tracked = setmetatable({}, { __mode = 'k' })
   elseif cmd == 'disarm' then
      V._cell_active = false
      _tracked = nil
   elseif cmd == 'poke' then
      -- two visible-volume events in one call: every water and waterfall renderer updates twice, the second time
      -- within the waterfall's effect period
      assert(V._cell_active, 'the cell is not armed')
      local sv = stonehearth.subterranean_view
      local c0 = {}
      for k, v in pairs(_c) do c0[k] = v end
      local o = V.state()
      o.ready_n = sv:is_ready() and 1 or 0
      o.clip_n = sv.clip_enabled and 1 or 0
      o.xray = tostring(sv.xray_mode)
      o.ordinary_n = _ordinary_view() and 1 or 0
      radiant.events.trigger(sv, 'stonehearth:visible_volume_changed')
      radiant.events.trigger(sv, 'stonehearth:visible_volume_changed')
      for k, v in pairs(_c) do o['d_' .. k] = v - c0[k] end
      return o
   elseif cmd == 'kick' then
      -- each remembered storage renderer: the live slot, then the pinned original on what it left
      assert(V._cell_active, 'the cell is not armed')
      local list = {}
      for r in pairs(_tracked or {}) do list[#list + 1] = r end
      local b0 = _c.s_breaks
      local o = { renderers = 0, same = 0, moved = 0, faults = 0 }
      for _, r in ipairs(list) do
         if rawget(r, '_data_trace') ~= nil then
            o.renderers = o.renderers + 1
            local before = _snap(r)
            local ok1 = pcall(r._update, r)
            local mid = _snap(r)
            local ok2 = pcall(V.orig.storage, r)
            local after = _snap(r)
            if not (ok1 and ok2) then o.faults = o.faults + 1 elseif mid == after then o.same = o.same + 1 end
            if before ~= mid then o.moved = o.moved + 1 end
         end
      end
      local st = V.state()
      for k, v in pairs(o) do st[k] = v end
      st.d_s_breaks = _c.s_breaks - b0
      return st
   end
   return V.state()
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 408270db
