--[[
   Benchmark v3 world pack (server VM only): world and entity infrastructure under fixed, scripted work.

   Every scenario builds its fixture in setup at fixed coordinates, with inputs from fixed data or ctx.rng, calls the
   same APIs in the same order on every rep, ends each rep in its post-setup state and destroys everything it created
   in teardown; a setup that fails part-way destroys what it already made. Fingerprints are counts, areas, coordinates
   and distances, never entity ids, so repeated runs in one boot and runs in different boots compare equal.

   All scenarios are sync: the engine has synchronous entry points for every path covered here, including A*
   (pathfinder component get_sync_pathfinder + search_until_travelled, the follow_path/restock form).

   Two stock helpers draw from the game RNG internally: find_placement_point (its start cell) and
   find_closest_standable_point_to (its scan direction). Their fixtures make every draw cost the same work and the
   fingerprints exclude the drawn values.

   Layout on the flat 128x128 bench3 world (x range, z range; the town banner at 0,0 is avoided):
     lifecycle   16..23   16..20     forms       16..38   26        components  -48..-17  16..22
     points     -48..-17 -48..-17    cubes       30..52  -50..-28   placement    36..60   36..60
     moves       49..58  -13..-1     direct      16..48  -30..-14   astar       -62..-31 -14..16
     select     -44..-22  40..58     inventory  -60..-38  46..58    stockpile   -48..-41  32..39
   The ground height is read once through the placement path the micro world uses (a probe at -62,-62).
]]

local PLAYER = 'player_1'
local LOG = 'stonehearth:resources:wood:oak_log'
local STONE = 'stonehearth:resources:stone:hunk_of_stone'
local TABLE = 'stonehearth:furniture:table_for_one'
local TRANSIENT = 'stonehearth:object:transient'
local ASTAR_RANGE = 200

-- stock aliases read by world_data_lookup (each present in stonehearth/manifest.json)
local DATA_ALIASES = {
   'resources:wood:oak_log', 'resources:stone:hunk_of_stone', 'resources:fiber:silkweed_bundle',
   'resources:fiber:wool_bundle', 'resources:coal:lump_of_coal', 'resources:copper:ore', 'resources:gold:ore',
   'resources:clay:clay_mound', 'resources:herb:brightbell', 'resources:herb:frostsnap', 'resources:deer_pelt',
   'resources:feathers:poyo_feathers',
   'furniture:table_for_one', 'furniture:simple_wooden_chair', 'furniture:comfy_bed', 'furniture:dining_table',
   'furniture:bench', 'furniture:stone_chair', 'furniture:stone_table', 'furniture:dresser', 'furniture:writing_desk',
   'furniture:not_much_of_a_bed',
   'containers:large_crate', 'containers:small_crate', 'containers:stone_chest', 'containers:log_pile',
   'containers:output_box:wood', 'containers:input_bin:woven',
   'decoration:wooden_garden_lantern', 'decoration:stone_brazier', 'decoration:firepit', 'decoration:fur_rug',
   'decoration:sundial', 'decoration:wooden_sign', 'decoration:bird_bath', 'decoration:stone_torch',
   'food:berries:berry_basket', 'food:corn:corn_basket', 'food:flour', 'food:egg', 'food:pie_berry', 'food:sausage',
   'armor:wooden_shield', 'armor:leather_vest', 'consumables:light_bandage', 'consumables:healing_tonic:small',
   'consumables:seeds:wheat_seeds', 'loot:gold',
}

local function is_log(entity)
   return entity:get_uri() == LOG
end

