--[[
   0.95 server fix cells (route aoc:drive_v1095 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Each command runs one fix's real class body (fix leg: AOC's wrapper or replica; control leg with its
   kill switch: the original) on disposable entities near the village and reports what the body did. The fix module is
   marked cell-active for the call, so its bounded DELIVERED receipt stays unspent. Staged INPUTS are named per command
   (a net worth for V-548, a stockpile view for V-603, scenario rows for V-582); the code under test is never replaced.
     opinionated  V-554  the trait's _get_extreme_sentiment through a real SubjectMatter component's _transform_sentiment
     catradius    V-560  RaycastLib.get_visible_items_in_radius(radius 20) for a citizen 12 blocks away in plain sight
     lootier      V-548  the zombie camp's tiered chest piece at a staged net worth of 9000; which tier reached create_entity
     ice          V-637  the frost trap's ice_trap buff on a citizen: does the buff run an effect
     styles       V-664  a male citizen's real customization picks the misspelled chin_beard from a one-entry package
     scenarios    V-582  ScenarioIndex:_sort_scenarios with the engine RNG, twelve seeds: the random-priority part's orders
     steal        V-603  ChooseItemInStockpileAction:start_thinking 600 times over 8 logs, 4 leased by another citizen
     chunkfilter  V-737  FabricateChunk's cached filter after its action's work player changed
     altforms     V-498  an inventory holding a bed's root form gets its iconic form: is the root still listed
     nearby_*     V-878  a shared nearby-items search with 16+ cached results, exhausted, then a GetNearbyItems on it
     v954_stat    V-954  a real duration-statistic buff on a citizen: _update_duration_stat twice, the statistic grows
                         by the elapsed calendar time
     v970_cap     V-970  player_1's inventory capacity set to half its item count (town at the cap); its herbalists' tend
                         events counted until restore, which puts the capacity back
--     v973_permits V-973  a real WorkerPermitManager on a disposable project, four disposable workers, staggered releases
--                         on calendar timers; held permits at A's and B's deadlines
--     v976_rest    (V-976 retired) ACE's own RunRestEffect run (recorder ai, own coroutine) for a player_1 citizen already well
--     v975_rate    V-975  the live heal_entity patient rating for player_1 hearthlings at full guts
--     v968_lease   V-968  a disposable crate fully reserved, then released: V-968's note and V-848's space_freed
--     v971_lonely  V-971  a disposable citizen far from the town at zero social satisfaction: the live InitiateConversation
--     v969_defend  V-969  a footman's live DefendMelee: an assault offered, cancelled before the defense timer
--     v387_late    V-387  the live MicroMapGenerator after every mod's mixin: who owns _match_plains_percentile, what
--                         the fix takes it for, and pairs of the original path and the live generate_micro_map
--     fix_status   lib/fix_status.lua's server rows: totals and a few named keys
--     v983sl_*     V-983  three cabbagelings across a save/load: where each pet and its item form are after the load
     cleanup      every entity this cell created, leases released
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1095_cell'))
local Point3 = _radiant.csg.Point3
local made = {}
local leases = {}

local function _track(e) made[#made + 1] = e; return e end
local function _valid(e) return e ~= nil and e:is_valid() end

local function _origin()
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no landing location')
   return o
end

local function _ground(dx, dz)
   local o = _origin()
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _citizen(gender, at)
   local pop = stonehearth.population:get_population('player_1')
   local c = _track(pop:create_new_citizen(nil, gender))
   assert(_valid(c), 'no citizen created')
   if at then radiant.terrain.place_entity(c, at) end
   return c
end

-- runs fn with module M marked cell-active; errors propagate after the flag is cleared
local function _cell(M, fn)
   if M then M._cell_active = true end
   local ok, a, b = pcall(fn)
   if M then M._cell_active = false end
   if not ok then error(a, 0) end
   return a, b
end

local function _req(name)
   local m
   pcall(function() m = require(name) end)
   return m
end

local CMD = {}

function CMD.opinionated(out)
   local V = _req('patches.v554_opinionated')
   local OT = radiant.mods.require('stonehearth.data.traits.opinionated.opinionated_trait')
   local S = stonehearth.constants.sentiment
   local c = _citizen()
   local smc = c:add_component('stonehearth:subject_matter')
   local kept_max, kept_min, neutral_extreme, n = 0, 0, 0, 40
   _cell(V, function()
      smc:set_sentiment_transform_fn(OT._get_extreme_sentiment)
      for _ = 1, n do
         if smc:_transform_sentiment(S.MAX) == S.MAX then kept_max = kept_max + 1 end
         if smc:_transform_sentiment(S.MIN) == S.MIN then kept_min = kept_min + 1 end
         local x = smc:_transform_sentiment(0)
         if x == S.MAX or x == S.MIN then neutral_extreme = neutral_extreme + 1 end
      end
      smc:unset_sentiment_transform_fn()
   end)
   out.rounds = n
   out.kept_max = kept_max
   out.kept_min = kept_min
   out.neutral_extreme = neutral_extreme
   out.counters = V and string.format('calls=%d kept=%d drawn=%d', V.counters.calls, V.counters.kept, V.counters.drawn) or 'absent'
end

function CMD.catradius(out)
   local V = _req('patches.v560_catradius')
   local RL = radiant.mods.require('stonehearth.ai.lib.raycast_lib')
   local at = _ground(-38, 30)
   local c = _citizen(nil, at)
   local tp = c:get_component('mob'):get_world_location()
   local origin = Point3(tp.x - 12, tp.y + 1, tp.z)
   local og = radiant.terrain.get_point_on_terrain(Point3(origin.x, origin.y, origin.z))
   if og then origin = Point3(og.x, og.y + 1, og.z) end
   out.distance = math.floor(origin:distance_to(tp) * 10 + 0.5) / 10
   out.clear_sight_n = RL.is_sight_blocked_by_terrain_or_building(origin, tp) and 0 or 1
   local only = function(e) return e == c end
   _cell(V, function()
      out.seen20 = #RL.get_visible_items_in_radius(origin, 20, only)
      out.seen7 = #RL.get_visible_items_in_radius(origin, 7, only)
   end)
end

function CMD.lootier(out)
   local V = _req('patches.v548_lootier')
   local TC = radiant.mods.require('stonehearth.services.server.game_master.controllers.camp_pieces.camp_piece_tiered_chest')
   local gml = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
   local j = radiant.resources.load_json('stonehearth/data/gm/campaigns/ambient_threats/arcs/trigger/ambient_threats/encounters/create_zombie_chest_camp/zombie_chest.json')
   assert(j and j.script_info and j.script_info.loot_chests, 'zombie chest piece missing')
   local function copy(t)
      if type(t) ~= 'table' then return t end
      local o = {}
      for k, v in pairs(t) do o[k] = copy(v) end
      return o
   end
   local info = copy(j.script_info)   -- never the shared JSON
   info.ctx_entity_registration_path = nil   -- no ctx registration for a disposable chest
   local worth = 9000
   -- the original's own choice and the highest qualifying tier, over the same table
   local first, best
   for _, chest in pairs(info.loot_chests) do
      if worth >= chest.net_worth_threshold then
         if not first then first = chest end
         if not best or chest.net_worth_threshold > best.net_worth_threshold then best = chest end
      end
   end
   out.first_threshold = first and first.net_worth_threshold or -1
   out.best_threshold = best and best.net_worth_threshold or -1
   out.discriminating_n = (first ~= best) and 1 or 0
   local seen
   local svc = stonehearth.score
   local own_slot = rawget(svc, 'get_scores_for_player')   -- normally nil: the method lives on the class
   local real_scores = svc.get_scores_for_player
   local real_create = rawget(gml, 'create_entity')
   -- staged input: player_1's net worth reads 9000 for this call; observer: which tier info reached create_entity
   rawset(svc, 'get_scores_for_player', function(self, pid)
      if pid == 'player_1' then
         return { get_score_data = function() return { total_scores = {
            contains = function(_, k) return k == 'net_worth' end, get = function() return worth end } } end }
      end
      return real_scores(self, pid)
   end)
   rawset(gml, 'create_entity', function(chest_info, ...)
      seen = chest_info
      local e = real_create(chest_info, ...)
      if e then _track(e) end
      return e
   end)
   local ok, err = pcall(function()
      _cell(V, function()
         TC():create_piece({ position = { x = 0, y = 0 } }, { npc_player_id = 'undead', player_id = 'player_1', enemy_location = _ground(44, 44) }, info, 'aoc_v548_cell')
      end)
   end)
   rawset(gml, 'create_entity', real_create)
   rawset(svc, 'get_scores_for_player', own_slot)
   if not ok then error(err, 0) end
   out.chosen_threshold = seen and seen.net_worth_threshold or -1
end

function CMD.ice(out)
   local V = _req('patches.v637_iceeffect')
   local c = _citizen(nil, _ground(-30, 36))
   local uri = 'stonehearth_ace:buffs:ice_trap'
   _cell(V, function()
      radiant.entities.add_buff(c, uri)
   end)
   local bc = c:get_component('stonehearth:buffs')
   local b = bc and bc._sv.buffs[uri]   -- buffs_component.lua:59: the live Buff per uri
   out.has_buff_n = (bc and bc:has_buff(uri)) and 1 or 0
   out.effect_n = (b and b._effect ~= nil) and 1 or 0
   pcall(function() radiant.entities.remove_buff(c, uri) end)
   out.removed_n = (bc and not bc:has_buff(uri)) and 1 or 0
end

function CMD.styles(out)
   local V = _req('patches.v664_styles')
   local c = _citizen('male')
   local cc = c:get_component('stonehearth:customization')
   assert(cc, 'customization component missing')
   out.misspelled_file = tostring(cc:get_style_info('facial_hair', 'chin_beard'))
   out.index_file = tostring(cc:get_style_info('facial_hair', 'beard_chin'))
   _cell(V, function()
      cc:_add_styles_from_package({ aoc = { facial_hair = { weights = { chin_beard = 1 } } } }, 'aoc', nil)
   end)
   local s = cc:get_added_styles('facial_hair')
   out.style = s and tostring(s.style) or 'none'
   out.file = s and tostring(s.file_path) or 'none'
end

function CMD.scenarios(out)
   local V = _req('patches.v582_scenarioshuffle')
   local SI = radiant.mods.require('stonehearth.services.server.world_generation.scenario_index')
   -- staged rows: six random-priority scenarios after two ordered ones, the shape select_scenarios collects
   local function row(name, cat, w) return { name = name, category = cat, weight = w, size = { width = 4, length = 4 } } end
   local orders, distinct = {}, 0
   local input = table.concat({ 'a', 'b', 'c', 'd', 'e', 'f' }, '')
   _cell(V, function()
      for seed = 1, 12 do
         local rng = _radiant.math.RandomNumberGenerator(seed)   -- the world generator's own RNG type
         local idx = setmetatable({ _categories = { rnd = { priority = 'random' }, ord = { priority = 5 } }, _rng = rng }, { __index = SI })
         local list = { row('o1', 'ord', 1), row('a', 'rnd', 1), row('b', 'rnd', 1), row('o2', 'ord', 2), row('c', 'rnd', 1),
                        row('d', 'rnd', 1), row('e', 'rnd', 1), row('f', 'rnd', 1) }
         local r = idx:_sort_scenarios(list)
         local s = {}
         for i = 3, #r do s[#s + 1] = r[i].name end
         local key = table.concat(s, '')
         if not orders[key] then orders[key] = true; distinct = distinct + 1 end
         out['head_' .. seed] = tostring(r[1].name) .. tostring(r[2].name)
      end
   end)
   out.distinct_orders = distinct
   out.input_order_seen_n = orders[input] and 1 or 0
   out.heads_sorted_n = (out.head_1 == 'o1o2' or out.head_1 == 'o2o1') and 1 or 0
end

-- P(item k chosen) for reservoir sampling whose draw range after the first eligible item is count_k (stock: every
-- filter-passing item counts; fix: only eligible ones)
local function _expect(order, fix)
   local counts, count, first = {}, 1, nil
   for i, it in ipairs(order) do
      if it.free then
         counts[i] = count
         if not first then first = i end
         count = count + 1
      elseif not fix then
         count = count + 1
      end
   end
   local p = {}
   for i, it in ipairs(order) do
      if it.free then
         local q = (i == first) and 1 or (1 / counts[i])
         for j = i + 1, #order do
            if order[j].free and j ~= first then q = q * (1 - 1 / counts[j]) end
         end
         p[i] = q
      end
   end
   return p
end

function CMD.steal(out)
   local V = _req('patches.v603_stealpick')
   local C = radiant.mods.require('stonehearth.ai.actions.choose_item_in_stockpile_action')
   local holder = _citizen(nil, _ground(26, -40))
   local thief = _citizen(nil, _ground(28, -40))
   local items = {}
   for i = 1, 8 do
      local l = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' }))
      radiant.terrain.place_entity(l, _ground(24 + i, -44))
      items[l:get_id()] = l
   end
   -- the stockpile view's iteration order, then every second item leased by the holder (interleaved, so the two
   -- draw rules differ)
   local order = {}
   for _, it in pairs(items) do order[#order + 1] = { item = it } end
   for i, o in ipairs(order) do
      o.free = (i % 2 == 1)
      if not o.free then
         stonehearth.ai:acquire_ai_lease(o.item, holder)
         leases[#leases + 1] = { o.item, holder }
      end
   end
   local leased_ok = 0
   for _, o in ipairs(order) do
      if not o.free and not stonehearth.ai:can_acquire_ai_lease(o.item, thief) then leased_ok = leased_ok + 1 end
   end
   out.leased_blocked = leased_ok
   local view = { get_component = function(_, n) if n == 'stonehearth:stockpile' then return { get_items = function() return items end } end end }
   local picks, N = {}, 600
   local action = setmetatable({}, { __index = C })
   _cell(V, function()
      for _ = 1, N do
         local chosen
         local ai = { set_think_output = function(_, o) chosen = o.item end, reject = function() end }
         action:start_thinking(ai, thief, { stockpile = view, retry_delay = '1h' })
         action:stop_thinking(ai, thief, {})
         if chosen then picks[chosen:get_id()] = (picks[chosen:get_id()] or 0) + 1 end
      end
   end)
   local pf, ps = _expect(order, true), _expect(order, false)
   local df, ds, leased_picked = 0, 0, 0
   local shape = {}
   for i, o in ipairs(order) do
      local got = (picks[o.item:get_id()] or 0) / N
      if o.free then
         df = df + math.abs(got - pf[i])
         ds = ds + math.abs(got - ps[i])
         shape[#shape + 1] = string.format('%d:%.2f/%.2f/%.2f', i, got, pf[i], ps[i])
      elseif got > 0 then
         leased_picked = leased_picked + 1
      end
   end
   out.dist_fix = math.floor(df * 1000 + 0.5) / 1000
   out.dist_stock = math.floor(ds * 1000 + 0.5) / 1000
   out.leased_picked = leased_picked
   out.shape = table.concat(shape, ' ')
   local gap = 0
   for i in pairs(pf) do gap = gap + math.abs(pf[i] - ps[i]) end
   out.rule_gap = math.floor(gap * 1000 + 0.5) / 1000
end

function CMD.chunkfilter(out)
   local V = _req('patches.v737_chunkfilter')
   local factory = radiant.mods.require('stonehearth.ai.actions.fabrication.fabricate_chunk_action')
   local Base = type(factory) == 'table' and (factory._base_action or factory) or nil
   assert(type(Base) == 'table' and type(Base.start_thinking) == 'function', 'FabricateChunk class missing')
   -- a fresh work player key, so the service creates this action's filter; the worker is a disposable entity owned by
   -- that player (get_work_player_id falls back to the player id), never a re-owned citizen
   local wp = string.format('aoc_v737_cell_%d', math.floor(stonehearth.calendar:get_elapsed_time()))
   local worker = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = wp }))
   radiant.terrain.place_entity(worker, _ground(-44, -30))
   out.work_player_seen = tostring(radiant.entities.get_work_player_id(worker))
   -- staged input: an item reporting the chunk uri and the work player (a real chunk needs a building plan,
   -- chunk.lua:22); the filter reads only get_uri and get_player_id (entities.lua get_player_id)
   local chunk = { get_uri = function() return 'stonehearth:build2:entities:chunk' end, get_player_id = function() return wp end }
   local action = setmetatable({}, { __index = Base })
   rawset(action, '_start_item_finder', function() end)   -- staged: no world-wide item finder for a disposable action
   _cell(V, function()
      action:start_thinking({ CURRENT = { location = radiant.entities.get_world_grid_location(worker) } }, worker, {})
   end)
   local f = action._filter_fn
   out.filter_n = type(f) == 'function' and 1 or 0
   out.before = f and tostring(f(chunk)) or 'nil'
   action._work_player_id = 'player_2'   -- the same action later works for another player
   out.after_owner_change = f and tostring(f(chunk)) or 'nil'
end

function CMD.altforms(out)
   local V = _req('patches.v498_altforms')
   local efl = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   local inv = stonehearth.inventory:get_inventory('player_1')
   local root = _track(radiant.entities.create_entity('stonehearth:furniture:comfy_bed', { owner = 'player_1' }))
   local r, iconic = efl.get_forms(root)
   assert(r == root and _valid(iconic), 'bed forms missing')
   _cell(V, function()
      inv:add_item(root)
      out.root_listed_before_n = inv:contains_item(root) and 1 or 0
      inv:add_item(iconic)
   end)
   out.root_listed_after_n = inv:contains_item(root) and 1 or 0
   out.iconic_listed_n = inv:contains_item(iconic) and 1 or 0
   pcall(function() if inv:contains_item(iconic) then inv:remove_item(iconic:get_id()) end end)
   pcall(function() if inv:contains_item(root) then inv:remove_item(root:get_id()) end end)
end

-- V-878: a shared nearby-items search with 16+ cached results that is already exhausted, then a GetNearbyItems that
-- registers on it. The keeper (same entity, filter, location and max_distance, so R-130 shares the search) never accepts
-- an item, so the search caches every one; the fixture logs belong to their own player, so the village never takes them.
local NB = nil
local function _nb_search()
   local ifc = NB and NB.c:get_component('stonehearth:item_finder')
   local root = ifc and rawget(ifc, '_sperf_searches')
   local byloc = root and root[NB.filter]
   local byflags = byloc and byloc[tostring(NB.loc)]
   return byflags and byflags['lx16']
end
local function _count(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

function CMD.nearby_setup(out)
   assert(NB == nil, 'nearby fixture armed; nearby_cleanup first')
   local c = _citizen(nil, _ground(-46, 40))
   local loc = radiant.entities.get_world_grid_location(c)
   assert(loc, 'citizen not placed')
   local ids, logs = {}, {}
   for i = 1, 18 do
      local l = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'aoc_v878_cell' }))
      radiant.terrain.place_entity(l, _ground(-46 + (i % 6) - 3, 40 + math.floor((i - 1) / 6) * 2 - 2))
      ids[l:get_id()] = true
      logs[#logs + 1] = l
   end
   local filter = function(item) return ids[item:get_id()] == true end
   NB = { c = c, loc = loc, filter = filter, exhausted = false }
   NB.keeper = c:add_component('stonehearth:item_finder'):find_reachable_entity_type(loc, filter, function() return false end,
      { description = 'aoc v878 keeper', max_distance = 16, exhausted_cb = function() NB.exhausted = true end })
   out.placed = #logs
end

function CMD.nearby_state(out)
   assert(NB, 'nearby_setup first')
   local s = _nb_search()
   out.shared_n = s and 1 or 0
   out.cached = s and _count(s._found_items) or -1
   out.exhausted_n = NB.exhausted and 1 or 0
   out.found_cbs = s and _count(s._found_cbs) or -1
end

function CMD.nearby_run(out)
   assert(NB, 'nearby_setup first')
   local V = _req('patches.v878_nearbyowner')
   local GNI = radiant.mods.require('stonehearth.ai.actions.get_nearby_items_action')
   out.fix_n = rawget(GNI, '_aoc_v878') == true and 1 or 0
   local s = _nb_search()
   out.cached = s and _count(s._found_items) or -1
   out.cbs_before = s and _count(s._found_cbs) or -1
   local action = setmetatable({}, { __index = GNI })
   local got
   local ai = { set_debug_progress = function() end, set_think_output = function(_, o) got = o end }
   local c0 = V and V.counters.cell_released or 0
   if V then V._cell_active = true end
   local ok, err = pcall(GNI.start_thinking, action, ai, NB.c, { location = NB.loc, range = 16, filter_fn = NB.filter })
   if V then V._cell_active = false end
   out.run_ok_n = ok and 1 or 0
   out.run_err = ok and '' or tostring(err)
   out.items = got and got.items and #got.items or -1
   out.cbs_after = s and _count(s._found_cbs) or -1
   out.handle_published_n = action._ground_item_finder ~= nil and 1 or 0
   out.cell_released = V and (V.counters.cell_released - c0) or -1
   NB.action = action
end

function CMD.nearby_cleanup(out)
   if not NB then return end
   pcall(function() if NB.action then NB.action:stop_thinking(nil, NB.c, {}) end end)
   pcall(function() NB.keeper:destroy() end)
   local s = _nb_search()
   out.left_cbs = s and _count(s._found_cbs) or 0
   NB = nil
end

-- V-067: the real _find_best_potential_connectors on real Region3 cubes (native intersects/intersect/area), connectors
-- keyed by the class's own _get_region_keys; in a leg with v067_fix on the replica and the pinned stock body run on the
-- same input. Staged input: the connector records (a service-shaped table over the real class).
function CMD.geom(out)
   local V = _req('patches.v067_connectorgeom')
   local PC = radiant.mods.require('stonehearth_ace.services.server.connection.player_connections')
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local o = _origin()
   local function cube(x0, y0, z0, x1, y1, z1)
      return Region3(Cube3(Point3(o.x + x0, o.y + y0, o.z + z0), Point3(o.x + x1, o.y + y1, o.z + z1)))
   end
   local function connector(id, region, maxc)
      return { id = id, entity_id = 9000 + id, connection = 'aoc_v067_cell', max_connections = maxc or 4,
               region_area = region:get_area(), region_intersection_threshold = 0.1, trans_region = region,
               chunk_region_keys = PC._get_region_keys(nil, region) }
   end
   local conns = { connector(1, cube(0, 0, 0, 20, 10, 20)), connector(2, cube(5, 0, 5, 25, 10, 25)), connector(3, cube(10, 2, 0, 30, 8, 12)),
                   connector(4, cube(0, 0, 0, 20, 10, 20), 0), connector(5, cube(40, 0, 40, 45, 5, 45)), connector(6, cube(1, 1, 1, 19, 9, 19)) }
   local svc_c, locs = {}, {}
   for _, c in ipairs(conns) do
      svc_c[c.id] = c
      for _, k in ipairs(c.chunk_region_keys) do locs[k] = locs[k] or {}; locs[k][c.id] = true end
   end
   local svc = setmetatable({ _connectors = svc_c, get_connections = function() return { connector_locations = locs } end }, { __index = PC })
   local function shape(res)
      local s = {}
      for _, r in ipairs(res) do s[#s + 1] = string.format('%d:%.4f:%.4f', r.target_connector.id, r.this_rank, r.target_rank) end
      return table.concat(s, ','), #res
   end
   out.keys_src = #conns[1].chunk_region_keys
   local live = rawget(PC, '_find_best_potential_connectors')
   out.fix_n = rawget(PC, '_aoc_v067') == true and 1 or 0
   local m0, r0 = V and V.counters.pairs_measured or 0, V and V.counters.reused or 0
   local a, na
   _cell(V, function() a, na = shape(live(svc, conns[1], nil)) end)
   out.records = na
   out.measured = V and (V.counters.pairs_measured - m0) or -1
   out.reused = V and (V.counters.reused - r0) or -1
   if out.fix_n == 1 and V and V.orig then
      local b = shape(V.orig(svc, conns[1], nil))
      out.same_as_stock_n = (a == b) and 1 or 0
   end
   out.shape_head = a:sub(1, 120)
end

-- V-879: a real item search on a disposable citizen over six fixture logs (their own player), a consumer that never
-- accepts (every item is offered), and a forwarding observer that counts can_acquire_ai_lease calls for the fixture
-- items with this citizen as owner
local LS = nil
function CMD.lease_setup(out)
   assert(LS == nil, 'lease fixture armed')
   local c = _citizen(nil, _ground(40, -46))
   local loc = radiant.entities.get_world_grid_location(c)
   local ids = {}
   for i = 1, 6 do
      local l = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'aoc_v879_cell' }))
      radiant.terrain.place_entity(l, _ground(40 + i - 3, -44))
      ids[l:get_id()] = true
   end
   LS = { c = c, q = 0, found = 0, seen = {} }
   local ai = stonehearth.ai
   LS.own = rawget(ai, 'can_acquire_ai_lease')
   local real = ai.can_acquire_ai_lease
   rawset(ai, 'can_acquire_ai_lease', function(self, item, owner, ...)
      if owner == c and item and ids[item:get_id()] then LS.q = LS.q + 1 end
      return real(self, item, owner, ...)
   end)
   LS.real = real
   local filter = function(item) return ids[item:get_id()] == true end
   LS.calls = 0
   LS.handle = c:add_component('stonehearth:item_finder'):find_reachable_entity_type(loc, filter, function(item)
         LS.calls = LS.calls + 1
         if not LS.seen[item:get_id()] then LS.seen[item:get_id()] = true; LS.found = LS.found + 1 end
         return false
      end, { description = 'aoc v879 lease probe', max_distance = 16 })
   out.fix_n = rawget(radiant.mods.require('stonehearth.components.item_finder.item_search'), '_aoc_v879') == true and 1 or 0
   out.placed = 6
