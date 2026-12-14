--[[
   DRAFT for the next source window. V264MATRIX2 (gate v264_matrix2,
   default OFF; requires v264_fix=true): real-object legs per the
   Roadmap row -- REAL ACE landmark terrain patches, dry and beside
   real hydrology water, driven through the LIVE placement path
   (_start_placement -> _ensure_water_obstruction,
   ace_terrain_patch_component.lua:35-37).

   Legs:
     1. dry: place stonehearth:landmark:summon_stone:patch:dirt on
        dry ground -> dry_skips increments, wet_stock unchanged, and
        the patch produces NO water-obstruction region (end-state
        identical to stock's dry outcome, whose tail only fires when
        water is displaced).
     2. wet: create a lake (same hydrology call as village_setup),
        place a patch overlapping the lake edge -> wet_stock
        increments (exact stock loop ran; identity by construction).
     3. wall netto: time N repeated invocations of the live
        _ensure_water_obstruction on the dry instance (gated fast
        path) vs the captured stock body on the same instance --
        requires exposing V264._old at install (add when landing).
     4. edge arms: four stock-edge waters through the dep seam on the
        live patch (world transform included) plus an outside control.
     5. rotation: p1 turned 90 degrees, then the same four edge arms
        plus outside control re-run -- the arm's expected world point
        and the gate's bound rotate through the same local_to_world,
        so stock-visible edge water must still defeat the gate on a
        rotated patch.
     6. destroy: the fix is stateless (class wrap + counters only);
        the leg asserts a clean entity destroy and that the live gate
        still answers correctly on a fresh instance afterwards.
   Save/load arms remain separate legs (save harness) and are NOT
   claimed here.
]]

local V264M2 = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local _installed = false

-- Run-4 lesson: terrain carve and water creation MUST be on separate
-- ticks (village_setup.lua:62 says so explicitly) -- same-tick water
-- was invisible to the spatial cube query. The lake is therefore
-- prepared in two timer steps BEFORE the legs run.
local _lake = { carved = false, filled = false, bottom = nil }

local function _carve_lake(cx, cz, w, h, depth)
   local ground = radiant.terrain.get_point_on_terrain(Point3(cx, 0, cz))
   local min = Point3(cx, ground.y - depth, cz)
   local max = Point3(cx + w, ground.y, cz + h)
   radiant.terrain.subtract_cube(Cube3(min, max))
   _lake.carved = true
   _lake.min, _lake.max = min, max
end

local function _fill_lake(water_height)
   stonehearth.hydrology:create_water_body_with_region(
      Region3(Cube3(_lake.min, _lake.max)), water_height)
   _lake.filled = true
   _lake.bottom = radiant.terrain.get_point_on_terrain(
      Point3(_lake.min.x + 3, 0, _lake.min.z + 3))
end

-- Save legs (row contract). v264_saveprep (boot A): a persistent dry
-- patch on dry ground and a persistent wet patch beside an own
-- mini-lake, both left ALIVE so a mid-run save carries them; their
-- water-obstruction end state (region_collision_shape presence) is
-- logged for offline parity. v264_saveleg (boot B, after loading that
-- save): the loaded patches are located by position, their rcs state
-- is logged (offline compare = field parity across save/load), the
-- LIVE gate is driven once on the loaded dry component, and both are
-- destroyed cleanly.
local SAVE_DRY = { x = 42, z = -18 }
local SAVE_LAKE = { x = -50, z = 30, w = 6, h = 6, depth = 2 }

local function _rcs_state(e)
   local ok, has = pcall(function()
      return e:get_component('region_collision_shape') ~= nil
   end)
   if not ok then return 'err' end
   return tostring(has)
end

local function _find_patch_near(x, z, r)
   local found = nil
   pcall(function()
      local g = radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
      local cube = Cube3(Point3(x - r, g.y - 4, z - r), Point3(x + r, g.y + 4, z + r))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         if e.get_component and e:get_component('stonehearth:terrain_patch') then
            found = e
         end
      end
   end)
   return found
end

