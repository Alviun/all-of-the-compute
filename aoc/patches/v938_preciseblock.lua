--[[
   V-938 A building plan that fails marks the blocked blocks, not the whole piece (gate v938_fix, default on; kill switch
   mods.aoc.v938_fix=false). Alviun 2026-11-01: "visa spelare mer precist var felet är istället för att göra hela
   bygget rött"; a player's road through a building turned red end to end.

   Stock ComputePlanJob:compute_build_up_plan (plan_job.lua:750-825) gives up on a round in which no piece could be
   placed and hands every skipped piece's whole world region to Building:_on_plan_job_failed (building.lua:832-838),
   which draws each one red for 30 s. A piece wider than one block in x and z must have the three blocks above its
   bounds free (_process_chunk :630-634 via _is_blocked :284-301: a navgrid proxy or an unconsumed solid building piece
   in that cube); one obstacle anywhere above fails the whole rectangular prism, so a long road prism turns red from end
   to end.

   Fix: set_failure_payload on the plan job (called once, at :823, with exactly those regions, while the plan's nav grid
   still exists) narrows each such region to the blocks of that piece that lie under what _is_blocked found -- the same
   cube, filter and nav grid. Pieces that failed for another reason (no scaffolding, no path) and any
   region the query cannot narrow keep their whole region. The plan, its outcome and the 30 s red display are
   unchanged; only the drawn region shrinks. Server-side and visual only: every client sees the same boxes.

   Thin pieces (addendum 2026-12-02, V-1512 part 2 under CLAUDE.md rule 9): a wall, a fence or a post one block thick
   is not refused by _is_blocked; it needs scaffolding beside it (_compute_scaffolding_region :425-459): the two sides
   across a wall, all four sides of a 1x1 post. _compute_single_scaffolding_region (:202-259) rejects a side when its
   slab holds a solid block (blocked by world, :212) or, after a wall's slab is cut to its top minus 2, when the slab
   extruded two up for headroom does (:233-237); then come the projection and the door check. When every side the
   planner tried was rejected by solid blocks, the piece's blocks behind those solid blocks are marked (a block above
   the piece's top marks the top block under it); when any side passed both solid checks the piece failed for another
   reason and keeps its whole region. Fixtures (windows, doors, lamps) are planned by _process_fixture without
   scaffolding: their regions are always kept, thin or wide. The two scaffolding functions are file locals (the game's
   VM has no debug.getupvalue to read them, and nothing can replace a local without replacing the file); they stand
   before _process_chunk, whose line pin (617-699) fails on any line added or removed above it.
]]

local V938 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v938'))
local _installed = false
local _c = { failures = 0, regions = 0, narrowed = 0, kept = 0, faults = 0, delivered = 0 }
V938.counters = _c
V938.HEADROOM = 3   -- _is_blocked's standable cube height (plan_job.lua:289-291)
V938.SCAFFOLD_HEADROOM = 2   -- extruded('y', 0, 2) in _compute_single_scaffolding_region (:233)
V938.WALL_TOP_CUT = 2   -- a wall's scaffolding slab ends this far below the wall's top (:225-229)
-- ALL_NORMALS (:198) as { x, z }
local NORMALS = { { 0, 1 }, { 0, -1 }, { 1, 0 }, { -1, 0 } }
-- the thin-piece narrowing (on whenever the wrap installs; the offline test turns it off to model the old rule)
V938.thin = true

local function _csg() return _radiant.csg end

-- Native reads behind a seam so the offline test can drive the decisions.
V938._deps = {
   -- plan_job.lua:292-298, verbatim filter
   colliding = function(cube, nav_grid_id)
      return radiant.terrain.get_entities_in_cube(cube, function(e)
         return e:get_uri() == 'stonehearth:entities:navgrid_proxy' or
            (e:get_uri() == 'stonehearth:build2:entities:building_piece' and
            e:get('region_collision_shape') and
            e:get('region_collision_shape'):get_region_collision_type() == _radiant.om.RegionCollisionShape.SOLID)
      end, nav_grid_id)
   end,
   -- the planner's physics calls (:210, :212, :230, :234)
   clip_world = function(region, nav_grid_id)
      return _physics:clip_region_to_world_bounds(region, nav_grid_id)
   end,
   clip_solid = function(region, nav_grid_id)
      return _physics:clip_region(region, _radiant.physics.Physics.CLIP_SOLID, nav_grid_id)
   end,
   -- what the entity occupies in world space: its collision shape, else its destination
   shape_w = function(e)
      local rcs = e:get('region_collision_shape')
      local r = rcs and rcs:get_region()
      if not r then
         local d = e:get('destination')
         r = d and d:get_region()
      end
      return r and radiant.entities.local_to_world(r:get(), e)
   end,
}

