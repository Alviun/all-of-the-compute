--[[
   Build test world setup (harness only; benchmark.lua runs it for the microworld index aoc:benchmark:world:buildtest
   when the runner owns world setup, never for a loaded save). Alviun 2026-10-30: a 512x512 flat world with infinite
   building material in the middle, so builders never wait for materials.

   The material list is benchmark/buildtest_materials.json (tools/buildtest_materials.py): every material string a
   building brush asks for and every fixture uri the 67 ACE templates place. Each material string resolves through
   the catalog's own matching (CatalogService:is_material, the rule building uses) to one resource item, preferring
   stock resources, then the alphabetically first alias.

   Everything lies on the ground in stockpiles, one item per cell, and every watch tick puts a new item on each cell
   whose item was carried off, used or destroyed. A scripted test chest did not work: builders, with AOC and in stock
   alike (2026-10-30, batch ace_asc_t1_a), took the first logs and no fixture at all out of it, while a stockpile on the
   ground served every wall at once. The main stockpile holds PILE of each resolved resource and the fixtures (iconic
   forms): one of each, or, for a batch, one more than all of that batch's templates place together. A small second
   stockpile holds food, so a long batch never starves the builders. Fetching, carrying and building are the game's
   own path.

   With --mods.aoc.buildtest_batch=<key> (benchmark/buildtest_batches.json, tools/buildtest_batches.py) the setup then
   places that batch's templates the way the client placement tool does (TemplatePlacementTool:_commit: offset =
   position + temp-building offset, where the offset centres the blueprints' x/z bounds and puts their lowest block on
   the ground, one lower for a sunk template). The bounds come from one measuring load at STAGING that is destroyed
   again. Plots form a north and a south row, GAP blocks apart and at least CLEAR blocks from the centre. A calendar
   watch then follows every building (progress and banking, status, plan phase, the game's own building monitor) and
   every citizen (shut off from the centre, awake and not moving, asleep above the ground outside a bed) until all
   buildings complete or the hour cap.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local entity_forms_lib = require 'stonehearth.lib.entity_forms.entity_forms_lib'
local template_utils = require 'stonehearth.lib.building.template_utils'

local BuildtestSetup = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('buildtest'))
local PLAYER = 'player_1'
local PILE = { ['wood resource'] = 60 }   -- items per resolved material; others PILE_DEFAULT
local PILE_DEFAULT = 30
local MAIN_ORIGIN, MAIN_SIZE = Point3(-10, 1, -10), { x = 20, y = 20 }
local FOOD, PER_FOOD = 'stonehearth:food:corn_bread', 20
local FOOD_ORIGIN, FOOD_SIZE = Point3(-16, 1, -2), { x = 4, y = 5 }
local GAP, CLEAR = 12, 32
local STAGING = Point3(-180, 0, -180)
local TICK = '30m'
-- in watch ticks of 30 game minutes: 4 h without building progress, 4 h awake on one block, 1 h shut off
local STALL_TICKS, STILL_TICKS, TRAP_TICKS = 8, 8, 2
local SUMMARY_TICKS = 8
local S = { faults = 0, resolved = {}, missing = {}, piles = {}, cells = {}, pile_refills = 0, need = {}, need_by = {},
            b = {}, cit = {}, tick = 0, stuck_unique = {}, stuck_max = 0, sleep_on_building = 0, act = {}, glitches = 0,
            -- V-910 house hops, idle with or without open building work, ladder churn (V-267 / mid-build supports)
            hop = {}, open_now = 0, idle_open = 0, idle_none = 0, ready_now = 0, idle_ready = 0, idle_ready_reach = 0, idle_nobuild = 0, ready_chunks = {},
            -- V-910 hop census: why a builder left a house (_hop_census)
            hopc = { why = {}, phase = {}, doing = {}, dist = 0, n = 0 },
            ladder = { created = 0, teardowns = 0, rebuilds = 0, destroyed = 0, same_base = 0, bases = {},
                       kind = { scaffold = 0, reach = 0, rescue = 0, other = 0 } },
            -- FabricateChunk census (_fab_census)
            fab = { per = {}, thinks = 0, found = 0, found_unbanked = 0, found_full = 0, failsafe = 0, failsafe_unbanked = 0,
                    rejects = 0, permit_calls = 0, permit_rejects = 0, wait_calls = 0, waits = 0, wait_ms = 0, runs = 0,
                    search_ms = 0, search_max = 0, run_tries = 0, idle = {}, gap = {}, reject_kind = {}, ta_thinks = 0,
                    nt_ms = 0, nt_n = 0, nt_long = 0, multi_inst = 0, start_refused = 0, zero_reason = {}, zero_reached = 0, zero_unreached = {},
                    co = setmetatable({}, { __mode = 'k' }),
                    run = { built = { n = 0, ms = 0, blocks = 0, short = 0 }, zero = { n = 0, ms = 0, blocks = 0, short = 0 },
                            unknown = { n = 0, ms = 0, blocks = 0, short = 0 } } } }
BuildtestSetup.state = S

-- one resource item for a material string, by the catalog's own material rule
function BuildtestSetup.resolve(material)
   local cat = stonehearth.catalog
   local best, best_score
   for uri in pairs(cat:get_all_entity_uris() or {}) do
      if cat:is_item(uri) and cat:is_material(uri, material) then
         local score = uri:find('^stonehearth:resources:') and 0 or 1
         if not best or score < best_score or (score == best_score and uri < best) then best, best_score = uri, score end
      end
   end
   return best
end

-- one item of the cell's uri on the cell (its iconic form when it has one, as a dropped item), owned and in the
-- player's inventory
local function _pile_put(cell)
   local root = radiant.entities.create_entity(cell.uri, { owner = PLAYER })
   local _, iconic = entity_forms_lib.get_forms(root)
   local item = iconic or root
   radiant.terrain.place_entity(item, cell.at)
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   if inv and not inv:contains_item(item) then inv:add_item(item) end
   cell.item = item
end

local function _on_ground(e)
   if not (e and e:is_valid()) then return false end
   local parent = radiant.entities.get_parent(e)
   return parent ~= nil and parent:get_id() == radiant._root_entity_id
end

-- every cell whose item was carried off, used up or destroyed gets a new one
local function _pile_refill()
   for _, cell in ipairs(S.cells) do
      if not _on_ground(cell.item) then
         local ok, err = pcall(_pile_put, cell)
         if ok then
            S.pile_refills = S.pile_refills + 1
         else
            S.faults = S.faults + 1
            if S.faults <= 3 then log:always('BUILDTEST pile refill of %s failed: %s', cell.uri, tostring(err)) end
         end
      end
   end
end

-- a stockpile at origin/size with one cell per item of uris ({ uri, n } entries), filled at once
local function _make_pile(origin, size, uris)
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   S.piles[#S.piles + 1] = inv:create_stockpile(origin, size)
   local k = 0
   for _, u in ipairs(uris) do
      for _ = 1, u.n do
         local x, z = k % size.x, math.floor(k / size.x)
         assert(z < size.y, 'stockpile too small')
         local cell = { uri = u.uri, at = origin + Point3(x, 0, z) }
         S.cells[#S.cells + 1] = cell
         local ok, err = pcall(_pile_put, cell)
         if not ok then
            S.faults = S.faults + 1
            if S.faults <= 3 then log:always('BUILDTEST stock of %s failed: %s', u.uri, tostring(err)) end
         end
         k = k + 1
      end
   end
end

-- fixture uri -> count over the templates of one batch (top-level FixtureData entries, as load_template_from_data
-- creates one fixture blueprint per entry)
local function _fixture_need(templates)
   local total, by = {}, {}
   for _, t in ipairs(templates) do
      local ok, template = pcall(template_utils.load_template_data, t.id)
      local mine = {}
      if ok and template and template.data then
         for _, j in pairs(template.data) do
            if type(j) == 'table' and j.__classname == 'stonehearth:FixtureData' and type(j.uri) == 'string' then
               mine[j.uri] = (mine[j.uri] or 0) + 1
               total[j.uri] = (total[j.uri] or 0) + 1
            end
         end
      end
      by[t.name] = mine
   end
   return total, by
end

-- uri -> items on the ground in the stockpiles right now
local function _pile_counts()
   local n = {}
   for _, cell in ipairs(S.cells) do
      if _on_ground(cell.item) then n[cell.uri] = (n[cell.uri] or 0) + 1 end
   end
   return n
end

-- ---------------------------------------------------------------------------------------------------------------------
-- batch placement

-- lowest corner of the template's unowned structures, so the measuring load lands near STAGING
local function _anchor(template)
   local a
   for _, j in pairs(template.data or {}) do
      if type(j) == 'table' and j.origin and j.owner_bid == nil and j.__classname ~= 'stonehearth:FixtureData' then
         local o = j.origin
         a = a and Point3(math.min(a.x, o.x), math.min(a.y, o.y), math.min(a.z, o.z)) or Point3(o.x, o.y, o.z)
      end
   end
   return a or Point3(0, 0, 0)
end

-- the union of the building's blueprint regions, as TempBuilding:finish computes it
local function _blueprint_bounds(building)
   local box
   for _, bp in building:get('stonehearth:build2:building'):get_blueprints():each() do
      local data = bp:get('stonehearth:build2:blueprint'):get_data()
      local ok, b = pcall(function() return data:get_world_real_region():get_bounds() end)
      if ok and b and b:get_area() > 0 then
         if box then box:grow(b) else box = Cube3(b) end
      end
   end
   return box
end

local function _ground(x, z)
   return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y
end

-- template-local bounds from one load at STAGING, destroyed again before anything is built
local function _measure(t)
   local template = template_utils.load_template_data(t.id)
   assert(template and template.header and template.data, 'no template data')
   local at = Point3(STAGING.x, _ground(STAGING.x, STAGING.z), STAGING.z) - _anchor(template)
   local id = stonehearth.building:load_building(PLAYER, t.id, at, Point3(0, 0, 0), 0)
   local building = stonehearth.building:get_building(id)
   local box = building and _blueprint_bounds(building)
   stonehearth.building:destroy_building(id)
   assert(box, 'template has no blueprint region')
   return { t = t, lo = box.min - at, hi = box.max - at, sunk = template.header.sunk and true or false }
end

-- plot centres: odd items in the north row (z < 0), even items in the south row, each row centred on x = 0
local function _layout(items)
   local rows = { {}, {} }
   for i, it in ipairs(items) do table.insert(rows[(i % 2 == 1) and 1 or 2], it) end
   for r, row in ipairs(rows) do
      local width = 0
      for k, it in ipairs(row) do width = width + (it.hi.x - it.lo.x) + (k > 1 and GAP or 0) end
      local x = -math.floor(width / 2)
      for _, it in ipairs(row) do
         local w, d = it.hi.x - it.lo.x, it.hi.z - it.lo.z
         it.cx = x + math.floor(w / 2)
         it.cz = (CLEAR + math.ceil(d / 2)) * (r == 1 and -1 or 1)
         x = x + w + GAP
      end
   end
end

-- census part 8: one row per citizen V-904 counts as up on a completing building
local function _census8(b, job, at)
   if not job or (b.complete and at > 3) then return end
   local V904 = require('patches.v904_egress')
   local up = V904.citizens_up(job)
   S.c8 = S.c8 or { checks = 0, up = 0 }
   S.c8.checks = S.c8.checks + 1
   for _, c in ipairs(up) do
      S.c8.up = S.c8.up + 1
      local pos = radiant.entities.get_world_grid_location(c)
      local ground = radiant.terrain.get_point_on_terrain(Point3(pos.x, 0, pos.z))
      local okS, key = pcall(function() return c:get_component('stonehearth:ai'):get_status_text_key() end)
      local under = {}
      for _, e in pairs(radiant.terrain.get_entities_at_point(pos - Point3(0, 1, 0)) or {}) do
         under[#under + 1] = tostring(e:get_uri()):match('([^:]+)$')
      end
      for _, e in pairs(radiant.terrain.get_entities_at_point(pos) or {}) do
         if e ~= c then under[#under + 1] = 'at:' .. tostring(e:get_uri()):match('([^:]+)$') end
      end
      local affected = job._affected_citizens and job._affected_citizens[c:get_id()] ~= nil
      log:always('BUILDTEST up i=%d name=%s at_s=%d who=%s id=%d dy=%d affected=%s status=%s under=[%s] complete=%s', b.i, b.name, at,
         tostring(radiant.entities.get_custom_name(c)):gsub('%s', '_'), c:get_id(), pos.y - (ground and ground.y or pos.y),
         tostring(affected), okS and tostring(key):match('([^%.:]+)$') or 'err', table.concat(under, ','), tostring(b.complete ~= nil))
   end
end

local function _place(i, it)
   local pos = Point3(it.cx, _ground(it.cx, it.cz), it.cz)
   if it.sunk then pos = pos + Point3(0, -1, 0) end
   local offset = pos + Point3(-(it.lo.x + it.hi.x) / 2, -it.lo.y, -(it.lo.z + it.hi.z) / 2):to_int()
   local id = stonehearth.building:load_building(PLAYER, it.t.id, offset, pos, 0)
   local entity = stonehearth.building:get_building(id)
   assert(entity, 'load_building returned no building')
   local b = { i = i, name = it.t.name, id = id, entity = entity, lo = it.lo + offset, hi = it.hi + offset,
               placed = S.tick, last = S.tick, moves = 0, stalls = 0, longest = 0, planned = nil, complete = nil }
   b.listeners = {
      radiant.events.listen(entity, 'stonehearth:build2:building_progress', function() b.last = S.tick; b.moves = b.moves + 1 end),
      radiant.events.listen(entity, 'stonehearth:build2:building_fixture_progress', function() b.last = S.tick; b.moves = b.moves + 1 end),
      radiant.events.listen(entity, 'stonehearth:build2:plan:start', function() b.planned = S.tick; b.last = S.tick end),
      radiant.events.listen(entity, 'stonehearth:build2:building_complete', function()
         b.complete = S.tick
         -- census part 7: plan done (status FINISHED, BuildingCompletionJob started) to supports gone; stock waits up
         -- to 30 s realtime for the congregation (building_completion_job.lua:54) and 7 s more when it celebrates (:97)
         if b.stop_rt then
            b.unveil_rt = radiant.get_realtime() - b.stop_rt
            b.unveil_cal = stonehearth.calendar:get_elapsed_time() - b.stop_cal
         end
      end),
      radiant.events.listen(entity, 'stonehearth:build2:plan:stop', function()
         if b.stop_rt then return end
         b.stop_rt, b.stop_cal = radiant.get_realtime(), stonehearth.calendar:get_elapsed_time()
         pcall(function()
            local job = entity:get('stonehearth:build2:building')._sv._building_complete_job
            b.affected = job and radiant.size(job._affected_citizens or {})
            -- census part 8: who keeps a completion waiting (V-904's test: 2+ blocks up within the bounds + 2), what
            -- they do and what they stand on, 3 s and 20 s real time after the plan is done
            for _, at in ipairs({ 3, 20 }) do
               radiant.set_realtime_timer('buildtest census8', at * 1000, function()
                  pcall(_census8, b, job, at)
               end)
            end
         end)
      end),
   }
   b.build_status = tostring(stonehearth.building:build(id))
   S.b[#S.b + 1] = b
   log:always('BUILDTEST placed i=%d name=%s size=%dx%dx%d at=%d,%d sunk=%s build=%s', i, b.name, it.hi.x - it.lo.x,
      it.hi.y - it.lo.y, it.hi.z - it.lo.z, it.cx, it.cz, tostring(it.sunk), b.build_status)
end

-- ---------------------------------------------------------------------------------------------------------------------
-- watch

local function _hours(ticks) return ticks / 2 end

local function _phase(bc)
   local plan = bc:get_plan()
   local node = plan and plan:get_active_node()
   return node and (tostring(node.__classname or '?'):match('(%w+)$') or '?') or '-'
end

-- the game's own building monitor (an unreachable working region, a missing material), then what this harness can
-- see itself: a remaining material ACE has not banked, or a fixture of this template the chest no longer holds
local function _reason(b, bc)
   local mon = b.entity:get_component('stonehearth:build2:building_monitor')
   local sv = mon and mon._sv
   if sv and sv.unreachable_region and sv.unreachable_region:get_area() > 0 then return 'unreachable' end
   if mon and mon._out_of_resources_effect then return 'material' end
   local parts = {}
   pcall(function()
      local seen = {}
      for _, costs in pairs(bc._sv._remaining_resource_costs or {}) do
         for mat, c in pairs(costs) do
            if not seen[mat] and (tonumber(c) or 0) > 0 then
               seen[mat] = true
               local banked, pre = bc:get_banked_resource_count(mat)
               if (banked or 0) + (pre or 0) == 0 then parts[#parts + 1] = 'unbanked:' .. mat:gsub(' ', '_') end
            end
         end
      end
   end)
   local have = _pile_counts()
   for uri in pairs(S.need_by[b.name] or {}) do
      if (have[uri] or 0) == 0 then parts[#parts + 1] = 'no_fixture:' .. uri end
   end
   return #parts > 0 and table.concat(parts, ',') or 'unknown'
end

-- whether a chunk's materials are banked at the building, read from the chunk's material counts. Never call
-- Chunk:get_required_material here: it draws from the game's rng (chunk.lua:531-541, G-1249).
local function _chunk_banked(cc, bc)
   local NO_MATERIAL = stonehearth.constants.construction.NO_MATERIAL
   local any, all, n = false, true, 0
   for mat, count in pairs(rawget(cc, '_material_counts') or {}) do
      if (tonumber(count) or 0) > 0 then
         n = n + 1
         local ok = mat == NO_MATERIAL or (bc ~= nil and bc:has_banked_resource(mat))
         any, all = any or ok, all and ok
      end
   end
   return n > 0 and any, n > 0 and all
end

-- the active chunk node at a stall: its chunks, worker places held and free, chunks whose material is banked, chunks
-- whose current destination is empty or whose standing region the town's landing point reaches, and what the permit
-- holders are doing
-- a ReduceScaffoldingNode at a stall: each teardown chunk's world bounds y, the y range of its standing region and
-- whether a citizen can reach it, and the ladders standing near the building with the height they reach
local function _reduce_detail(bc, node)
   local town = stonehearth.town:get_town(PLAYER)
   local from = {}
   for _, c in town:get_citizens():each() do
      local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if p then from[#from + 1] = p end
   end
   local parts = {}
   for _, ce in pairs(rawget(node, '_chunks') or {}) do
      if ce and ce:is_valid() and #parts < 6 then
         local wb = radiant.entities.get_world_bounds(ce)
         local adj = radiant.entities.get_world_adjacency_region(ce)
         local ab = adj and not adj:empty() and adj:get_bounds()
         local reach = false
         for _, p in ipairs(from) do
            if ab and _radiant.sim.topology.are_connected(p, adj, 0) then reach = true; break end
         end
         parts[#parts + 1] = string.format('y%d-%d/adj%s/%s', wb.min.y, wb.max.y, ab and string.format('%d-%d', ab.min.y, ab.max.y) or '-',
            reach and 'reach' or 'no')
      end
   end
   local ladders = {}
   local bb = bc:get_bounds():inflated(Point3(3, 0, 3))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(Cube3(Point3(bb.min.x, -1000, bb.min.z), Point3(bb.max.x, 1000, bb.max.z))) or {}) do
      local lc = e:get_component('stonehearth:ladder')
      if lc and #ladders < 8 then
         local okb, b = pcall(radiant.entities.get_world_bounds, e)
         ladders[#ladders + 1] = okb and b and string.format('%d-%d', b.min.y, b.max.y) or '?'
      end
   end
   return string.format('reduce_chunks=[%s] ladders=[%s]', table.concat(parts, ','), table.concat(ladders, ','))
end

-- V-921 watch sampler: buildings waiting in ReduceScaffoldingNode, and whether one of their chunks has no holder
local function _teardown_tick()
   local n, zero = 0, false
   for _, b in ipairs(S.b) do
      local bc = b.entity:is_valid() and b.entity:get_component('stonehearth:build2:building')
      local plan = bc and bc:get_plan()
      local node = plan and plan:get_active_node()
      if node and tostring(node.__classname or ''):find('ReduceScaffolding') then
         local chunks = rawget(node, '_chunks') or {}
         if next(chunks) ~= nil then
            n = n + 1
            for _, ce in pairs(chunks) do
               local cc = ce and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
               local pm = cc and rawget(cc, '_permits')
               if pm and next(pm._workers or {}) == nil then zero = true end
            end
         end
      end
   end
   S.td_now = n
   if n > 0 then S.teardown.td_ticks = S.teardown.td_ticks + 1 end
   if zero then S.teardown.td_zero_ticks = S.teardown.td_zero_ticks + 1 end
end

local function _chunk_detail(bc)
   local plan = bc:get_plan()
   local node = plan and plan:get_active_node()
   if node and tostring(node.__classname or ''):find('ReduceScaffolding') then return _reduce_detail(bc, node) end
   if not (node and type(node.add_chunk) == 'function') then return 'chunks=-' end
   -- reachability as the AI's search sees it: from where the town's citizens stand
   local town = stonehearth.town:get_town(PLAYER)
   local from = {}
   for _, c in town:get_citizens():each() do
      local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if p then from[#from + 1] = p end
   end
   local function reachable(ce)
      local adj = radiant.entities.get_world_adjacency_region(ce)
      if not adj or adj:empty() then return false end
      for _, p in ipairs(from) do
         if _radiant.sim.topology.are_connected(p, adj, 0) then return true end
      end
      return false
   end
   local doing = {}
   local function tally(ce, t)
      local cc = ce and ce.is_valid and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
      if not cc then return end
      t.n = t.n + 1
      local p = rawget(cc, '_permits')
      local h = 0
      for id in pairs(p and p._workers or {}) do
         h = h + 1
         local w = radiant.entities.get_entity(id)
         local ai = w and w:is_valid() and w:get_component('stonehearth:ai')
         local key = ai and tostring(ai:get_status_text_key() or '-') or 'gone'
         key = key:match('([%w_]+)$') or key
         doing[key] = (doing[key] or 0) + 1
      end
      t.held = t.held + h
      t.free = t.free + math.max(0, (p and p._max_workers or 0) - h)
      for mat, count in pairs(rawget(cc, '_material_counts') or {}) do
         if (tonumber(count) or 0) > 0 then
            local mk = tostring(mat):gsub(' ', '_')
            t.mats[mk] = (t.mats[mk] or 0) + 1
         end
      end
      local _, all = _chunk_banked(cc, bc)
      if all then t.banked = t.banked + 1 end
      local dst = ce:get_component('destination')
      local dr = dst and dst:get_region():get()
      if not dr or dr:empty() then t.dst_empty = t.dst_empty + 1 end
      if reachable(ce) then t.reach = t.reach + 1 end
   end
   local main = { n = 0, held = 0, free = 0, banked = 0, reach = 0, dst_empty = 0, mats = {} }
   local scaf = { n = 0, held = 0, free = 0, banked = 0, reach = 0, dst_empty = 0, mats = {} }
   for _, chunk in pairs(rawget(node, '_chunks') or {}) do
      tally(type(chunk) == 'table' and chunk.chunk_entity or chunk, main)
      for _, sc in ipairs(type(chunk) == 'table' and chunk.scaffolding_region_chunks or {}) do tally(sc, scaf) end
   end
   local function join(t)
      local out = {}
      for k, v in pairs(t) do out[#out + 1] = k .. ':' .. v end
      table.sort(out)
      return #out > 0 and table.concat(out, ',') or '-'
   end
   return string.format('chunks=%d held=%d free=%d banked=%d reach=%d dst_empty=%d mats=%s scaf=%d scaf_held=%d scaf_free=%d scaf_banked=%d scaf_reach=%d scaf_dst_empty=%d scaf_mats=%s holders=%s',
      main.n, main.held, main.free, main.banked, main.reach, main.dst_empty, join(main.mats),
      scaf.n, scaf.held, scaf.free, scaf.banked, scaf.reach, scaf.dst_empty, join(scaf.mats), join(doing))
end

-- Pass-through census on ACE's FabricateChunk (fabricate_chunk_action.lua) and two think steps after it, harness world
-- only: the chunk each builder's finder offered (material banked at its building? a free worker place?), how the
-- search ended (the 5 s failsafe reject, a later step rejecting, or the compound starting), the waits in
-- wait_for_building_material_banked and the permit rejects. The AI debug tree is not used: TaskAction refreshes it only
-- on callbacks (task_action.lua:138-166), so it shows old states.
local F = S.fab
-- census part 5: realtime from a think output to the run's start, against the 5 s realtime failsafes
F.rt_fab, F.rt_fix, F.fix_failsafe = { 0, 0, 0, 0, 0 }, { 0, 0, 0, 0, 0 }, 0
-- census part 6: what the builder does right after a run stopped before its chunk without a Lua abort
F.next_after_stop = {}
local function _rt_bucket(t, ms)
   local i = ms < 250 and 1 or (ms < 1000 and 2 or (ms < 2000 and 3 or (ms < 5000 and 4 or 5)))
   t[i] = t[i] + 1
end
-- V-921: does nearest-first chunk search (ACE fabricate_chunk_action.lua:37-100) starve a teardown chunk? Offers and
-- runs on teardown chunks against other chunks while some building waits in ReduceScaffoldingNode, and the watch
-- hours with such a wait and with nobody holding one of its chunks
local T = { offers_td = 0, offers_other_while_td = 0, runs_td = 0, runs_other_while_td = 0, td_ticks = 0, td_zero_ticks = 0 }
S.teardown = T
S.td_now = 0
local function _chunk_mode(chunk)
   local cc = chunk and chunk:is_valid() and chunk:get_component('stonehearth:build2:chunk')
   local sv = cc and rawget(cc, '_sv')
   return sv and sv._mode
end
-- calendar milliseconds, the clock of the watch's hours (radiant.gamestate.now() counts ticks, 9 per calendar second,
-- calendar_service.lua:205-207)
local function _now() return stonehearth.calendar:get_elapsed_time() * 1000 end
local function _gap(kind, d)
   local g = F.gap[kind]
   if not g then g = { n = 0, ms = 0, max = 0, long = 0 }; F.gap[kind] = g end
   g.n, g.ms, g.max = g.n + 1, g.ms + d, math.max(g.max, d)
   if d >= 3600000 then g.long = g.long + 1 end
end
local function _fab_per(entity)
   local id = entity:get_id()
   local p = F.per[id]
   if not p then
      p = { tries = 0, failsafe = 0, rejects = 0 }
      F.per[id] = p
   end
   return p
end

-- the watch's record of a building while it is stalled (offers, runs and rejects on its chunks are counted there)
local function _stalled_b(bid)
   if not bid then return nil end
   for _, b in ipairs(S.b) do
      if b.stalled and b.entity:is_valid() and b.entity:get_id() == bid then return b end
   end
   return nil
end

-- an ai stand-in that records set_think_output / reject and forwards everything to the real ai
local function _ai_proxy(ai, on_output, on_reject, on_abort)
   local real = type(ai) == 'table' and rawget(ai, '_aoc_bt_real') or ai
   local proxy = setmetatable({ _aoc_bt_real = real }, { __index = function(t, k)
      local v = real[k]
      if type(v) == 'function' then
         local f = function(_, ...) return v(real, ...) end
         rawset(t, k, f)
         return f
      end
      return v
   end })
   if on_output then proxy.set_think_output = function(_, out) pcall(on_output, out); return real:set_think_output(out) end end
   if on_reject then proxy.reject = function(_, why) pcall(on_reject, why); return real:reject(why) end end
   if on_abort then proxy.abort = function(_, why) pcall(on_abort, why); return real:abort(why) end end
   return proxy
end

-- V-910 event census (2026-11-05, after the sampled hop census): the building of every chunk run's start and of every
-- material drop-off, per builder in order. A change of building between two such events is counted by what the two
-- events were (fab>fab, fab>deliver, deliver>fab, deliver>deliver); for fab>fab it also records whether the house left
-- still had free places on banked chunks at the last watch tick (the builder could have stayed). The half-hour samples
-- cannot see a delivery in between; this does.
S.hev = { last = {}, trans = {}, stay = {}, fab_left_ready = 0, fab_left_none = 0, events = 0 }
local function _b_of(bid)
   for _, b in ipairs(S.b) do if b.entity:is_valid() and b.entity:get_id() == bid then return b end end
end
local function _house_event(entity, building, kind)
   if not (entity and building and building:is_valid()) then return end
   local H = S.hev
   H.events = H.events + 1
   local id, bid = entity:get_id(), building:get_id()
   local prev = H.last[id]
   if prev then
      local key = prev.kind .. '>' .. kind
      if prev.bid ~= bid then
         H.trans[key] = (H.trans[key] or 0) + 1
         if key == 'fab>fab' then
            local old = _b_of(prev.bid)
            if old and not old.complete and (old.ready_now or 0) > 0 then H.fab_left_ready = H.fab_left_ready + 1
            else H.fab_left_none = H.fab_left_none + 1 end
         end
      else
         H.stay[key] = (H.stay[key] or 0) + 1
      end
   end
   H.last[id] = { bid = bid, kind = kind }
end
local function _house_events_install()
   local okd, D = pcall(radiant.mods.require, 'stonehearth_ace.ai.actions.fabrication.drop_off_building_material')
   if okd and type(D) == 'table' and type(D.run) == 'function' and not rawget(D, '_aoc_buildtest_hev') then
      rawset(D, '_aoc_buildtest_hev', true)
      local o_run = D.run
      D.run = function(self, ai, entity, args)
         pcall(_house_event, entity, args and args.building, 'deliver')
         return o_run(self, ai, entity, args)
      end
   end
end

-- Choice census (2026-11-11, Alviun: the builders spend most of their time walking from house to house). At every
-- chunk the search offers a builder: the house the builder stands at against the offered chunk's house. At the first
-- offer of a search also the live state of the house at hand: worker places free on chunks whose material is banked,
-- how far the nearest lies and whether its standing region connects to the builder. For every run in another house:
-- what led there. Read live at the decision, not from the half-hourly watch.
local CH = { offers = {}, first = {}, fo = { ready = 0, reach = 0, nearer = 0, none = 0, d_off = 0, d_near = 0, n_d = 0 },
             same_state = {}, same_rej = {}, runs = {}, walk = {}, other_why = {}, node_places = 0, node_n = 0,
             -- part 2: run outcomes by where the run went, the places of a chunk taken in another house, how soon a
             -- house left without a ready place had one again, the supply of ready places per house and watch tick
             out = {}, other_places = {}, pending = {}, again = {}, sup = { ticks = 0, open = 0, ready = 0, zero = 0 },
             sup_phase = {},
             -- part 3: how a run that laid nothing ended, by where it went (arrived at its chunk, cut off on the way
             -- without a Lua abort, revoked, or the abort's own reason)
             zero_why = {},
             -- part 4: a run to another house by how many other builders were on such a run to the same house when
             -- it started, and whether it laid a block
             flight = {} }
S.choice = CH
function CH.bump(tb, k, v) tb[k] = (tb[k] or 0) + (v or 1) end
function CH.house_at(loc)
   if not loc then return 0 end
   for i, b in ipairs(S.b) do
      if loc.x >= b.lo.x - 3 and loc.x < b.hi.x + 3 and loc.z >= b.lo.z - 3 and loc.z < b.hi.z + 3 then return i end
   end
   return 0
end
function CH.dist(loc, ce)
   local wb = radiant.entities.get_world_bounds(ce)
   if not (loc and wb) then return -1 end
   local function ax(v, lo, hi) return v < lo and lo - v or (v > hi - 1 and v - (hi - 1) or 0) end
   local dx, dy, dz = ax(loc.x, wb.min.x, wb.max.x), ax(loc.y, wb.min.y, wb.max.y), ax(loc.z, wb.min.z, wb.max.z)
   return math.sqrt(dx * dx + dy * dy + dz * dz)
end
-- the house's active node: free places on banked chunks, the nearest such chunk and whether one of them connects
function CH.live(b, loc)
   local bc = b and b.entity:is_valid() and b.entity:get('stonehearth:build2:building')
   local plan = bc and bc:get_plan()
   local node = plan and plan:get_active_node()
   local ready, nearest, reach, places = 0, nil, false, 0
   if not node then return 0, nil, false, 0 end
   for _, chunk in pairs(rawget(node, '_chunks') or {}) do
      local ce = type(chunk) == 'table' and chunk.chunk_entity or chunk
      local cc = ce and ce.is_valid and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
      local pm = cc and rawget(cc, '_permits')
      if pm and pm._workers then
         local held = 0
         for _ in pairs(pm._workers) do held = held + 1 end
         local free = math.max(0, (pm._max_workers or 0) - held)
         places = places + (pm._max_workers or 0)
         if free > 0 then
            local ok, _, banked = pcall(_chunk_banked, cc, bc)
            if ok and banked then
               ready = ready + free
               local d = loc and CH.dist(loc, ce) or -1
               if d >= 0 and (nearest == nil or d < nearest) then nearest = d end
               if loc and not reach then
                  local adj = radiant.entities.get_world_adjacency_region(ce)
                  if adj and not adj:empty() and _radiant.sim.topology.are_connected(loc, adj, 0) then reach = true end
               end
            end
         end
      end
   end
   return ready, nearest, reach, places
end
function CH.offer(action, entity, chunk, bld, banked, free, p)
   local loc = rawget(action, '_location')
   local here = CH.house_at(loc)
   local tb = bld and _b_of(bld:get_id())
   local there = tb and tb.i or -1
   local rel = here == 0 and 'no_house' or (here == there and 'same' or 'other')
   local c = p.ch
   local first = c == nil
   if first then
      c = { here = here, same_offers = 0, first = rel }
      p.ch = c
      CH.bump(CH.first, rel)
      if here ~= 0 then
         local ready, nearest, reach, places = CH.live(S.b[here], loc)
         c.ready, c.reach = ready, reach
         CH.node_places, CH.node_n = CH.node_places + places, CH.node_n + 1
         if rel == 'other' then
            local fo = CH.fo
            if ready > 0 then
               fo.ready = fo.ready + 1
               if reach then fo.reach = fo.reach + 1 end
               local d = CH.dist(loc, chunk)
               if nearest and d >= 0 then
                  fo.d_off, fo.d_near, fo.n_d = fo.d_off + d, fo.d_near + nearest, fo.n_d + 1
                  if nearest + 1 < d then fo.nearer = fo.nearer + 1 end
               end
            else
               fo.none = fo.none + 1
               if #CH.pending < 600 then CH.pending[#CH.pending + 1] = { house = here, t = _now() } end
            end
         end
      end
   end
   CH.bump(CH.offers, (first and 'first:' or 'later:') .. rel)
   c.last_same = rel == 'same'
   if rel == 'same' then
      c.same_offers = c.same_offers + 1
      CH.bump(CH.same_state, (not banked) and 'unbanked' or (free == 0 and 'full' or 'ready'))
   end
end
function CH.reject(p, kind)
   local c = p.ch
   if c and c.last_same then
      CH.bump(CH.same_rej, kind)
      c.last_same = false
   end
end
function CH.run(action, entity, p)
   local c = p.ch
   p.ch = nil
   local chunk = rawget(action, '_chunk')
   local bld = chunk and chunk:is_valid() and chunk:get('stonehearth:build2:chunk'):get_owning_building()
   local tb = bld and _b_of(bld:get_id())
   local there = tb and tb.i or -1
   local here = c and c.here or CH.house_at(radiant.entities.get_world_grid_location(entity))
   local rel = here == 0 and 'from_no_house' or (here == there and 'same_house' or 'other_house')
   CH.bump(CH.runs, rel)
   CH.bump(CH.walk, rel, tonumber(rawget(action, '_total_length')) or 0)
   p.run_rel, p.run_bid = rel, bld and bld:get_id() or nil
   if rel == 'other_house' then
      local n = 0
      for _, q in pairs(F.per) do
         if q ~= p and q.run_at and q.run_rel == 'other_house' and q.run_bid == p.run_bid then n = n + 1 end
      end
      p.flight = n
      local cc = chunk:get('stonehearth:build2:chunk')
      local pm = cc and rawget(cc, '_permits')
      local mx = pm and pm._max_workers or 0
      CH.bump(CH.other_places, mx <= 1 and 'places_1' or (mx == 2 and 'places_2' or 'places_3_up'))
   end
   if rel == 'other_house' then
      local why
      if not c then why = 'no_offer_seen'
      elseif c.same_offers > 0 then why = 'own_house_offered_and_rejected'
      elseif (c.ready or 0) > 0 and c.reach then why = 'own_house_ready_and_connected_never_offered'
      elseif (c.ready or 0) > 0 then why = 'own_house_ready_not_connected'
      else why = 'own_house_had_no_ready_place' end
      CH.bump(CH.other_why, why)
   end
end
function CH.done(p, key, blocks)
   local r = p.run_rel or 'unknown'
   p.run_rel = nil
   if r == 'other_house' then
      local n = p.flight or 0
      CH.bump(CH.flight, (key == 'zero' and 'nothing' or 'laid') .. ':with_' .. (n >= 3 and '3_up' or tostring(n)))
   end
   p.flight = nil
   CH.bump(CH.out, r .. ':runs')
   if key == 'zero' then
      CH.bump(CH.out, r .. ':zero')
      local why = p.reached and 'arrived' or tostring(p.zero_why or 'none')
      if why == 'none' or why:find('Define_INCLUDE', 1, true) then why = 'cut_off' end
      CH.bump(CH.zero_why, r .. ':' .. why)
   end
   p.zero_why = nil
   CH.bump(CH.out, r .. ':blocks', blocks or 0)
end
-- once a game minute: has a house that a builder left without a ready place got one again?
function CH.tick()
   local now = _now()
   for i = #CH.pending, 1, -1 do
      local e = CH.pending[i]
      local b = S.b[e.house]
      local mins = (now - e.t) / 60000
      local key
      if not b or b.complete then key = 'house_done'
      elseif (CH.live(b, nil)) > 0 then
         key = mins <= 5 and 'le_5' or (mins <= 15 and 'le_15' or (mins <= 30 and 'le_30' or (mins <= 60 and 'le_60' or 'gt_60')))
      elseif mins > 180 then key = 'gt_180'
      end
      if key then
         CH.bump(CH.again, key)
         table.remove(CH.pending, i)
      end
   end
end
function CH.supply(b, open, ready)
   local s = CH.sup
   s.ticks, s.open, s.ready = s.ticks + 1, s.open + (open or 0), s.ready + (ready or 0)
   if (ready or 0) == 0 then s.zero = s.zero + 1 end
   local ph = tostring(b.phase or '-')
   local q = CH.sup_phase[ph]
   if not q then q = { n = 0, zero = 0 }; CH.sup_phase[ph] = q end
   q.n = q.n + 1
   if (ready or 0) == 0 then q.zero = q.zero + 1 end
end
function CH.row2()
   local function kv(tb)
      local parts = {}
      for k, v in pairs(tb) do parts[#parts + 1] = k .. '=' .. string.format('%d', v) end
      table.sort(parts)
      return table.concat(parts, ' ')
   end
   local ph = {}
   for k, q in pairs(CH.sup_phase) do ph[#ph + 1] = string.format('%s:%d/%d', k, q.zero, q.n) end
   table.sort(ph)
   local s = CH.sup
   return string.format('BUILDTEST choice2 run_outcomes=[%s] other_house_chunk_places=[%s] home_ready_again_min=[%s] pending_left=%d supply[house_ticks=%d mean_open=%.1f mean_ready=%.1f zero_ready_pct=%.0f] zero_ready_by_phase=[%s] zero_run_why=[%s] far_run_fellow_walkers=[%s]',
      kv(CH.out), kv(CH.other_places), kv(CH.again), #CH.pending, s.ticks, s.ticks > 0 and s.open / s.ticks or 0,
      s.ticks > 0 and s.ready / s.ticks or 0, s.ticks > 0 and s.zero * 100 / s.ticks or 0, table.concat(ph, ','), kv(CH.zero_why),
      kv(CH.flight))
end
function CH.row()
   local function kv(tb, fmt)
      local parts = {}
      for k, v in pairs(tb) do parts[#parts + 1] = k .. '=' .. string.format(fmt or '%d', v) end
      table.sort(parts)
      return table.concat(parts, ' ')
   end
   local fo = CH.fo
   local walk = {}
   for k, v in pairs(CH.walk) do walk[k] = (CH.runs[k] or 0) > 0 and v / CH.runs[k] or 0 end
   return string.format('BUILDTEST choice offers=[%s] first=[%s] first_other[own_ready=%d own_ready_connected=%d own_ready_nearer=%d own_none=%d mean_dist_offered=%.1f mean_dist_own_nearest=%.1f] own_offer_state=[%s] own_rejects=[%s] runs=[%s] mean_path=[%s] other_house_why=[%s] own_node_places_mean=%.1f',
      kv(CH.offers), kv(CH.first), fo.ready, fo.reach, fo.nearer, fo.none, fo.n_d > 0 and fo.d_off / fo.n_d or 0,
      fo.n_d > 0 and fo.d_near / fo.n_d or 0, kv(CH.same_state), kv(CH.same_rej), kv(CH.runs), kv(walk, '%.1f'), kv(CH.other_why),
      CH.node_n > 0 and CH.node_places / CH.node_n or 0)
end

local function _fab_census()
   local okf, factory = pcall(radiant.mods.require, 'stonehearth.ai.actions.fabrication.fabricate_chunk_action')
   local A = okf and type(factory) == 'table' and (factory._base_action or factory)
   if type(A) ~= 'table' or rawget(A, '_aoc_buildtest_fab') then return end
   rawset(A, '_aoc_buildtest_fab', true)
   local o_st, o_stop, o_rej, o_start, o_sif = A.start_thinking, A.stop_thinking, A.on_reject, A.start, A._start_item_finder
   local o_stopa = A.stop
   A.start_thinking = function(self, ai, entity, args)
      F.thinks = F.thinks + 1
      local p = _fab_per(entity)
      -- the dead time between a stop that followed a reject and the next think, by the reject's kind
      if p.stop_at and p.stop_kind then _gap(p.stop_kind, _now() - p.stop_at) end
      -- and between the end of a run and the next think
      if p.run_end then _gap('after_run', _now() - p.run_end) end
      p.thinking, p.search_since, p.stop_at, p.stop_kind, p.run_end = true, p.search_since or _now(), nil, nil, nil
      -- a fresh search (not the continuation after a reject) starts a new choice record
      if not rawget(self, '_rejecting') then p.ch = nil end
      if p.inst ~= nil and p.inst ~= self then F.multi_inst = F.multi_inst + 1 end   -- per-builder state assumes one instance
      p.inst = self
      return o_st(self, ai, entity, args)
   end
   A.stop_thinking = function(self, ai, entity, args)
      local p = _fab_per(entity)
      p.thinking, p.stop_at = false, _now()
      if p.rejected then p.stop_kind = p.rejected end
      return o_stop(self, ai, entity, args)
   end
   A.on_reject = function(self, ai, entity, args)
      F.rejects = F.rejects + 1
      local p = _fab_per(entity)
      local kind = p.kind or 'other'
      F.reject_kind[kind] = (F.reject_kind[kind] or 0) + 1
      local sb = _stalled_b(p.bid)
      if sb then
         sb.st_rej = sb.st_rej or {}
         sb.st_rej[kind] = (sb.st_rej[kind] or 0) + 1
      end
      p.rejects, p.chunk, p.kind, p.rejected = p.rejects + 1, nil, nil, kind
      pcall(CH.reject, p, kind)
      if not p.thinking and p.stop_at then p.stop_kind = kind end   -- the stop came first
      return o_rej(self, ai, entity, args)
   end
   A.start = function(self, ai, entity, args)
      local p = _fab_per(entity)
      p.rejected = nil
      F.runs = F.runs + 1
      local sb = _stalled_b(p.bid)
      if sb then sb.st_runs = (sb.st_runs or 0) + 1 end
      -- the run's outcome: refused at start (the permit the think step saw is gone), or the blocks it placed (ACE's
      -- per-citizen statistic) and how long it took, read at stop
      local okp, can = pcall(function()
         return rawget(self, '_chunk'):get('stonehearth:build2:chunk'):can_acquire_work_permit(entity, rawget(self, '_total_length') or 0)
      end)
      if okp and can == false then F.start_refused = F.start_refused + 1 end
      p.run_at, p.run_b0, p.reached, p.abort_kind = _now(), nil, false, nil
      pcall(function() p.run_b0 = entity:get_component('stonehearth_ace:statistics'):get_stat('performed_actions', 'build', 0) end)
      if p.search_since then
         local d = _now() - p.search_since
         F.search_ms, F.search_max = F.search_ms + d, math.max(F.search_max, d)
      end
      F.run_tries = F.run_tries + p.tries
      pcall(CH.run, self, entity, p)
      p.search_since, p.tries, p.chunk = nil, 0, nil
      if p.found_rt then _rt_bucket(F.rt_fab, (radiant.get_realtime() - p.found_rt) * 1000); p.found_rt = nil end
      local okm, mode = pcall(_chunk_mode, rawget(self, '_chunk'))
      if okm and mode == 2 then T.runs_td = T.runs_td + 1
      elseif S.td_now > 0 then T.runs_other_while_td = T.runs_other_while_td + 1 end
      pcall(function() _house_event(entity, rawget(self, '_chunk'):get('stonehearth:build2:chunk'):get_owning_building(), 'fab') end)
      return o_start(self, ai, entity, args)
   end
   A.stop = function(self, ai, entity, args)
      local p = _fab_per(entity)
      if p.run_at then
         local d = _now() - p.run_at
         local b
         pcall(function() b = entity:get_component('stonehearth_ace:statistics'):get_stat('performed_actions', 'build', 0) - p.run_b0 end)
         local key = b == nil and 'unknown' or (b > 0 and 'built' or 'zero')
         if key == 'zero' and p.reached then F.zero_reached = F.zero_reached + 1 end
         -- a run that never reached its chunk: revoked by a nearer builder (stock or V-907) or ended otherwise
         if key == 'zero' and not p.reached then
            local why = rawget(self, '_revoked') and 'revoked' or nil
            if not why and p.abort_kind then why = p.abort_kind end   -- census part 4: a Lua abort inside the run
            if not why then
               -- the fabricate frame's own last abort reason (native ExecutionFrame, G-1249)
               pcall(function()
                  local r2 = p.ta and rawget(p.ta, '_execution_frame'):get_last_abort_reason()
                  if r2 and tostring(r2) ~= '' then why = tostring(r2):sub(1, 28):gsub('[^%w]+', '_') end
               end)
            end
            why = why or 'none'
            p.zero_why = why
            F.zero_unreached[why] = (F.zero_unreached[why] or 0) + 1
            if why == 'none' or why:find('Define_INCLUDE', 1, true) then
               local ent = entity
               radiant.set_realtime_timer('buildtest census6', 300, function()
                  local ok, key = pcall(function() return ent:get_component('stonehearth:ai'):get_status_text_key() end)
                  local k = ok and (tostring(key or 'none'):match('([^%.:]+)$') or 'none') or 'err'
                  F.next_after_stop[k] = (F.next_after_stop[k] or 0) + 1
               end)
            end
         end
         local r = F.run[key]
         r.n, r.ms, r.blocks = r.n + 1, r.ms + d, r.blocks + (b or 0)
         pcall(CH.done, p, key, b)
         if d < 60000 then r.short = r.short + 1 end
         p.run_at, p.run_end = nil, _now()
      end
      return o_stopa(self, ai, entity, args)
   end
   A._start_item_finder = function(self, ai, entity, args)
      local proxy = _ai_proxy(ai, function(out)
         local chunk = out and out.chunk
         if not (chunk and chunk:is_valid()) then return end
         local p = _fab_per(entity)
         F.found, p.tries = F.found + 1, p.tries + 1
         p.found_rt = radiant.get_realtime()
         local cc = chunk:get_component('stonehearth:build2:chunk')
         local bld = cc:get_owning_building()
         local bc = bld and bld:get_component('stonehearth:build2:building')
         local _, banked = _chunk_banked(cc, bc)
         local pm = rawget(cc, '_permits')
         local held = 0
         for _ in pairs(pm and pm._workers or {}) do held = held + 1 end
         local free = math.max(0, (pm and pm._max_workers or 0) - held)
         if not banked then F.found_unbanked = F.found_unbanked + 1 end
         if free == 0 then F.found_full = F.found_full + 1 end
         p.chunk, p.bid, p.banked, p.free, p.found_at = chunk:get_id(), bld and bld:get_id(), banked, free, _now()
         local okc, cerr = pcall(CH.offer, self, entity, chunk, bld, banked, free, p)
         if not okc then CH.err = tostring(cerr) end
         local sb = _stalled_b(p.bid)
         if sb then sb.st_offers = (sb.st_offers or 0) + 1 end
         if _chunk_mode(chunk) == 2 then T.offers_td = T.offers_td + 1
         elseif S.td_now > 0 then T.offers_other_while_td = T.offers_other_while_td + 1 end
      end, function(why)
         if why == 'fail safe timeout hit' then
            local p = _fab_per(entity)
            F.failsafe, p.failsafe, p.kind = F.failsafe + 1, p.failsafe + 1, 'failsafe'
            p.found_rt = nil
            if p.banked == false then F.failsafe_unbanked = F.failsafe_unbanked + 1 end
         end
      end)
      return o_sif(self, proxy, entity, args)
   end
   local okw, W = pcall(radiant.mods.require, 'stonehearth_ace.ai.actions.fabrication.wait_for_building_material_banked')
   if okw and type(W) == 'table' and not rawget(W, '_aoc_buildtest_fab') then
      rawset(W, '_aoc_buildtest_fab', true)
      local o_wst, o_wstop = W.start_thinking, W.stop_thinking
      W.start_thinking = function(self, ai, entity, args)
         F.wait_calls = F.wait_calls + 1
         local r = o_wst(self, ai, entity, args)
         if self._resource_banked_listener then
            F.waits = F.waits + 1
            local p = _fab_per(entity)
            p.wait_since, p.wait_mat = _now(), args.material
         end
         return r
      end
      W.stop_thinking = function(self, ai, entity, args)
         local p = _fab_per(entity)
         if p.wait_since then F.wait_ms, p.wait_since = F.wait_ms + (_now() - p.wait_since), nil end
         return o_wstop(self, ai, entity, args)
      end
   end
   local okp, P = pcall(radiant.mods.require, 'stonehearth.ai.actions.fabrication.get_chunk_work_permit_action')
   if okp and type(P) == 'table' and not rawget(P, '_aoc_buildtest_fab') then
      rawset(P, '_aoc_buildtest_fab', true)
      local o_pst = P.start_thinking
      P.start_thinking = function(self, ai, entity, args)
         F.permit_calls = F.permit_calls + 1
         return o_pst(self, _ai_proxy(ai, nil, function()
            F.permit_rejects = F.permit_rejects + 1
            _fab_per(entity).kind = 'permit'
         end), entity, args)
      end
   end
   -- why a run placed nothing: did it reach fabricate_chunk_adjacent's run, and why Chunk:fabricate_blocks returned 0
   -- (chunk.lua:328-439 wall, :441-503 volume), read from the chunk's state right after the call
   local okj, J = pcall(radiant.mods.require, 'stonehearth.ai.actions.fabrication.fabricate_chunk_adjacent_action')
   if okj and type(J) == 'table' and not rawget(J, '_aoc_buildtest_fab') then
      rawset(J, '_aoc_buildtest_fab', true)
      local o_jrun = J.run
      J.run = function(self, ai, entity, args)
         _fab_per(entity).reached = true
         -- the run's own AI thread: fabricate_blocks below runs in it, so its first call is the arrival's
         local co = coroutine.running()
         if co then F.co[co] = true end
         return o_jrun(self, ai, entity, args)
      end
   end
   local okc, CH = pcall(radiant.mods.require, 'stonehearth.components.building2.plan.chunk')
   if okc and type(CH) == 'table' and not rawget(CH, '_aoc_buildtest_fab') then
      rawset(CH, '_aoc_buildtest_fab', true)
      local o_fb = CH.fabricate_blocks
      local INF = 9999999
      local MAXSQ = stonehearth.constants.construction.MAX_DEFAULT_MULTI_BLOCK_DISTANCE ^ 2
      local function reason(cc, material, standing_l)
         local sv = cc._sv
         if cc:_get_normal() then
            local clip = sv._owning_structure:get('stonehearth:build2:structure'):get_clip_mask():translated(-sv._structure_offset)
            if sv._material_region_l:intersects_region(clip) then return 'wall_clip' end
            local available = sv._remaining_l:intersect_cube(sv._allowed_mask)
            local ab = available:get_bounds()
            if ab:get_area() == 0 then return 'wall_empty' end
            local pt = available:get_closest_point(standing_l)
            local y = ab.min.y
            while y < ab.max.y and not available:contains(Point3(pt.x, y, pt.z)) do y = y + 1 end
            if y == ab.max.y then return 'wall_column' end
            if not sv._allow_unrestricted_building and math.abs(y - standing_l.y) >= sv._build_height then return 'wall_height' end
            if sv._mat_lookup[sv._material_region_l:get_tag(Point3(pt.x, y, pt.z))] ~= material then return 'wall_material' end
            return 'wall_other'
         end
         local rem = sv._remaining_l:intersect_cube(Cube3(Point3(-INF, sv._last_bottom, -INF), Point3(INF, sv._last_bottom + 1, INF)))
         if rem:empty() then return 'vol_level_empty' end
         local pt = rem:get_closest_point(standing_l)
         if pt:distance_to_squared(standing_l) > MAXSQ then return 'vol_far' end
         if sv._mat_lookup[sv._material_region_l:get_tag(pt)] ~= material then return 'vol_material' end
         return 'vol_other'
      end
      CH.fabricate_blocks = function(self, material, standing_l, max_times)
         local n, more = o_fb(self, material, standing_l, max_times)
         local co = coroutine.running()
         local first = co ~= nil and F.co[co] == true
         if first then F.co[co] = nil end
         if n == 0 then
            local okr, why = pcall(reason, self, material, standing_l)
            why = (first and 'arrive_' or 'end_') .. (okr and why or 'err')
            F.zero_reason[why] = (F.zero_reason[why] or 0) + 1
         end
         return n, more
      end
   end
   -- the reject reasons of the compound's other think steps (fabricate_chunk_action.lua:185-221), for fabricate's own
   -- calls only (a chunk destination or argument, the build work order event)
   local CHUNK = 'stonehearth:build2:entities:chunk'
   local function is_chunk(e) return e ~= nil and type(e) ~= 'table' and e:is_valid() and e:get_uri() == CHUNK end
   for _, s in ipairs({
      { 'stonehearth.ai.actions.find_path_to_reachable_entity', 'path', function(a) return is_chunk(a.destination) end },
      { 'stonehearth.ai.actions.fabrication.select_material_from_chunk', 'material', function() return true end },
      { 'stonehearth.ai.actions.fabrication.fabricate_chunk_adjacent_action', 'adjacent', function() return true end },
      { 'stonehearth.ai.actions.abort_on_event_triggered', 'work_order', function(a) return a.event_name == 'stonehearth:work_order:build:work_player_id_changed' end },
      { 'stonehearth.ai.actions.call_method_think', 'permit_note', function(a) return a.method == 'remember_permit' end },
   }) do
      local okx, X = pcall(radiant.mods.require, s[1])
      if okx and type(X) == 'table' and not rawget(X, '_aoc_buildtest_fab') and type(X.start_thinking) == 'function' then
         rawset(X, '_aoc_buildtest_fab', true)
         local o_x = X.start_thinking
         X.start_thinking = function(self, ai, entity, args)
            local okm, mine = pcall(s[3], args or {})
            if not (okm and mine) then return o_x(self, ai, entity, args) end
            return o_x(self, _ai_proxy(ai, nil, function(why)
               local kind = s[2] .. ':' .. tostring(why):sub(1, 24):gsub('[^%w]+', '_')
               _fab_per(entity).kind = kind
            end), entity, args)
         end
      end
   end
   -- the fabricate_chunk TaskAction per builder (build task group), for its live think flags and frame state
   local okt, TA = pcall(radiant.mods.require, 'stonehearth.services.server.tasks.task_action')
   if okt and type(TA) == 'table' and not rawget(TA, '_aoc_buildtest_fab') then
      rawset(TA, '_aoc_buildtest_fab', true)
      local o_tst, o_tstop = TA.start_thinking, TA.stop_thinking
      TA.start_thinking = function(self, ai, entity, ...)
         if rawget(self, '_activity') == 'stonehearth:fabricate_chunk' and entity then
            F.ta_thinks = F.ta_thinks + 1
            local p = _fab_per(entity)
            p.ta = self
            if p.ta_stop then _gap('task_action', _now() - p.ta_stop); p.ta_stop = nil end
         end
         return o_tst(self, ai, entity, ...)
      end
      TA.stop_thinking = function(self, ai, entity, ...)
         if rawget(self, '_activity') == 'stonehearth:fabricate_chunk' and entity then _fab_per(entity).ta_stop = _now() end
         return o_tstop(self, ai, entity, ...)
      end
   end
end

-- where an idle builder's fabricate_chunk search stands
local function _fab_class(c, count)
   local p = F.per[c:get_id()]
   if not p then return 'never' end
   if not p.thinking then
      -- why it stopped, how long ago, and whether the TaskAction above it still wants to think
      local ta, tas = p.ta, '-'
      if ta then
         local st = '-'
         pcall(function() st = tostring(rawget(ta, '_execution_frame'):get_state()) end)
         tas = string.format('%s%s/%s', rawget(ta, '_should_think') and 'S' or 's', rawget(ta, '_thinking') and 'T' or 't', st)
      end
      if count then
         local age = p.stop_at and (_now() - p.stop_at) or 0
         F.nt_ms, F.nt_n = F.nt_ms + age, F.nt_n + 1
         if age >= 3600000 then F.nt_long = F.nt_long + 1 end
      end
      local age = p.stop_at and (_now() - p.stop_at) or 0
      return string.format('not_thinking/%s/%s/%s', p.stop_kind or (p.rejected and 'rej' or 'run'), tas,
         age < 300000 and 'lt5m' or (age < 3600000 and 'lt1h' or 'ge1h'))
   end
   if p.wait_since then return 'wait_banked' end
   if p.chunk then return p.banked and 'offered_ready' or 'offered_unbanked' end
   return 'searching'
end

-- at the first stall: every idle builder's search state, the offered chunk's building and its age in game minutes
local _fab_dumped = false
local function _fab_dump()
   if _fab_dumped then return end
   _fab_dumped = true
   local names = {}
   for _, b in ipairs(S.b) do if b.entity:is_valid() then names[b.entity:get_id()] = b.name end end
   local rows = {}
   for _, c in stonehearth.town:get_town(PLAYER):get_citizens():each() do
      local key = '-'
      pcall(function() key = tostring(c:get_component('stonehearth:ai'):get_status_text_key() or '-') end)
      if key:match('idle$') and #rows < 8 then
         local p = F.per[c:get_id()] or {}
         rows[#rows + 1] = string.format('%s{%s|tries=%d|failsafe=%d|rejects=%d|at=%s|banked=%s|free=%s|age_min=%s|search_min=%s}',
            tostring(radiant.entities.get_custom_name(c)):gsub(' ', '_'), _fab_class(c), p.tries or 0, p.failsafe or 0, p.rejects or 0,
            p.bid and (names[p.bid] or tostring(p.bid)) or '-', tostring(p.banked), tostring(p.free),
            p.found_at and string.format('%.0f', (_now() - p.found_at) / 60000) or '-',
            p.search_since and string.format('%.0f', (_now() - p.search_since) / 60000) or '-')
      end
   end
   log:always('BUILDTEST fab_dump h=%.1f idle=%d %s', S.tick / 2, #rows, table.concat(rows, ' '))
end

local function _remaining(bc)
   local n = 0
   pcall(function()
      for _, costs in pairs(bc._sv._remaining_resource_costs or {}) do
         for _, c in pairs(costs) do n = n + (tonumber(c) or 0) end
      end
   end)
   return n
end

local function _inside(pos)
   for _, b in ipairs(S.b) do
      if pos.x >= b.lo.x and pos.x < b.hi.x and pos.z >= b.lo.z and pos.z < b.hi.z then return b.name, b end
   end
   return '-', nil
end

-- what a stuck citizen is doing and where it stands, for the stuck row
local function _stuck_context(c, pos)
   local ai = c:get_component('stonehearth:ai')
   local key = ai and tostring(ai:get_status_text_key() or '-') or '-'
   key = key:match('([%w_]+)$') or key
   local carry = radiant.entities.get_carrying(c)
   local _, b = _inside(pos)
   local phase = b and tostring(b.phase or '-') or '-'
   -- what stands at the citizen's own cell and the cell below it (a window, a wall, furniture, scaffolding)
   local function uris_at(p)
      local t, terrain = {}, false
      for id, e in pairs(radiant.terrain.get_entities_at_point(p) or {}) do
         if id == radiant._root_entity_id then
            terrain = true
         elseif id ~= c:get_id() then
            t[#t + 1] = (e:get_uri():gsub('^stonehearth:', ''):gsub('^build2:entities:', 'b2:'))
         end
      end
      table.sort(t)
      if terrain then t[#t + 1] = 'terrain' end
      return #t > 0 and table.concat(t, '+') or '-'
   end
   -- each side at feet height: what blocks the feet or the head cell, else 'open' over a floor or 'dropN' over N empty
   -- cells (a citizen walks off at most one block down)
   local ring = {}
   for _, d in ipairs({ { 'E', 1, 0 }, { 'W', -1, 0 }, { 'S', 0, 1 }, { 'N', 0, -1 } }) do
      local feet = Point3(pos.x + d[2], pos.y, pos.z + d[3])
      local head = feet + Point3(0, 1, 0)
      local what
      if _physics:is_blocked(feet, 0) then
         what = uris_at(feet)
      elseif _physics:is_blocked(head, 0) then
         what = 'head:' .. uris_at(head)
      else
         local n = 0
         while n < 5 and not _physics:is_blocked(feet - Point3(0, n + 1, 0), 0) do n = n + 1 end
         what = n == 0 and 'open' or ('drop' .. n)
      end
      ring[#ring + 1] = d[1] .. ':' .. what
   end
   return string.format('doing=%s carry=%s above_ground=%d phase=%s at=%s below=%s ring=%s', key, carry and carry:get_uri() or '-',
      pos.y - (S.flat_y or _ground(pos.x, pos.z)), phase, uris_at(pos), uris_at(pos - Point3(0, 1, 0)), table.concat(ring, '/'))
end

-- free worker places on the active node's chunks plus its pending fixtures, and the free places on chunks a builder
-- can take now: ACE's fabricate_chunk waits until the chunk's material is banked (fabricate_chunk_action.lua:195-198)
local function _open_work(bc)
   local plan = bc:get_plan()
   local node = plan and plan:get_active_node()
   local n, ready = 0, 0
   if not node then return 0, 0 end
   for _, chunk in pairs(rawget(node, '_chunks') or {}) do
      local ce = type(chunk) == 'table' and chunk.chunk_entity or chunk
      local cc = ce and ce.is_valid and ce:is_valid() and ce:get_component('stonehearth:build2:chunk')
      local p = cc and rawget(cc, '_permits')
      if p and p._workers then
         local held = 0
         for _ in pairs(p._workers) do held = held + 1 end
         local free = math.max(0, (p._max_workers or 0) - held)
         n = n + free
         if free > 0 then
            local ok, _, banked = pcall(_chunk_banked, cc, bc)
            if ok and banked then
               ready = ready + free
               S.ready_chunks[#S.ready_chunks + 1] = ce
            end
         end
      end
   end
   for _ in pairs(rawget(node, '_fixtures') or {}) do n = n + 1 end
   return n, ready
end

-- the plan's phases (Build2 runs its nodes one after another; a chunk node completes when its last chunk does): per
-- building the plan's node count, the chunk nodes seen, their watch ticks, and the ticks where the active chunk node
-- had a single chunk left (most builders then have nothing to do in that building)
local function _phase_census(b, bc)
   local plan = bc:get_plan()
   local node = plan and plan:get_active_node()
   local pc = b.pc
   if not pc then
      pc = { nodes = 0, chunk_nodes = 0, chunk_ticks = 0, tail_ticks = 0, max_chunks = 0, node = nil }
      b.pc = pc
   end
   if plan and pc.nodes == 0 then pc.nodes = plan:get_num_nodes() or 0 end
   if node ~= pc.node then
      pc.node = node
      if node and type(node.add_chunk) == 'function' then pc.chunk_nodes = pc.chunk_nodes + 1 end
   end
   if node and type(node.add_chunk) == 'function' then
      local n = 0
      for _ in pairs(rawget(node, '_chunks') or {}) do n = n + 1 end
      pc.chunk_ticks = pc.chunk_ticks + 1
      if n == 1 then pc.tail_ticks = pc.tail_ticks + 1 end
      if n > pc.max_chunks then pc.max_chunks = n end
   end
end

local function _watch_buildings()
   local BS = stonehearth.constants.building.building_status
   local done, stalled = 0, 0
   S.open_now, S.ready_now, S.ready_chunks = 0, 0, {}
   for _, b in ipairs(S.b) do
      if b.complete then
         done = done + 1
      elseif b.entity:is_valid() then
         local bc = b.entity:get('stonehearth:build2:building')
         local st = bc:get_building_status()
         b.status, b.phase = st, _phase(bc)
         -- watch ticks per kind of active plan node (where each house's time goes)
         b.ph = b.ph or {}
         local pk = tostring(b.phase or '-')
         b.ph[pk] = (b.ph[pk] or 0) + 1
         pcall(_phase_census, b, bc)
         local oko, open, ready = pcall(_open_work, bc)
         b.open_now, b.ready_now = 0, 0
         if oko then
            S.open_now = S.open_now + open
            S.ready_now = S.ready_now + (ready or 0)
            b.open_now, b.ready_now = open or 0, ready or 0
            pcall(CH.supply, b, open, ready)
         end
         -- ACE banks fetched materials before any block goes up; a change in the banked total is progress too
         local okb, banked = pcall(function()
            local sum = 0
            for _, costs in pairs(bc._sv._remaining_resource_costs or {}) do
               for mat in pairs(costs) do
                  local a, p = bc:get_banked_resource_count(mat)
                  sum = sum + (a or 0) + (p or 0)
               end
            end
            return sum
         end)
         if okb and banked ~= b.banked then
            if b.banked ~= nil then b.last = S.tick end
            b.banked = banked
         end
         local idle = S.tick - b.last
         if st == BS.BUILDING and idle >= STALL_TICKS then
            stalled = stalled + 1
            if not b.stalled then
               b.stalled, b.stalls = b.last, b.stalls + 1
               b.st_offers, b.st_runs, b.st_rej = 0, 0, {}
               b.reason = _reason(b, bc)
               local okd, detail = pcall(_chunk_detail, bc)
               local oka, why = pcall(_fab_dump)
               if not oka then log:always('BUILDTEST fab_dump_err %s', tostring(why)) end
               log:always('BUILDTEST building_stuck i=%d name=%s phase=%s reason=%s idle_h=%.1f remaining=%d %s', b.i, b.name,
                  b.phase, b.reason, _hours(idle), _remaining(bc), okd and detail or ('detail_err=' .. tostring(detail):gsub('%s', '_')))
            end
         elseif b.stalled then
            b.longest = math.max(b.longest, b.last - b.stalled)
            -- what the builders did with this building's chunks while it stood still
            local rj = {}
            for k, v in pairs(b.st_rej or {}) do rj[#rj + 1] = k .. ':' .. v end
            table.sort(rj)
            log:always('BUILDTEST building_moving i=%d name=%s phase=%s after_h=%.1f stall_offers=%d stall_runs=%d stall_rejects=[%s]', b.i, b.name,
               b.phase, _hours(b.last - b.stalled), b.st_offers or 0, b.st_runs or 0, table.concat(rj, ','))
            b.stalled = nil
         end
         if st == BS.NONE and not b.plan_failed then
            b.plan_failed = true
            log:always('BUILDTEST plan_failed i=%d name=%s job=%s', b.i, b.name, tostring(bc._sv.plan_job_status))
         end
      end
   end
   return done, stalled
end

-- for a sleep on a building: V-146's clear-ground rule (v146_sleepground.lua _clear_ground/_spot) over every cell of
-- rings 1..40 around the sleeper, giving the first ring with clear ground and the first with clear ground the sleeper
-- is connected to (V-146 samples every second cell of even rings up to 20)
local function _sleep_spot_probe(loc)
   local first_clear, checked = nil, 0
   for r = 1, 40 do
      for d = -r, r - 1 do
         for _, o in ipairs({ { d, -r }, { r, d }, { -d, r }, { -r, -d } }) do
            local g = radiant.terrain.get_point_on_terrain(Point3(loc.x + o[1], 0, loc.z + o[2]))
            checked = checked + 1
            if g then
               local clear = true
               for _, q in ipairs({ g, g - Point3(0, 1, 0) }) do
                  for _, e in pairs(radiant.terrain.get_entities_at_point(q) or {}) do
                     if e:get_component('stonehearth:build2:structure') or e:get_uri():find('build2', 1, true) then clear = false end
                  end
               end
               if clear then
                  first_clear = first_clear or r
                  if _radiant.sim.topology.are_connected(loc, Region3(Cube3(g, g + Point3(1, 1, 1))), 0) then
                     return first_clear, r, checked, g.y
                  end
               end
            end
         end
      end
   end
   return first_clear, nil, checked, nil
end

-- shut off: no path to any of the open-ground anchors (one anchor can be cut off by a build next to it, four far apart
-- cannot)
local function _shut_off(pos)
   for _, r in ipairs(S.anchors or {}) do
      if _radiant.sim.topology.are_connected(pos, r, 0) then return false end
   end
   return true
end

-- V-910 hop census (Alviun 2026-11-05: material is banked early, then the builders only build until the furnishing,
-- yet each works on all six houses): why a builder changed house. The old house at this watch tick (the buildings are
-- watched first): done; free places on chunks whose material is banked (it could have stayed); free places but none
-- banked (unbanked chunks or fixtures only); or no free place (every place held by other builders). Also the old
-- house's plan phase, the activity at the new house and the distance between the two house centres.
local function _hop_census(old, new, key)
   local hc = S.hopc
   local why
   if old.complete then why = 'old_done'
   elseif (old.ready_now or 0) > 0 then why = 'old_had_ready'
   elseif (old.open_now or 0) > 0 then why = 'old_open_unbanked'
   else why = 'old_full' end
   hc.why[why] = (hc.why[why] or 0) + 1
   local ph = tostring(old.phase or '-')
   hc.phase[ph] = (hc.phase[ph] or 0) + 1
   hc.doing[key] = (hc.doing[key] or 0) + 1
   local ax, az = (old.lo.x + old.hi.x) / 2, (old.lo.z + old.hi.z) / 2
   local bx, bz = (new.lo.x + new.hi.x) / 2, (new.lo.z + new.hi.z) / 2
   hc.dist = hc.dist + math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
   hc.n = hc.n + 1
end

local function _watch_citizens()
   local town = stonehearth.town:get_town(PLAYER)
   local now = 0
   if not (town and S.anchors) then return 0 end
   -- pass 1: where everybody is, what they do, whether they are shut off
   local rows, n, shut = {}, 0, 0
   for _, c in town:get_citizens():each() do
      local pos = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if pos then
         local key = '-'
         pcall(function() key = tostring(c:get_component('stonehearth:ai'):get_status_text_key() or '-') end)
         key = key:match('([%w_]+)$') or key
         S.act[key] = (S.act[key] or 0) + 1
         if key == 'idle' then
            -- the build task group only feeds citizens whose 'build' work order is on (task_group.lua:196-221)
            local okw, en = pcall(function()
               local wo = c:get_component('stonehearth:work_order')
               return wo and wo:is_work_order_enabled('build')
            end)
            if okw and en == false then S.idle_nobuild = S.idle_nobuild + 1 end
            if S.open_now > 0 then S.idle_open = S.idle_open + 1 else S.idle_none = S.idle_none + 1 end
            if S.ready_now > 0 then
               S.idle_ready = S.idle_ready + 1
               -- can this idle citizen reach the standing region of any such chunk (topology, as the AI's search would)?
               local okr, reach = pcall(function()
                  for _, ce in ipairs(S.ready_chunks or {}) do
                     local adj = ce:is_valid() and radiant.entities.get_world_adjacency_region(ce)
                     if adj and not adj:empty() and _radiant.sim.topology.are_connected(pos, adj, 0) then return true end
                  end
                  return false
               end)
               if okr and reach then
                  S.idle_ready_reach = S.idle_ready_reach + 1
                  local okc, cls = pcall(_fab_class, c, true)
                  cls = okc and cls or 'err'
                  F.idle[cls] = (F.idle[cls] or 0) + 1
               end
            end
         end
         -- the building a citizen works at: the one whose bounds, grown by 3 for scaffolding and ladders, hold it
         local at
         for i, b in ipairs(S.b) do
            if pos.x >= b.lo.x - 3 and pos.x < b.hi.x + 3 and pos.z >= b.lo.z - 3 and pos.z < b.hi.z + 3 then at = i; break end
         end
         if at then
            local h = S.hop[c:get_id()]
            if not h then h = { set = {}, n = 0 }; S.hop[c:get_id()] = h end
            if h.last and h.last ~= at then
               h.n = h.n + 1
               pcall(_hop_census, S.b[h.last], S.b[at], key)
            end
            h.last, h.set[at] = at, true
         end
         local r = { c = c, pos = pos, trapped = _shut_off(pos) }
         rows[#rows + 1] = r
         n = n + 1
         if r.trapped then shut = shut + 1 end
      end
   end
   -- more than half shut off at once is the topology being rebuilt (2026-10-30 stock leg: 9 citizens at ground level,
   -- working, "shut off" for the same half hour), not that many citizens walled in
   if n > 0 and shut * 2 > n then
      S.glitches = S.glitches + 1
      log:always('BUILDTEST topology_glitch h=%.1f shut_off=%d of=%d (not counted)', _hours(S.tick), shut, n)
      for _, r in ipairs(rows) do r.trapped = nil end
   end
   for _, r in ipairs(rows) do
      local c, pos = r.c, r.pos
      do
         local id = c:get_id()
         local st = S.cit[id]
         if not st then
            st = { trap = 0, still = 0, name = tostring(radiant.entities.get_custom_name(c) or id) }
            S.cit[id] = st
         end
         do
            local trapped = r.trapped
            local asleep = radiant.entities.has_buff(c, 'stonehearth:buffs:sleeping')
            if asleep and not st.asleep then
               -- Alviun 2026-10-30: nobody may sleep on a building. A sleep outside a bed that starts two blocks or more
               -- above the flat world's standing height counts (a roof, a wall top, a window gap, scaffolding); the
               -- floor of a sunk or a raised house is at most one block off it
               local okx, ctx = pcall(_stuck_context, c, pos)
               local up = pos.y - (S.flat_y or _ground(0, 0))
               local key = ''
               pcall(function() key = tostring(c:get_component('stonehearth:ai'):get_status_text_key() or '') end)
               local on_building = up >= 2 and not key:find('bed')
               if on_building then
                  S.sleep_on_building = S.sleep_on_building + 1
                  local okp, fc, fconn, n, gy = pcall(_sleep_spot_probe, pos)
                  log:always('BUILDTEST sleep_spot name=%s ok=%s first_clear_r=%s first_connected_r=%s checked=%s ground_y=%s', st.name:gsub(' ', '_'),
                     tostring(okp), tostring(fc), tostring(fconn), tostring(n), tostring(gy))
               end
               log:always('BUILDTEST citizen_sleep name=%s on_building=%s pos=%d,%d,%d inside=%s h=%.1f %s', st.name, tostring(on_building),
                  pos.x, pos.y, pos.z, (_inside(pos)), _hours(S.tick), okx and ctx or '-')
            end
            st.asleep = asleep
            if trapped ~= nil then st.trap = trapped and st.trap + 1 or 0 end   -- a glitch tick keeps the count
            local same = st.pos and st.pos.x == pos.x and st.pos.y == pos.y and st.pos.z == pos.z
            st.still = (same and not asleep) and st.still + 1 or 0
            st.pos = pos
            local why = (st.trap >= TRAP_TICKS and 'trapped') or (st.still >= STILL_TICKS and 'still') or nil
            if why and not st.flagged then
               st.flagged, st.since = why, S.tick
               S.stuck_unique[id] = S.stuck_unique[id] or why
               local okx, ctx = pcall(_stuck_context, c, pos)
               log:always('BUILDTEST citizen_stuck name=%s why=%s pos=%d,%d,%d inside=%s h=%.1f %s', st.name, why, pos.x, pos.y,
                  pos.z, (_inside(pos)), _hours(S.tick), okx and ctx or ('ctx_err=' .. tostring(ctx)))
            elseif not why and st.flagged then
               log:always('BUILDTEST citizen_free name=%s why=%s after_h=%.1f', st.name, st.flagged, _hours(S.tick - st.since))
               st.flagged = nil
            end
            if st.flagged then now = now + 1 end
         end
      end
   end
   S.stuck_max = math.max(S.stuck_max, now)
   return now
end

local function _finish(reason)
   if S.finished then return end
   S.finished = true
   if S.timer then S.timer:destroy(); S.timer = nil end
   if S.choice_timer then S.choice_timer:destroy(); S.choice_timer = nil end
   local done, trapped, still, stalled_now = 0, 0, 0, 0
   for _, b in ipairs(S.b) do
      for _, l in ipairs(b.listeners or {}) do l:destroy() end
      b.listeners = nil
      if b.complete then done = done + 1 end
      if b.stalled then
         stalled_now = stalled_now + 1
         b.longest = math.max(b.longest, S.tick - b.stalled)
      end
      local pc = b.pc or {}
      local phs = {}
      for k, v in pairs(b.ph or {}) do phs[#phs + 1] = string.format('%s:%.1f', k, _hours(v)) end
      table.sort(phs)
      log:always('BUILDTEST phase_hours i=%d name=%s [%s]', b.i, b.name, table.concat(phs, ','))
      log:always('BUILDTEST result i=%d name=%s complete=%s build_h=%s plan_h=%s stalls=%d longest_stall_h=%.1f status=%s phase=%s reason=%s plan_nodes=%d chunk_nodes=%d chunk_node_h=%.1f tail_h=%.1f max_chunks=%d',
         b.i, b.name, tostring(b.complete ~= nil), b.complete and string.format('%.1f', _hours(b.complete - b.placed)) or '-',
         b.planned and string.format('%.1f', _hours(b.planned - b.placed)) or '-', b.stalls, _hours(b.longest),
         tostring(b.status), tostring(b.phase or '-'), tostring(b.stalled and b.reason or '-'),
         pc.nodes or 0, pc.chunk_nodes or 0, _hours(pc.chunk_ticks or 0), _hours(pc.tail_ticks or 0), pc.max_chunks or 0)
      log:always('BUILDTEST unveil i=%d name=%s rt_s=%s game_min=%s affected=%s', b.i, b.name,
         b.unveil_rt and string.format('%.1f', b.unveil_rt) or '-', b.unveil_cal and string.format('%.0f', b.unveil_cal / 60) or '-',
         tostring(b.affected or '-'))
   end
   for _, why in pairs(S.stuck_unique) do
      if why == 'trapped' then trapped = trapped + 1 else still = still + 1 end
   end
   local cits = 0
   for _ in pairs(S.cit) do cits = cits + 1 end
   -- what the citizens did, as shares of all half-hour samples
   local total, acts = 0, {}
   for k, v in pairs(S.act) do total = total + v; acts[#acts + 1] = { k = k, v = v } end
   table.sort(acts, function(a, b) return a.v > b.v end)
   local parts = {}
   for _, a in ipairs(acts) do parts[#parts + 1] = string.format('%s=%.1f', a.k, total > 0 and a.v * 100 / total or 0) end
   log:always('BUILDTEST activity samples=%d glitches=%d [%s]', total, S.glitches, table.concat(parts, ' '))
   -- V-910: building changes per citizen; idle samples with and without open building work; ladder churn
   local hops, houses, hn = 0, 0, 0
   for _, h in pairs(S.hop) do
      hn = hn + 1
      hops = hops + h.n
      for _ in pairs(h.set) do houses = houses + 1 end
   end
   local days = math.max(_hours(S.tick) / 24, 0.01)
   local idle = S.idle_open + S.idle_none
   log:always('BUILDTEST efficiency hops_per_citizen_day=%.1f houses_per_citizen=%.1f idle_samples=%d idle_with_open_work=%.1f idle_no_open_work=%.1f ladders_created=%d ladder_teardowns=%d ladder_rebuilds=%d ladders_destroyed=%d',
      hn > 0 and hops / hn / days or 0, hn > 0 and houses / hn or 0, idle, idle > 0 and S.idle_open * 100 / idle or 0,
      idle > 0 and S.idle_none * 100 / idle or 0, S.ladder.created, S.ladder.teardowns, S.ladder.rebuilds, S.ladder.destroyed)
   do
      local function kv(t)
         local p = {}
         for k, v in pairs(t) do p[#p + 1] = k .. '=' .. v end
         table.sort(p)
         return table.concat(p, ' ')
      end
      local hc = S.hopc
      log:always('BUILDTEST hop_census hops=%d mean_dist=%.1f why=[%s] old_phase=[%s] doing_at_new=[%s]', hc.n,
         hc.n > 0 and hc.dist / hc.n or 0, kv(hc.why), kv(hc.phase), kv(hc.doing))
      local H = S.hev
      log:always('BUILDTEST house_events events=%d changes=[%s] stays=[%s] fab_fab_left_ready=%d fab_fab_left_none=%d',
         H.events, kv(H.trans), kv(H.stay), H.fab_left_ready, H.fab_left_none)
   end
   -- idle while a chunk with banked material had a free place; ladders by requester; V-906/V-912 rescue ladders
   local k = S.ladder.kind
   local okr, r = pcall(function() return require('patches.v906_rescue').counters end)
   r = okr and type(r) == 'table' and r or {}
   log:always('BUILDTEST efficiency3 idle_with_reachable_ready_work=%.1f idle_without_build_order=%.1f', idle > 0 and S.idle_ready_reach * 100 / idle or 0,
      idle > 0 and S.idle_nobuild * 100 / idle or 0)
   log:always('BUILDTEST efficiency2 idle_with_ready_work=%.1f ladders_scaffold=%d ladders_reach=%d ladders_rescue=%d ladders_other=%d ladders_same_base=%d rescue_requests=%d rescued=%d recovered=%d rescue_ladders_left=%d',
      idle > 0 and S.idle_ready * 100 / idle or 0, k.scaffold, k.reach, k.rescue, k.other, S.ladder.same_base,
      r.requested or 0, r.rescued or 0, r.recovered or 0, r.builders or 0)
   local cls = {}
   for k2, v in pairs(F.idle) do cls[#cls + 1] = k2 .. ':' .. v end
   table.sort(cls)
   log:always('BUILDTEST fab thinks=%d found=%d found_unbanked=%d found_full=%d failsafe=%d failsafe_unbanked=%d rejects=%d permit_calls=%d permit_rejects=%d wait_calls=%d waits=%d wait_h=%.1f runs=%d search_h=%.1f search_max_h=%.1f tries_per_run=%.2f idle_reach=[%s]',
      F.thinks, F.found, F.found_unbanked, F.found_full, F.failsafe, F.failsafe_unbanked, F.rejects, F.permit_calls, F.permit_rejects,
      F.wait_calls, F.waits, F.wait_ms / 3600000, F.runs, F.search_ms / 3600000, F.search_max / 3600000,
      F.runs > 0 and F.run_tries / F.runs or 0, table.concat(cls, ','))
   local gaps, kinds = {}, {}
   for k2, g in pairs(F.gap) do
      gaps[#gaps + 1] = string.format('%s:n%d/mean_min%.0f/max_h%.1f/long%d', k2, g.n, g.n > 0 and g.ms / g.n / 60000 or 0, g.max / 3600000, g.long)
   end
   for k2, v in pairs(F.reject_kind) do kinds[#kinds + 1] = k2 .. ':' .. v end
   table.sort(gaps)
   table.sort(kinds)
   log:always('BUILDTEST fab2 ta_thinks=%d multi_inst=%d reject_kinds=[%s] dead_after_reject=[%s] not_thinking_samples=%d not_thinking_mean_min=%.0f not_thinking_over_1h=%d',
      F.ta_thinks, F.multi_inst, table.concat(kinds, ','), table.concat(gaps, ','), F.nt_n, F.nt_n > 0 and F.nt_ms / F.nt_n / 60000 or 0, F.nt_long)
   local runs = {}
   for _, k2 in ipairs({ 'built', 'zero', 'unknown' }) do
      local r = F.run[k2]
      runs[#runs + 1] = string.format('%s:n%d/h%.1f/blocks%d/short%d', k2, r.n, r.ms / 3600000, r.blocks, r.short)
   end
   local zr = {}
   for k2, v in pairs(F.zero_reason) do zr[#zr + 1] = k2 .. ':' .. v end
   table.sort(zr)
   local okv, v918 = pcall(function() return require('patches.v918_wallreach').counters end)
   v918 = okv and type(v918) == 'table' and v918 or {}
   local okr7, v907 = pcall(function() return require('patches.v907_permits').counters end)
   v907 = okr7 and type(v907) == 'table' and v907 or {}
   local zu = {}
   for k2, v in pairs(F.zero_unreached) do zu[#zu + 1] = k2 .. ':' .. v end
   table.sort(zu)
   local mc = S.matcount or { calls = 0, checks = 0, max = 0, hist = { 0, 0, 0, 0, 0 } }
   log:always('BUILDTEST matcount calls=%d tag_checks=%d max_cubes=%d cubes_1=%d cubes_2_4=%d cubes_5_16=%d cubes_17_64=%d cubes_65_up=%d',
      mc.calls, mc.checks, mc.max, mc.hist[1], mc.hist[2], mc.hist[3], mc.hist[4], mc.hist[5])
   local ok146, v146 = pcall(function() return require('patches.v146_sleepground').counters end)
   v146 = ok146 and type(v146) == 'table' and v146 or {}
   log:always('BUILDTEST v146 plans=%d waits=%d starts=%d no_spot=%d no_building=%d',
      v146.plans or 0, v146.waits or 0, v146.starts or 0, v146.no_spot or 0, v146.no_building or 0)
   log:always('BUILDTEST fab3 start_refused=%d runs=[%s] zero_runs_reached=%d zero_unreached=[%s] zero_blocks=[%s] v918_runs=%d v918_columns=%d v918_extra=%d v907_revoked=%d',
      F.start_refused, table.concat(runs, ','), F.zero_reached, table.concat(zu, ','), table.concat(zr, ','), v918.runs or 0, v918.columns or 0,
      v918.extra or 0, v907.revoked or 0)
   pcall(function() log:always('%s%s', CH.row(), CH.err and (' err=' .. CH.err) or '') end)
   pcall(function() log:always('%s', CH.row2()) end)
   -- V-909: per fixture node, the calendar hours after its start at which each fixture was placed
   local fx = S.fixture or { by = {}, nodes = {}, conc_sum = 0, conc_n = 0, conc_max = 0 }
   local names = {}
   for _, b in ipairs(S.b) do
      if b.entity:is_valid() then names[b.entity:get_id()] = b.name end
   end
   for _, rec in pairs(fx.nodes) do
      local at = {}
      for i, t in ipairs(rec.placed) do at[#at + 1] = string.format('%.1f/%s', (t - rec.t0) / 3600000, tostring(rec.uris[i])) end
      log:always('BUILDTEST fixture_node name=%s fixtures=%d placed=%d starts=%d at_h=[%s]',
         tostring(names[rec.bid] or rec.bid), rec.n, #rec.placed, rec.starts, table.concat(at, ','))
   end
   local by = {}
   for tag, c in pairs(fx.by) do
      by[#by + 1] = string.format('%s:runs%d/h%.1f/entries%d/restarts%d/failsafe%d', tag, c.runs, c.run_ms / 3600000, c.entries,
         c.restarts, c.failsafe)
   end
   table.sort(by)
   log:always('BUILDTEST fixture placers_mean=%.2f placers_max=%d by=[%s]', fx.conc_n > 0 and fx.conc_sum / fx.conc_n or 0,
      fx.conc_max, table.concat(by, ','))
   local rv = fx.reserve
   if rv then
      local okp, v929 = pcall(function() return require('patches.v929_permitreap').counters end)
      v929 = okp and type(v929) == 'table' and v929 or {}
      log:always('BUILDTEST fixture2 runs ok=%d lost_reserve=%d other=%d think=%d temp_fail=%d starts=%d start_ok=%d start_lost=%d gap_ms=[<1s:%d,<5s:%d,<30s:%d,30s+:%d] same_ghost_max=%d v929_releases=%d v929_held_others=%d v929_early=%d',
         rv.run_ok, rv.run_lost, rv.run_other, rv.think, rv.temp_fail, rv.starts, rv.start_ok, rv.start_lost, rv.gap_ms[1], rv.gap_ms[2],
         rv.gap_ms[3], rv.gap_ms[4], rv.same_ghost_max, v929.releases or 0, v929.held_others or 0, v929.early_reaps or 0)
   end
   local function _b(t) return string.format('<250:%d,<1000:%d,<2000:%d,<5000:%d,5000+:%d', t[1], t[2], t[3], t[4], t[5]) end
   if F.next_after_stop then
      local ns = {}
      for k, n in pairs(F.next_after_stop) do ns[#ns + 1] = { k, n } end
      table.sort(ns, function(a, b) return a[2] > b[2] end)
      local parts = {}
      for _, e in ipairs(ns) do parts[#parts + 1] = e[1] .. ':' .. e[2] end
      log:always('BUILDTEST fab6 next_after_unreached_stop=[%s]', table.concat(parts, ','))
   end
   if F.rt_fab then
      log:always('BUILDTEST rt5 fab_start_ms=[%s] fab_failsafe=%d fix_start_ms=[%s] fix_failsafe=%d', _b(F.rt_fab), F.failsafe, _b(F.rt_fix), F.fix_failsafe)
   end
   local s3 = fx.steps3
   if s3 then
      local parts = {}
      for k, s in pairs(s3.steps) do
         parts[#parts + 1] = string.format('%s:n%d/mean_min%.1f/max_min%.1f', k, s.n, s.n > 0 and s.ms / s.n / 60000 or 0, s.max / 60000)
      end
      table.sort(parts)
      log:always('BUILDTEST fixture3 steps=[%s]', table.concat(parts, ','))
   end
   local q4 = S.fixture4
   if q4 then
      local parts = {}
      for k, t in pairs(q4.t) do parts[#parts + 1] = string.format('%s:%.0fs/n%d', k, t, q4.n[k] or 0) end
      table.sort(parts)
      log:always('BUILDTEST fixture4 real_s_while_fixtures_wait=[%s]', table.concat(parts, ','))
   end
   local f5 = S.fixture5
   if f5 then
      local parts = {}
      for k, n in pairs(f5.kinds) do parts[#parts + 1] = k .. ':' .. n end
      table.sort(parts)
      local t = math.max(1, f5.ticks)
      log:always('BUILDTEST fixture5 failsafe_kinds=[%s] offers_without_item=%d per_tick_while_fixtures_wait[ticks=%d ghosts=%.1f leased=%.1f free_with_standing_spot=%.1f free_without=%.1f placing=%.1f]',
         table.concat(parts, ','), f5.freta, f5.ticks, f5.ghosts / t, f5.leased / t, f5.free_spot / t, f5.free_nospot / t, f5.placing / t)
   end
   local fd = S.fixdrop
   if fd then
      local parts = {}
      for k, n in pairs(fd.uris) do parts[#parts + 1] = k .. ':' .. n end
      table.sort(parts)
      log:always('BUILDTEST fixdrop needed_fixtures_put_down now_restock=%d now_other=%d idle=%d runs_ended_with_fixture_in_hands=%d uris=[%s]', fd.now_restock, fd.now_other, fd.idle,
         fd.stop_carrying or 0, table.concat(parts, ','))
   end
   -- V-1108 (2026-11-13): the rule's own counters, when it is installed
   local ok8, c8 = pcall(function() return require('patches.v1108_furnish').counters end)
   if ok8 and type(c8) == 'table' and (c8.steers or 0) > 0 then
      log:always('BUILDTEST v1108 steers=%d carried_first=%d skipped=%d claims=%d claims_kept=%d claims_expired=%d held=%d hold_ended=%d hold_no_place=%d faults=%d',
         c8.steers, c8.carried_first, c8.skipped, c8.claims, c8.claims_kept, c8.claims_expired, c8.held, c8.hold_ended, c8.hold_no_place, c8.faults)
   end
   local td = S.teardown
   if td then
      local okv, v921 = pcall(function() return require('patches.v921_teardownfirst').counters end)
      v921 = okv and type(v921) == 'table' and v921 or {}
      log:always('BUILDTEST teardown offers_td=%d offers_other_while_td=%d runs_td=%d runs_other_while_td=%d td_h=%.1f td_zero_holder_h=%.1f v921_searches=%d v921_skipped=%d v921_teardown_after_skip=%d v921_retries=%d',
         td.offers_td, td.offers_other_while_td, td.runs_td, td.runs_other_while_td, _hours(td.td_ticks), _hours(td.td_zero_ticks),
         v921.searches or 0, v921.skipped or 0, v921.teardown_after_skip or 0, v921.retries or 0)
   end
   -- census part 7 counters: V-904's hold and V-934's early unveils (0 when a module is not loaded)
   local ok4, v904c = pcall(function() return require('patches.v904_egress').counters end)
   local ok9, v934c = pcall(function() return require('patches.v934_unveilnow').counters end)
   v904c = ok4 and type(v904c) == 'table' and v904c or {}
   v934c = ok9 and type(v934c) == 'table' and v934c or {}
   log:always('BUILDTEST unveil_counters v904_holds=%d v904_tasked=%d v904_released_clear=%d v904_released_cap=%d v934_armed=%d v934_early=%d v934_held=%d v934_stock_first=%d v934_err=%d',
      v904c.holds or 0, v904c.tasked or 0, v904c.released_clear or 0, v904c.released_cap or 0,
      v934c.armed or 0, v934c.early or 0, v934c.held or 0, v934c.stock_first or 0, v934c.err or 0)
   -- V-909's fixture batches (0 when the module is not installed)
   local ok5, v909c = pcall(function() return require('patches.v909_fixturebatch').counters end)
   v909c = ok5 and type(v909c) == 'table' and v909c or {}
   log:always('BUILDTEST v909_counters nodes=%d nodes_stock=%d plans=%d stashed=%d extras_planned=%d extras_picked=%d extras_gone=%d no_need=%d no_room=%d no_candidates=%d timeouts=%d faults=%d',
      v909c.nodes or 0, v909c.nodes_stock or 0, v909c.plans or 0, v909c.stashed or 0, v909c.extras_planned or 0,
      v909c.extras_picked or 0, v909c.extras_gone or 0, v909c.no_need or 0, v909c.no_room or 0, v909c.no_candidates or 0,
      v909c.timeouts or 0, v909c.faults or 0)
   log:always('BUILDTEST v909_counters2 not_adjacent=%d marked=%d idle_kept=%d delivered=%d',
      v909c.not_adjacent or 0, v909c.marked or 0, v909c.idle_kept or 0, v909c.delivered or 0)
   log:always('BUILDTEST done batch=%s why=%s placed=%d complete=%d stalled_now=%d citizens=%d stuck_unique=%d trapped=%d still=%d stuck_max=%d hours=%.1f refills=%d faults=%d sleep_on_building=%d',
      tostring(S.batch), reason, #S.b, done, stalled_now, cits, trapped + still, trapped, still, S.stuck_max, _hours(S.tick),
      S.pile_refills, S.faults, S.sleep_on_building)
end

local function _tick()
   S.tick = S.tick + 1
   local done, stalled = _watch_buildings()
   local stuck = _watch_citizens()
   if S.fixture_tick then pcall(S.fixture_tick) end
   pcall(_teardown_tick)
   if S.tick % SUMMARY_TICKS == 0 then
      local phases = {}
      for _, b in ipairs(S.b) do phases[#phases + 1] = b.complete and 'done' or tostring(b.phase or '-') end
      local uniq = 0
      for _ in pairs(S.stuck_unique) do uniq = uniq + 1 end
      log:always('BUILDTEST tick h=%.1f complete=%d/%d stalled=%d phases=[%s] citizens_stuck=%d unique=%d', _hours(S.tick), done,
         #S.b, stalled, table.concat(phases, ','), stuck, uniq)
   end
   if #S.b > 0 and done == #S.b then
      _finish('all_complete')
   elseif _hours(S.tick) >= S.max_hours then
      _finish('hour_cap')
   end
end

-- pass-through counters on stock's LadderBuilder (harness world only): ladders made, teardowns begun, teardowns turned
-- back into builds, ladders removed
local function _ladder_census()
   local ok, LB = pcall(radiant.mods.require, 'stonehearth.services.server.build.ladder_builder')
   if not (ok and type(LB) == 'table') or rawget(LB, '_aoc_buildtest_census') then return end
   local o_create, o_mode = LB.create, LB.set_build_mode
   if type(o_create) ~= 'function' or type(o_mode) ~= 'function' then return end
   rawset(LB, '_aoc_buildtest_census', true)
   LB.create = function(self, manager, id, owner, base, normal, options, ...)
      S.ladder.created = S.ladder.created + 1
      -- by requester: Build2's reachability node and V-906 pass the player id, scaffolding and items their entity
      local kind = 'other'
      if type(owner) == 'string' then
         kind = (type(options) == 'table' and options.category == 'aoc_v906') and 'rescue' or 'reach'
      else
         local okc, isscaf = pcall(function() return owner:get_component('stonehearth:build2:scaffolding') ~= nil end)
         if okc and isscaf then kind = 'scaffold' end
      end
      S.ladder.kind[kind] = S.ladder.kind[kind] + 1
      local okb, key = pcall(function() return string.format('%d,%d,%d', base.x, base.y, base.z) end)
      if okb then
         if S.ladder.bases[key] then S.ladder.same_base = S.ladder.same_base + 1 end
         S.ladder.bases[key] = true
      end
      return o_create(self, manager, id, owner, base, normal, options, ...)
   end
   LB.set_build_mode = function(self, mode, ...)
      local prev = self._sv and self._sv._build_mode
      if mode == 'teardown' and prev ~= 'teardown' then S.ladder.teardowns = S.ladder.teardowns + 1 end
      if mode == 'build' and prev == 'teardown' then S.ladder.rebuilds = S.ladder.rebuilds + 1 end
      if mode == nil and prev ~= nil then S.ladder.destroyed = S.ladder.destroyed + 1 end
      return o_mode(self, mode, ...)
   end
end

-- V-146's decisions that give no walk-off plan while the citizen stands two blocks or more above the flat ground: where,
-- and which of its reasons (counter that moved). The step actions call V146.plan through the module table.
local function _v146_census()
   local ok, V = pcall(function() local m = require('patches.v146_sleepground'); return m end)
   if not (ok and type(V) == 'table' and type(V.plan) == 'function') or rawget(V, '_aoc_buildtest') then return end
   rawset(V, '_aoc_buildtest', true)
   local o_plan = V.plan
   local logged = 0
   V.plan = function(ai, entity)
      local c = V.counters
      local b_spot, b_bld, b_un = c.no_spot, c.no_building, c.no_unlocated
      local plan = o_plan(ai, entity)
      if plan == nil and logged < 12 then
         local loc = ai and ai.CURRENT and ai.CURRENT.location
         local up = loc and (loc.y - (S.flat_y or 10)) or -99
         local why = c.no_spot > b_spot and 'spot' or (c.no_building > b_bld and 'building' or (c.no_unlocated > b_un and 'unlocated' or 'cached'))
         if up >= 2 and why ~= 'cached' then
            logged = logged + 1
            local okx, ctx = pcall(_stuck_context, entity, loc)
            log:always('BUILDTEST v146_decision name=%s why=%s pos=%d,%d,%d above_ground=%d h=%.1f %s',
               tostring(radiant.entities.get_custom_name(entity)):gsub(' ', '_'), why, loc.x, loc.y, loc.z, up, _hours(S.tick), okx and ctx or '-')
         end
      end
      return plan
   end
end

-- V-920: how many cubes the destination regions of Chunk:_update_material_counts (chunk.lua:630-661) hold, and the
-- get_tag containment checks stock's per-cube lookup costs there (N(N+1)/2 for N separate cubes)
local M = { calls = 0, checks = 0, max = 0, hist = { 0, 0, 0, 0, 0 } }
S.matcount = M
local function _matcount_census()
   local ok, CH = pcall(radiant.mods.require, 'stonehearth.components.building2.plan.chunk')
   if not (ok and type(CH) == 'table') or rawget(CH, '_aoc_buildtest_mc') then return end
   local o = rawget(CH, '_update_material_counts')
   if type(o) ~= 'function' then return end
   rawset(CH, '_aoc_buildtest_mc', true)
   rawset(CH, '_update_material_counts', function(self, new_dest_l, ...)
      local okn, n = pcall(function() return new_dest_l:get_num_rects() end)
      if okn and type(n) == 'number' then
         M.calls, M.checks, M.max = M.calls + 1, M.checks + n * (n + 1) / 2, math.max(M.max, n)
         local i = n <= 1 and 1 or (n <= 4 and 2 or (n <= 16 and 3 or (n <= 64 and 4 or 5)))
         M.hist[i] = M.hist[i] + 1
      end
      return o(self, new_dest_l, ...)
   end)
end

-- Fixture phase (V-909, the dining hall's furnishing): when each NewFixtureNode starts and when each of its fixtures is
-- placed (new_fixture_node.lua:63-70, 121-135), and how the placement actions spend their turns: entries tried, full
-- passes over the town's list (2 s realtime restart), 5 s failsafe rejects, runs, and how many run at the same time.
-- ACE sends building fixtures to its own list, placed by builders (ace_ghost_form_component.lua:84-88,
-- build_item_type_on_structure.lua); other ghosts stay with place_item_type_on_structure_2. Read-only pass-through
-- wrappers, harness world only. Both timers are realtime: at speed 4 (~440 calendar s per real s) they cost about four
-- times the game time they cost at speed 1 (50 ms tick = 5.6 calendar s).
local X = { by = {}, conc_sum = 0, conc_n = 0, conc_max = 0, nodes = {}, running = {} }
S.fixture = X

local function _wrap_placer(path, tag)
   local okp, factory = pcall(radiant.mods.require, path)
   local P = okp and type(factory) == 'table' and (factory._base_action or factory)
   if type(P) ~= 'table' or rawget(P, '_aoc_buildtest_fx') or type(P._try_next_entry) ~= 'function' then return end
   rawset(P, '_aoc_buildtest_fx', true)
   local c = { entries = 0, restarts = 0, failsafe = 0, runs = 0, run_ms = 0 }
   X.by[tag] = c
   local o_next, o_start, o_stop = P._try_next_entry, P.start, P.stop
   P._try_next_entry = function(self, ai, entity, ...)
      local r = o_next(self, _ai_proxy(ai, function()
         if entity and tag == 'build' then F.fix_rt = F.fix_rt or {}; F.fix_rt[entity:get_id()] = radiant.get_realtime() end
      end, function(why)
         if why == 'fail safe timeout hit' then
            c.failsafe = c.failsafe + 1
            if tag == 'build' then F.fix_failsafe = F.fix_failsafe + 1 end
            if tag == 'build' and S.failsafe_kind then pcall(S.failsafe_kind, self, entity) end
            if entity and F.fix_rt then F.fix_rt[entity:get_id()] = nil end
         end
      end), entity, ...)
      if rawget(self, '_item_type_cursor') == nil then c.restarts = c.restarts + 1 else c.entries = c.entries + 1 end
      return r
   end
   P.start = function(self, ai, entity, ...)
      c.runs = c.runs + 1
      local frt = entity and F.fix_rt and F.fix_rt[entity:get_id()]
      if frt then _rt_bucket(F.rt_fix, (radiant.get_realtime() - frt) * 1000); F.fix_rt[entity:get_id()] = nil end
      if entity then
         X.running[entity:get_id()] = _now()
         if X.reserve then X.reserve.by_entity[entity:get_id()] = nil end
         if tag == 'build' and X.steps3 then pcall(X.steps3.run_start, entity) end
      end
      return o_start(self, ai, entity, ...)
   end
   P.stop = function(self, ai, entity, ...)
      local t = entity and X.running[entity:get_id()]
      if t then c.run_ms, X.running[entity:get_id()] = c.run_ms + (_now() - t), nil end
      if entity and tag == 'build' and X.steps3 then pcall(X.steps3.run_stop, entity) end
      -- the run's own reserve step: won the ghost, lost it at start, or stopped before reaching it
      local R = X.reserve
      if R and entity and tag == 'build' then
         local s = R.by_entity[entity:get_id()]
         if s == 'ok' then R.run_ok = R.run_ok + 1 elseif s == 'lost' then R.run_lost = R.run_lost + 1 else R.run_other = R.run_other + 1 end
         R.by_entity[entity:get_id()] = nil
      end
      return o_stop(self, ai, entity, ...)
   end
end
local function _fixture_census()
   local okn, N = pcall(radiant.mods.require, 'stonehearth.components.building2.plan.nodes.new_fixture_node')
   if okn and type(N) == 'table' and not rawget(N, '_aoc_buildtest_fx') then
      rawset(N, '_aoc_buildtest_fx', true)
      local o_start, o_placed = N.start, N._on_item_placed
      N.start = function(self, ...)
         local rec = X.nodes[self]
         if not rec then
            local n = 0
            for _ in pairs(rawget(self, '_fixtures') or {}) do n = n + 1 end
            local b = rawget(self, '_building')
            rec = { bid = b and b:is_valid() and b:get_id(), n = n, t0 = _now(), placed = {}, uris = {}, starts = 0 }
            X.nodes[self] = rec
         end
         rec.starts = rec.starts + 1
         return o_start(self, ...)
      end
      N._on_item_placed = function(self, event, ...)
         local r = o_placed(self, event, ...)
         local rec = X.nodes[self]
         if rec then
            local item = type(event) == 'table' and event.placed_item
            local uri = item and item:is_valid() and item:get_uri() or '?'
            rec.placed[#rec.placed + 1] = _now()
            rec.uris[#rec.placed] = uri:match('([^:/]+)$') or uri
         end
         return r
      end
   end
   pcall(_wrap_placer, 'stonehearth_ace.ai.actions.build_item_type_on_structure', 'build')
   pcall(_wrap_placer, 'stonehearth.ai.actions.place_item_type_on_structure_2', 'place')
end

-- V-909 part 2: the reservation step of the fixture placement (reserve_entity.lua:21-115) on building-fixture ghosts.
-- start_thinking takes a 1000 ms realtime temp lease; the permanent lease is taken in start. Counts per ghost how many
-- builders reached start, how many temp leases were refused at think, how many starts found the ghost held by someone
-- else (abort), the realtime gap from think to start, and per placement run whether its own reserve start succeeded.
-- Read-only pass-through, harness world only.
local R = { think = 0, temp_fail = 0, starts = 0, start_ok = 0, start_lost = 0, gap_ms = { 0, 0, 0, 0 }, ghosts = {}, same_ghost_max = 0,
            run_ok = 0, run_lost = 0, run_other = 0, by_entity = {} }
X.reserve = R
local function _fixture_ghost(e)
   local g = e and e:is_valid() and e:get_component('stonehearth:ghost_form')
   return g and g:is_building_fixture() and g:is_place_item_type()
end
local function _reserve_census()
   local okr, RE = pcall(radiant.mods.require, 'stonehearth.ai.actions.reserve_entity')
   if not (okr and type(RE) == 'table') or rawget(RE, '_aoc_buildtest_fx') then return end
   rawset(RE, '_aoc_buildtest_fx', true)
   local o_think, o_start = RE.start_thinking, RE.start
   RE.start_thinking = function(self, ai, entity, args, ...)
      local r = o_think(self, ai, entity, args, ...)
      local okg, fx = pcall(_fixture_ghost, args and args.entity)
      if okg and fx then
         R.think = R.think + 1
         if rawget(self, '_temp_lease') == nil then R.temp_fail = R.temp_fail + 1 else rawset(self, '_aoc_fx_think_rt', radiant.get_realtime()) end
      end
      return r
   end
   RE.start = function(self, ai, entity, args, ...)
      local okg, fx = pcall(_fixture_ghost, args and args.entity)
      if not (okg and fx) then return o_start(self, ai, entity, args, ...) end
      R.starts = R.starts + 1
      local t = rawget(self, '_aoc_fx_think_rt')
      if t then
         local ms = (radiant.get_realtime() - t) * 1000
         local i = ms < 1000 and 1 or (ms < 5000 and 2 or (ms < 30000 and 3 or 4))
         R.gap_ms[i] = R.gap_ms[i] + 1
      end
      local gid = args.entity:get_id()
      local g = R.ghosts[gid] or { n = 0, who = {} }
      R.ghosts[gid] = g
      if entity and not g.who[entity:get_id()] then
         g.who[entity:get_id()] = true
         g.n = g.n + 1
         R.same_ghost_max = math.max(R.same_ghost_max, g.n)
      end
      local r = o_start(self, ai, entity, args, ...)
      local won = rawget(self, '_permanent_lease') ~= nil
      if won then R.start_ok = R.start_ok + 1 else R.start_lost = R.start_lost + 1 end
      if entity then R.by_entity[entity:get_id()] = won and 'ok' or 'lost' end
      return r
   end
end

-- V-909 part 3: where a build placement run's time goes. The fixtures lie ready in the main stockpile, the leases are
-- won (part 2), and a run takes ~37 calendar min. Every step's start comes within 1 s of the think (part 2: reserve
-- starts <1 s), so step start/stop cannot split the run; the builder's own carrying change can: a 'build' run is
-- timed from its start to the first item in its hands (find + walk + pick up) and from there to its stop (walk to the
-- ghost + place, or the end of a run that gave up). Pass-through listener per run, harness world only.
local P3 = { steps = { pickup = { n = 0, ms = 0, max = 0 }, after_pickup = { n = 0, ms = 0, max = 0 }, no_pickup = { n = 0, ms = 0, max = 0 } }, runs = {} }
X.steps3 = P3
local function _s3_add(key, d)
   local s = P3.steps[key]
   s.n, s.ms, s.max = s.n + 1, s.ms + d, math.max(s.max, d)
end
function P3.run_start(entity)
   local id = entity:get_id()
   local r = { t0 = _now() }
   P3.runs[id] = r
   r.l = radiant.events.listen(entity, 'stonehearth:carry_block:carrying_changed', function()
      if r.t1 == nil and radiant.entities.get_carrying(entity) ~= nil then r.t1 = _now() end
   end)
end
function P3.run_stop(entity)
   local id = entity:get_id()
   local r = P3.runs[id]
   if not r then return end
   P3.runs[id] = nil
   if r.l then r.l:destroy() end
   local now = _now()
   if r.t1 then
      _s3_add('pickup', r.t1 - r.t0)
      _s3_add('after_pickup', now - r.t1)
   else
      _s3_add('no_pickup', now - r.t0)
   end
end

-- census part 4: why a fabricate run that never reached its chunk ended (~320 per leg, AOC and stock alike). The Lua
-- aborts inside a run: follow_path's mover (follow_path_action.lua:99-101, :74) and select_material_from_chunk's start
-- (:33-41); a run stopped without one was preempted or aborted natively. Pass-through ai proxy while a run is active.
local function _abort_census()
   local function wrap(path, method, kind)
      local okf, f = pcall(radiant.mods.require, path)
      local A = okf and type(f) == 'table' and (f._base_action or f)
      if type(A) ~= 'table' or rawget(A, '_aoc_bt_ab_' .. method) or type(A[method]) ~= 'function' then return end
      rawset(A, '_aoc_bt_ab_' .. method, true)
      local o = A[method]
      A[method] = function(self, ai, entity, ...)
         local p = entity and F.per[entity:get_id()]
         if p and p.run_at then
            ai = _ai_proxy(ai, nil, nil, function(why)
               local m = tostring(why or '')
               p.abort_kind = kind .. ':' .. (m:find('mover aborted', 1, true) and 'mover' or (m:find('root entity', 1, true) and 'not_root'
                  or (m:find('material', 1, true) and 'material' or 'other')))
            end)
         end
         return o(self, ai, entity, ...)
      end
   end
   wrap('stonehearth.ai.actions.follow_path_action', 'run', 'path')
   wrap('stonehearth.ai.actions.fabrication.select_material_from_chunk', 'start', 'select')
end
-- per watch tick while any fixture node waits: how many builders are running a placement
local function _fixture_tick()
   local waiting = false
   for _, rec in pairs(X.nodes) do
      if #rec.placed < rec.n then waiting = true; break end
   end
   if not waiting then return end
   local n = 0
   for _ in pairs(X.running) do n = n + 1 end
   X.conc_sum, X.conc_n, X.conc_max = X.conc_sum + n, X.conc_n + 1, math.max(X.conc_max, n)
   if S.fixture5_tick then pcall(S.fixture5_tick) end
end
S.fixture_tick = _fixture_tick

do   -- own scope: the file's main chunk is near Lua's limit of 200 locals
-- V-909 part 4 (2026-11-12): where a builder's placement action spends REAL time while fixtures wait. States of ACE's
-- BuildItemTypeOnStructure per builder: offered (an entry's think output is out; it ends in a run, in the 5 s failsafe
-- or in another stop), pause (the list was run through: the 2 s restart timer, with a non-empty or an empty list),
-- run (start to stop), none (the action is not thinking). Real seconds, counted for states that began while a fixture
-- node waited; game hours would weigh the two realtime timers by the clock's speed.
local Q = { t = {}, n = {}, st = {} }
S.fixture4 = Q
local function _q_waiting()
   for _, rec in pairs(X.nodes) do
      if #rec.placed < rec.n then return true end
   end
   return false
end
local function _q_add(k, dt, waiting)
   if not waiting then return end
   Q.t[k] = (Q.t[k] or 0) + dt
   Q.n[k] = (Q.n[k] or 0) + 1
end
local function _q_close(id, by_start)
   local s = Q.st[id]
   if not s then return end
   Q.st[id] = nil
   local now = radiant.get_realtime()
   local k = s.kind
   if k == 'offered' then k = s.failsafe and 'offered_failsafe' or (by_start and 'offered_to_run' or 'offered_other') end
   _q_add(k, (s.t_stop or now) - s.t0, s.waiting)
   if s.t_stop and not by_start then _q_add('none', now - s.t_stop, s.waiting) end
end
local function _q_open(id, kind)
   Q.st[id] = { kind = kind, t0 = radiant.get_realtime(), waiting = _q_waiting() }
end
local function _fixture_state_census()
   local okp, factory = pcall(radiant.mods.require, 'stonehearth_ace.ai.actions.build_item_type_on_structure')
   local P = okp and type(factory) == 'table' and (factory._base_action or factory)
   if type(P) ~= 'table' or rawget(P, '_aoc_buildtest_fx4') or type(P._try_next_entry) ~= 'function' then return end
   rawset(P, '_aoc_buildtest_fx4', true)
   local o_next, o_start, o_stop, o_stop_thinking = P._try_next_entry, P.start, P.stop, P.stop_thinking
   P._try_next_entry = function(self, ai, entity, ...)
      local id = entity and entity:get_id()
      if not id then return o_next(self, ai, entity, ...) end
      _q_close(id)
      local r = o_next(self, _ai_proxy(ai, nil, function(why)
         local s = Q.st[id]
         if s and why == 'fail safe timeout hit' then s.failsafe = true end
      end), entity, ...)
      pcall(function()
         if rawget(self, '_item_type_cursor') == nil then
            local town = stonehearth.town:get_town(radiant.entities.get_work_player_id(entity))
            local list = town and town:get_requested_build_placement_tasks() or {}
            _q_open(id, next(list) ~= nil and 'pause_list_end' or 'pause_empty_list')
         else
            _q_open(id, 'offered')
         end
      end)
      return r
   end
   P.start = function(self, ai, entity, ...)
      local id = entity and entity:get_id()
      if id then
         _q_close(id, true)
         _q_open(id, 'run')
      end
      return o_start(self, ai, entity, ...)
   end
   P.stop = function(self, ai, entity, ...)
      local id = entity and entity:get_id()
      if id then
         local was_run = Q.st[id] ~= nil and Q.st[id].kind == 'run'
         _q_close(id)
         _q_open(id, 'none')
         -- V-1108: a run that ends with a still-needed fixture in the builder's hands (it lost its place)
         pcall(function()
            local d = S.fixdrop
            if was_run and d and S.needed_fixture and S.needed_fixture(entity, radiant.entities.get_carrying(entity)) then
               d.stop_carrying = (d.stop_carrying or 0) + 1
            end
         end)
      end
      return o_stop(self, ai, entity, ...)
   end
   P.stop_thinking = function(self, ai, entity, ...)
      local s = entity and Q.st[entity:get_id()]
      -- a stop of the thinking: the state ends here; what follows (a run, or the next entry) names it
      if s and (s.kind == 'offered' or s.kind == 'pause_list_end' or s.kind == 'pause_empty_list') and not s.t_stop then
         s.t_stop = radiant.get_realtime()
      end
      return o_stop_thinking(self, ai, entity, ...)
   end
end

-- V-994 (2026-11-12): a fixture a build ghost still waits for, put on the ground by its carrier. drop_carrying_now is
-- the first step of ACE's restock errand (execute_restock_errand_action.lua:197) and of the meal and sleep chains;
-- drop_carrying_when_idle empties hands and backpack. Counted when the carried item's uri is on the town's build
-- placement list, split by whether the carrier is the executor of a restock errand at that moment.
local D = { now_restock = 0, now_other = 0, idle = 0, uris = {} }
S.fixdrop = D
local function _needed_fixture(entity, item)
   if not (item and item:is_valid()) then return false end
   local town = stonehearth.town:get_town(radiant.entities.get_work_player_id(entity))
   local list = town and town:get_requested_build_placement_tasks() or {}
   local uri = item:get_uri()
   for _, e in pairs(list) do
      if e.iconic_uri == uri then return true end
   end
   return false
end
S.needed_fixture = _needed_fixture
local function _restock_executor(entity)
   local inv = stonehearth.inventory:get_inventory(radiant.entities.get_work_player_id(entity))
   for _, t in pairs(stonehearth.constants.inventory.restock_director.types) do
      local d = inv and inv:get_restock_director(t)
      for _, e in pairs(d and rawget(d, '_errands') or {}) do
         if e.executor == entity then return true end
      end
   end
   return false
end
local function _fixdrop_census()
   local function wrap(path, kind)
      local okf, f = pcall(radiant.mods.require, path)
      local A = okf and type(f) == 'table' and (f._base_action or f)
      if type(A) ~= 'table' or rawget(A, '_aoc_bt_fixdrop') or type(A.run) ~= 'function' then return end
      rawset(A, '_aoc_bt_fixdrop', true)
      local o = A.run
      A.run = function(self, ai, entity, ...)
         pcall(function()
            local item = radiant.entities.get_carrying(entity)
            if _needed_fixture(entity, item) then
               local k = kind == 'idle' and 'idle' or (_restock_executor(entity) and 'now_restock' or 'now_other')
               D[k] = D[k] + 1
               local name = item:get_uri():match('([^:/]+)$') or item:get_uri()
               D.uris[name] = (D.uris[name] or 0) + 1
            end
         end)
         return o(self, ai, entity, ...)
      end
   end
   wrap('stonehearth.ai.actions.drop_carrying_now_action', 'now')
   wrap('stonehearth.ai.actions.drop_carrying_when_idle_action', 'idle')
end
S.fixture_state_census, S.fixdrop_census = _fixture_state_census, _fixdrop_census

-- V-909 part 5 (2026-11-12): the waiting fixture ghosts, from the fixture nodes the census knows
local K = { kinds = {}, freta = 0, ticks = 0, ghosts = 0, leased = 0, free_spot = 0, free_nospot = 0, placing = 0, idle_or_haul = 0 }
S.fixture5 = K
local function _each_ghost(fn)
   for node in pairs(X.nodes) do
      for _, fixture in pairs(rawget(node, '_fixtures') or {}) do
         local fc = fixture:is_valid() and fixture:get('stonehearth:build2:fixture')
         local ghost = fc and radiant.entities.get_entity(fc:get_waiting_ghost_id())
         local gf = ghost and ghost:is_valid() and ghost:get_component('stonehearth:ghost_form')
         if gf then fn(ghost, gf) end
      end
   end
end
function S.failsafe_kind(action, entity)
   local town = stonehearth.town:get_town(radiant.entities.get_work_player_id(entity))
   local entry = town and town:get_requested_build_placement_tasks()[rawget(action, '_item_type_cursor')]
   local kind = 'no_entry'
   if entry then
      local loc = radiant.entities.get_world_grid_location(entity)
      local total, leased, nospot, unreach, reach = 0, 0, 0, 0, 0
      _each_ghost(function(ghost, gf)
         if gf:get_iconic_uri() ~= entry.iconic_uri then return end
         total = total + 1
         if not stonehearth.ai:can_acquire_ai_lease(ghost, entity) then
            leased = leased + 1
            return
         end
         local adj = radiant.entities.get_world_adjacency_region(ghost)
         if not adj or adj:empty() then
            nospot = nospot + 1
         elseif loc and _radiant.sim.topology.are_connected(loc, adj, 0) then
            reach = reach + 1
         else
            unreach = unreach + 1
         end
      end)
      kind = total == 0 and 'no_ghost' or (reach > 0 and 'free_reachable' or (unreach > 0 and 'free_unreachable'
         or (nospot > 0 and 'free_no_standing_spot' or 'all_leased')))
   end
   K.kinds[kind] = (K.kinds[kind] or 0) + 1
end
-- per watch tick while fixtures wait: the ghosts by state, and the builders placing against those idle or hauling
function S.fixture5_tick()
   local total, leased, spot, nospot = 0, 0, 0, 0
   _each_ghost(function(ghost)
      total = total + 1
      local adj = radiant.entities.get_world_adjacency_region(ghost)
      local held = stonehearth.ai:get_ai_lease_owner(ghost) ~= nil
      if held then leased = leased + 1
      elseif adj and not adj:empty() then spot = spot + 1
      else nospot = nospot + 1 end
   end)
   if total == 0 then return end
   local placing = 0
   for _ in pairs(X.running) do placing = placing + 1 end
   K.ticks, K.ghosts, K.leased, K.free_spot, K.free_nospot, K.placing = K.ticks + 1, K.ghosts + total, K.leased + leased, K.free_spot + spot,
      K.free_nospot + nospot, K.placing + placing
end
local function _freta_census()
   local okf, A = pcall(radiant.mods.require, 'stonehearth_ace.ai.actions.find_reachable_entity_type_anywhere')
   if not okf or type(A) ~= 'table' or rawget(A, '_aoc_bt_freta') or type(A._set_exhausted) ~= 'function' then return end
   rawset(A, '_aoc_bt_freta', true)
   local o = A._set_exhausted
   A._set_exhausted = function(self, kind)
      -- ground (2) and storage (1) both exhausted: the action rejects, no item of the type was found
      if (rawget(self, '_exhausted') or 0) + kind == 3 and tostring(rawget(self, '_description')):find('place_item_type_on_structure', 1, true) then
         K.freta = K.freta + 1
      end
      return o(self, kind)
   end
end
S.freta_census = _freta_census
end

function BuildtestSetup.start_batch(key)
   pcall(_ladder_census)
   pcall(_v146_census)
   pcall(_matcount_census)
   pcall(_fixture_census)
   pcall(_reserve_census)
   pcall(_abort_census)
   pcall(S.fixture_state_census)
   pcall(S.fixdrop_census)
   pcall(S.freta_census)
   local okf, ferr = pcall(_fab_census)
   if not okf then log:always('BUILDTEST fab_census_err %s', tostring(ferr)) end
   local okh, herr = pcall(_house_events_install)
   if not okh then log:always('BUILDTEST house_events_err %s', tostring(herr)) end
   local all = radiant.resources.load_json('/aoc/benchmark/buildtest_batches.json', true, false)
   local batch = all and all.batches and all.batches[key]
   assert(batch, 'unknown batch ' .. tostring(key))
   S.batch, S.max_hours = key, tonumber(radiant.util.get_config('buildtest_max_hours', 120)) or 120
   local items = {}
   for _, t in ipairs(batch.templates) do
      local ok, m = pcall(_measure, t)
      if ok then
         items[#items + 1] = m
      else
         log:always('BUILDTEST measure_failed name=%s err=%s', t.name, tostring(m))
      end
   end
   _layout(items)
   for i, it in ipairs(items) do
      local ok, err = pcall(_place, i, it)
      if not ok then log:always('BUILDTEST place_failed i=%d name=%s err=%s', i, it.t.name, tostring(err)) end
   end
   -- four 7x7 patches of open ground far outside every plot: a citizen with a path to none of them is shut off
   local gy = _ground(0, 0)
   S.anchors = {}
   for _, a in ipairs({ { -120, -120 }, { 120, -120 }, { -120, 120 }, { 120, 120 } }) do
      S.anchors[#S.anchors + 1] = Region3(Cube3(Point3(a[1] - 3, gy, a[2] - 3), Point3(a[1] + 4, gy + 1, a[2] + 4)))
   end
   -- BUILDTRACE (Alviun 2026-11-05: "en karta där du ser vart alla hearthlings var under hela benet och deras path och
   -- vad de gjorde"): the geometry once, then one row per game minute with every citizen's position, activity (the AI
   -- status key), the house it stands at (bounds grown by 3, as the hop watch) and what it carries;
   -- tools/buildtrace_map.py turns the rows into a map. Harness world only; mods.aoc.buildtest_trace=false turns it off.
   if radiant.util.get_config('buildtest_trace', true) ~= false then
      pcall(function()
         local parts = {}
         for i, b in ipairs(S.b) do
            parts[#parts + 1] = string.format('%d:%s:%d,%d,%d,%d', i, tostring(b.name), b.lo.x, b.lo.z, b.hi.x, b.hi.z)
         end
         log:always('BUILDTRACE buildings %s', table.concat(parts, ' '))
         local pp = {}
         for _, p in ipairs(S.piles) do
            local okb, box = pcall(function()
               local r = p:get_component('stonehearth:stockpile'):get_bounds()
               return r
            end)
            local okl, loc = pcall(radiant.entities.get_world_grid_location, p)
            if okl and loc then
               local sz = okb and box and string.format('%d,%d', box.max.x - box.min.x, box.max.z - box.min.z) or '0,0'
               pp[#pp + 1] = string.format('%d,%d,%s', loc.x, loc.z, sz)
            end
         end
         log:always('BUILDTRACE piles %s', table.concat(pp, ' '))
      end)
      local tmin = 0
      S.trace_timer = stonehearth.calendar:set_interval('buildtest trace', '1m', function()
         tmin = tmin + 1
         pcall(function()
            local town = stonehearth.town:get_town(PLAYER)
            if not town then return end
            if tmin == 1 or tmin % 240 == 0 then
               -- names (again every 4 game hours, for citizens that arrive later)
               local nm = {}
               for _, c in town:get_citizens():each() do
                  if c and c:is_valid() then
                     local n = tostring(radiant.entities.get_custom_name(c) or c:get_id()):gsub('[%s,;:]', '_')
                     nm[#nm + 1] = string.format('%d:%s', c:get_id(), n)
                  end
               end
               log:always('BUILDTRACE citizens %s', table.concat(nm, ' '))
            end
            local rows = {}
            for _, c in town:get_citizens():each() do
               local pos = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
               if pos then
                  local key = '-'
                  pcall(function() key = tostring(c:get_component('stonehearth:ai'):get_status_text_key() or '-') end)
                  key = key:match('([%w_]+)$') or key
                  local at = 0
                  for i, b in ipairs(S.b) do
                     if pos.x >= b.lo.x - 3 and pos.x < b.hi.x + 3 and pos.z >= b.lo.z - 3 and pos.z < b.hi.z + 3 then at = i; break end
                  end
                  local carry = radiant.entities.get_carrying(c)
                  local cu = carry and tostring(carry:get_uri()):match('([%w_]+)$') or '-'
                  rows[#rows + 1] = string.format('%d,%d,%d,%d,%s,%d,%s', c:get_id(), pos.x, pos.z, pos.y, key, at, cu)
               end
            end
            log:always('BUILDTRACE m=%d %s', tmin, table.concat(rows, ';'))
         end)
      end)
   end
   S.choice_timer = stonehearth.calendar:set_interval('buildtest choice', '1m', function() pcall(CH.tick) end)
   S.timer = stonehearth.calendar:set_interval('buildtest watch', TICK, function()
      local ok, err = pcall(_tick)
      if not ok then
         S.faults = S.faults + 1
         if S.faults <= 3 then log:always('BUILDTEST watch fault: %s', tostring(err)) end
      end
   end)
   log:always('BUILDTEST batch key=%s group=%s/%s/t%s placed=%d of=%d max_h=%d', key, tostring(batch.source),
      tostring(batch.kingdom), tostring(batch.tier), #S.b, #batch.templates, S.max_hours)
end

function BuildtestSetup.run()
   local list = radiant.resources.load_json('/aoc/benchmark/buildtest_materials.json', true, false)
   assert(type(list) == 'table' and type(list.materials) == 'table' and type(list.fixtures) == 'table', 'buildtest_materials.json missing')
   local key = radiant.util.get_config('buildtest_batch', '')
   if type(key) ~= 'string' then key = '' end
   if key ~= '' then
      local all = radiant.resources.load_json('/aoc/benchmark/buildtest_batches.json', true, false)
      local batch = all and all.batches and all.batches[key]
      if batch then S.need, S.need_by = _fixture_need(batch.templates) end
   end
   S.flat_y = _ground(0, 0)   -- the standing height of the flat world, measured before anything is built
   local main = {}
   for _, m in ipairs(list.materials) do
      local uri = BuildtestSetup.resolve(m)
      if uri then
         S.resolved[m] = uri
         main[#main + 1] = { uri = uri, n = PILE[m] or PILE_DEFAULT }
      else
         S.missing[#S.missing + 1] = m
      end
   end
   -- a batch gets exactly its own fixtures (need + 1 each); the plain world gets one of every listed fixture
   local fixture_uris = {}
   if key ~= '' then
      for uri in pairs(S.need) do fixture_uris[#fixture_uris + 1] = uri end
      table.sort(fixture_uris)
   else
      for _, uri in ipairs(list.fixtures) do fixture_uris[#fixture_uris + 1] = uri end
   end
   local kinds = 0
   for _, uri in ipairs(fixture_uris) do
      if stonehearth.catalog:get_catalog_data(uri) then
         main[#main + 1] = { uri = uri, n = (S.need[uri] or 0) + 1 }
         kinds = kinds + 1
      else
         S.missing[#S.missing + 1] = uri
      end
   end
   local okm, errm = pcall(_make_pile, MAIN_ORIGIN, MAIN_SIZE, main)
   local okf, errf = pcall(_make_pile, FOOD_ORIGIN, FOOD_SIZE, { { uri = FOOD, n = PER_FOOD } })
   if not (okm and okf) then
      log:always('BUILDTEST pile failed: %s %s', tostring(errm), tostring(errf))
   end
   S.refill_timer = stonehearth.calendar:set_interval('buildtest pile refill', TICK, function()
      local ok, err = pcall(_pile_refill)
      if not ok then
         S.faults = S.faults + 1
         if S.faults <= 3 then log:always('BUILDTEST pile refill fault: %s', tostring(err)) end
      end
   end)
   local on_ground = 0
   for _, n in pairs(_pile_counts()) do on_ground = on_ground + n end
   local res = {}
   for m, uri in pairs(S.resolved) do res[#res + 1] = m .. '=' .. uri end
   table.sort(res)
   local need_kinds, need_items = 0, 0
   for _, n in pairs(S.need) do need_kinds, need_items = need_kinds + 1, need_items + n end
   log:always('BUILDTEST ready cells=%d on_ground=%d fixture_kinds=%d faults=%d missing=%d [%s] materials [%s] food=%d batch_fixtures=%d/%d flat_y=%d',
      #S.cells, on_ground, kinds, S.faults, #S.missing, table.concat(S.missing, ','), table.concat(res, ', '), PER_FOOD,
      need_kinds, need_items, S.flat_y)
   if key ~= '' then
      -- after the town and the stocked piles have settled
      radiant.set_realtime_timer('buildtest batch', 3000, function()
         local ok, err = pcall(BuildtestSetup.start_batch, key)
         if not ok then log:always('BUILDTEST batch failed key=%s err=%s', key, tostring(err)) end
      end)
   end
end

return BuildtestSetup
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2da15d76