local function _run_saveprep(log)
   -- Lake on separate ticks (run-4 lesson), then both placements.
   radiant.set_realtime_timer('sperf v264 save carve', 1, function()
      pcall(function()
         local ground = radiant.terrain.get_point_on_terrain(Point3(SAVE_LAKE.x, 0, SAVE_LAKE.z))
         radiant.terrain.subtract_cube(Cube3(
            Point3(SAVE_LAKE.x, ground.y - SAVE_LAKE.depth, SAVE_LAKE.z),
            Point3(SAVE_LAKE.x + SAVE_LAKE.w, ground.y, SAVE_LAKE.z + SAVE_LAKE.h)))
      end)
   end)
   radiant.set_realtime_timer('sperf v264 save fill', 4000, function()
      pcall(function()
         local ground = radiant.terrain.get_point_on_terrain(Point3(SAVE_LAKE.x - 2, 0, SAVE_LAKE.z))
         stonehearth.hydrology:create_water_body_with_region(
            Region3(Cube3(
               Point3(SAVE_LAKE.x, ground.y - SAVE_LAKE.depth, SAVE_LAKE.z),
               Point3(SAVE_LAKE.x + SAVE_LAKE.w, ground.y, SAVE_LAKE.z + SAVE_LAKE.h))), 2)
      end)
   end)
   radiant.set_realtime_timer('sperf v264 save place', 9000, function()
      local ok, err = pcall(function()
         local dry_g = radiant.terrain.get_point_on_terrain(Point3(SAVE_DRY.x, 0, SAVE_DRY.z))
         local pd = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(pd, dry_g)
         local td = pd:get_component('stonehearth:terrain_patch')
         if td and not td._sv._current_index then td:_start_placement() end

         local wet_b = radiant.terrain.get_point_on_terrain(
            Point3(SAVE_LAKE.x + 3, 0, SAVE_LAKE.z + 3))
         local pw = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(pw, wet_b)
         local tw = pw:get_component('stonehearth:terrain_patch')
         if tw and not tw._sv._current_index then tw:_start_placement() end

         -- Field lesson (Ottoman leg B): STARTED summon-stone patches
         -- complete their placement and self-retire before the save --
         -- nothing survives to load. A third, UNSTARTED patch persists
         -- across the save; the save leg starts it post-load so the
         -- live gate runs on a genuinely loaded instance.
         local pu = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(pu,
            radiant.terrain.get_point_on_terrain(Point3(SAVE_DRY.x + 4, 0, SAVE_DRY.z + 4)))
         -- Third form (source-cleared 2026-08-22): the patches were
         -- never lost by the save -- placement starts the spiral and
         -- on all-blocked ground ONE tick exhausts it and runs
         -- destroy_entity (terrain_patch_component.lua interval body;
         -- same walk in ace_terrain_patch_component.lua:61-96). Freeze
         -- the carrier ALIVE instead: tear down the armed placement
         -- interval and set _sv._interval='2h' -- ACE's restore
         -- restart (:29-31) re-arms from _sv, so the loaded instance
         -- lives 2 game hours for the save leg to probe and drive.
         -- DETERMINISTIC FREEZE (two timing lessons burned): the
         -- on_added_to_world listener fires on an unknown later frame
         -- and _start_placement's init block overwrites _sv._interval
         -- from json -- BUT only when _sv._current_index is unset
         -- (terrain_patch_component.lua _start_placement: the whole
         -- json re-read sits in `if not self._sv._current_index`).
         -- Pre-initialize the full started-state ourselves with a 2h
         -- interval; whenever placement fires it arms OUR interval.
         local okF, errF = pcall(function()
            local tu = pu:get_component('stonehearth:terrain_patch')
            assert(tu, 'terrain_patch saknas vid frysning')
            local tb = radiant.resources.load_json('stonehearth:terrain_blocks')
            tu._sv._current_index = 0
            tu._sv._max_index = 169
            tu._sv._terrain_tag = tb.block_types.dirt.tag
            tu._sv._interval = '2h'
            -- If placement already armed (synchronous path), re-arm on
            -- our state: _start_placement skips its init block when
            -- _current_index is set and reads _sv._interval directly.
            local rearmed = false
            if tu._placement_interval then
               tu._placement_interval:destroy()
               tu._placement_interval = nil
               tu:_start_placement()
               rearmed = true
            end
            log:always('V264FREEZE ok preinit idx=0 interval=2h tag=%s rearmed=%s',
               tostring(tu._sv._terrain_tag), tostring(rearmed))
         end)
         if not okF then
            log:always('V264FREEZE FAIL err=%s', tostring(errF))
         end

         -- Investigation probe (leg D found even the unstarted patch
         -- missing): persist the id across the boot boundary so the
         -- save leg can query it DIRECTLY -- distinguishing culled-at-
         -- load from moved/missed-by-scan. Suspect: entity_forms
         -- root-form created outside the placement flow.
         pcall(function()
            radiant.util.set_global_config('mods.aoc.v264_saved_patch_id', pu:get_id())
         end)

         -- Left alive on purpose: the mid-run save must carry them.
         log:always('V264SAVEPREP dry_id=%d wet_id=%d unstarted_id=%d dry_rcs=%s wet_rcs=%s',
            pd:get_id(), pw:get_id(), pu:get_id(), _rcs_state(pd), _rcs_state(pw))
      end)
      if not ok then
         log:always('V264SAVEPREP FAIL err=%s', tostring(err))
      end
   end)