-- The solid blocks that made the planner reject one side of a thin piece (:207-237), or nil when the side passed both
-- solid checks.
function V938._side_blocked(region, n, size, nav_grid_id)
   local csg = _csg()
   local Point3, Region3 = csg.Point3, csg.Region3
   local d = V938._deps
   local side = d.clip_world(region:translated(Point3(n[1], 0, n[2])) - region, nav_grid_id)
   local free = d.clip_solid(side, nav_grid_id)
   if free:get_area() ~= side:get_area() then
      return side - free
   end
   if size.y ~= 1 and (size.x == 1 or size.z == 1) and not (size.x == 1 and size.z == 1) then
      local c = side:get_bounds()
      c.max.y = c.max.y - V938.WALL_TOP_CUT
      if c.max.y <= c.min.y then
         c.max.y = c.min.y + 1
      end
      side = d.clip_solid(Region3(c), nav_grid_id)
   end
   local ext = side:extruded('y', 0, V938.SCAFFOLD_HEADROOM)
   free = d.clip_solid(ext, nav_grid_id)
   if free:get_area() ~= ext:get_area() then
      return ext - free
   end
   return nil
end

-- A thin piece's blocks behind the solid blocks on every side the planner tried, or nil to keep the whole region.
function V938.narrow_thin(region, nav_grid_id)
   local csg = _csg()
   local Point3, Cube3, Region3 = csg.Point3, csg.Cube3, csg.Region3
   local b = region:get_bounds()
   local size = { x = b.max.x - b.min.x, y = b.max.y - b.min.y, z = b.max.z - b.min.z }
   local normals = NORMALS
   if size.x > 1 or size.z > 1 then
      if size.x == 1 then
         normals = { NORMALS[3], NORMALS[4] }
      elseif size.z == 1 then
         normals = { NORMALS[1], NORMALS[2] }
      end
   end
   local out = Region3()
   for _, n in ipairs(normals) do
      local blocked = V938._side_blocked(region, n, size, nav_grid_id)
      if not blocked or blocked:empty() then
         return nil   -- this side passed the solid checks: the piece failed for another reason
      end
      for c in blocked:each_cube() do
         local lo, hi = math.max(c.min.y, b.min.y), math.min(c.max.y, b.max.y)
         if c.min.y >= b.max.y then
            lo, hi = b.max.y - 1, b.max.y
         end
         if lo < hi then
            out:add_region(region:intersect_cube(Cube3(Point3(c.min.x - n[1], lo, c.min.z - n[2]), Point3(c.max.x - n[1], hi, c.max.z - n[2]))))
         end
      end
   end
   if out:empty() then
      return nil
   end
   out:optimize('v938 blocked blocks')
   return out
end

-- The blocks of one failed piece that lie under its obstacles, or nil to keep the whole region.
function V938.narrow(region, nav_grid_id)
   local csg = _csg()
   local Point3, Cube3, Region3 = csg.Point3, csg.Cube3, csg.Region3
   local b = region:get_bounds()
   if not (b.max.x - b.min.x > 1 and b.max.z - b.min.z > 1) then
      -- thin pieces are not refused by _is_blocked (:630): scaffolding beside them is
      if V938.thin then
         return V938.narrow_thin(region, nav_grid_id)
      end
      return nil
   end
   local above = Cube3(Point3(b.min.x, b.max.y, b.min.z), Point3(b.max.x, b.max.y + V938.HEADROOM, b.max.z))
   local hits = V938._deps.colliding(above, nav_grid_id)
   if not hits or next(hits) == nil then
      return nil   -- not blocked: the piece failed for another reason
   end
   local out = Region3()
   for _, e in pairs(hits) do
      local s = V938._deps.shape_w(e)
      if s then
         for c in s:intersect_cube(above):each_cube() do
            out:add_region(region:intersect_cube(Cube3(Point3(c.min.x, b.min.y, c.min.z), Point3(c.max.x, b.max.y, c.max.z))))
         end
      end
   end
   if out:empty() then
      return nil   -- the obstacle is over the bounds but over none of the piece's blocks: show the piece
   end
   out:optimize('v938 blocked blocks')
   return out