return function(Core, vm)
   assert(vm == 'server', 'benchmark.bench3.packs.world is a server-only pack')

   local Point2 = _radiant.csg.Point2
   local Point3 = _radiant.csg.Point3
   local Cube3 = _radiant.csg.Cube3
   local Region3 = _radiant.csg.Region3
   local csg_lib = require 'stonehearth.lib.csg.csg_lib'
   local forms_lib = require 'stonehearth.lib.entity_forms.entity_forms_lib'

   -- shared helpers live in one table so every scenario closure needs a single upvalue for them
   local H = {}
   local ground = {}

   -- surface height of the flat world, read once through radiant.terrain.place_entity at y=1
   function H.ground_y()
      if ground.y then
         return ground.y
      end
      local probe = radiant.entities.create_entity(LOG)
      local ok, y = pcall(function()
         radiant.terrain.place_entity(probe, Point3(-62, 1, -62))
         local p = radiant.entities.get_world_grid_location(probe)
         assert(p, 'ground probe was not placed')
         return p.y
      end)
      radiant.entities.destroy_entity(probe)
      if not ok then
         error(y, 0)
      end
      ground.y = y
      return y
   end

   function H.make(st, uri, owner)
      local e = radiant.entities.create_entity(uri, { owner = owner })
      st.ents[#st.ents + 1] = e
      return e
   end

   function H.place(e, x, y, z)
      radiant.terrain.place_entity_at_exact_location(e, Point3(x, y, z))
      return e
   end

   function H.destroy_list(list)
      for i = #list, 1, -1 do
         local e = list[i]
         list[i] = nil
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
         end
      end
   end

   -- a solid box: a transient entity with a SOLID collision region, the shape structures add at runtime
   function H.solid_box(st, x, y, z, sx, sy, sz)
      local e = H.make(st, TRANSIENT, nil)
      local region = _radiant.sim.alloc_region3()
      region:modify(function(cursor)
         cursor:add_cube(Cube3(Point3(0, 0, 0), Point3(sx, sy, sz)))
      end)
      local rcs = e:add_component('region_collision_shape')
      rcs:set_region(region)
      rcs:set_region_collision_type(_radiant.om.RegionCollisionShape.SOLID)
      return H.place(e, x, y, z)
   end

   -- a humanoid-sized mob without AI: the entity the placement and path queries are asked for
   function H.walker(st)
      local e = H.make(st, TRANSIENT, PLAYER)
      e:add_component('mob'):set_mob_collision_type(_radiant.om.Mob.HUMANOID)
      return e
   end

   function H.area_of(entity, component)
      return entity:get_component(component):get_region():get():get_area()
   end

   function H.items_of(inventory, uri)
      local entry = inventory:get_items_of_type(uri)
      return entry and entry.count or 0
   end

   function H.same_point(a, b)
      return a.x == b.x and a.y == b.y and a.z == b.z
   end

   -- st.live: entities a rep creates; st.ents: the fixture; st.after: forms that normally die with their root
   local function teardown_state(def, st)
      local err = nil
      if def.teardown then
         local ok, e = pcall(def.teardown, st)
         if not ok then
            err = e
         end
      end
      H.destroy_list(st.live)
      H.destroy_list(st.ents)
      H.destroy_list(st.after)
      if err then
         error(err, 0)
      end
   end

   local function add(def)
      Core.register({
         name = def.name,
         group = 'world',
         kind = 'sync',
         ops = def.ops,
         setup = function(ctx)
            local st = { ents = {}, live = {}, after = {} }
            local ok, err = pcall(def.setup, st, ctx)
            if not ok then
               pcall(teardown_state, def, st)
               error(err, 0)
            end
            return st
         end,
         rep = function(st, ctx)
            def.rep(st, ctx)
         end,
         check = function(st)
            return Core.fingerprint(st.res)
         end,
         teardown = function(st)
            teardown_state(def, st)
         end,
      })
   end

   ------------------------------------------------------------------------------------------------------------------
   -- csg: native Region3 operations on fixed shapes (no world state)

   add({
      name = 'world_csg_ops', ops = 256,
      setup = function(st, ctx)
         local shapes = {}
         for s = 1, 16 do
            local r = Region3()
            for _ = 1, 4 do
               local x, y, z = ctx.rng.int(0, 24), ctx.rng.int(0, 6), ctx.rng.int(0, 24)
               r:add_cube(Cube3(Point3(x, y, z), Point3(x + ctx.rng.int(1, 4), y + ctx.rng.int(1, 3), z + ctx.rng.int(1, 4))))
            end
            shapes[s] = r
         end
         local probes = {}
         for k = 1, 8 do
            probes[k] = Point3(ctx.rng.int(0, 28), ctx.rng.int(0, 8), ctx.rng.int(0, 28))
         end
         st.shapes, st.probes = shapes, probes
         st.offsets = { Point3(3, 0, -2), Point3(-5, 1, 4), Point3(0, -1, 7), Point3(9, 2, 1) }
         st.grow = Point3(1, 0, 1)
      end,
      rep = function(st)
         local shapes, probes, offsets, grow = st.shapes, st.probes, st.offsets, st.grow
         local area, bounds, hits, inside, closest = 0, 0, 0, 0, 0
         for i = 1, 256 do
            local a = shapes[(i % 16) + 1]
            local b = shapes[((i * 7 + 3) % 16) + 1]
            local p = probes[(i % 8) + 1]
            local u = a:duplicate()
            u:add_region(b)
            u:optimize('bench3 world_csg_ops')
            local d = a:duplicate()
            d:subtract_region(b)
            local x = a:intersect_region(b)
            local t = a:translated(offsets[(i % 4) + 1])
            local g = a:inflated(grow)
            local e = b:extruded('y', 0, 1)
            area = area + u:get_area() + d:get_area() + x:get_area() + t:get_area() + g:get_area() + e:get_area()
            local bb = u:get_bounds()
            bounds = bounds + bb.min.x + bb.min.y + bb.min.z + bb.max.x + bb.max.y + bb.max.z
            if a:intersects_region(b) then
               hits = hits + 1
            end
            if u:contains(p) then
               inside = inside + 1
            end
            local c = a:get_closest_point(p)
            closest = closest + c.x + c.y + c.z
         end
         st.res = { area = area, bounds = bounds, hits = hits, inside = inside, closest = closest }
      end,
   })

   -- csg_lib (Lua over native regions): connectivity, footprint, inflation, adjacency; every value is invariant
   -- to how the engine splits a region into cubes
   add({
      name = 'world_csg_lib', ops = 32,
      setup = function(st, ctx)
         local shapes = {}
         for s = 1, 32 do
            local r = Region3()
            for _ = 1, 5 do
               local x, y, z = ctx.rng.int(0, 14), ctx.rng.int(0, 4), ctx.rng.int(0, 14)
               r:add_cube(Cube3(Point3(x, y, z), Point3(x + ctx.rng.int(1, 5), y + ctx.rng.int(1, 3), z + ctx.rng.int(1, 5))))
            end
            shapes[s] = r
         end
         st.shapes = shapes
      end,
      rep = function(st)
         local shapes = st.shapes
         local pieces, piece_area, foot, inflated, adjacent = 0, 0, 0, 0, 0
         for i = 1, 32 do
            local r = shapes[i]
            local parts = csg_lib.get_contiguous_regions(r)
            pieces = pieces + #parts
            for k = 1, #parts do
               piece_area = piece_area + parts[k]:get_area()
            end
            foot = foot + csg_lib.get_region_footprint(r):get_area()
            inflated = inflated + csg_lib.get_non_diagonal_xyz_inflated_region(r):get_area()
            if csg_lib.are_adjacent_regions(r, shapes[(i % 32) + 1]) then
               adjacent = adjacent + 1
            end
         end
         st.res = { pieces = pieces, piece_area = piece_area, foot = foot, inflated = inflated, adjacent = adjacent }
      end,
   })

   ------------------------------------------------------------------------------------------------------------------
   -- data: cached JSON, entity data, component data and catalog lookups over a fixed alias list

   add({
      name = 'world_data_lookup', ops = 16 * #DATA_ALIASES,
      setup = function(st)
         local uris = {}
         for i, alias in ipairs(DATA_ALIASES) do
            uris[i] = 'stonehearth:' .. alias
         end
         st.uris = uris
      end,
      rep = function(st)
         local uris, catalog = st.uris, stonehearth.catalog
         local count = #uris
         local loaded, cat, worth, forms, cataloged, items, wood, path_len = 0, 0, 0, 0, 0, 0, 0, 0
         for _ = 1, 16 do
            for i = 1, count do
               local uri = uris[i]
               if radiant.resources.load_json(uri) then
                  loaded = loaded + 1
               end
               if radiant.entities.get_entity_data(uri, 'stonehearth:catalog') then
                  cat = cat + 1
               end
               local nw = radiant.entities.get_entity_data(uri, 'stonehearth:net_worth')
               if nw and nw.value_in_gold then
                  worth = worth + nw.value_in_gold
               end
               if radiant.entities.get_component_data(uri, 'stonehearth:entity_forms') then
                  forms = forms + 1
               end
               if catalog:get_catalog_data(uri) then
                  cataloged = cataloged + 1
               end
               if catalog:is_item(uri) then
                  items = items + 1
               end
               if catalog:is_material(uri, 'wood') then
                  wood = wood + 1
               end
               local path = radiant.resources.convert_to_canonical_path(uri)
               if path then
                  path_len = path_len + #path
               end
            end
         end
         st.res = { loaded = loaded, cat = cat, worth = worth, forms = forms, cataloged = cataloged, items = items,
                    wood = wood, path_len = path_len }
      end,
   })

   ------------------------------------------------------------------------------------------------------------------
   -- terrain and physics point queries over a 32x32 grid with logs and solid boxes in it

   add({
      name = 'world_terrain_points', ops = 1024,
      setup = function(st, ctx)
         local y = H.ground_y()
         local x0, z0 = -48, -48
         local taken = {}
         local boxes = { { 4, 4 }, { 20, 4 }, { 4, 20 }, { 20, 20 } }
         for _, b in ipairs(boxes) do
            H.solid_box(st, x0 + b[1], y, z0 + b[2], 2, 2, 2)
            for dx = 0, 1 do
               for dz = 0, 1 do
                  taken[(b[1] + dx) * 32 + b[2] + dz] = true
               end
            end
         end
         local logs = 0
         while logs < 16 do
            local cx, cz = ctx.rng.int(0, 31), ctx.rng.int(0, 31)
            local key = cx * 32 + cz
            if not taken[key] then
               taken[key] = true
               H.place(H.make(st, LOG, PLAYER), x0 + cx, y, z0 + cz)
               logs = logs + 1
            end
         end
         st.walker = H.walker(st)
         local ground_pts, air_pts = {}, {}
         for i = 0, 1023 do
            local x, z = x0 + (i % 32), z0 + math.floor(i / 32)
            ground_pts[i + 1] = Point3(x, y, z)
            air_pts[i + 1] = Point3(x, y + 3, z)
         end
         st.ground_pts, st.air_pts = ground_pts, air_pts
      end,
      rep = function(st)
         local ground_pts, air_pts, walker = st.ground_pts, st.air_pts, st.walker
         local top, standable, blocked, supported, occupied, drop = 0, 0, 0, 0, 0, 0
         for i = 1, 1024 do
            local p = ground_pts[i]
            local t = radiant.terrain.get_point_on_terrain(p)
            if t then
               top = top + t.y
            end
            if radiant.terrain.is_standable(p) then
               standable = standable + 1
            end
            if radiant.terrain.is_blocked(p) then
               blocked = blocked + 1
            end
            if radiant.terrain.is_supported(p) then
               supported = supported + 1
            end
            if _physics:is_occupied(p, 0) then
               occupied = occupied + 1
            end
            drop = drop + radiant.terrain.get_standable_point(walker, air_pts[i]).y
         end
         st.res = { top = top, standable = standable, blocked = blocked, supported = supported, occupied = occupied,
                    drop = drop }
      end,
   })

   -- spatial queries: entities in cubes, regions and points over an 8x8 log grid
   add({
      name = 'world_entities_in_cube', ops = 576,
      setup = function(st, ctx)
         local y = H.ground_y()
         for i = 0, 63 do
            H.place(H.make(st, LOG, PLAYER), 32 + 2 * (i % 8), y, -48 + 2 * math.floor(i / 8))
         end
         local cubes, regions, pts = {}, {}, {}
         for i = 1, 256 do
            local x, z = ctx.rng.int(30, 46), ctx.rng.int(-50, -34)
            local y0 = y - ctx.rng.int(0, 1)
            cubes[i] = Cube3(Point3(x, y0, z), Point3(x + ctx.rng.int(1, 6), y + 1, z + ctx.rng.int(1, 6)))
         end
         for i = 1, 64 do
            local r = Region3()
            r:add_cube(cubes[i])
            r:add_cube(cubes[i + 64])
            r:add_cube(cubes[i + 128])
            regions[i] = r
         end
         for i = 1, 256 do
            pts[i] = Point3(ctx.rng.int(31, 47), y, ctx.rng.int(-49, -33))
         end
         st.cubes, st.regions, st.pts = cubes, regions, pts
      end,
      rep = function(st)
         local cubes, regions, pts = st.cubes, st.regions, st.pts
         local raw, logs, region_logs, point_logs = 0, 0, 0, 0
         for i = 1, 256 do
            for _, e in pairs(radiant.terrain.get_entities_in_cube(cubes[i])) do
               raw = raw + 1
               if e:get_uri() == LOG then
                  logs = logs + 1
               end
            end
         end
         for i = 1, 64 do
            for _ in pairs(radiant.terrain.get_entities_in_region(regions[i], is_log)) do
               region_logs = region_logs + 1
            end
         end
         for i = 1, 256 do
            for _ in pairs(radiant.terrain.get_entities_at_point(pts[i], is_log)) do
               point_logs = point_logs + 1
            end
         end
         st.res = { raw = raw, logs = logs, region_logs = region_logs, point_logs = point_logs }
      end,
   })

   -- placement searches: find_placement_point on open ground (hits its first cell) and an exhaustive
   -- find_closest_standable_point_to from points in the air (scans all 169 cells of radius 6)
   add({
      name = 'world_placement_search', ops = 64,
      setup = function(st, ctx)
         local y = H.ground_y()
         st.walker = H.walker(st)
         local origins, air = {}, {}
         for i = 1, 32 do
            origins[i] = Point3(ctx.rng.int(38, 58), y, ctx.rng.int(38, 58))
            air[i] = Point3(ctx.rng.int(38, 58), y + 4, ctx.rng.int(38, 58))
         end
         st.origins, st.air = origins, air
      end,
      rep = function(st)
         local origins, air, walker = st.origins, st.air, st.walker
         local found, in_box, missed, same = 0, 0, 0, 0
         for i = 1, 32 do
            local o = origins[i]
            local pt, ok = radiant.terrain.find_placement_point(o, 0, 2)
            if ok then
               found = found + 1
            end
            if pt.y == o.y and math.abs(pt.x - o.x) <= 2 and math.abs(pt.z - o.z) <= 2 then
               in_box = in_box + 1
            end
         end
         for i = 1, 32 do
            local pt, ok = radiant.terrain.find_closest_standable_point_to(air[i], 6, walker, true)
            if not ok then
               missed = missed + 1
            end
            if H.same_point(pt, air[i]) then
               same = same + 1
            end
         end
         st.res = { found = found, in_box = in_box, missed = missed, same = same }
      end,
   })

   -- mob moves: 48 logs each walk an 8-cell ring twice (move_to, turn_to, location read) and return home
   add({
      name = 'world_mob_moves', ops = 816,
      setup = function(st)
         local y = H.ground_y()
         local ring = { { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 } }
         local movers, homes, ways = {}, {}, {}
         for i = 0, 47 do
            local x, z = 50 + (i % 8), -12 + 2 * math.floor(i / 8)
            homes[i + 1] = Point3(x, y, z)
            movers[i + 1] = H.place(H.make(st, LOG, PLAYER), x, y, z)
            local w = {}
            for k = 1, 8 do
               w[k] = Point3(x + ring[k][1], y, z + ring[k][2])
            end
            ways[i + 1] = w
         end
         st.movers, st.homes, st.ways = movers, homes, ways
      end,
      rep = function(st)
         local movers, homes, ways = st.movers, st.homes, st.ways
         local trail = 0
         for i = 1, 48 do
            local e, w = movers[i], ways[i]
            for k = 1, 16 do
               radiant.entities.move_to(e, w[(k - 1) % 8 + 1])
               radiant.entities.turn_to(e, 45 * k)
               local p = radiant.entities.get_world_grid_location(e)
               trail = trail + p.x * 3 + p.z
            end
            radiant.entities.move_to(e, homes[i])
            radiant.entities.turn_to(e, 0)
         end
         local home, facing = 0, 0
         for i = 1, 48 do
            local p = radiant.entities.get_world_grid_location(movers[i])
            home = home + p.x * 3 + p.z
            facing = facing + math.floor((radiant.entities.get_facing(movers[i]) or 0) + 0.5)
         end
         st.res = { trail = trail, home = home, facing = facing }
      end,
   })

   ------------------------------------------------------------------------------------------------------------------
   -- entity lifecycle

   -- create, place on the terrain and destroy 40 logs
   add({
      name = 'world_entity_lifecycle', ops = 40,
      setup = function(st)
         local y = H.ground_y()
         local pts = {}
         for i = 0, 39 do
            pts[i + 1] = Point3(16 + (i % 8), y, 16 + math.floor(i / 8))
         end
         st.pts = pts
      end,
      rep = function(st)
         local pts, live = st.pts, st.live
         for i = 1, 40 do
            local e = radiant.entities.create_entity(LOG, { owner = PLAYER })
            live[i] = e
            radiant.terrain.place_entity(e, pts[i])
         end
         local placed, sum = 0, 0
         for i = 1, 40 do
            local p = radiant.entities.get_world_grid_location(live[i])
            if p then
               placed = placed + 1
               sum = sum + p.x * 7 + p.y * 3 + p.z
            end
         end
         for i = 1, 40 do
            radiant.entities.destroy_entity(live[i])
         end
         local alive = 0
         for i = 1, 40 do
            if live[i]:is_valid() then
               alive = alive + 1
            end
            live[i] = nil
         end
         st.res = { placed = placed, sum = sum, alive = alive }
      end,
   })

   -- entity forms: create a placeable root (its iconic comes with it), place the iconic, swap to the root in the
   -- world, destroy the root (the iconic goes with it)
   add({
      name = 'world_entity_forms', ops = 12,
      setup = function(st)
         local y = H.ground_y()
         local pts = {}
         for i = 1, 12 do
            pts[i] = Point3(14 + 2 * i, y, 26)
         end
         st.pts = pts
      end,
      rep = function(st)
         local pts, live, after = st.pts, st.live, st.after
         local iconic_placed, root_link, iconic_in_world, root_in_world = 0, 0, 0, 0
         for i = 1, 12 do
            local root = radiant.entities.create_entity(TABLE, { owner = PLAYER })
            live[i] = root
            local _, iconic = forms_lib.get_forms(root)
            after[i] = iconic
            local placed = radiant.terrain.place_entity(root, pts[i])
            if iconic and placed:get_id() == iconic:get_id() then
               iconic_placed = iconic_placed + 1
            end
            local back = forms_lib.get_root_entity(placed)
            if back and back:get_id() == root:get_id() then
               root_link = root_link + 1
            end
            local _, form = forms_lib.get_in_world_form(root)
            if form == 'iconic' then
               iconic_in_world = iconic_in_world + 1
            end
            radiant.terrain.remove_entity(placed)
            radiant.terrain.place_entity_at_exact_location(root, pts[i], { force_iconic = false })
            local _, form2 = forms_lib.get_in_world_form(root)
            if form2 == 'root' then
               root_in_world = root_in_world + 1
            end
            radiant.entities.destroy_entity(root)
         end
         local roots_left, icons_left = 0, 0
         for i = 1, 12 do
            if live[i]:is_valid() then
               roots_left = roots_left + 1
            end
            local iconic = after[i]
            if iconic and iconic:is_valid() then
               -- the engine normally destroys the iconic with its root; never let a survivor accumulate
               icons_left = icons_left + 1
               radiant.entities.destroy_entity(iconic)
            end
            live[i] = nil
            after[i] = nil
         end
         st.res = { iconic_placed = iconic_placed, root_link = root_link, iconic_in_world = iconic_in_world,
                    root_in_world = root_in_world, roots_left = roots_left, icons_left = icons_left }
      end,
   })

   -- components: add and remove native destination/region_collision_shape and the Lua lease component on 128
   -- placed entities
   add({
      name = 'world_components', ops = 128,
      setup = function(st)
         local y = H.ground_y()
         local hosts = {}
         for i = 0, 127 do
            hosts[i + 1] = H.place(H.make(st, TRANSIENT, PLAYER), -48 + (i % 32), y, 16 + 2 * math.floor(i / 32))
         end
         st.hosts = hosts
         local unit = Cube3(Point3(0, 0, 0), Point3(1, 1, 1))
         st.fill = function(cursor)
            cursor:add_cube(unit)
         end
      end,
      rep = function(st)
         local hosts, fill = st.hosts, st.fill
         local NONE = _radiant.om.RegionCollisionShape.NONE
         local added, area, removed = 0, 0, 0
         for i = 1, 128 do
            local e = hosts[i]
            local dst = e:add_component('destination')
            local dst_region = _radiant.sim.alloc_region3()
            dst_region:modify(fill)
            dst:set_region(dst_region)
            local rcs = e:add_component('region_collision_shape')
            local rcs_region = _radiant.sim.alloc_region3()
            rcs_region:modify(fill)
            rcs:set_region(rcs_region)
            rcs:set_region_collision_type(NONE)
            e:add_component('stonehearth:lease')
            if e:get_component('destination') and e:get_component('region_collision_shape')
                  and e:get_component('stonehearth:lease') then
               added = added + 1
            end
            area = area + dst:get_region():get():get_area() + rcs:get_region():get():get_area()
            e:remove_component('stonehearth:lease')
            e:remove_component('region_collision_shape')
            e:remove_component('destination')
            if not e:get_component('destination') and not e:get_component('region_collision_shape')
                  and not e:get_component('stonehearth:lease') then
               removed = removed + 1
            end
         end
         st.res = { added = added, area = area, removed = removed }
      end,
   })

   ------------------------------------------------------------------------------------------------------------------
   -- pathfinding (both synchronous): direct paths and A* around fixed solid walls

   -- 128 walks across three walls and 32 inside the open lane between the first two
   add({
      name = 'world_path_direct', ops = 160,
      setup = function(st, ctx)
         local y = H.ground_y()
         local blocked = 0
         for _, w in ipairs({ { 24, -28, 11 }, { 32, -26, 11 }, { 40, -28, 9 } }) do
            H.solid_box(st, w[1], y, w[2], 1, 3, w[3])
            if _physics:is_blocked(Point3(w[1], y, w[2] + 1), 0) then
               blocked = blocked + 1
            end
         end
         st.walker = H.place(H.walker(st), 48, y, -14)
         local from, to = {}, {}
         for i = 1, 128 do
            from[i] = Point3(ctx.rng.int(17, 22), y, ctx.rng.int(-29, -15))
            to[i] = Point3(ctx.rng.int(41, 46), y, ctx.rng.int(-29, -15))
         end
         for i = 129, 160 do
            from[i] = Point3(ctx.rng.int(25, 31), y, ctx.rng.int(-29, -15))
            to[i] = Point3(ctx.rng.int(25, 31), y, ctx.rng.int(-29, -15))
         end
         st.from, st.to, st.blocked = from, to, blocked
      end,
      rep = function(st)
         local from, to, walker = st.from, st.to, st.walker
         local sx, sy, sz, complete = 0, 0, 0, 0
         for i = 1, 160 do
            local e = radiant.terrain.get_direct_path_end_point(from[i], to[i], walker, true)
            sx, sy, sz = sx + e.x, sy + e.y, sz + e.z
            if H.same_point(e, to[i]) then
               complete = complete + 1
            end
         end
         st.res = { sx = sx, sy = sy, sz = sz, complete = complete, blocked = st.blocked }
      end,
   })

   add({
      name = 'world_path_astar', ops = 12,
      setup = function(st, ctx)
         local y = H.ground_y()
         local blocked = 0
         for _, w in ipairs({ { -54, -14 }, { -46, -9 }, { -38, -14 } }) do
            H.solid_box(st, w[1], y, w[2], 1, 3, 23)
            if _physics:is_blocked(Point3(w[1], y, w[2] + 1), 0) then
               blocked = blocked + 1
            end
         end
         local walker = H.place(H.walker(st), -62, y, 16)
         st.finder = walker:add_component('stonehearth:pathfinder')
         -- goals are location markers built like stonehearth:find_path_to_location builds them: a transient entity
         -- whose destination and adjacent regions are its own cell
         local cell = _radiant.sim.alloc_region3()
         cell:modify(function(cursor)
            cursor:add_point(Point3(0, 0, 0))
         end)
         -- four searches per leg: across all three walls, across the middle wall, and over open ground
         local legs = { { -60, -33 }, { -50, -42 }, { -61, -57 } }
         local src, dst = {}, {}
         for i = 1, 12 do
            local leg = legs[math.floor((i - 1) / 4) + 1]
            src[i] = Point3(leg[1], y, ctx.rng.int(-12, 11))
            local goal = radiant.entities.create_entity(TRANSIENT, { destination_region = cell, adjacent_region = cell })
            st.ents[#st.ents + 1] = goal
            radiant.entities.add_child(radiant._root_entity, goal, Point3(leg[2], y, ctx.rng.int(-12, 11)))
            dst[i] = goal
         end
         st.src, st.dst, st.blocked = src, dst, blocked
      end,
      rep = function(st)
         local finder, src, dst = st.finder, st.src, st.dst
         local found, points, dist, fx, fz = 0, 0, 0, 0, 0
         for i = 1, 12 do
            local pf = finder:get_sync_pathfinder()
            pf:set_source(src[i])
            pf:add_destination(dst[i])
            pf:start()
            local path = pf:search_until_travelled(ASTAR_RANGE)
            pf:stop()
            pf:reset()
            if path then
               found = found + 1
               points = points + #path:get_points()
               dist = dist + path:get_distance()
               local f = path:get_finish_point()
               fx, fz = fx + f.x, fz + f.z
            end
         end
         st.res = { found = found, points = points, dist = dist, fx = fx, fz = fz, blocked = st.blocked }
      end,
   })

   ------------------------------------------------------------------------------------------------------------------
   -- items: selection with leases and filters, inventory trackers, stockpile restock

   -- 16 searches, each by its own lease holder: lease check, item/material filter and distance over 48 items, then
   -- lease the nearest passing item; every lease is released at the end of the rep
   add({
      name = 'world_item_select', ops = 768,
      setup = function(st, ctx)
         local y = H.ground_y()
         local items, owners, srcs = {}, {}, {}
         for i = 0, 47 do
            local uri = (i % 2 == 0) and LOG or STONE
            items[i + 1] = H.place(H.make(st, uri, PLAYER), -40 + 2 * (i % 8), y, 44 + 2 * math.floor(i / 8))
         end
         for s = 1, 16 do
            owners[s] = H.make(st, TRANSIENT, PLAYER)
            srcs[s] = Point3(ctx.rng.int(-44, -22), y, ctx.rng.int(40, 58))
         end
         st.items, st.owners, st.srcs, st.leases = items, owners, srcs, {}
      end,
      rep = function(st)
         local items, owners, srcs, leases = st.items, st.owners, st.srcs, st.leases
         local ai, catalog = stonehearth.ai, stonehearth.catalog
         local passed, picked, dist = 0, 0, 0
         for s = 1, 16 do
            local owner, src = owners[s], srcs[s]
            local best_i, best_d = nil, nil
            for i = 1, 48 do
               local item = items[i]
               if ai:can_acquire_ai_lease(item, owner) and catalog:is_item(item:get_uri())
                     and radiant.entities.is_material(item, 'wood') then
                  passed = passed + 1
                  local d = radiant.entities.distance_between(src, item)
                  if not best_d or d < best_d then
                     best_i, best_d = i, d
                  end
               end
            end
            if best_i then
               leases[s] = ai:acquire_ai_lease(items[best_i], owner)
               picked = picked + best_i
               dist = dist + best_d
            end
         end
         for s = 1, 16 do
            local lease = leases[s]
            leases[s] = nil
            if lease then
               lease:destroy()
            end
         end
         st.res = { passed = passed, picked = picked, dist = dist }
      end,
      teardown = function(st)
         for s, lease in pairs(st.leases or {}) do
            st.leases[s] = nil
            lease:destroy()
         end
      end,
   })

   -- inventory: add 48 loose logs (every tracker sees them), query the nearest unused placeable iconic for 8 points,
   -- remove the logs again
   add({
      name = 'world_inventory', ops = 96,
      setup = function(st, ctx)
         local y = H.ground_y()
         local inv = stonehearth.inventory:get_inventory(PLAYER)
         assert(inv, 'no inventory for ' .. PLAYER)
         st.inv = inv
         local logs, icons = {}, {}
         for i = 1, 48 do
            logs[i] = H.make(st, LOG, PLAYER)
         end
         st.logs, st.icons = logs, icons
         for k = 0, 7 do
            local root = H.make(st, TABLE, PLAYER)
            local iconic = radiant.terrain.place_entity(root, Point3(-56 + 2 * k, y, 52))
            st.after[#st.after + 1] = iconic
            icons[k + 1] = iconic
            inv:add_item(iconic)
         end
         st.icon_uri = icons[1]:get_uri()
         local query = {}
         for k = 1, 8 do
            query[k] = Point3(ctx.rng.int(-60, -38), y, ctx.rng.int(46, 58))
         end
         st.query = query
         st.base_items, st.base_logs = inv:item_count(), H.items_of(inv, LOG)
      end,
      rep = function(st)
         local inv, logs, query, uri = st.inv, st.logs, st.query, st.icon_uri
         for i = 1, 48 do
            inv:add_item(logs[i])
         end
         local items_mid = inv:item_count() - st.base_items
         local logs_mid = H.items_of(inv, LOG) - st.base_logs
         local near, avail = 0, 0
         for k = 1, 8 do
            local item, count = inv:find_closest_unused_placable_item(uri, query[k])
            if item then
               near = near + radiant.entities.get_world_grid_location(item):distance_to(query[k])
            end
            avail = avail + (count or 0)
         end
         for i = 1, 48 do
            inv:remove_item(logs[i]:get_id())
         end
         st.res = { items_mid = items_mid, logs_mid = logs_mid, near = near, avail = avail,
                    items_end = inv:item_count() - st.base_items, logs_end = H.items_of(inv, LOG) - st.base_logs }
      end,
      teardown = function(st)
         local inv = st.inv
         if not inv then
            return
         end
         for _, list in ipairs({ st.logs or {}, st.icons or {} }) do
            for _, e in ipairs(list) do
               if e:is_valid() and inv:contains_item(e) then
                  inv:remove_item(e:get_id())
               end
            end
         end
      end,
   })

   -- stockpile: 48 logs dropped onto an 8x8 stockpile (its sync terrain trace stocks them into storage and the
   -- inventory), lifted off again, then dropped from the inventory
   add({
      name = 'world_stockpile', ops = 48,
      setup = function(st)
         local inv = stonehearth.inventory:get_inventory(PLAYER)
         assert(inv, 'no inventory for ' .. PLAYER)
         st.inv = inv
         local pile = inv:create_stockpile(Point3(-48, 1, 32), Point2(8, 8))
         st.ents[#st.ents + 1] = pile
         st.pile = pile
         st.storage = pile:get_component('stonehearth:storage')
         st.storage:set_filter({ 'stockpile_wood' })
         local origin = radiant.entities.get_world_grid_location(pile)
         assert(origin, 'stockpile was not placed')
         local logs, cells = {}, {}
         for i = 0, 47 do
            logs[i + 1] = H.make(st, LOG, PLAYER)
            cells[i + 1] = Point3(origin.x + (i % 8), origin.y, origin.z + math.floor(i / 8))
         end
         st.logs, st.cells = logs, cells
         st.base_items, st.base_logs = inv:item_count(), H.items_of(inv, LOG)
      end,
      rep = function(st)
         local inv, storage, pile, logs, cells = st.inv, st.storage, st.pile, st.logs, st.cells
         for i = 1, 48 do
            radiant.terrain.place_entity_at_exact_location(logs[i], cells[i])
         end
         local stocked = storage:get_num_items()
         local free = H.area_of(pile, 'destination')
         local items_in = inv:item_count() - st.base_items
         local logs_in = H.items_of(inv, LOG) - st.base_logs
         for i = 1, 48 do
            radiant.terrain.remove_entity(logs[i])
         end
         local stocked_after = storage:get_num_items()
         local free_after = H.area_of(pile, 'destination')
         for i = 1, 48 do
            inv:remove_item(logs[i]:get_id())
         end
         st.res = { stocked = stocked, free = free, items_in = items_in, logs_in = logs_in,
                    stocked_after = stocked_after, free_after = free_after,
                    items_end = inv:item_count() - st.base_items }
      end,
      teardown = function(st)
         local inv = st.inv
         for _, e in ipairs(st.logs or {}) do
            if e:is_valid() then
               if radiant.entities.get_world_grid_location(e) then
                  radiant.terrain.remove_entity(e)
               end
               if inv and inv:contains_item(e) then
                  inv:remove_item(e:get_id())
               end
            end
         end
      end,
   })
end
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 74729225