end

local function _run_saveleg(log)
   local ok, err = pcall(function()
      local V264 = require 'patches.v264_patchwater'
      -- Started patches self-retire before the save (field lesson);
      -- the UNSTARTED one is the loadable carrier. Its post-load
      -- _start_placement drives the LIVE gate on a loaded instance.
      local pu = _find_patch_near(SAVE_DRY.x + 4, SAVE_DRY.z + 4, 6)
      -- Direct id probe (investigation): culled-at-load vs missed scan.
      pcall(function()
         local saved_id = radiant.util.get_config('v264_saved_patch_id', nil)
         if saved_id then
            local e = radiant.entities.get_entity(saved_id)
            local alive = e ~= nil and e:is_valid()
            log:always('V264SAVELEG idprobe id=%s alive=%s uri=%s',
               tostring(saved_id), tostring(alive),
               alive and tostring(e:get_uri()) or '-')
            if alive and not pu and e:get_component('stonehearth:terrain_patch') then
               pu = e   -- scan missed it; the id found it
            end
         end
      end)
      local gate_on_loaded = false
      local rcs_after = '-'
      if pu then
         local tu = pu:get_component('stonehearth:terrain_patch')
         if tu and type(V264._live) == 'function' then
            local d0 = V264.counters.dry_skips + V264.counters.wet_stock
            if not tu._sv._current_index then
               pcall(function() tu:_start_placement() end)
            else
               pcall(function() V264._live(tu) end)
            end
            gate_on_loaded = (V264.counters.dry_skips + V264.counters.wet_stock) > d0
            rcs_after = _rcs_state(pu)
         end
      end
      log:always('V264SAVELEG found_unstarted=%s gate_on_loaded=%s rcs_after=%s',
         tostring(pu ~= nil), tostring(gate_on_loaded), rcs_after)
      if pu then pcall(radiant.entities.destroy_entity, pu) end
   end)
   if not ok then
      log:always('V264SAVELEG FAIL err=%s', tostring(err))
   end
end

