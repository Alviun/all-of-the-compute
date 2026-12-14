--[[
   V070PATTERNBOUND -- PatternXZ grid render scans only the live box
   (V-070).

   ACE's PatternXZRegionSelector:_render_grid_entity_nodes
   (pattern_xz_region_selector.lua:334-377) loops the FULL pattern
   max_size^2 on every render update (every mouse drag step), although
   every iteration outside the current selection box either gets nil
   from get_pattern_coords (coords beyond set_size) or is cut by the
   in-box guard `location < box.max` (:352). The end state depends
   only on iterations with x <= size.x and y <= size.z, because
   location = box.min + (x-1, 0, y-1) and the guard cuts exactly
   x > size.x / y > size.z; everything before it is pure reads.

   OWNERSHIP (boot 5 field find): AOC's own V-142 replica owns the
   live body by default (v142_pattern.lua). Per the v326/v187 pattern
   the bound therefore lives INSIDE v142's replica behind this same
   v070_fix gate; this module then only verifies the composition and
   marks the class. When V-142 is off/absent the stock ACE body is
   owned here with a verbatim replica whose only change is the two
   loop bounds. Gate v070_fix, default OFF until the parity cell and
   the HOST preview/pixel leg pass.

   Cell (gate v070_cell): mechanical arms driving the LIVE body
   (whichever owner) through the calculator seam and placement seams --
   the bounded loop still places the complete in-box set, visits
   exactly xmax*ymax cells (savings counted vs max_size^2), passes
   rotation through, and clamps an oversized box to max_size.
]]

local V070 = {}

local Point3 = _radiant.csg.Point3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v070'))

local _installed = false
local _owner = nil
local _c = { renders = 0, cells_visited = 0, cells_saved = 0 }
V070.counters = _c