end

function CMD.lease_state(out)
   assert(LS, 'lease_setup first')
   out.found = LS.found
   out.calls = LS.calls
   out.queries = LS.q
end

function CMD.lease_cleanup(out)
   if not LS then return end
   pcall(function() LS.handle:destroy() end)
   rawset(stonehearth.ai, 'can_acquire_ai_lease', LS.own)
   out.observer_removed_n = rawget(stonehearth.ai, 'can_acquire_ai_lease') == LS.own and 1 or 0
   LS = nil
end

-- V-883: the two action classes' own stop slots
function CMD.stopcheck(out)
   local E = radiant.mods.require('stonehearth.ai.actions.eat_carrying_action')
   local D = radiant.mods.require('stonehearth_ace.ai.actions.drinking.drink_carrying_action')
   out.eat_stop = type(E and E.stop)
   out.drink_stop = type(D and D.stop)
   out.eat_run = type(E and E.run)
end

-- V-883 natural watch: forwarding observers on the two actions' run (class slots, put back at eatwatch_stop) count the
-- village's own meals and drinks that started and returned (the action then ends through the engine's stop path).
-- eatwatch_close stops admitting new meals; the ones already open are then drained. An open meal whose eater still
-- carries the same food is reported as held. The wrappers keep their own state table, so a meal that returns after
-- eatwatch_stop still finds it.
local EW = nil
local function ew_open(st, out)
   local open, held = 0, 0
   for tok in pairs(st.open) do
      open = open + 1
      if radiant.entities.exists(tok.entity) and tok.food ~= nil and radiant.entities.get_carrying(tok.entity) == tok.food then
         held = held + 1
      end
   end
   out.open, out.held = open, held