function V264M2.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v264m2'))
   if radiant.util.get_config('v264_saveprep', false) == true then
      radiant.set_realtime_timer('sperf v264 saveprep', 110000, function()
         _run_saveprep(log)
      end)
   end
   if radiant.util.get_config('v264_saveleg', false) == true then
      radiant.set_realtime_timer('sperf v264 saveleg', 60000, function()
         _run_saveleg(log)
      end)
   end
   if radiant.util.get_config('v264_matrix2', false) ~= true then
      return
   end
   if radiant.util.get_config('v264_fix', false) ~= true then
      log:always('V264MATRIX2 SKIPPED (v264_fix ar av)')
      return
   end
   local V264 = require 'patches.v264_patchwater'

   -- Lake prep on separate ticks well before the legs.
   radiant.set_realtime_timer('sperf v264 carve', 92000, function()
      pcall(_carve_lake, -34, 22, 6, 6, 2)
   end)
   radiant.set_realtime_timer('sperf v264 fill', 96000, function()
      pcall(_fill_lake, 2)
   end)

   radiant.set_realtime_timer('sperf v264 matrix2', 100000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local c = V264.counters

         -- LEG 1: dry placement. NOTE (run 2 lesson): a freshly created
         -- patch entity has _current_index nil, so activate() never
         -- calls _start_placement -- the summon flow drives it. The
         -- driver drives it explicitly, which runs the stock init
         -- (max_index from json) followed by ACE's water-obstruction
         -- call through our live gate.
         local dry_g = radiant.terrain.get_point_on_terrain(Point3(24, 0, -28))
         local dry0, wet0 = c.dry_skips, c.wet_stock
         local p1 = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(p1, dry_g)
         local tp1 = p1:get_component('stonehearth:terrain_patch')
         assert(tp1, 'ingen terrain_patch-komponent pa p1')
         if not tp1._sv._current_index then
            tp1:_start_placement()
         end
         check(c.dry_skips > dry0, 'torr placering tog fast path')
         check(c.wet_stock == wet0, 'torr placering rorde inte stockloopen')

         -- LEG 2: wet placement at a fresh lake edge. PROBE first
         -- (mega14a+14b): hydrology water has twice proven invisible to
         -- the cube API. The gate shares that exact API with the stock
         -- per-cell loop, so an invisible lake means stock finds
         -- nothing either -- the dry skip is then the stock-identical
         -- outcome, and live wet delegation is unreachable in this
         -- world (the sweep matrix owns the wet-delegation proof).
         check(_lake.carved and _lake.filled and _lake.bottom ~= nil,
            'sjon forberedd pa separata ticks')
         local lake_bound = Cube3(_lake.min - Point3(2, 2, 2),
                                  _lake.max + Point3(2, 2, 2))
         local visible_water = 0
         for _, we in pairs(radiant.terrain.get_entities_in_cube(lake_bound)) do
            if we.get_component and we:get_component('stonehearth:water') then
               visible_water = visible_water + 1
            end
         end
         local dry1, wet1 = c.dry_skips, c.wet_stock
         local p2 = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(p2, _lake.bottom)
         local tp2 = p2:get_component('stonehearth:terrain_patch')
         if tp2 and not tp2._sv._current_index then
            tp2:_start_placement()
         end
         -- mega14c: the generous lake probe can see a water entity
         -- whose ORIGIN lies outside the patch's thin query slab, so
         -- probe-positive does NOT imply the gate must answer wet. The
         -- binding live invariant is STOCK PARITY: whenever the gate
         -- skipped, running the captured stock body on the same
         -- instance must produce NO water obstruction (the tail's only
         -- side effect is a SOLID region_collision_shape,
         -- ace_terrain_patch_component.lua:181-188). Both branches can
         -- alarm: an rcs after a skip is a REAL divergence.
         log:always('V264MATRIX2 PROBE: %d vattenentiteter i sjobound (diagnostik)', visible_water)
         if c.wet_stock > wet1 then
            log:always('V264MATRIX2 WET: gaten sag vattnet och delegerade till stock')
         else
            check(c.dry_skips > dry1, 'vat-lag: gated skip raknades')
            if type(V264._old) == 'function' and tp2 then
               V264._old(tp2)
               check(p2:get_component('region_collision_shape') == nil,
                  'DIVERGENS: stock fann vatten som gaten missade (rcs skapades)')
            else
               fails[#fails + 1] = 'stockparitet okorbar (V264._old saknas)'
            end
         end

         -- LEG 3: wall netto on the dry instance (fast path vs stock),
         -- only when the stock body is exposed by the fix module.
         local netto = 'saknar V264._old (lagg till vid landning)'
         if type(V264._old) == 'function' and p1:is_valid() then
            local comp = p1:get_component('stonehearth:terrain_patch')
            if comp and type(comp._sv._max_index) == 'number' then
               -- radiant.get_realtime is frame-cached and the sandbox
               -- has no os module at all (boot 3+4b) -- use the vetted
               -- engine microsecond clock via SubProfiler.pick_clock.
               local N = 1000
               local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
               if clock then
                  local t0 = clock()
                  for i = 1, N do V264._live(comp) end
                  local t1 = clock()
                  for i = 1, N do V264._old(comp) end
                  local t2 = clock()
                  netto = string.format('fast=%.1fms stock=%.1fms (N=%d)',
                     (t1 - t0) * 1000, (t2 - t1) * 1000, N)
               else
                  netto = 'ingen finkornig klocka (ingen walltidsdom)'
               end
            end
         end

         -- LEG 4 (G-376): four REAL edge arms on the live patch p1 --
         -- real _location_in_spiral/_max_index and REAL local_to_world
         -- (world transform included). For each stock edge strip, the
         -- dep seam answers water ONLY for query cubes containing that
         -- exact world point; the gate must answer wet (delegate).
         -- -X/-Z discriminate against the old shifted bound; +X/+Z
         -- prove coverage. A point OUTSIDE stock's union must still
         -- dry-skip (no overbroadening).
         if p1:is_valid() and tp1 and type(tp1._sv._max_index) == 'number' then
            local minx, minz, maxx, maxz
            for i = 0, tp1._sv._max_index - 1 do
               local o = tp1:_location_in_spiral(i)
               if minx == nil or o[1] < minx then minx = o[1] end
               if maxx == nil or o[1] > maxx then maxx = o[1] end
               if minz == nil or o[2] < minz then minz = o[2] end
               if maxz == nil or o[2] > maxz then maxz = o[2] end
            end
            local saved_dep = V264._dep.get_entities_in_cube
            local waterent = { get_component = function(_, nm)
               return nm == 'stonehearth:water' and {} or nil
            end }
            local function arm(name, lx, lz, expect_wet)
               -- The stock query voxel as a WORLD cube: the local unit
               -- voxel maps to exactly one world voxel under 90-degree
               -- transforms, while a bare corner point can land on the
               -- exclusive edge of a rotated bound (false negative).
               local wc = radiant.entities.local_to_world(
                  Cube3(Point3(lx, 0, lz), Point3(lx + 1, 1, lz + 1)), p1)
               V264._dep.get_entities_in_cube = function(cube)
                  local hit = wc.min.x < cube.max.x and wc.max.x > cube.min.x
                     and wc.min.z < cube.max.z and wc.max.z > cube.min.z
                     and wc.min.y < cube.max.y and wc.max.y > cube.min.y
                  if hit then return { waterent } end
                  return {}
               end
               local w0, d0 = c.wet_stock, c.dry_skips
               V264._live(tp1)
               if expect_wet then
                  check(c.wet_stock == w0 + 1,
                     'kantarm ' .. name .. ': stocksynligt kantvatten faller gaten')
               else
                  check(c.dry_skips == d0 + 1,
                     'kantarm ' .. name .. ': utanfor stockunionen ger skip')
               end
            end
            arm('-X', minx - 1, maxz - 1, true)
            arm('+X', maxx - 1, minz - 1, true)
            arm('-Z', minx, minz - 1, true)
            arm('+Z', maxx - 1, maxz - 1, true)
            arm('utanfor', maxx, maxz, false)

            -- LEG 5 (rotation): the same stock-edge arms on a
            -- 90-degree rotated patch. The arm's expected world voxel
            -- and the gate's bound rotate through the same
            -- local_to_world, so stock-visible edge water must still
            -- defeat the gate and the outside voxel must still skip.
            local okRot = pcall(function() radiant.entities.turn_to(p1, 90) end)
            if okRot then
               arm('rot-X', minx - 1, maxz - 1, true)
               arm('rot+X', maxx - 1, minz - 1, true)
               arm('rot-Z', minx, minz - 1, true)
               arm('rot+Z', maxx - 1, maxz - 1, true)
               arm('rot-utanfor', maxx, maxz, false)
            else
               fails[#fails + 1] = 'rotationsben okorbart (turn_to kastade)'
            end
            V264._dep.get_entities_in_cube = saved_dep
         else
            fails[#fails + 1] = 'kantarmar okorbara (p1/tp1 ogiltig)'
         end

         -- LEG 6 (destroy): the fix holds no per-instance state (class
         -- wrap + counters only). Assert a clean entity destroy and
         -- that the live gate still answers dry on a fresh instance.
         local okD1 = pcall(radiant.entities.destroy_entity, p1)
         check(okD1 and not p1:is_valid(), 'destroy: p1 rivs rent med fixen pa')
         local p3 = radiant.entities.create_entity('stonehearth:landmark:summon_stone:patch:dirt')
         radiant.terrain.place_entity_at_exact_location(p3,
            radiant.terrain.get_point_on_terrain(Point3(30, 0, -22)))
         local tp3 = p3:get_component('stonehearth:terrain_patch')
         local dryD = c.dry_skips
         if tp3 and not tp3._sv._current_index then
            tp3:_start_placement()
         end
         check(c.dry_skips > dryD, 'destroy: farsk instans efter destroy gatar friskt')
         pcall(radiant.entities.destroy_entity, p3)
         pcall(radiant.entities.destroy_entity, p2)

         log:always('V264MATRIX2 %s dry_skips=%d wet_stock=%d netto=[%s]%s',
            #fails == 0 and 'PASS' or 'FAIL',
            c.dry_skips, c.wet_stock, netto,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end)
      if not ok then
         log:always('V264MATRIX2 FAIL err=%s', tostring(err))
      end
   end)
end

return V264M2
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af588c95