-- Seam: the exact stock calculator expression (used by the own-replica
-- path; the v142 path has its own identical seam).
function V070._mk_calculator(self, size)
   local PatternCalculator = radiant.mods.require('stonehearth_ace.lib.pattern.pattern_calculator')
   return PatternCalculator(self._pattern, self._max_size, self._border)
      :set_rotation(self._rotation):set_size(size.x, size.z)
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local PS = radiant.mods.require('stonehearth_ace.services.client.selection.pattern_xz_region_selector')
   assert(type(PS) == 'table', 'PatternXZRegionSelector saknas')
   assert(rawget(PS, '_sperf_v070') == nil, 'already patched')
   local fn = PS._render_grid_entity_nodes
   assert(type(fn) == 'function', '_render_grid_entity_nodes saknas')
   local d = debug.getinfo(fn, 'S')

   if d.short_src:find('v142_pattern', 1, true) then
      -- V-142 owns the live body; the bound lives there behind this
      -- same gate. Verify the owner actually read the gate (install
      -- order: V142Pattern before V070PatternBound).
      local V142 = require 'patches.v142_pattern'
      assert(V142._v070_on == true, 'v142 laste inte v070-granden (installordning)')
      PS._sperf_v070 = true
      _owner = 'v142'
      return
   end

   -- Stock ACE body: own the full replica here.
   assert(d.short_src:find('pattern_xz_region_selector', 1, true)
      and d.linedefined == 334 and d.lastlinedefined == 377,
      'body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   PS._sperf_v070 = true
   PS._sperf_v070_old_render = fn

   -- Replica of :334-377; ONLY the two loop bounds change.
   PS._render_grid_entity_nodes = function(self, box)
      local size = box:get_size()
      local border = self._border
      local max_size = self._max_size
      local xb_max, yb_max = size.x - border * 2, size.z - border * 2
      local color = self._color
      self._pattern_calculator = V070._mk_calculator(self, size)

      self:_hide_grid_entity_nodes()

      local xmax = math.min(max_size, size.x)
      local ymax = math.min(max_size, size.z)
      _c.renders = _c.renders + 1
      _c.cells_visited = _c.cells_visited + xmax * ymax
      _c.cells_saved = _c.cells_saved + (max_size * max_size - xmax * ymax)
      for x = 1, xmax do
         for y = 1, ymax do
            local rot_x, rot_y = self._pattern_calculator:get_pattern_coords(x, y)
            if rot_x and rot_y then
               local entity = self._grid[rot_x][rot_y]
               if entity then
                  local location = box.min + Point3(x - 1, 0, y - 1)
                  if location.x < box.max.x and location.z < box.max.z then
                     radiant.terrain.place_entity_at_exact_location(entity, location, {force_iconic = false})
                     if self._rotate_entities then
                        radiant.entities.turn_to(entity, -self._rotation * 90)
                     end
                     if not self._grid_entities[entity] then
                        self._grid_entities[entity] = _radiant.client.trace_render_frame()
                           :on_frame_start('adjust grid entity', function(now, alpha, frame_time, frame_time_wallclock)
                                 local render_entity = _radiant.client.get_render_entity(entity)
                                 if render_entity and render_entity:is_valid() then
                                    render_entity:add_query_flag(_radiant.renderer.QueryFlags.UNSELECTABLE)
                                    render_entity:get_node():set_can_query(false)
                                    render_entity:get_node():set_visible(true)
                                    render_entity:get_model():set_material('materials/always_on_top_obj.material.json', true)
                                    render_entity:get_model():get_material():set_vector_parameter('widgetColor', color.r / 255.0, color.g / 255.0, color.b / 255.0, 0.4)
                                    self._grid_entities[entity]:destroy()
                                    self._grid_entities[entity] = false
                                 end
                              end)
                     end
                  end
               end
            end
         end
      end
   end
   _owner = 'own'
end

local function _run_cell()
   local PS = radiant.mods.require('stonehearth_ace.services.client.selection.pattern_xz_region_selector')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(PS, '_sperf_v070') == nil then
      log:always('V070CELL FAIL fails=[fixen inte installerad (v070_fix=true kravs)]')
      return
   end

   local V142 = _owner == 'v142' and require('patches.v142_pattern') or nil
   local saved_mk_own = V070._mk_calculator
   local saved_mk_v142 = V142 and V142._mk_calculator
   local saved_place_own = radiant.terrain.place_entity_at_exact_location
   local saved_place_v142 = V142 and V142._dep.place

   local ok, err = pcall(function()
      local placed = {}
      local coord_calls = 0
      local rot_seen = nil
      local function mk_cal(self, size)
         return {
            get_pattern_coords = function(_, x, y)
               coord_calls = coord_calls + 1
               if x <= size.x and y <= size.z then
                  rot_seen = self._rotation
                  return x, y
               end
               return nil, nil
            end,
         }
      end
      local function record_place(entity, location)
         placed[#placed + 1] = entity.id .. '@' .. location.x .. ',' .. location.z
      end
      if V142 then
         V142._mk_calculator = mk_cal
         V142._dep.place = record_place
      else
         V070._mk_calculator = mk_cal
         radiant.terrain.place_entity_at_exact_location = record_place
      end

      local function mk_self(max_size)
         local grid = {}
         local ge = {}
         for x = 1, max_size do
            grid[x] = {}
            for y = 1, max_size do
               local e = { id = 'e' .. x .. '_' .. y }
               grid[x][y] = e
               ge[e] = true   -- pre-marked: the render-trace/enqueue branch is skipped
            end
         end
         return {
            _border = 0,
            _max_size = max_size,
            _rotation = 2,
            _color = { r = 1, g = 2, b = 3 },
            _grid = grid,
            _grid_entities = ge,
            _hide_grid_entity_nodes = function() end,
            _get_pattern_entity = function() return nil end,
         }
      end
      local P3 = _radiant.csg.Point3
      local function mk_box(sx, sz)
         return {
            min = P3(10, 0, 20),
            max = P3(10 + sx, 1, 20 + sz),
            get_size = function() return { x = sx, y = 1, z = sz } end,
         }
      end

      -- Arm 1: 3x2 box on an 8x8 pattern -> exactly the 6 in-box
      -- placements and 6 coord calls (58 saved vs stock's 64).
      local v0, sv0 = _c.cells_visited, _c.cells_saved
      PS._render_grid_entity_nodes(mk_self(8), mk_box(3, 2))
      check(#placed == 6, 'arm1: exakt 6 in-box-placeringar (' .. #placed .. ')')
      check(coord_calls == 6, 'arm1: exakt 6 koordinatanrop (' .. coord_calls .. ')')
      check(_c.cells_visited == v0 + 6 and _c.cells_saved == sv0 + 58,
         'arm1: 58 celler sparade mot stockens 64')

      -- Arm 2: full-size box -> the complete grid is still placed.
      placed = {}
      coord_calls = 0
      PS._render_grid_entity_nodes(mk_self(4), mk_box(4, 4))
      check(#placed == 16 and coord_calls == 16,
         'arm2: full box placerar hela gridet (' .. #placed .. '/' .. coord_calls .. ')')

      -- Arm 3: rotation passes through to the calculator seam.
      check(rot_seen == 2, 'arm3: rotationen nar kalkylatorn (' .. tostring(rot_seen) .. ')')

      -- Arm 4: oversized box clamps to max_size.
      placed = {}
      coord_calls = 0
      PS._render_grid_entity_nodes(mk_self(3), mk_box(9, 9))
      check(#placed == 9 and coord_calls == 9,
         'arm4: box storre an max klipps till max_size (' .. #placed .. ')')
   end)

   V070._mk_calculator = saved_mk_own
   radiant.terrain.place_entity_at_exact_location = saved_place_own
   if V142 then
      V142._mk_calculator = saved_mk_v142
      V142._dep.place = saved_place_v142
   end
   if not ok then
      log:always('V070CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V070CELL %s arms=4 owner=%s visited=%d saved=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', tostring(_owner), _c.cells_visited, _c.cells_saved,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V070.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Default ON since R-070/FIX (C-673/G-739): four-arm cell green, 4 228
   -- live render calls in the player lane without preview divergence.
   -- Explicit v070_fix=false is the kill switch (v142_pattern.lua reads the
   -- same default so the composition stays consistent).
   local want_fix = radiant.util.get_config('v070_fix', true) == true
   local want_cell = radiant.util.get_config('v070_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v070_fix SKIPPED (gate off)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v070_fix %s%s',
         ok and ('INSTALLED (bounded PatternXZ render scan; owner=' .. tostring(_owner) .. ')')
            or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v070 cell', 45000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V070CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V070
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1ac2c465