end
function CMD.eatwatch_start(out)
   assert(EW == nil, 'eat watch armed')
   local st = { started = 0, finished = 0, drink_started = 0, drink_finished = 0, slots = {}, open = {}, closed = false }
   EW = st
   local function observe(C, key)
      local orig = rawget(C, 'run')
      assert(type(orig) == 'function', 'run missing')
      local wrapper = function(self, ai, entity, ...)
         local tok = nil
         if not st.closed then
            st[key .. 'started'] = st[key .. 'started'] + 1
            tok = { entity = entity, food = radiant.entities.get_carrying(entity) }
            st.open[tok] = true
         end
         local r = orig(self, ai, entity, ...)
         if tok then
            st[key .. 'finished'] = st[key .. 'finished'] + 1
            st.open[tok] = nil
         end
         return r
      end
      rawset(C, 'run', wrapper)
      st.slots[#st.slots + 1] = { C = C, orig = orig, wrapper = wrapper }
   end
   observe(radiant.mods.require('stonehearth.ai.actions.eat_carrying_action'), '')
   observe(radiant.mods.require('stonehearth_ace.ai.actions.drinking.drink_carrying_action'), 'drink_')
   out.armed_n = 1
end

function CMD.eatwatch_state(out)
   assert(EW, 'eatwatch_start first')
   out.started, out.finished = EW.started, EW.finished
   out.drink_started, out.drink_finished = EW.drink_started, EW.drink_finished
   out.closed = EW.closed and 1 or 0
   ew_open(EW, out)
end

function CMD.eatwatch_close(out)
   assert(EW, 'eatwatch_start first')
   EW.closed = true
   CMD.eatwatch_state(out)
end

function CMD.eatwatch_stop(out)
   if not EW then return end
   local restored = 0
   for _, s in ipairs(EW.slots) do
      if rawget(s.C, 'run') == s.wrapper then rawset(s.C, 'run', s.orig); restored = restored + 1 end
   end
   out.restored = restored
   EW = nil
end

-- V-894: the live CraftOrder slot and the original it replaced on the town's real usable-item tracking data, for a set of
-- common recipe materials; then V-098's own consumer check on the live classes
function CMD.qualitycheck(out)
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   local V = _req('patches.v894_qualitycheck')
   local name = '_has_multiple_qualities_material_ingredient'
   local live = rawget(CO, name)
   local reg = rawget(CO, '__v894')
   local orig = (type(reg) == 'table' and type(reg.original) == 'function') and reg.original or live
   out.installed = (V and live == V._replica) and 1 or 0
   local td = stonehearth.inventory:get_inventory('player_1'):get_item_tracker('stonehearth:usable_item_tracker'):get_tracking_data()
   local mats = { 'wood resource', 'stone resource', 'fiber resource', 'clay resource', 'ore resource', 'metal resource',
                  'cloth resource', 'leather resource', 'pelt resource', 'bone resource', 'gold resource', 'fuel' }
   out.mats, out.same, out.yes, out.err = 0, 0, 0, 0
   for _, m in ipairs(mats) do
      if pcall(function() return stonehearth.catalog:get_material_object(m):get_id() end) then
         out.mats = out.mats + 1
         local okA, a = true, nil
         _cell(V, function() okA, a = pcall(live, {}, { material = m }, td) end)
         local okB, b = pcall(orig, {}, { material = m }, td)
         if okA == okB and (not okA or a == b) then out.same = out.same + 1 end
         if not okB then out.err = out.err + 1 elseif b then out.yes = out.yes + 1 end
      end
   end
   local V098 = _req('patches.v098_lazy_matmap')
   if V098 then
      local ok, n = pcall(function() return V098.check_consumers(V098.consumer_owners()) end)
      out.v098_consumers = ok and n or ('refused: ' .. tostring(n))
   else
      out.v098_consumers = 'no module'
   end
end

-- V-773: two real disposable firepits (the V-471 owner) whose real parent traces the cell releases; both fields then
-- hold the same cell-owned handle whose release fails, and both components are removed (the engine's destroy path);
-- then the handle recovers and the module's retry runs
function CMD.tracedebt(out)
   local T = _req('patches.v470_trace_teardown')
   assert(T and T.pending_count, 'v470 module missing')
   local fake = { attempts = 0, fails = 1000 }
   function fake:destroy() self.attempts = self.attempts + 1; if self.fails > 0 then self.fails = self.fails - 1; error('cell release fault') end end
   local comps, ents = {}, {}
   for i = 1, 2 do
      local e = _track(radiant.entities.create_entity('stonehearth:decoration:firepit', { owner = 'player_1' }))
      radiant.terrain.place_entity(e, _ground(-16, 11 + 2 * i))
      local comp = e:get_component('stonehearth:firepit')
      assert(comp, 'no firepit component')
      local real = comp._parent_trace
      if real then pcall(function() real:destroy() end) end
      comp._parent_trace = fake
      comps[i], ents[i] = comp, e
   end
   local p0 = T.pending_count()
   for i = 1, 2 do ents[i]:remove_component('stonehearth:firepit') end
   out.pending_added = T.pending_count() - p0
   out.attempts = fake.attempts
   fake.fails = 0
   T.retry_pending()
   out.cleared = (comps[1]._parent_trace == nil and comps[2]._parent_trace == nil) and 1 or 0
   out.pending_left = T.pending_count() - p0
   out.dedupe = (T.v773_counters and T.v773_counters.deduped or 0)
end

-- V-537: a real placed powered cook mill (consumes 40): the consumption row its component info published, then a
-- restored-shaped old row (the original's keys) and post_activate as a load runs it
function CMD.consumesrow(out)
   local V = _req('patches.v537_consumes')
   local e = _track(radiant.entities.create_entity('stonehearth_ace:cook:mill_powered', { owner = 'player_1' }))
   radiant.terrain.place_entity(e, _ground(-18, 15))
   local mech = e:get_component('stonehearth_ace:mechanical')
   assert(mech, 'no mechanical component')
   _cell(V, function() mech:_update_component_info() end)
   local ci = e:get_component('stonehearth_ace:component_info')
   local function row() local c = ci and ci._sv.components['stonehearth_ace:mechanical']; return c and c.details and c.details.consumes end
   local r = row()
   out.has_row = r and 1 or 0
   out.consumes_key = (r and r.i18n_data and r.i18n_data.consumes ~= nil) and 1 or 0
   out.produces_key = (r and r.i18n_data and r.i18n_data.produces ~= nil) and 1 or 0
   if r then
      r.i18n_data = { def_consumes = 40, produces = 0 }
      mech._is_restore = true
      _cell(V, function() mech:post_activate() end)
      mech._is_restore = nil
      local r2 = row()
      out.repaired = (r2 and r2.i18n_data and r2.i18n_data.consumes ~= nil and r2.i18n_data.produces == nil) and 1 or 0
   end
end

-- V-597: the live (cached) dynasty gong script's transform on a disposable player_1 entity; the 12 h timer it sets is
-- captured (the real timer is destroyed after) and its callback run at once, after a celebration request for player_1;
-- every music request for player_1 is recorded; the player's music request is cleared at the end
function CMD.gong(out)
   local V = _req('patches.v597_gongowner')
   local G = radiant.mods.load_script('stonehearth_ace:scripts:transform:dynasty_gong')
   out.installed = (V and rawget(G, 'transform') == V._transform) and 1 or 0
   local e = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' }))
   radiant.terrain.place_entity(e, _ground(-24, 9))
   local seen = {}
   local l = radiant.events.listen(radiant, 'stonehearth:request_music_track', function(p)
      if type(p) == 'table' and p.player_id == 'player_1' then seen[#seen + 1] = tostring(p.track) end
   end)
   local cal = stonehearth.calendar
   local real_set = cal.set_timer
   local captured, timer
   local ok, err = pcall(function()
      cal.set_timer = function(c, reason, d, fn, ...)
         local t = real_set(c, reason, d, fn, ...)
         if reason == 'Dynasty_gong_stop' then captured, timer = fn, t end
         return t
      end
      G.transform(e)
      cal.set_timer = real_set
      radiant.events.trigger(radiant, 'stonehearth:request_music_track', { player_id = 'player_1', track = 'celebration' })
      local before = #seen
      assert(captured, 'no gong timer captured')
      if V then V._cell_active = true end
      captured()
      if V then V._cell_active = false end
      out.cleared_after = (#seen > before and seen[#seen] == '') and 1 or 0
   end)
   cal.set_timer = real_set
   if V then V._cell_active = false end
   if timer then pcall(function() timer:destroy() end) end
   l:destroy()
   radiant.events.trigger(radiant, 'stonehearth:request_music_track', { player_id = 'player_1', track = '' })
   out.requests = table.concat(seen, ',')
   out.captured = captured and 1 or 0
   if not ok then out.err = tostring(err) end
end

-- V-983 save/load (tools/cells/lib/v983sl_*.ps1): three player_1 cabbagelings (an entity with an item form) placed as
-- themselves 22-28 blocks from the landing location before the save:
--   a  made as ACE's reembark does (create, convert_to_pet, set_owner)
--   b  as a, with its iconic form also put on the terrain (left there by an earlier load)
--   c  created for player_1 and given its owner by ACE's self_tame (the ordinary way); recorded, not required
-- after the load: where each root and iconic form is, and V-983's books
local V983_KEYS = { 'a', 'b', 'c' }
local function _v983_owner()
   for _, c in stonehearth.town:get_town('player_1'):get_citizens():each() do
      if c and c:is_valid() then return c end
   end
end
local function _v983_cabbageling(at, tame)
   local pet = radiant.entities.create_entity('stonehearth_ace:pets:cabbageling', { owner = 'player_1' })
   if tame then
      local pc = pet:add_component('stonehearth:pet')
      pc:convert_to_pet('player_1')
      pc:set_owner(tame)
   end
   radiant.terrain.place_entity_at_exact_location(pet, at, { force_iconic = false })
   return pet
end
local function _v983_facts(out, k, root)
   local lp = stonehearth.town:get_town('player_1'):get_landing_location()
   local function dist(p) return p and math.max(math.abs(p.x - lp.x), math.abs(p.z - lp.z)) or -1 end
   local ok = root and root:is_valid()
   local rp = ok and radiant.entities.get_world_grid_location(root)
   local ef = ok and root:get_component('stonehearth:entity_forms')
   local ic = ef and ef:get_iconic_entity()
   local icp = ic and ic:is_valid() and radiant.entities.get_parent(ic)
   local pc = ok and root:get_component('stonehearth:pet')
   local owner = pc and pc:get_owner()
   out[k .. '_root'] = ok and root:get_id() or 0
   out[k .. '_root_dist'] = dist(rp)
   out[k .. '_iconic'] = (ic and ic:is_valid()) and ic:get_id() or 0
   out[k .. '_iconic_world'] = (icp and icp:get_id() == radiant._root_entity_id) and 1 or 0
   out[k .. '_iconic_dist'] = (icp and icp:get_id() == radiant._root_entity_id) and dist(radiant.entities.get_world_grid_location(ic)) or -1
   out[k .. '_owner'] = (owner and owner:is_valid()) and owner:get_id() or 0
end
function CMD.v983sl_setup(out)
   local owner = _v983_owner()
   assert(owner, 'no player_1 citizen')
   local a = _track(_v983_cabbageling(_ground(-22, 18), owner))
   local b = _track(_v983_cabbageling(_ground(-26, 10), owner))
   local bi = b:get_component('stonehearth:entity_forms'):get_iconic_entity()
   radiant.terrain.place_entity_at_exact_location(bi, _ground(-18, 24), { force_iconic = false })
   local c = _track(_v983_cabbageling(_ground(-22, 26), nil))
   -- ACE's own self-tame (the ordinary owner path), called directly: its one-loop wait did not run in c134 within 4 s
   local okT, tamed = pcall(function() return c:get_component('stonehearth:pet'):self_tame() end)
   out.c_tamed = (okT and tamed) and 1 or 0
   for k, e in pairs({ a = a, b = b, c = c }) do _v983_facts(out, k, e) end
end
function CMD.v983sl_state(out, arg)
   for _, k in ipairs(V983_KEYS) do _v983_facts(out, k, radiant.entities.get_entity(tonumber(arg and arg[k]) or 0)) end
end
function CMD.v983sl_check(out, arg)
   CMD.v983sl_state(out, arg)
   local V = _req('patches.v983_petplace')
   local c = V and V.counters or {}
   out.c_restores, out.c_moved, out.c_moved_with_form = c.restores or 0, c.moved or 0, c.moved_with_form or 0
   out.c_stray_removed, out.c_faults, out.c_delivered = c.stray_removed or 0, c.faults or 0, c.delivered or 0
   for _, k in ipairs(V983_KEYS) do
      local e = radiant.entities.get_entity(tonumber(arg and arg[k]) or 0)
      if e and e:is_valid() then radiant.entities.destroy_entity(e) end
   end
end

-- Build test world (benchmark/buildtest_setup.lua): the stockpiles' state, then one stocked item destroyed, which the
-- setup's next refill tick must replace on the same cell with one of the same uri
function CMD.buildtest_state(out)
   local B = _req('benchmark.buildtest_setup')
   local S = B and B.state or {}
   local on_ground = 0
   for _, cell in ipairs(S.cells or {}) do
      local e = cell.item
      local parent = e and e:is_valid() and radiant.entities.get_parent(e)
      if parent and parent:get_id() == radiant._root_entity_id then on_ground = on_ground + 1 end
   end
   out.piles, out.cells, out.on_ground = #(S.piles or {}), #(S.cells or {}), on_ground
   out.refills, out.faults, out.missing = S.pile_refills or 0, S.faults or 0, #(S.missing or {})
   local res = {}
   for m, uri in pairs(S.resolved or {}) do res[#res + 1] = m .. '=' .. uri end
   table.sort(res)
   out.resolved = table.concat(res, ',')
end
function CMD.buildtest_take(out)
   local B = _req('benchmark.buildtest_setup')
   local S = B and B.state
   local cell = S and S.cells and S.cells[#S.cells]
   assert(cell and cell.item and cell.item:is_valid(), 'no stocked cell')
   out.taken_uri = tostring(cell.uri)
   radiant.entities.destroy_entity(cell.item)
end

-- V-912: one citizen of the build world set on a terrain pillar 4 blocks high with no way down (the tags of stock's
-- water autotests), then its height, its path to the landing point as V-906 checks it, and V-906's books
local V912_H = 4
local function _v912_strand(out, x, z)
   local town = stonehearth.town:get_town('player_1')
   local cit
   for _, c in town:get_citizens():each() do
      if c and c:is_valid() then cit = c break end
   end
   assert(cit, 'no citizen')
   -- the cell drives V-906's real path but must not consume its product receipt
   local V = _req('patches.v906_rescue')
   if V then V._cell_active = true end
   local Cube3 = _radiant.csg.Cube3
   local fy, h = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y, V912_H
   radiant.terrain.add_cube(Cube3(Point3(x, fy, z), Point3(x + 1, fy + h - 1, z + 1), 200))
   radiant.terrain.add_cube(Cube3(Point3(x, fy + h - 1, z), Point3(x + 1, fy + h, z + 1), 301))
   radiant.entities.move_to(cit, Point3(x, fy + h, z))
   out.citizen, out.top_y, out.flat_y = cit:get_id(), fy + h, fy
   return cit
end
function CMD.v912_strand(out)
   _v912_strand(out, 30, 30)
end
-- save half of the V-912 save/load part (v906 on): stranded off the landing point; once the topology has the pillar
-- (a few seconds later) the request is made at once
function CMD.v912sl_setup(out)
   local lp = stonehearth.town:get_town('player_1'):get_landing_location()
   _v912_strand(out, lp.x + 12, lp.z - 12)
end
function CMD.v912sl_request(out, arg)
   local cit = radiant.entities.get_entity(tonumber(arg and arg.citizen) or 0)
   assert(cit and cit:is_valid(), 'citizen gone')
   _req('patches.v906_rescue')._cell_request(cit)
   out.builders = _req('patches.v906_rescue').count_builders()
end
-- load half: the restored citizen's height and path, V-906's books and this category's builders after the load
function CMD.v912sl_check(out, arg)
   local V = _req('patches.v906_rescue')
   if V then V._cell_active = true end
   CMD.v912_state(out, arg)
   out.c_load_released = V and V.counters.load_released or 0
   out.builders_now = V and V.count_builders() or -1
end
function CMD.v912_state(out, arg)
   local e = radiant.entities.get_entity(tonumber(arg and arg.citizen) or 0)
   local p = e and e:is_valid() and radiant.entities.get_world_grid_location(e)
   out.x, out.y, out.z = p and p.x or 0, p and p.y or -1, p and p.z or 0
   local town = stonehearth.town:get_town('player_1')
   local lp = town and town:get_landing_location()
   out.connected = -1
   if p and lp then
      local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
      local anchor = Region3(Cube3(Point3(lp.x - 3, lp.y, lp.z - 3), Point3(lp.x + 4, lp.y + 1, lp.z + 4)))
      out.connected = _radiant.sim.topology.are_connected(p, anchor, 0) and 1 or 0
   end
   local V = _req('patches.v906_rescue')
   local c = V and V.counters or {}
   for _, k in ipairs({ 'ticks', 'stranded', 'requested', 'rescued', 'recovered', 'released', 'builders', 'tasks_started',
                        'tasks_stopped', 'no_spot', 'err', 'delivered' }) do
      out['c_' .. k] = c[k] or 0
   end
end

-- Walled-in citizens (Stonehearth Expanded's report relayed 2026-12-10): four citizens of player_1, each in its own
-- terrain enclosure: A a 1x1 box on the ground, walls 3 high; B a 3x3 room on the ground with no door; C on the sill of
-- a gap between two real windows two blocks up in a 4-high wall; D a 2x1 box on the ground whose south wall is a real
-- window at ground level. V-906 sees them through its own 30-minute checks; walledin_state reads where each stands,
-- whether it has a path to the landing point and V-906's view of it.
local WALLEDIN = { { 'A', 30, 30 }, { 'B', 40, 30 }, { 'C', 52, 30 }, { 'D', 62, 30 } }
local WALLEDIN_WIN = 'stonehearth:construction:blue_latticed_window'
local _walledin = {}
local function _wcube(x0, y0, z0, x1, y1, z1) return _radiant.csg.Cube3(Point3(x0, y0, z0), Point3(x1, y1, z1), 200) end
local function _wwindow(x, y, z)
   local w = radiant.entities.create_entity(WALLEDIN_WIN, { owner = 'player_1' })
   radiant.terrain.place_entity_at_exact_location(w, Point3(x, y, z), { force_iconic = false })
   return w
end
function CMD.walledin_setup(out)
   local V = _req('patches.v906_rescue')
   if V then V._cell_active = true end
   local town = stonehearth.town:get_town('player_1')
   local cits = {}
   for _, c in town:get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   assert(#cits >= 8, 'too few citizens')
   out.arms = {}
   for i, a in ipairs(WALLEDIN) do
      local name, x, z = a[1], a[2], a[3]
      local fy = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y
      local c = cits[i]
      local pos, win = nil, {}
      if name == 'A' then
         radiant.terrain.add_cube(_wcube(x - 1, fy, z - 1, x + 2, fy + 3, z))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z + 1, x + 2, fy + 3, z + 2))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z, x, fy + 3, z + 1))
         radiant.terrain.add_cube(_wcube(x + 1, fy, z, x + 2, fy + 3, z + 1))
         pos = Point3(x, fy, z)
      elseif name == 'B' then
         radiant.terrain.add_cube(_wcube(x - 1, fy, z - 1, x + 4, fy + 3, z))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z + 3, x + 4, fy + 3, z + 4))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z, x, fy + 3, z + 3))
         radiant.terrain.add_cube(_wcube(x + 3, fy, z, x + 4, fy + 3, z + 3))
         pos = Point3(x + 1, fy, z + 1)
      elseif name == 'C' then
         -- a wall along x, 4 high; the gap at x and the window holes x-2..x-1 and x+1..x+2 open at fy+2..fy+3
         radiant.terrain.add_cube(_wcube(x - 4, fy, z, x + 5, fy + 4, z + 1))
         radiant.terrain.subtract_cube(_wcube(x - 2, fy + 2, z, x + 3, fy + 4, z + 1))
         win = { _wwindow(x - 1, fy + 2, z), _wwindow(x + 2, fy + 2, z) }
         pos = Point3(x, fy + 2, z)
      else
         -- D: a 2x1 box whose south wall holds a window at ground level
         radiant.terrain.add_cube(_wcube(x - 1, fy, z - 1, x + 3, fy + 3, z))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z, x, fy + 3, z + 1))
         radiant.terrain.add_cube(_wcube(x + 2, fy, z, x + 3, fy + 3, z + 1))
         radiant.terrain.add_cube(_wcube(x - 1, fy, z + 1, x + 3, fy + 3, z + 2))
         radiant.terrain.subtract_cube(_wcube(x, fy, z + 1, x + 2, fy + 2, z + 2))
         win = { _wwindow(x + 1, fy, z + 1) }
         pos = Point3(x, fy, z)
      end
      radiant.entities.move_to(c, pos)
      _walledin[name] = { c = c, pos = pos, win = win }
      local wl = {}
      for _, w in ipairs(win) do
         local l = w:is_valid() and radiant.entities.get_world_grid_location(w)
         wl[#wl + 1] = l and string.format('%d,%d,%d', l.x, l.y, l.z) or 'none'
      end
      out.arms[name] = { citizen = c:get_id(), x = pos.x, y = pos.y, z = pos.z, ground = fy, windows = table.concat(wl, ';'),
                         n_windows = #win }
   end
end
function CMD.walledin_state(out)
   local V = _req('patches.v906_rescue')
   local lp = stonehearth.town:get_town('player_1'):get_landing_location()
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local anchor = Region3(Cube3(Point3(lp.x - 3, lp.y, lp.z - 3), Point3(lp.x + 4, lp.y + 1, lp.z + 4)))
   out.arms = {}
   for name, a in pairs(_walledin) do
      local p = a.c:is_valid() and radiant.entities.get_world_grid_location(a.c)
      local r = { x = p and p.x or 0, y = p and p.y or -1, z = p and p.z or 0 }
      r.connected = (p and _radiant.sim.topology.are_connected(p, anchor, 0)) and 1 or 0
      r.moved = (p and (p.x ~= a.pos.x or p.y ~= a.pos.y or p.z ~= a.pos.z)) and 1 or 0
      local st = V and V.state_of and V.state_of(a.c:get_id())
      r.off = st and st.off or 0
      r.ladder = (st and st.ladder) and 1 or 0
      r.top = (st and st.top) and string.format('%d,%d,%d', st.top.x, st.top.y, st.top.z) or ''
      r.gave_up = (st and st.gave_up) and 1 or 0
      out.arms[name] = r
   end
   local c = V and V.counters or {}
   for _, k in ipairs({ 'ticks', 'stranded', 'requested', 'no_spot', 'rescued', 'recovered', 'expired', 'far', 'glitch_ticks', 'err', 'moved', 'no_way_out' }) do
      out['c_' .. k] = c[k] or 0
   end
end

-- V-902: the restore census of this load (both legs) and the fix's books
function CMD.v902_state(out)
   local V = _req('patches.v902_restoreorder')
   local cen = V and V.census or {}
   local C = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   out.installed = (C and rawget(C, '_aoc_v902') ~= nil) and 1 or 0
   out.census = cen.on and 1 or 0
   out.done = cen.done and 1 or 0
   out.entities, out.attrs, out.recalcs, out.restores, out.digest = cen.entities or 0, cen.attrs or 0, cen.recalcs or 0, cen.restores or 0, tostring(cen.digest or '')
   local c = V and V.counters or {}
   out.c_restores, out.c_evaluated, out.c_deferred, out.c_cycles, out.c_faults = c.restores or 0, c.evaluated or 0, c.deferred or 0, c.cycles or 0, c.faults or 0
end

-- V-954: stage 'a' picks a player_1 citizen's buff that has a duration_statistics_key and runs its
-- _update_duration_stat once; stage 'b' (seconds later) runs it again. Every call adds now - prev and stores now, so
-- whatever ran in between (the buff's own timer included) the statistic grows by exactly prev_b - prev_a in both legs.
local S954 = nil
function CMD.v954_stat(out, arg)
   local V = _req('patches.v954_markskip')
   local B = radiant.mods.require('stonehearth.components.buffs.buff')
   out.installed = (B and rawget(B, '_aoc_v954') ~= nil) and 1 or 0
   local c = V and V.counters or {}
   if tostring(arg) == 'a' then
      S954 = nil
      local pop = stonehearth.population:get_population('player_1')
      for _, e in pop:get_citizens():each() do
         local bc = e:is_valid() and e:get_component('stonehearth:buffs')
         local sc = e:is_valid() and e:get_component('stonehearth_ace:statistics')
         if bc and sc then
            for uri, buff in pairs(bc._sv.buffs or {}) do
               local key = buff._json and buff._json.duration_statistics_key
               if key then S954 = { e = e, bc = bc, uri = uri, buff = buff, key = key, sc = sc }; break end
            end
         end
         if S954 then break end
      end
      assert(S954, 'no player_1 citizen with a duration-statistic buff')
      S954.calls0 = c.calls or 0
      S954.buff:_update_duration_stat()
      S954.prev_a = S954.buff._sv.prev_duration_time
      S954.stat_a = S954.sc:get_stat('buffs_duration', S954.key, 0)
      out.uri, out.key, out.prev_a, out.stat_a = S954.uri, S954.key, S954.prev_a or -1, S954.stat_a
   else
      assert(S954 and S954.e:is_valid() and S954.bc._sv.buffs[S954.uri] == S954.buff, 'stage a missing or the buff ended')
      S954.buff:_update_duration_stat()
      local prev_b = S954.buff._sv.prev_duration_time
      local stat_b = S954.sc:get_stat('buffs_duration', S954.key, 0)
      out.uri, out.key = S954.uri, S954.key
      out.elapsed = (prev_b or 0) - (S954.prev_a or 0)
      out.delta = stat_b - S954.stat_a
      out.calls = (c.calls or 0) - S954.calls0
      out.skipped = c.skipped_marks or 0
      S954 = nil
   end
end

-- V-970: 'setup' records the inventory capacity, lists player_1's herbalists (job level) and planters (tendable at the
-- best level), listens for their tend events (tend_herbalist_planter_adjacent.lua:32-37) and sets the capacity to half
-- the item count so Inventory:is_full holds; 'check' reports the tends since setup; 'uncap' puts the capacity back and keeps
-- counting (the control leg's positive control); 'restore' puts it back and stops listening. Every stage reports.
local S970 = nil
local function _v970_report(out)
   local V = _req('patches.v970_tendcap')
   local c = V and V.counters or {}
   out.full = S970.inv:is_full() and 1 or 0
   out.items, out.capacity, out.capacity0 = S970.inv._item_count or -1, S970.inv:get_capacity(), S970.cap0
   out.tends, out.tends_full, out.tends_open = S970.tends, S970.tends_full, S970.tends - S970.tends_full
   out.c_nodes, out.c_ready, out.c_at_cap = c.nodes or 0, c.ready or 0, c.at_cap or 0
   out.herbalists, out.max_level, out.planters, out.tendable = S970.herbalists, S970.max_level, S970.planters, S970.tendable
   out.made_tendable, out.tend_enabled_by_cell = S970.made_tendable, S970.tend_enabled_by_cell
   out.no_crop, out.tend_off, out.level_high = S970.no_crop, S970.tend_off, S970.level_high
   out.planted_by_cell, out.crop_chosen_by_cell = S970.planted_by_cell, S970.crop_chosen_by_cell
   out.has_tend_action = S970.has_tend_action or -1
   out.paused_lists = #(S970.paused_lists or {})
   local h = S970.herbalist
   local aic = h and h:is_valid() and h:get_component('stonehearth:ai')
   out.herbalist_status = tostring(aic and aic._sv and aic._sv.status_text_key or '-'):gsub('^.*%.', '')
end

function CMD.v970_cap(out, arg)
   arg = tostring(arg)
   if arg == 'setup' then
      assert(S970 == nil, 'v970 cell already set up')
      local inv = stonehearth.inventory:get_inventory('player_1')
      assert(inv, 'no player_1 inventory')
      local s = { inv = inv, cap0 = inv:get_capacity(), tends = 0, tends_full = 0, listeners = {}, herbalists = 0,
                  max_level = 0, planters = 0, tendable = 0 }
      local pop = stonehearth.population:get_population('player_1')
      for _, e in pop:get_citizens():each() do
         local jc = e:is_valid() and e:get_component('stonehearth:job')
         local uri = jc and jc:get_job_uri() or ''
         if uri:find('herbalist', 1, true) then
            s.herbalists = s.herbalists + 1
            s.max_level = math.max(s.max_level, jc:get_current_job_level() or 0)
            s.herbalist = e
            local aic = e:get_component('stonehearth:ai')
            local rc = aic and rawget(aic, '_ref_counts')
            s.has_tend_action = rc and rc:get_ref_count('stonehearth_ace:actions:herbalist:tend_herbalist_planter') or -1
            -- fixture (both legs): c121's herbalist crafted the whole window, so its order list is paused until restore
            local info = stonehearth.job:get_job_info('player_1', uri)
            local list = info and info:get_order_list()
            if list and not list:is_paused() then
               list:toggle_pause()
               s.paused_lists = s.paused_lists or {}
               s.paused_lists[#s.paused_lists + 1] = list
            end
            s.listeners[#s.listeners + 1] = radiant.events.listen(e, 'stonehearth_ace:interact_herbalist_planter', function(a)
               if a and a.type == 'tend_planter' then
                  s.tends = s.tends + 1
                  if inv:is_full() then s.tends_full = s.tends_full + 1 end
               end
            end)
         end
      end
      -- fixture (both legs): the 24 h hard tend cooldown (herbalist_planter_component.lua:639-650) is ended on every
      -- planter so a tend can happen inside the window; only that timer goes, then the AI reconsiders the planter
      -- and tending is switched on where a crop grows with it off; the reasons a planter is not tendable are counted
      -- An empty planter (c119: all 12 on the stress test save) is planted through the component's own plant_crop with the
      -- player's chosen crop, else the lowest-level allowed crop the herbalist can tend (sorted by level and name).
      s.made_tendable, s.tend_enabled_by_cell, s.no_crop, s.tend_off, s.level_high = 0, 0, 0, 0, 0
      s.planted_by_cell, s.crop_chosen_by_cell = 0, 0
      local crops = radiant.resources.load_json('stonehearth_ace:data:herbalist_planter:crops')
      for _, item in pairs(inv:get_all_items() or {}) do
         local pc = item and item:is_valid() and item:get_component('stonehearth_ace:herbalist_planter')
         if pc then
            s.planters = s.planters + 1
            if not (pc._sv.planted_crop and pc._planted_crop_stats) then
               s.no_crop = s.no_crop + 1
               if not pc._sv.current_crop then
                  local pick = {}
                  for key, on in pairs(pc._sv.allowed_crops or {}) do
                     local c = on and crops and crops.crops and crops.crops[key]
                     if c and (c.level or 1) <= s.max_level then pick[#pick + 1] = { key = key, level = c.level or 1 } end
                  end
                  table.sort(pick, function(a, b) if a.level ~= b.level then return a.level < b.level end return a.key < b.key end)
                  if pick[1] then
                     pc:set_current_crop(pick[1].key)
                     s.crop_chosen_by_cell = s.crop_chosen_by_cell + 1
                  end
               end
               if pc._sv.current_crop then
                  pc:plant_crop(nil, nil)
                  s.planted_by_cell = s.planted_by_cell + 1
               end
            end
            local crop = pc._sv.planted_crop and pc._planted_crop_stats
            if crop then
               if not pc:is_tend_enabled() then
                  s.tend_off = s.tend_off + 1
                  pc:set_tend_enabled(true)
                  s.tend_enabled_by_cell = s.tend_enabled_by_cell + 1
               end
               if s.max_level < pc:get_planted_crop_level() then s.level_high = s.level_high + 1 end
               if pc._recently_tended_timer then
                  pc._recently_tended_timer:destroy()
                  pc._recently_tended_timer = nil
                  s.made_tendable = s.made_tendable + 1
               end
               pc:_reconsider()
            end
            if pc:is_tendable(s.max_level) then s.tendable = s.tendable + 1 end
         end
      end
      S970 = s
      -- half the item count: the town stays at the cap while crafting consumes items during the window
      inv:set_capacity(math.max(1, math.floor((inv._item_count or 0) / 2)))
   elseif arg == 'uncap' or arg == 'restore' then
      assert(S970, 'v970 cell not set up')
      S970.inv:set_capacity(S970.cap0)
      if arg == 'restore' then
         _v970_report(out)
         out.unpaused = 0
         for _, list in ipairs(S970.paused_lists or {}) do
            pcall(function() if list:is_paused() then list:toggle_pause(); out.unpaused = out.unpaused + 1 end end)
         end
         for _, l in ipairs(S970.listeners) do pcall(function() l:destroy() end) end
         S970 = nil
         out.restored = 1
         return
      end
   else
      assert(S970, 'v970 cell not set up')
   end
   _v970_report(out)
end

local function _well_citizen()
   local healing_lib = require 'stonehearth_ace.ai.lib.healing_lib'
   local pop = stonehearth.population:get_population('player_1')
   for _, e in pop:get_citizens():each() do
      if e:is_valid() and radiant.entities.get_world_location(e)
            and radiant.entities.get_health_percentage(e) >= stonehearth.constants.health.STOP_RESTING_PERCENTAGE
            and not next(healing_lib.get_conditions_needing_cure(e)) then
         return e
      end
   end
end

-- V-973: A stops at 0 (deadline g), B at g/2 (deadline 1.5g). Probe 1 at 1.2g records the permits still held (the
-- fix frees A's at g: 3; stock holds all four until 1.5g). Probe 2 at 1.7g records them before and after an
-- outsider's is_work_available: once the project is no longer full neither stock nor the fix arms a timer, and an
-- expired permit is swept at the next question (worker_permit_manager.lua:69), so the count after the question is 2
-- in both legs (CR-288: the first oracle expected a timer there). wake is when the project was reconsidered as
-- "work is now available" (:49-51), in graces after A stopped: about 1.0 with the fix, 1.5 in stock.
-- The whole window is cell-active so the timer-driven receipt stays unspent.
local S973 = nil
function CMD.v973_permits(out, arg)
   local V = _req('patches.v973_permitearly')
   local C = radiant.mods.require('stonehearth.lib.worker.worker_permit_manager')
   out.installed = (C and rawget(C, '_aoc_v973') ~= nil) and 1 or 0
   local function held(m) local n = 0; for _ in pairs(m._work_permits) do n = n + 1 end; return n end
   if tostring(arg) == 'a' then
      assert(S973 == nil, 'v973 cell already running')
      if V then V._cell_active = true end
      local project = _track(radiant.entities.create_entity('stonehearth:object:transient'))
      local m = C(project, 4)
      local W = {}
      for i = 1, 5 do W[i] = _track(radiant.entities.create_entity('stonehearth:object:transient')) end
      for i = 1, 4 do assert(m:begin_working(W[i]), 'permit ' .. i .. ' refused') end
      local g = stonehearth.calendar:realtime_to_game_seconds(4)
      local s = { m = m, W = W, g = g, timers = {}, wakes = 0 }
      -- the manager's own wake, recorded on the service instance for this window (pass-through)
      local ai_svc = stonehearth.ai
      local class_reconsider = ai_svc.reconsider_entity
      local prior = rawget(ai_svc, 'reconsider_entity')
      s.unhook = function() rawset(ai_svc, 'reconsider_entity', prior) end
      ai_svc.reconsider_entity = function(svc, entity, reason, ...)
         if entity == project and reason == 'work is now available' then
            s.wakes = s.wakes + 1
            if not s.wake_t then s.wake_t = stonehearth.calendar:get_elapsed_time() end
         end
         return class_reconsider(svc, entity, reason, ...)
      end
      s.t0 = stonehearth.calendar:get_elapsed_time()
      m:end_working(W[1])
      s.timers[1] = stonehearth.calendar:set_timer('aoc v973 cell B', g / 2, function() m:end_working(W[2]) end)
      s.timers[2] = stonehearth.calendar:set_timer('aoc v973 cell probe 1', g * 1.2, function() s.held1 = held(m) end)
      s.timers[3] = stonehearth.calendar:set_timer('aoc v973 cell probe 2', g * 1.7, function()
         s.held2 = held(m)
         s.avail = m:is_work_available(W[5]) and 1 or 0
         s.held2q = held(m)
      end)
      S973 = s
      out.grace, out.held0 = g, held(m)
   else
      assert(S973, 'v973 cell not started')
      local s = S973
      out.held1, out.held2, out.held2q, out.avail = s.held1 or -1, s.held2 or -1, s.held2q or -1, s.avail or -1
      out.wakes = s.wakes
      out.wake_graces = s.wake_t and (math.floor((s.wake_t - s.t0) / s.g * 100 + 0.5) / 100) or -1
      pcall(s.unhook)
      for _, t in ipairs(s.timers) do pcall(function() t:destroy() end) end
      pcall(function() s.m:destroy() end)
      S973 = nil
      if V then V._cell_active = false end
      local c = V and V.counters or {}
      out.c_armed, out.c_fired, out.c_freed, out.c_rearmed = c.armed or 0, c.fired or 0, c.freed or 0, c.rearmed or 0
   end
end

-- V-1050: the live FindBest class (ACE's mixin under V-599's wrapper) thinks once for a disposable citizen whose item
-- finder is a recorder (the STAGED INPUT: it hands the action's own consider/exhausted callbacks to the cell, bound
-- through the unowned-return path exactly as the shipped assignment). Three real entities are then offered in the
-- order of the defect: A (0.4), exhaustion, B (0.7), and weak candidates past the examine cap. What the action
-- published last is the result: B with the fix, A with B's rating in the control leg.
function CMD.v1050_pair(out)
   local V = _req('patches.v599_handoff')
   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   out.installed = (V and V._v1050 == true) and 1 or 0
   out.v599 = (FB and rawget(FB, '_aoc_v599') ~= nil) and 1 or 0
   local A = _track(radiant.entities.create_entity('stonehearth:object:transient'))
   local B = _track(radiant.entities.create_entity('stonehearth:object:transient'))
   local rating = { [A:get_id()] = 0.4, [B:get_id()] = 0.7 }
   local got, timers, outs = {}, {}, {}
   local ifc = { find_reachable_entity_type = function(_, _, _, consider, opts)
      got.consider, got.exhausted = consider, opts.exhausted_cb
      return { destroy = function() end }
   end }
   local worker = { add_component = function() return ifc end, get_id = function() return 0 end, is_valid = function() return true end }
   local ai = { CURRENT = { location = _ground(30, -44), self_reserved = {} }, set_debug_progress = function() end,
      clear_think_output = function() end, set_utility = function() end,
      set_think_output = function(_, o) outs[#outs + 1] = { item = o.item, rating = o.rating } end }
   local CAP = 6
   local args = { filter_fn = function() return true end, rating_fn = function(i) return rating[i:get_id()] or 0.1 end,
      description = 'aoc v1050 cell', ignore_leases = false, max_items_to_examine = CAP, owner_player_id = 'player_1' }
   local action = setmetatable({}, { __index = FB })
   -- the action defers its registration by one game loop; the cell runs that callback itself
   local real_once = radiant.on_game_loop_once
   radiant.on_game_loop_once = function(name, cb)
      local h = { destroy = function() end }
      timers[#timers + 1] = cb
      return h
   end
   local ok, err = pcall(function()
      _cell(V, function()
         if V then V._cell_actions[action] = true end
         action:start_thinking(ai, worker, args)
      end)
   end)
   radiant.on_game_loop_once = real_once
   assert(ok, err)
   assert(#timers == 1, 'the action did not defer its start')
   _cell(V, function()
      timers[1]()
      assert(got.consider and got.exhausted, 'the action did not register')
      got.consider(A)
      got.exhausted()
      got.consider(B)
      for _ = 2, CAP do got.consider(_track(radiant.entities.create_entity('stonehearth:object:transient'))) end
      action:stop_thinking(ai, worker, args)
   end)
   local last = outs[#outs]
   out.outputs = #outs
   out.last_is_b = (last and last.item == B) and 1 or 0
   out.last_is_a = (last and last.item == A) and 1 or 0
   out.last_rating = last and last.rating or -1
   out.second_is_b = (outs[2] and outs[2].item == B) and 1 or 0
end

-- V-1049: the live FindPathToReachableEntity (V-784's replica) thinks for a disposable citizen toward a disposable
-- entity, with the count of exhausted searches toward it set to 60 (a wait of 3 to 6 real seconds). Stage a starts the
-- first offer; a server-side interval then stops the action and offers again every 1.5 s, as a parent's failsafe
-- would (eight times, 12 s). Stage b reports whether a search ever started (the action's pathfinder slot): with the
-- fix after about the wait's own length; in the control leg never, each offer arms the whole wait again.
local S1049 = nil
function CMD.v1049_wait(out, arg)
   local V = _req('patches.v784_reachbackoff')
   local FPRE = radiant.mods.require('stonehearth.ai.actions.find_path_to_reachable_entity')
   out.v784 = (FPRE and rawget(FPRE, '_aoc_v784') ~= nil) and 1 or 0
   if tostring(arg) == 'a' then
      assert(S1049 == nil, 'v1049 cell already running')
      assert(V, 'v784 module missing')
      local c = _citizen(nil, _ground(40, -40))
      local dst = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' }))
      radiant.terrain.place_entity(dst, _ground(44, -40))
      local loc = radiant.entities.get_world_grid_location(c)
      local ai = { CURRENT = { location = loc }, rejects = 0, outputs = 0 }
      function ai:unprotect_argument() end
      function ai:protect_argument() end
      function ai:reject() self.rejects = self.rejects + 1 end
      function ai:set_think_output() self.outputs = self.outputs + 1 end
      local inst = setmetatable({}, { __index = FPRE })
      local s = { c = c, dst = dst, ai = ai, inst = inst, offers = 0, started_at_offer = 0, t0 = radiant.get_realtime() }
      local c0 = V.counters
      s.resumed0, s.served0, s.fired0 = c0.due_resumed or 0, c0.due_served or 0, c0.wait_fired or 0
      local N = 60
      s.wait_ms = V.wait_ms(N, c:get_id())
      local function offer()
         inst._aoc_v784_exhausted = N
         -- V-821 keeps the count per destination: bank it there too, so the swap at the think loads it
         local bank = rawget(inst, '_aoc_v821_bank')
         if not bank then
            bank = {}
            rawset(inst, '_aoc_v821_bank', bank)
            rawset(inst, '_aoc_v821_n', 0)
         end
         if bank[dst:get_id()] == nil then rawset(inst, '_aoc_v821_n', rawget(inst, '_aoc_v821_n') + 1) end
         bank[dst:get_id()] = N
         inst:start_thinking(ai, c, { destination = dst })
         s.offers = s.offers + 1
      end
      V._cell_active = true
      offer()
      s.first_timer = (rawget(inst, '_wait_timer') ~= nil) and 1 or 0
      s.interval = radiant.set_realtime_interval('aoc v1049 cell offers', 1500, function()
         local ok = pcall(function()
            if rawget(inst, '_pathfinder') ~= nil or ai.outputs > 0 or ai.rejects > 0 then
               if s.started_at_offer == 0 then
                  s.started_at_offer = s.offers
                  s.started_s = radiant.get_realtime() - s.t0
               end
            end
            if s.started_at_offer ~= 0 or s.offers >= 9 then
               s.interval:destroy(); s.interval = nil
               return
            end
            inst:stop_thinking(ai, c, {})
            offer()
         end)
         if not ok and s.interval then s.interval:destroy(); s.interval = nil end
      end)
      S1049 = s
      out.wait_ms, out.first_timer = s.wait_ms, s.first_timer
   else
      assert(S1049, 'v1049 cell not started')
      local s = S1049
      S1049 = nil
      if s.interval then s.interval:destroy() end
      out.offers, out.started_at_offer = s.offers, s.started_at_offer
      out.started_s = s.started_s and (math.floor(s.started_s * 10 + 0.5) / 10) or -1
      out.wait_ms = s.wait_ms
      pcall(function() s.inst:stop_thinking(s.ai, s.c, {}) end)
      local c1 = V.counters
      out.d_resumed, out.d_served, out.d_fired = (c1.due_resumed or 0) - s.resumed0, (c1.due_served or 0) - s.served0, (c1.wait_fired or 0) - s.fired0
      V._cell_active = false
   end
end

-- V-958: a real citizen's sleepiness observer, in one synchronous call (the citizen's own AI gets no turn between
-- the steps). The citizen starts sleeping on the ground and the sleep is finished at once (the fix clears the start
-- time there, stock leaves it). Then, with the sleepiness set to 20 each time, the live bed action's stop runs on a
-- real bed, which is what happens when the action stops before the citizen fell asleep: once as it is, and once with
-- the STAGED INPUT of a start time a game day old (what the observer of a save made without the fix holds; stock
-- never clears it). Stock rests the citizen fully at the second stop; the fix leaves it at 20 both times.
function CMD.v958_stop(out)
   local V = _req('patches.v958_sleepreset')
   local SO = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   out.installed = (SO and rawget(SO, '_aoc_v958') ~= nil) and 1 or 0
   local c = _citizen(nil, _ground(34, -40))
   local o = radiant.entities.get_observer(c, 'stonehearth:observers:sleepiness')
   assert(o, 'no sleepiness observer')
   local er = c:get_component('stonehearth:expendable_resources')
   local bed = _track(radiant.entities.create_entity('stonehearth:furniture:comfy_bed', { owner = 'player_1' }))
   radiant.terrain.place_entity(bed, _ground(36, -40))
   local Adj = radiant.mods.require('stonehearth.ai.actions.sleeping.sleep_in_bed_adjacent_action')
   local c0 = V and V.counters or {}
   local cleared0, unslept0, stale0 = c0.cleared or 0, c0.unslept or 0, c0.stale or 0
   _cell(V, function()
      er:set_value('sleepiness', 20)
      o:start_sleeping()
      out.asleep_flag = (o._sv.asleep == true) and 1 or 0
      o:finish_sleeping()
      out.start_cleared = (o._sv.started_sleeping_time == nil) and 1 or 0
      er:set_value('sleepiness', 20)
      Adj.stop(setmetatable({}, { __index = Adj }), {}, c, { bed = bed })
      out.after_stop = er:get_value('sleepiness')
      o._sv.started_sleeping_time = stonehearth.calendar:get_elapsed_time() - 86400
      o._sv.sleep_duration = o._sv.sleep_duration or 3600
      er:set_value('sleepiness', 20)
      Adj.stop(setmetatable({}, { __index = Adj }), {}, c, { bed = bed })
      out.after_stale_stop = er:get_value('sleepiness')
      out.stale_start_left = (o._sv.started_sleeping_time ~= nil) and 1 or 0
   end)
   local c1 = V and V.counters or {}
   out.d_cleared, out.d_unslept, out.d_stale = (c1.cleared or 0) - cleared0, (c1.unslept or 0) - unslept0, (c1.stale or 0) - stale0
end

-- V-958 across a save. Setup: citizen a is left with a sleep in progress (start time and ACE's flag set), citizen b
-- with a finished sleep (the fix cleared its start time; stock leaves it). Both get sleepiness 0, so their own AI
-- does not go to bed before the save or after the load, and they stay in the world for the save (not tracked).
-- Check, after the load: what the two observers kept; a's sleep is resumed and finished as the bed action would; b
-- gets a stop without a sleep at sleepiness 20. The check destroys both citizens.
function CMD.v958sl_setup(out)
   local V = _req('patches.v958_sleepreset')
   local pop = stonehearth.population:get_population('player_1')
   local function mk(dx)
      local c = pop:create_new_citizen()
      assert(_valid(c), 'no citizen created')
      radiant.terrain.place_entity(c, _ground(dx, -46))
      local o = radiant.entities.get_observer(c, 'stonehearth:observers:sleepiness')
      assert(o, 'no sleepiness observer')
      return c, o, c:get_component('stonehearth:expendable_resources')
   end
   local a, oa, ra = mk(30)
   local b, ob, rb = mk(33)
   _cell(V, function()
      oa:start_sleeping()
      ob:start_sleeping()
      ob:finish_sleeping()
   end)
   ra:set_value('sleepiness', 0)
   rb:set_value('sleepiness', 0)
   out.a, out.b = a:get_id(), b:get_id()
   out.a_started = (oa._sv.started_sleeping_time ~= nil) and 1 or 0
   out.a_asleep = (oa._sv.asleep == true) and 1 or 0
   out.b_started = (ob._sv.started_sleeping_time ~= nil) and 1 or 0
end

function CMD.v958sl_check(out, arg)
   local V = _req('patches.v958_sleepreset')
   local SO = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   out.installed = (SO and rawget(SO, '_aoc_v958') ~= nil) and 1 or 0
   local a = radiant.entities.get_entity(tonumber(arg and arg.a))
   local b = radiant.entities.get_entity(tonumber(arg and arg.b))
   assert(_valid(a) and _valid(b), 'the saved citizens did not load')
   local oa = radiant.entities.get_observer(a, 'stonehearth:observers:sleepiness')
   local ob = radiant.entities.get_observer(b, 'stonehearth:observers:sleepiness')
   out.a_started = (oa._sv.started_sleeping_time ~= nil) and 1 or 0
   out.a_asleep = (oa._sv.asleep == true) and 1 or 0
   out.b_started = (ob._sv.started_sleeping_time ~= nil) and 1 or 0
   local ok, err = pcall(function()
      _cell(V, function()
         out.a_duration = oa._sv.sleep_duration or -1
         out.a_left = oa:resume_sleeping(oa._sv.bed)
         local ra = a:get_component('stonehearth:expendable_resources')
         ra:set_value('sleepiness', 20)
         oa:finish_sleeping()
         out.a_after = ra:get_value('sleepiness')
         out.a_started_after = (oa._sv.started_sleeping_time ~= nil) and 1 or 0
         local rb = b:get_component('stonehearth:expendable_resources')
         rb:set_value('sleepiness', 20)
         ob:finish_sleeping()
         out.b_after = rb:get_value('sleepiness')
      end)
   end)
   for _, e in ipairs({ a, b }) do pcall(function() radiant.entities.destroy_entity(e) end) end
   assert(ok, err)
end

-- V-976 is retired with ACE 0.9.6.22: ACE's own run in an own coroutine whose ai:execute yields one rest effect; a well
-- citizen with no conditions ends the rest at once on both legs, with nothing of AOC's on run
function CMD.v976_rest(out)
   local V = _req('patches.v976_restentry')
   local C = radiant.mods.require('stonehearth.ai.actions.health.run_rest_effect_action')
   out.installed = (C and rawget(C, '_aoc_v976') ~= nil) and 1 or 0
   local e = _well_citizen()
   assert(e, 'no well player_1 citizen')
   local inst = setmetatable({}, { __index = C })
   local effects = 0
   local ai = { execute = function() effects = effects + 1; coroutine.yield() end }
   local co = coroutine.create(function() C.run(inst, ai, e, { bed = e }) end)
   local ok, err = _cell(V, function() return coroutine.resume(co) end)
   out.effects = effects
   out.ended = coroutine.status(co) == 'dead' and 1 or 0
   out.signaled = inst._signaled and 1 or 0
   out.timer = inst._status_unchanged_timer and 1 or 0
   out.run_err = ok and '' or tostring(err)
   pcall(function() inst:destroy() end)
end

-- V-975: the live heal_entity patient rating of player_1 hearthlings with full guts
function CMD.v975_rate(out)
   local V = _req('patches.v975_revivepref')
   local f = radiant.mods.load_script('stonehearth:actions:health:heal_entity')
   out.installed = (f and rawget(f, '_aoc_v975') ~= nil) and 1 or 0
   local rate = f._activity_sequence[1].args.rating_fn
   out.rated, out.as_preferred, out.as_stock, out.other = 0, 0, 0, 0
   local pop = stonehearth.population:get_population('player_1')
   _cell(V, function()
      for _, e in pop:get_citizens():each() do
         local r = e:is_valid() and e:get_component('stonehearth:expendable_resources')
         if r and r:get_max_value('guts') and r:get_value('guts') >= r:get_max_value('guts') and out.rated < 8 then
            local jc = e:get_component('stonehearth:job')
            local lvl = jc and jc:get_normalized_level_score() or 0
            local s = rate(e)
            out.rated = out.rated + 1
            if math.abs(s - (0.7 + lvl * 0.3)) < 1e-9 then out.as_preferred = out.as_preferred + 1
            elseif math.abs(s - (0.2 + lvl * 0.55)) < 1e-9 then out.as_stock = out.as_stock + 1
            else out.other = out.other + 1 end
         end
      end
   end)
end

-- V-971: a disposable citizen far from the town (no partner in range) at zero social satisfaction; the live
-- InitiateConversation thinks with a recorder ai; the zero-satisfaction retry is armed or not
function CMD.v971_lonely(out)
   local V = _req('patches.v971_lonelyretry')
   local C = radiant.mods.load_script('stonehearth:actions:conversation:initiate')
   out.installed = (C and rawget(C, '_aoc_v971') ~= nil) and 1 or 0
   local c = _citizen(nil, _ground(160, 160))
   c:get_component('stonehearth:expendable_resources'):set_value('social_satisfaction', 0)
   local social = c:get_component('stonehearth:social')
   out.partner = social and social:get_citizen_to_talk_to() and 1 or 0
   local ai = { outs = 0 }
   function ai:set_think_output() self.outs = self.outs + 1 end
   function ai:clear_think_output() end
   function ai:set_debug_progress() end
   function ai:set_utility() end
   local inst = setmetatable({}, { __index = C })
   _cell(V, function() C.start_thinking(inst, ai, c, {}) end)
   out.ready, out.outs = inst._ready and 1 or 0, ai.outs
   out.retry = inst._zero_satisfaction_timer and 1 or 0
   C.stop_thinking(inst, ai, c, {})
   out.retry_after_stop = inst._zero_satisfaction_timer and 1 or 0
end

-- V-969: a player_1 footman's live DefendMelee thinks with a recorder ai; a melee assault 1 s out is offered as its
-- listener would, then cancelled before the delayed-defense timer; 'b' reads whether the listener came back
local S969 = nil
function CMD.v969_defend(out, arg)
   local V = _req('patches.v969_defendrearm')
   local C = radiant.mods.require('stonehearth.ai.actions.combat.defend_melee_action')
   out.installed = (C and rawget(C, '_aoc_v969') ~= nil) and 1 or 0
   if tostring(arg) == 'a' then
      assert(S969 == nil, 'v969 cell already running')
      local pop = stonehearth.population:get_population('player_1')
      local f
      for _, e in pop:get_citizens():each() do
         local jc = e:is_valid() and e:get_component('stonehearth:job')
         if jc and tostring(jc:get_job_uri()):find('footman', 1, true) and radiant.entities.get_world_location(e)
               and #(stonehearth.combat:get_combat_actions(e, 'stonehearth:combat:melee_defenses') or {}) > 0 then
            f = e
            break
         end
      end
      assert(f, 'no player_1 footman with a melee defense')
      local ai = { outs = 0 }
      function ai:set_think_output() self.outs = self.outs + 1 end
      local inst = setmetatable({}, { __index = C })
      if V then V._cell_active = true end
      C.start_thinking(inst, ai, f, {})
      local ctx = { attack_method = 'melee', impact_time = radiant.gamestate.now() + 1000, assault_active = true,
                    attacker = f, target = f }
      inst:_on_assault(ctx)
      out.scheduled, out.timer, out.listener_a = inst._defense_scheduled and 1 or 0, inst._defense_timer and 1 or 0,
         inst._assault_listener and 1 or 0
      ctx.assault_active = false
      S969 = { inst = inst, ai = ai, f = f }
   else
      assert(S969, 'v969 cell not started')
      local s = S969
      out.listener_b, out.scheduled_b, out.outs = s.inst._assault_listener and 1 or 0, s.inst._defense_scheduled and 1 or 0, s.ai.outs
      C.stop_thinking(s.inst, s.ai, s.f, {})
      S969 = nil
      if V then V._cell_active = false end
   end
end

-- V-968: a disposable crate, its whole capacity reserved, released; the next game loop decides
local S968 = nil
function CMD.v968_lease(out, arg)
   local V = _req('patches.v968_leasefree')
   local V848 = _req('patches.v848_requeueback')
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   out.installed = (SC and rawget(SC, '_aoc_v968') ~= nil) and 1 or 0
   if tostring(arg) == 'a' then
      local crate = _track(radiant.entities.create_entity('stonehearth:containers:small_crate', { owner = 'player_1' }))
      radiant.terrain.place_entity(crate, _ground(3, 3))
      local sc = crate:get_component('stonehearth:storage')
      local c0 = V and V.counters or {}
      S968 = { kicks0 = c0.kicks or 0, made0 = c0.made_room or 0, freed0 = V848 and V848.counters.space_freed or 0 }
      if V then V._cell_active = true end
      local lease = sc:reserve_space(nil, 'aoc v968 cell', sc:get_capacity())
      out.reserved, out.blocked = lease and lease.quantity or 0, sc:can_reserve_space() and 0 or 1
      if lease then lease.destroy() end
      out.room_after = sc:can_reserve_space() and 1 or 0
   else
      assert(S968, 'v968 cell not started')
      local c = V and V.counters or {}
      out.d_made_room, out.d_kicks = (c.made_room or 0) - S968.made0, (c.kicks or 0) - S968.kicks0
      out.d_space_freed = (V848 and V848.counters.space_freed or 0) - S968.freed0
      if V then V._cell_active = false end
      S968 = nil
   end
end

-- V-978 (tools/cells/v978dig.ps1): the live Build2 NewMiningNode on real terrain near the landing location with the real
-- mining service. 'a': node 1's dig is covered by a paused regular designation; node 2's region lies in the air (no
-- terrain). 'b': the designation is cancelled; node 1's own zone (if any) is then removed as a finished dig would be.
-- 'c': completions per node, then cleanup. A disposable player_1 entity stands in for the building (the node reads only
-- its player id and, for the pause rule, its building component, which it does not have).
local S978 = nil
function CMD.v978_dig(out, arg)
   local V = _req('patches.v978_digcovered')
   local N = radiant.mods.require('stonehearth.components.building2.plan.nodes.new_mining_node')
   local Region3, Cube3 = _radiant.csg.Region3, _radiant.csg.Cube3
   out.installed = (N and rawget(N, '_aoc_v978') == true) and 1 or 0
   local function own(node) local n = 0; for _ in pairs(node._mining_zones) do n = n + 1 end; return n end
   if tostring(arg) == 'a' then
      if V then V._cell_active = true end
      local g = _ground(-30, -26)
      local box = Region3(Cube3(Point3(g.x, g.y - 3, g.z), Point3(g.x + 3, g.y - 1, g.z + 3)))
      local cover = stonehearth.mining:dig_region('player_1', box)
      assert(cover, 'no covering designation')
      cover:add_component('stonehearth:mining_zone'):set_enabled(false)
      local bld = _track(radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' }))
      local n1, n2 = N(bld), N(bld)
      n1:add_terrain_region(box)
      local air = _ground(-36, -26)
      n2:add_terrain_region(Region3(Cube3(Point3(air.x, air.y + 20, air.z), Point3(air.x + 2, air.y + 22, air.z + 2))))
      S978 = { n1 = n1, n2 = n2, cover = cover, done1 = 0, done2 = 0, own_zones = {} }
      S978.l1 = radiant.events.listen(n1, 'stonehearth:build2:plan:node_complete', function() S978.done1 = S978.done1 + 1 end)
      S978.l2 = radiant.events.listen(n2, 'stonehearth:build2:plan:node_complete', function() S978.done2 = S978.done2 + 1 end)
      n1:start()
      n2:start()
      out.own1, out.watch1 = own(n1), (V and V._watch[n1]) and 1 or 0
      out.cover_paused = cover:get_component('stonehearth:mining_zone'):get_enabled() and 0 or 1
   elseif tostring(arg) == 'b' then
      assert(S978, 'v978 cell not started')
      local n1 = S978.n1
      out.done1_before = S978.done1
      radiant.entities.destroy_entity(S978.cover)
      out.own1_after_cancel = own(n1)
      for id, z in pairs(n1._mining_zones) do S978.own_zones[id] = z end
      for _, z in pairs(S978.own_zones) do if z:is_valid() then radiant.entities.destroy_entity(z) end end
   else
      assert(S978, 'v978 cell not started')
      out.done1, out.done2 = S978.done1, S978.done2
      out.watch1_left = (V and V._watch[S978.n1]) and 1 or 0
      local c = V and V.counters or {}
      out.c_watched, out.c_restarts, out.c_empty_done, out.c_faults = c.watched or 0, c.restarts or 0, c.empty_done or 0, c.faults or 0
      pcall(function() S978.l1:destroy(); S978.l2:destroy() end)
      pcall(function() S978.n1:destroy() end)
      pcall(function() S978.n2:destroy() end)
      for _, z in pairs(S978.own_zones) do if z:is_valid() then radiant.entities.destroy_entity(z) end end
      if V then V._cell_active = false end
      S978 = nil
   end
end

-- V-968 bound / V-972 marks (tools/cells/v968v972.ps1): one snapshot of the counters both read over a window
function CMD.b8_snap(out)
   local V = _req('patches.v968_leasefree')
   local c = V and V.counters or {}
   out.made_room, out.kicks, out.unwanted, out.retaken, out.gone, out.checks, out.faults68 =
      c.made_room or 0, c.kicks or 0, c.unwanted or 0, c.retaken or 0, c.gone or 0, c.checks or 0, c.faults or 0
   local V848 = _req('patches.v848_requeueback')
   out.space_freed = V848 and V848.counters.space_freed or 0
   local V972 = _req('patches.v972_attrmark')
   local A = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   out.v972_installed = (A and rawget(A, '_aoc_v972') == true) and 1 or 0
   out.set_calls, out.set_unchanged = V972 and V972.counters.sets or 0, V972 and V972.counters.set_unchanged or 0
   local V565 = _req('patches.v565_visibleclamp')
   out.recalc_skipped = V565 and (V565.unchanged_marks_skipped or 0) or 0
   out.v565_calls = V565 and V565.counters.calls or 0
   local C954 = _req('patches.v954_census')
   local k = C954 and C954.counters or {}
   out.attr_set, out.attr_set_same, out.attr_recalc, out.attr_recalc_same = k.attr_set or 0, k.attr_set_same or 0, k.attr_recalc or 0, k.attr_recalc_same or 0
   out.now = stonehearth.calendar:get_elapsed_time()
end

-- V-387 on the live MicroMapGenerator after every mod's radiant:required_loaded handler: who owns the plains step,
-- what the fix takes it for ('stock', 'emo' = Extra Map Options' listed copy, 'nil' = unknown), then pairs of the
-- original path and the live generate_micro_map on identical synthetic maps, one pair per mode of the mod (one pair
-- when the plains step is the game's). The original path's percentile calls go through the generator and are counted.
function CMD.v387_late(out)
   local V = require 'patches.v387_micromap'
   local MMG = radiant.mods.require('stonehearth.services.server.world_generation.micro_map_generator')
   out.installed = (MMG.generate_micro_map == V._generate) and 1 or 0
   local d = debug.getinfo(MMG._match_plains_percentile, 'S')
   out.match_src = tostring(d.source) .. ':' .. tostring(d.linedefined)   -- full chunk name; short_src drops the mod prefix
   out.kind = tostring(V._plains_kind(MMG._match_plains_percentile) or 'nil')
   out.drifted = (out.installed == 1 and V._drifted()) and 1 or 0
   local original = rawget(MMG, '_sperf_v387_old') or MMG.generate_micro_map
   local pct_calls = 0
   local function mk()
      local vals = {}
      for i = 1, 400 do vals[i] = ((i * 7919) % 173) + 0.25 * ((i * 104729) % 7) end
      local map = { width = 20, height = 20, _v = vals }
      function map:copy_to_1D_array() local o = {}; for i, v in ipairs(self._v) do o[i] = v end; return o end
      function map:process(fn) for i, v in ipairs(self._v) do self._v[i] = fn(v) end end
      local gen = setmetatable({
         _terrain_info = { plains_percentage = 30, foothills = { height_max = 57 },
            mountains = { height_base = 87, height_max = 197, step_size = 10 } },
         generate_noise_map = function() return map end,
         get_percentile_altitude = function(self, p, m) pct_calls = pct_calls + 1; return MMG.get_percentile_altitude(self, p, m) end,
         _quantize = function() end,
         _postprocess = function() end,
         _convert_to_elevation_map = function() return 'elev' end,
      }, { __index = MMG })
      return gen, map
   end
   -- the mod's plains step reads the options of the new game being made; a loaded world has none, so each pair gets
   -- a table for its duration and the service's own value is put back
   local from_mod = out.match_src:find('extra_map_options', 1, true) ~= nil
   local modes = from_mod and { {}, { canyons = true }, { superflat = true } } or { false }
   local GCS = stonehearth.game_creation
   local kept = rawget(GCS, '_extra_map_options')
   local d0, g0, l0 = V.counters.delegated, V.counters.generates, V.counters.listed
   local same, old_pct, new_pct = 0, 0, 0
   local ok, err = pcall(function()
      for _, mode in ipairs(modes) do
         if mode then GCS._extra_map_options = { modes = mode } end
         local ga, ma = mk()
         local n = pct_calls
         original(ga, 4, 4)
         old_pct = old_pct + (pct_calls - n)
         local gb, mb = mk()
         n = pct_calls
         MMG.generate_micro_map(gb, 4, 4)
         new_pct = new_pct + (pct_calls - n)
         local eq = true
         for i = 1, 400 do
            if ma._v[i] ~= mb._v[i] then eq = false; break end
         end
         if eq then same = same + 1 end
      end
   end)
   GCS._extra_map_options = kept
   assert(ok, err)
   out.pairs, out.same, out.old_pct, out.new_pct = #modes, same, old_pct, new_pct
   out.d_delegated, out.d_generates, out.d_listed = V.counters.delegated - d0, V.counters.generates - g0, V.counters.listed - l0
end

-- V-1048: the fix's counters (the town's own storage searches are the carrier; the census rows carry the waits)
function CMD.v1048_state(out)
   local V = _req('patches.v1048_leasewake')
   local C = radiant.mods.require('stonehearth.ai.actions.find_entity_type_in_storage_action')
   out.installed = (C and rawget(C, '_aoc_v1048') ~= nil) and 1 or 0
   local c = V and V.counters or {}
   for _, k in ipairs({ 'thinks', 'armed', 'watched', 'capped', 'releases', 'retries', 'picked', 'dropped', 'faults', 'mp', 'delivered' }) do
      out[k] = c[k] or 0
   end
end

-- V-1048 on real bodies: a disposable crate holds one log; a disposable citizen takes the standard one-second AI lease
-- on it (what ReserveEntity takes while its owner plans, reserve_entity.lua:33); a second citizen's live
-- FindEntityTypeInStorage thinks with a recorder ai. Stage a: the think finds only the leased item. Stage b, three
-- seconds later (the lease's own timer has released it): what the search published since. With the fix it looked
-- again on the release and published the log; without, it is still silent.
local S1048 = nil
function CMD.v1048_retry(out, arg)
   local V = _req('patches.v1048_leasewake')
   local C = radiant.mods.require('stonehearth.ai.actions.find_entity_type_in_storage_action')
   out.installed = (C and rawget(C, '_aoc_v1048') ~= nil) and 1 or 0
   if tostring(arg) == 'a' then
      assert(S1048 == nil, 'v1048 cell already running')
      local crate = _track(radiant.entities.create_entity('stonehearth:containers:small_crate', { owner = 'player_1' }))
      radiant.terrain.place_entity(crate, _ground(46, -40))
      local sc = crate:get_component('stonehearth:storage')
      local item = _track(radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' }))
      assert(sc:add_item(item, true), 'the crate refused the item')
      local holder = _citizen(nil, _ground(48, -40))
      local seeker = _citizen(nil, _ground(50, -40))
      local s = { item = item, seeker = seeker, outs = 0, item_ok = 0 }
      local ai = { CURRENT = { self_reserved = {} }, set_debug_progress = function() end, set_utility = function() end,
         set_think_output = function(_, o) s.outs = s.outs + 1; if o and o.item == item then s.item_ok = 1 end end }
      s.ai = ai
      s.args = { storage = crate, filter_fn = function(e) return e == item end, ignore_reserved_from_self = true, owner_player_id = 'player_1' }
      s.inst = setmetatable({}, { __index = C })
      local c0 = V and V.counters or {}
      s.rel0, s.ret0, s.pick0 = c0.releases or 0, c0.retries or 0, c0.picked or 0
      if V then V._cell_active = true end
      s.lease = stonehearth.ai:acquire_ai_lease(item, holder, 1000, 'player_1')
      assert(s.lease, 'the holder got no lease')
      out.blocked = stonehearth.ai:can_acquire_ai_lease(item, seeker, 'player_1') and 0 or 1
      s.inst:start_thinking(ai, seeker, s.args)
      out.outputs_at_think = s.outs
      out.watch = rawget(s.inst, '_aoc_v1048') ~= nil and 1 or 0
      S1048 = s
   else
      assert(S1048, 'v1048 cell not started')
      local s = S1048
      S1048 = nil
      out.outputs, out.item_ok = s.outs, s.item_ok
      out.free_now = stonehearth.ai:can_acquire_ai_lease(s.item, s.seeker, 'player_1') and 1 or 0
      if s.inst.stop_thinking then pcall(function() s.inst:stop_thinking(s.ai, s.seeker, s.args) end) end
      out.watch_after_stop = rawget(s.inst, '_aoc_v1048') ~= nil and 1 or 0
      local c = V and V.counters or {}
      out.d_releases, out.d_retries, out.d_picked = (c.releases or 0) - s.rel0, (c.retries or 0) - s.ret0, (c.picked or 0) - s.pick0
      if V then V._cell_active = false end
   end
end

-- V-1110 / V-1109: the modules' counters (the carrier is the town's own tasks and animals, or V-533's staged firepit)
function CMD.v1110_state(out)
   local V = _req('patches.v1110_readywithdraw')
   local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   out.installed = (TA and rawget(TA, '_aoc_v1110') ~= nil) and 1 or 0
   local c = V and V.counters or {}
   for _, k in ipairs({ 'stale', 'withdrawn', 'refused_starts', 'mp', 'faults', 'delivered' }) do out[k] = c[k] or 0 end
   local V9 = _req('patches.v1109_troughfirst')
   local c9 = V9 and V9.counters or {}
   for _, k in ipairs({ 'rethinks', 'payload', 'scans', 'skipped', 'faults' }) do out['t_' .. k] = c9[k] or 0 end
end

-- the server half of Advanced Settings' fix status
function CMD.fix_status(out)
   local FS = require 'lib.fix_status'
   local snap = FS.snapshot('server')
   local n, skipped = 0, 0
   for _, row in pairs(snap.rows) do
      n = n + 1
      if row.s == 'S' then skipped = skipped + 1 end
   end
   out.on, out.rows, out.skipped = snap.on, n, skipped
   for _, k in ipairs({ 'fix_status', 'v1012_fix', 'v387_fix', 'v386_fix', 'v120_fix' }) do
      local row = snap.rows[k]
      out['k_' .. k] = row and (row.s .. ' ' .. string.sub(row.r, 1, 80)) or '-'
   end
   out.faults, out.dropped = FS.counters.faults, FS.counters.dropped
end

function CMD.cleanup(out)
   out.released = 0
   for _, l in ipairs(leases) do
      pcall(function() stonehearth.ai:release_ai_lease(l[1], l[2]); out.released = out.released + 1 end)
   end
   leases = {}
   out.destroyed = 0
   for i = #made, 1, -1 do
      local e = made[i]
      pcall(function()
         if _valid(e) then
            radiant.entities.destroy_entity(e)
            out.destroyed = out.destroyed + 1
         end
      end)
   end
   made = {}
end

function CELL.drive(cmd, arg)
   local fn = CMD[tostring(cmd)]
   assert(type(fn) == 'function', 'v1095_cell: unknown command ' .. tostring(cmd))
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(fn, out, arg)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V1095CELL %s ok=%d err=%s', tostring(cmd), out.ok_n, out.err)
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9a5be781