end

-- Buildings a cell made (entity id -> true): their failures are counted apart and never spend the receipt.
V938.cell_buildings = {}
-- Picture cell only: true draws the stock (whole-piece) regions for the "before" shot in the same boot.
V938.bypass = false

local function _bkey(region)
   local b = region:get_bounds()
   return string.format('%d %d %d %d %d %d', b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
end
V938._bkey = _bkey

-- The payload with each narrowable region replaced; anything unexpected keeps the region as stock gave it. fixtures:
-- the bounds keys of the building's fixtures, whose regions are kept.
function V938.refine(payload, nav_grid_id, is_cell, fixtures)
   if type(payload) ~= 'table' then return payload end
   _c.failures = _c.failures + 1
   local out = {}
   local before, after, any = 0, 0, false
   for i, region in ipairs(payload) do
      _c.regions = _c.regions + 1
      local ok, r = true, nil
      local okF, fk = pcall(_bkey, region)
      if not (okF and type(fixtures) == 'table' and fixtures[fk]) then
         ok, r = pcall(V938.narrow, region, nav_grid_id)
      end
      if not ok then _c.faults = _c.faults + 1 end
      if ok and r then
         _c.narrowed = _c.narrowed + 1
         any = true
         pcall(function() before = before + region:get_area(); after = after + r:get_area() end)
         out[i] = r
      else
         _c.kept = _c.kept + 1
         out[i] = region
      end
   end
   if any and is_cell then
      _c.cell_narrowed = (_c.cell_narrowed or 0) + 1
   elseif any and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V938 DELIVERED #1 a failed building plan marks the blocked blocks: %d of %d red regions narrowed, %d blocks -> %d',
         _c.narrowed, _c.regions, before, after)
   end
   return out
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find('building2/plan/jobs/plan_job', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- Wraps set_failure_payload on the live plan job class; exposed for the offline test.
function V938._wrap(PJ)
   assert(type(PJ) == 'table', 'ComputePlanJob missing')
   assert(rawget(PJ, '_aoc_v938') == nil, 'already patched')
   -- the stock plan file: the pieces it checks and the failure it reports (:617-699, :701-748)
   _pin(PJ._process_chunk, '_process_chunk', 617, 699)
   _pin(PJ._process_fixture, '_process_fixture', 701, 748)
   -- PersistentJob's (persistent_job.lua:108-110) as unclasslib copies it into the class: a wrapper that calls the base
   -- body on the base part (unclasslib.lua:397-401); not redefined by the plan job
   local inherited = PJ.set_failure_payload
   local inh = rawget(PJ, '__inherited')
   assert(type(inherited) == 'function' and type(inh) == 'table' and inh.set_failure_payload == inherited,
      'set_failure_payload is not the inherited PersistentJob method; shape unknown')
   PJ._aoc_v938 = true
   PJ._aoc_v938_old = inherited
   PJ.set_failure_payload = function(self, payload)
      local refined = payload
      local okN, nav = pcall(function() return self._sv._nav_grid_id end)
      if okN and nav ~= nil and V938.bypass ~= true then
         local okB, bid = pcall(function() return self._sv._building:get_id() end)
         local fixtures = {}
         pcall(function()
            for _, piece in pairs(self._sv._building_pieces) do
               if piece:get('stonehearth:build2:building_piece'):is_fixture() then
                  fixtures[_bkey(radiant.entities.get_world_region(piece))] = true
               end
            end
         end)
         local ok, r = pcall(V938.refine, payload, nav, okB and V938.cell_buildings[bid] == true, fixtures)
         if ok then refined = r else _c.faults = _c.faults + 1 end
      end
      return inherited(self, refined)
   end
end

local function _install()
   local PJ = radiant.mods.require('stonehearth.components.building2.plan.jobs.plan_job')
   V938._wrap(PJ)
end

function V938.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v938_fix', true) == false then
      log:always('PATCH v938_fix SKIPPED (kill switch mods.aoc.v938_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v938_fix %s', ok and ('INSTALLED (a failed building plan marks the blocks under the obstacle, not the whole piece'
      .. '; thin pieces: the blocks beside the solid blocks)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v938', _c) end)
   end
end

return V938
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 03ec639a
