--[[
   V-114 multilink merge-pass fixture (route aoc:drive_v1114 -> patches/v1114_cell -> this module, through
   call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness only, disposable worlds). Requiring the
   module changes nothing; every effect comes from a route command.

   Shape (one 18x18 plus-shaped site on solid village ground): a hub pit H (6x6) and spoke pits W/E (5x6) and N/S (6x5)
   behind one-block walls, four layers dug, the lower three filled. Each wall has one breach block at the floor; it belongs
   to the hub's water region and carries one stock pressure channel pair (cross_section 1) to its spoke. That is the link
   topology simple_merge1 leaves once its breach body has merged, built directly so the next hydrology tick sees it. Every
   top layer is enclosed by terrain, so the stock flow only changes heights: no growth, no waterfall and no merge in
   _transfer_water (where the R55 merge happened, outside the census pass).

   Reach (hydrology_service.lua:630-682): non-empty bodies within MERGE_ELEVATION_THRESHOLD (0.1) on one top-layer
   elevation reach the area lines (:667-668). A higher->lower link then returns false when 1/A1 + 1/A2 < delta (areas 36
   and 30: 0.061) and its pressure capacity is non-zero. The lower->higher link of the same pair has capacity 0
   (channel_manager.lua:156-166 maps a negative pressure to 0), so _pressure_channel_is_zero (:677) merges the pair in the
   same pass: reach only occurs in merge passes.

   Roles: the pass walks _sv._links in pairs() order (channel_manager.lua:818-829). Once the links exist, build reads that
   live order and gives the high role to the fixture body walked first, so the first segment takes that body's area on
   more than one reaching link before the merge:
     hub first    H at base+0.095, three spokes at base, the spoke walked last far    3 false reaches, a merge, a cascade
     spoke first  that spoke at base+0.08, H at base, the other spokes far            1 false reach, a merge
   Far spokes start 0.2 below the base: their links are walked and equalized without reach until the flow brings them
   within 0.1, then they merge. The margins were checked on the stock and ACE code in tools/tests/v114multi_cell.test.lua.

   Commands: dig | build (at least one game loop after dig: the water-tight region follows dug tiles at loop end, as
   in v408_cell) | read | cleanup (destroys the fixture's water bodies, refills the dug cells with their layer tags).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v114multi'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local DUG, WATER = 4, 3                       -- dug layers y0-4..y0-1; water in the lower three
local BASE, HUB_D, SPOKE_D, FAR = 2.50, 0.095, 0.08, 2.30   -- heights above the floor layer
local HUB = { name = 'H', x = 6, z = 6, w = 6, l = 6 }
local SPOKES = {
   { name = 'W', x = 0, z = 6, w = 5, l = 6, breach = { 5, 8 }, inner = { 4, 8 } },
   { name = 'E', x = 13, z = 6, w = 5, l = 6, breach = { 12, 8 }, inner = { 13, 8 } },
   { name = 'N', x = 6, z = 0, w = 6, l = 5, breach = { 8, 5 }, inner = { 8, 4 } },
   { name = 'S', x = 6, z = 13, w = 6, l = 5, breach = { 8, 12 }, inner = { 8, 13 } },
}
local PITS = { HUB, SPOKES[1], SPOKES[2], SPOKES[3], SPOKES[4] }
local LIMIT = 58                              -- the village terrain spans about +-64 blocks around the origin

-- site corners relative to the landing location: twelve picked ones, then a 6-block grid nearest first, outside the
-- town core (footprint centre at least 14 blocks away)
local function offsets()
   local out = { { 12, 12 }, { 12, -30 }, { -30, 12 }, { -30, -30 }, { 16, -9 }, { -34, -9 }, { -9, 16 }, { -9, -34 },
                 { 22, 22 }, { 22, -40 }, { -40, 22 }, { -40, -40 } }
   local grid = {}
   for dx = -54, 36, 6 do
      for dz = -54, 36, 6 do
         local cx, cz = dx + 9, dz + 9
         local d = math.max(math.abs(cx), math.abs(cz))
         if d >= 14 then grid[#grid + 1] = { dx, dz, d } end
      end
   end
   table.sort(grid, function(p, q)
      if p[3] ~= q[3] then return p[3] < q[3] end
      if p[1] ~= q[1] then return p[1] < q[1] end
      return p[2] < q[2]
   end)
   for _, g in ipairs(grid) do out[#out + 1] = { g[1], g[2] } end
   return out
end
local DIRS = { Point3(1, 0, 0), Point3(-1, 0, 0), Point3(0, 1, 0), Point3(0, -1, 0), Point3(0, 0, 1), Point3(0, 0, -1) }
local CENSUS_KEYS = { 'passes', 'stable', 'links', 'walks', 'candidates', 'equalize', 'reach', 'reach_unknown', 'unique_seg',
                      'would_hit', 'merges', 'area_measured', 'area_us', 'pass_us', 'equalize_us', 'memo_mismatch', 'unclosed',
                      'err' }

local fx = nil

local function census()
   local s = nil
   pcall(function()
      local m = require 'patches.v114_census'   -- inside a closure, not a tail call: env.lua resolves the mod from this frame
      s = m.snapshot()
   end)
   return s
end

local function census_installed()
   local HS = radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service')
   return HS ~= nil and rawget(HS, '_aoc_v114census') == true
end

local function pit_cube(r, a, zz, y_lo, y_hi)
   return Cube3(Point3(a + r.x, y_lo, zz + r.z), Point3(a + r.x + r.w, y_hi, zz + r.z + r.l))
end

-- every pit column plus its walls: each pit rectangle grown by one block
local function columns(a, zz)
   local cols = {}
   for _, r in ipairs(PITS) do
      for x = a + r.x - 1, a + r.x + r.w do
         for z = zz + r.z - 1, zz + r.z + r.l do cols[x .. ',' .. z] = { x, z } end
      end
   end
   return cols
end

local function find_site()
   local town = stonehearth.town:get_town('player_1')
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   local wt = stonehearth.hydrology:get_water_tight_region()
   local tried, rejected = 0, {}
   for _, off in ipairs(offsets()) do
      tried = tried + 1
      local a, zz = o.x + off[1], o.z + off[2]
      local why = nil
      if a - 1 < -LIMIT or a + 18 > LIMIT or zz - 1 < -LIMIT or zz + 18 > LIMIT then why = 'bounds' end
      local cols = columns(a, zz)
      local lo, hi = nil, nil
      if not why then
         for _, c in pairs(cols) do
            local p = radiant.terrain.get_point_on_terrain(Point3(c[1], o.y, c[2]))
            if not p then why = 'ground'; break end
            lo = math.min(lo or p.y, p.y)
            hi = math.max(hi or p.y, p.y)
         end
         if not why and hi - lo > 2 then why = 'slope' end
      end
      if not why then
         -- pits, walls and floor are solid ground before the dig (no cave, no water, no structure)
         for _, c in pairs(cols) do
            for y = lo - DUG - 1, lo - 1 do
               if not wt:contains(Point3(c[1], y, c[2])) then why = 'hollow'; break end
            end
            if why then break end
         end
      end
      if not why then
         -- nothing may stand on or in the footprint: a falling item, a plant or a structure would leave the fixture's control
         for _, r in ipairs(PITS) do
            local cube = Cube3(Point3(a + r.x - 2, lo - DUG - 2, zz + r.z - 2), Point3(a + r.x + r.w + 2, hi + 3, zz + r.z + r.l + 2))
            for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
               if e:get_id() ~= radiant._root_entity_id then why = 'occupied'; break end
            end
            if why then break end
         end
      end
      if not why then return a, lo, zz, tried end
      rejected[why] = (rejected[why] or 0) + 1
   end
   local parts = {}
   for why, n in pairs(rejected) do parts[#parts + 1] = why .. '=' .. n end
   table.sort(parts)
   error('no solid, empty plus-shaped 18x18 site around the landing location (' .. tried .. ' tried: ' .. table.concat(parts, ',') .. ')')
end

-- fixture bodies alive: made by build, or born later inside the dug cells (an orphan split)
local function alive_bodies()
   local out = {}
   for id, e in pairs(stonehearth.hydrology:get_water_bodies()) do
      if e and e:is_valid() then
         local mine = fx.ids[id] ~= nil
         if not mine and not fx.before[id] then
            local wc = e:get_component('stonehearth:water')
            local loc = wc and wc:get_location()
            mine = loc ~= nil and wc:get_region():get():translated(loc):intersects_region(fx.dug)
         end
         if mine then
            fx.all_ids[id] = true
            out[#out + 1] = e
         end
      end
   end
   return out
end

local function link_ids(link)
   local from = link.from_entity and link.from_entity:get_id()
   local to = link.to_entity and link.to_entity:get_id()
   return from, to
end

-- fixture links that have channels, with a per-link description
local function fixture_links()
   local cm = stonehearth.hydrology:get_channel_manager()
   local n, parts, kinds = 0, {}, { pressure = 0, waterfall = 0, mixed = 0 }
   for _, links in pairs(cm._sv._links) do
      for _, link in pairs(links) do
         local from, to = link_ids(link)
         if (fx.all_ids[from] or fx.all_ids[to]) and cm:link_has_channels(link) then
            n = n + 1
            local wf = 0
            for _ in pairs(link.waterfall_channels) do wf = wf + 1 end
            local cs = link.pressure_channels.cross_section
            local kind = (cs > 0 and wf > 0) and 'mixed' or (wf > 0 and 'waterfall' or 'pressure')
            kinds[kind] = kinds[kind] + 1
            parts[#parts + 1] = string.format('%s>%s:p%d/w%d/cap%.3f', fx.ids[from] or tostring(from), fx.ids[to] or tostring(to), cs, wf,
               link.pressure_channels.capacity or 0)
         end
      end
   end
   table.sort(parts)
   return n, table.concat(parts, ' '), kinds
end

local function body_shape(e)
   local cm = stonehearth.hydrology:get_channel_manager()
   local wc = e:get_component('stonehearth:water')
   local id = e:get_id()
   local nout, nin = 0, 0
   cm:each_link_from(e, function(link) if cm:link_has_channels(link) then nout = nout + 1 end end)
   cm:each_link_to(e, function(link) if cm:link_has_channels(link) then nin = nin + 1 end end)
   return string.format('%s#%d lvl=%.4f top=%d area=%d out=%d in=%d', fx.ids[id] or 'born', id, wc:get_water_level() - fx.yb,
      wc._sv._top_layer_index, wc._sv._top_layer:get():get_area(), nout, nin)
end

function CELL.dig()
   local out = { dug_n = 0 }
   local ok, err = pcall(function()
      assert(fx == nil or fx.cleaned, 'a fixture is active: cleanup first')
      local a, y0, zz, tried = find_site()
      local yb = y0 - DUG
      local dug = Region3()
      dug:add_cube(pit_cube(HUB, a, zz, yb, y0))
      for _, s in ipairs(SPOKES) do
         dug:add_cube(pit_cube(s, a, zz, yb, y0))
         dug:add_point(Point3(a + s.breach[1], yb, zz + s.breach[2]))
      end
      -- refill tags per layer, read from a hub wall corner that is never dug
      local tags = {}
      for y = yb, y0 - 1 do
         local okt, t = pcall(radiant.terrain.get_block_tag_at, Point3(a + HUB.x - 1, y, zz + HUB.z - 1))
         tags[y] = (okt and t) or radiant.terrain.get_block_tag_from_kind('rock')
      end
      radiant.terrain.subtract_region(dug)
      fx = { a = a, y0 = y0, zz = zz, yb = yb, dug = dug, dug_cells = dug:get_area(), tags = tags, bodies = {}, ids = {},
             all_ids = {}, before = {}, merged = 0 }
      out.a, out.y0, out.z, out.sites_tried, out.dug_cells = a, y0, zz, tried, fx.dug_cells
      out.dug_n = 1
      log:always('V114MULTI dig site=(%d,%d,%d) tried=%d cells=%d', a, y0, zz, tried, fx.dug_cells)
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.build()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx and not fx.built and not fx.cleaned, 'dig first, at least one game loop before build')
      fx.built = true   -- before any creation: cleanup then covers a partial build
      local hs = stonehearth.hydrology
      local cm = hs:get_channel_manager()
      local wt = hs:get_water_tight_region()
      local a, zz, yb = fx.a, fx.zz, fx.yb
      for id in pairs(hs:get_water_bodies()) do fx.before[id] = true end

      -- 1. the dug cells are open and every block around the water is solid
      local regions = { H = Region3(pit_cube(HUB, a, zz, yb, yb + WATER)) }
      for _, s in ipairs(SPOKES) do
         regions.H:add_point(Point3(a + s.breach[1], yb, zz + s.breach[2]))
         regions[s.name] = Region3(pit_cube(s, a, zz, yb, yb + WATER))
      end
      local open_bad, solid_bad = 0, 0
      for p in fx.dug:each_point() do
         if wt:contains(p) then open_bad = open_bad + 1 end
      end
      for _, r in pairs(regions) do
         for p in r:each_point() do
            for _, d in ipairs(DIRS) do
               local q = p + d
               if not fx.dug:contains(q) and not wt:contains(q) then solid_bad = solid_bad + 1 end
            end
         end
      end
      out.open_bad, out.solid_bad = open_bad, solid_bad
      assert(open_bad == 0 and solid_bad == 0, 'water-tight region not ready: open_bad=' .. open_bad .. ' solid_bad=' .. solid_bad)

      -- 2. the bodies at the base height, then one stock pressure channel pair through each breach
      for _, name in ipairs({ 'H', 'W', 'E', 'N', 'S' }) do
         local e = hs:create_water_body_with_region(regions[name], BASE)
         fx.bodies[name] = e
         fx.ids[e:get_id()] = name
         fx.all_ids[e:get_id()] = true
      end
      for _, s in ipairs(SPOKES) do
         cm:add_pressure_channel_bidirectional(Point3(a + s.breach[1], yb, zz + s.breach[2]), Point3(a + s.inner[1], yb, zz + s.inner[2]),
            fx.bodies.H, fx.bodies[s.name])
      end

      -- 3. the live walk order decides the roles; nothing below inserts a link before the next pass
      local order, foreign_before, foreign = {}, 0, 0
      for key, links in pairs(cm._sv._links) do
         local name = fx.ids[key]
         if name then
            order[#order + 1] = name
         else
            for _ in pairs(links) do foreign = foreign + 1 end
            if #order == 0 then foreign_before = foreign_before + 1 end
         end
      end
      assert(#order == 5, 'expected five fixture link tables, walked ' .. #order)
      local h = {}
      if order[1] == 'H' then
         fx.case = 'hub_first'
         h.H = BASE + HUB_D
         for _, s in ipairs(SPOKES) do h[s.name] = (s.name == order[5]) and FAR or BASE end
      else
         fx.case = 'spoke_first'
         h.H = BASE
         for _, s in ipairs(SPOKES) do h[s.name] = (s.name == order[1]) and (BASE + SPOKE_D) or FAR end
      end
      for _, name in ipairs({ 'H', 'W', 'E', 'N', 'S' }) do
         local wc = fx.bodies[name]:get_component('stonehearth:water')
         wc:set_region(wc:get_region(), h[name])
         out['lvl_' .. name] = h[name]
         out['area_' .. name] = wc._sv._top_layer:get():get_area()
      end

      -- 4. the stock merge event (fired for every merge, in the pass or not) and the census baseline
      fx.listener = radiant.events.listen(hs, 'stonehearth:hydrology:water_bodies_merged', function() fx.merged = fx.merged + 1 end)
      fx.census0 = census()
      local nl, detail, kinds = fixture_links()
      out.case, out.order, out.first = fx.case, table.concat(order, ','), order[1]
      out.bodies, out.links, out.links_detail = #alive_bodies(), nl, detail
      out.pressure_links, out.waterfall_links = kinds.pressure, kinds.waterfall
      out.foreign_links, out.foreign_before = foreign, foreign_before
      out.census_installed_n = census_installed() and 1 or 0
      out.ok_n = 1
      log:always('V114MULTI build case=%s order=%s links=%d foreign=%d census=%d', fx.case, out.order, nl, foreign, out.census_installed_n)
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.read()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx, 'no fixture')
      out.case, out.cleaned_n, out.merged_events = fx.case, fx.cleaned and 1 or 0, fx.merged
      if fx.built and not fx.cleaned then
         local bodies, shape = alive_bodies(), {}
         for _, e in ipairs(bodies) do shape[#shape + 1] = body_shape(e) end
         table.sort(shape)
         local nl, detail, kinds = fixture_links()
         out.bodies, out.links, out.shape, out.links_detail = #bodies, nl, table.concat(shape, ' | '), detail
         out.pressure_links, out.waterfall_links, out.mixed_links = kinds.pressure, kinds.waterfall, kinds.mixed
      end
      -- census counts since build (exact attribution to the fixture window)
      local c, c0 = census(), fx.census0
      out.census_installed_n = census_installed() and 1 or 0
      if c and c0 then
         for _, k in ipairs(CENSUS_KEYS) do out['c_' .. k] = (c[k] or 0) - (c0[k] or 0) end
         out.c_ratio = out.c_unique_seg > 0 and (2 * out.c_reach / out.c_unique_seg) or 0
      end
      if fx.cleaned then
         local wt = stonehearth.hydrology:get_water_tight_region()
         local open = 0
         for p in fx.dug:each_point() do
            if not wt:contains(p) then open = open + 1 end
         end
         out.refill_open, out.refill_wt_n = open, open == 0 and 1 or 0
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, destroyed = 0 }
   local ok, err = pcall(function()
      if fx == nil then
         out.nothing_n = 1
         return
      end
      if fx.listener then
         fx.listener:destroy()
         fx.listener = nil
      end
      local hs = stonehearth.hydrology
      out.bodies_left, out.links_left = 0, 0
      if fx.built and not fx.cleaned then
         for _, e in ipairs(alive_bodies()) do
            hs:destroy_water_body(e)
            out.destroyed = out.destroyed + 1
         end
         out.bodies_left = #alive_bodies()
         local cm = hs:get_channel_manager()
         for _, links in pairs(cm._sv._links) do
            for _, link in pairs(links) do
               local from, to = link_ids(link)
               if fx.all_ids[from] or fx.all_ids[to] then out.links_left = out.links_left + 1 end
            end
         end
      end
      local wf = 0
      for _, e in pairs(radiant.terrain.get_entities_in_region(fx.dug) or {}) do
         if e:get_component('stonehearth:waterfall') then wf = wf + 1 end
      end
      out.waterfalls_left = wf
      if not fx.cleaned then
         -- refill layer by layer with the tag read at dig time
         local fill = Region3()
         local b = fx.dug:get_bounds()
         for y = fx.yb, fx.y0 - 1 do
            local layer = fx.dug:intersect_cube(Cube3(Point3(b.min.x, y, b.min.z), Point3(b.max.x, y + 1, b.max.z)))
            for c in layer:each_cube() do fill:add_cube(Cube3(c.min, c.max, fx.tags[y])) end
         end
         radiant.terrain.add_region(fill)
         out.refilled = fill:get_area()
         fx.cleaned = true
      end
      out.dug_cells, out.merged_events = fx.dug_cells, fx.merged
      out.ok_n = 1
      log:always('V114MULTI cleanup destroyed=%d bodies_left=%d links_left=%d refilled=%s', out.destroyed, out.bodies_left,
         out.links_left, tostring(out.refilled))
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ dig = CELL.dig, build = CELL.build, read = CELL.read, cleanup = CELL.cleanup })[tostring(cmd)]
   assert(f, 'v114multi_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d6c22a15
