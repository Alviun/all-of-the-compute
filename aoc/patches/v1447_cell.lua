--[[
   In-game carriers for the server fixes built offline on 2026-11-28 (route aoc:drive_v1447 via
   call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness only; tools/cells/b1447.ps1). Every
   command builds its carrier from real entities and calls the game's own (live, possibly wrapped) method; where a count
   is needed a recorder sits beside the path for the length of the call.

     aggro_spawn / aggro_read   V-1447: a real rabbit placed beside a real citizen and later moved away, so the
                                citizens' and the rabbit's sight sensors see it come and go; V-1447's counters over
                                that span and since the start
     restock_setup / restock_read / restock_cleanup   V-1448: two real crates three tiles apart, the source with four
                                real logs, the other with one; a real NearbyItemSearch from the source with a quota of
                                two, the game's own ground and storage stages. Read later: the list the done callback
                                received (the restock director keeps it as the errand's extra items), its size now,
                                and whether a storage finder was started after the quota was full
     taskmsg                    V-1438: the live TaskGroup._create_task of a real town task group without args: the
                                error text
     diagworld                  V-1439: the live aoc:diag_world handler; the roster reads counted beside the call
     census_start / census_read  a real town running (tools/cells/census1128.ps1): recorders beside the live paths for
                                the window, removed at the read. V-1444 the physics service's dirty-tile passes (tiles,
                                the two queries per tile and how many of them are distinct), V-1443 ACE's recursive
                                craft request (candidate recipes and linked orders per call), V-1451 item_io_lib
                                try_output calls with no direct input, V-1447 and V-1448 their own counters
     turkey                     V-1417 (tools/cells/evid1128.ps1): a real ACE wild turkey young and a real wild moomoo young
                                created as the game creates them: which of them has stonehearth:evolve
     levels {n}                 V-1375: a real citizen's live job level_up called n times (no visual effects); the
                                stonehearth_ace:stat_changed events it sent, its totals/levels statistic and its titles
     ds_setup / ds_push {n} / ds_cleanup   V-1460 (tools/cells/v1460.ps1): a server datastore whose `items` array holds
                                a real citizen (as an order's curr_crafters holds its crafter); ds_push writes the
                                citizen's debug text to another text and straight back, V-1214's own write, so the
                                citizen's record is sent again unchanged, n times. (2026-11-28: a datastore held in
                                another's array instead crashed the game, cells_fix_20261128_184541.)
     craftchain / trader_offers / pasture_any / citizens_n   the 2026-11-29 batch (tools/cells/b1129.ps1): V-1443 a real
                                order with an ingredient chain, removed again in the same call; V-1457 the game's own
                                returning trader encounters on bare instances of the real class; V-1459 every pasture's
                                one-trough check and the live _rethink on a stand-in animal; citizens to select
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local CRATE_URI = 'stonehearth:containers:small_crate'
local RABBIT_URI = 'stonehearth:rabbit'
local fx = { ids = {} }

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(p, dx, dz)
   local q = Point3(p.x + dx, p.y, p.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(q) end)
   return on or q
end

local function _destroy(list)
   local n = 0
   for i = #list, 1, -1 do
      local e = list[i]
      if pcall(function() if e and e:is_valid() then radiant.entities.destroy_entity(e) end end) then n = n + 1 end
   end
   return n
end

local function _mod(name)
   local m = require(name)   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

-- ---- V-1447
local function aggro_spawn()
   local V = _mod('patches.v1447_empty_aggro')
   local r = { installed = rawget(_mod('stonehearth.ai.observers.find_target_observer'), '_aoc_v1447_installed') == true }
   local citizen
   local pop = stonehearth.population:get_population('player_1')
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() and radiant.entities.get_world_grid_location(c) then citizen = c; break end
   end
   assert(citizen, 'no placed citizen')
   local at = radiant.entities.get_world_grid_location(citizen)
   local rabbit = radiant.entities.create_entity(RABBIT_URI, { owner = 'animals' })
   radiant.terrain.place_entity(rabbit, _ground(at, 2, 0))
   fx.rabbit, fx.citizen = rabbit, citizen
   local c = V.counters
   fx.c0 = { calls = c.calls, skipped = c.skipped, passed = c.passed }
   r.calls_before, r.skipped_before, r.passed_before = c.calls, c.skipped, c.passed
   r.rabbit_placed = radiant.entities.get_world_grid_location(rabbit) ~= nil
   return r
end

local function aggro_read(arg)
   local V = _mod('patches.v1447_empty_aggro')
   local r = {}
   if arg and arg.move and fx.rabbit and fx.rabbit:is_valid() then
      -- out of every nearby sensor's range
      radiant.terrain.place_entity(fx.rabbit, _ground(radiant.entities.get_world_grid_location(fx.citizen) or _origin(), 60, 60))
      r.moved = true
      return r
   end
   local c, c0 = V.counters, fx.c0 or { calls = 0, skipped = 0, passed = 0 }
   r.calls, r.skipped, r.passed, r.mp = c.calls - c0.calls, c.skipped - c0.skipped, c.passed - c0.passed, c.mp
   r.calls_total, r.skipped_total, r.passed_total, r.delivered = c.calls, c.skipped, c.passed, c.delivered
   r.destroyed = _destroy({ fx.rabbit })
   fx.rabbit, fx.citizen = nil, nil
   return r
end

-- ---- V-1448
local function restock_setup()
   local NIS = _mod('stonehearth.services.server.inventory.nearby_item_search')
   local V = _mod('patches.v1448_restock_done')
   local r = { installed = rawget(NIS, '_aoc_v1448_installed') == true }
   fx.made, fx.ids = {}, {}
   local function entity(uri)
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      fx.made[#fx.made + 1] = e
      return e
   end
   local o = _origin()
   local crates = {}
   for k = 1, 2 do
      local c = entity(CRATE_URI)
      radiant.terrain.place_entity(c, _ground(o, 30 + 3 * k, 30), { force_iconic = false })
      crates[k] = c
   end
   for k, n in ipairs({ 4, 1 }) do
      local sc = crates[k]:get_component('stonehearth:storage')
      for _ = 1, n do
         local l = entity(LOG_URI)
         fx.ids[l:get_id()] = true
         sc:add_item(l, true)
      end
      r['crate' .. k .. '_items'] = sc:num_items()
      r['crate' .. k .. '_public'] = sc:is_public() == true
   end
   -- only this cell's logs pass, so the village's own items and storages change nothing
   local filter = stonehearth.ai:filter_from_key('aoc_v1448_cell', 'cell_logs', function(item)
      return fx.ids[item:get_id()] == true
   end)
   fx.done_n, fx.delivered, fx.done_list = 0, nil, nil
   local s0 = V.counters.skipped + V.counters.cell_skipped
   fx.skip0 = s0
   V._cell_active = true
   fx.search = NIS('player_1', crates[1], filter, filter, {}, 2, function(results)
      fx.done_n = fx.done_n + 1
      fx.delivered = #results
      fx.done_list = results   -- the restock director keeps this very table as the errand's extra items
   end)
   fx.crates = crates
   r.started = fx.search ~= nil
   return r
end

local function restock_read()
   local V = _mod('patches.v1448_restock_done')
   local r = { done_n = fx.done_n or 0, delivered = fx.delivered or -1, now = fx.done_list and #fx.done_list or -1 }
   r.storage_finder = fx.search and rawget(fx.search, '_storage_item_finder') ~= nil or false
   r.ground_finder = fx.search and rawget(fx.search, '_ground_item_finder') ~= nil or false
   r.skipped = (V.counters.skipped + V.counters.cell_skipped) - (fx.skip0 or 0)
   return r
end

local function restock_cleanup()
   local r = {}
   pcall(function() if fx.search then fx.search:destroy() end end)
   fx.search = nil
   _mod('patches.v1448_restock_done')._cell_active = false
   r.destroyed = _destroy(fx.made or {})
   fx.made, fx.done_list, fx.crates = {}, nil, nil
   return r
end

-- ---- V-1438
local function taskmsg()
   local town = stonehearth.town:get_town('player_1')
   assert(town, 'no town')
   local name, tg
   for k, g in pairs(town._task_groups or {}) do name, tg = k, g; break end
   assert(tg, 'no task group')
   local TG = _mod('stonehearth.services.server.tasks.task_group')
   local d = debug.getinfo(TG._create_task, 'S')
   local r = { group = tostring(name), lazy = tostring(d.source):find('v160_lazy', 1, true) ~= nil }
   local ok, err = pcall(TG._create_task, tg, 'aoc:v1438_probe', nil)
   r.threw = not ok
   r.err = tostring(err)
   r.want = 'missing args for task aoc:v1438_probe in group ' .. tostring(tg:get_name())
   r.same = r.err == r.want
   return r
end

-- ---- V-1439
local function diagworld()
   local H = _mod('call_handlers.diag_names_call_handler')
   local P = stonehearth.player
   local own = rawget(P, 'get_non_npc_players')
   local orig = P.get_non_npc_players
   local n = 0
   P.get_non_npc_players = function(self, ...)
      n = n + 1
      return orig(self, ...)
   end
   local out
   local ok, err = pcall(H.diag_world, H, { player_id = 'player_1' }, { resolve = function(_, o) out = o end, reject = function(_, o) out = { rejected = o } end })
   rawset(P, 'get_non_npc_players', own)
   local r = { ran = ok, err = ok and '' or tostring(err), roster_reads = n, answered = out ~= nil }
   if out then r.players, r.citizens, r.citizens_all, r.towns = out.players, out.citizens, out.citizens_all, out.towns end
   return r
end

-- ---- the town census
local function census_start()
   local r = {}
   fx.census = { t0 = stonehearth.calendar:get_elapsed_time(), phys = { passes = 0, tiles = 0, distinct = 0, max_tiles = 0, overlap_passes = 0 },
                 craft = { calls = 0, candidates = 0, linked = 0, reads = 0, max_candidates = 0, max_linked = 0 },
                 io = { calls = 0, empty = 0, empty_items = 0, items = 0 } }
   local cs = fx.census
   -- V-1444
   local P = stonehearth.physics
   local own = rawget(P, '_update_dirty_tiles')
   local orig = P._update_dirty_tiles
   cs.phys_restore = function() rawset(P, '_update_dirty_tiles', own) end
   P._update_dirty_tiles = function(self, ...)
      local ok = pcall(function()
         local n, seen, d = 0, {}, 0
         for _, pt in pairs(self._dirty_tiles or {}) do
            n = n + 1
            for dy = 0, 1 do
               local k = string.format('%d,%d,%d', pt.x, pt.y + dy, pt.z)
               if not seen[k] then seen[k] = true; d = d + 1 end
            end
         end
         local c = cs.phys
         c.passes = c.passes + 1
         c.tiles = c.tiles + n
         c.distinct = c.distinct + d
         if n > c.max_tiles then c.max_tiles = n end
         if d < 2 * n then c.overlap_passes = c.overlap_passes + 1 end
      end)
      return orig(self, ...)
   end
   r.phys = true
   -- V-1443
   local PJC = _mod('stonehearth.services.server.job.player_jobs_controller')
   local gr = PJC and PJC._get_recipe_info_from_products
   if type(gr) == 'function' then
      cs.craft_restore = function() PJC._get_recipe_info_from_products = gr end
      PJC._get_recipe_info_from_products = function(self, products, amount, associated_orders, current_recipe)
         pcall(function()
            local ci = stonehearth_ace.crafter_info:get_crafter_info(self._sv.player_id)
            local cand = 0
            for product, consider in pairs(products or {}) do
               if consider then for _ in pairs(ci:get_possible_recipes(product) or {}) do cand = cand + 1 end end
            end
            local linked = associated_orders and #associated_orders or 0
            local c = cs.craft
            c.calls = c.calls + 1
            c.candidates = c.candidates + cand
            c.linked = c.linked + linked
            c.reads = c.reads + cand * linked
            if cand > c.max_candidates then c.max_candidates = cand end
            if linked > c.max_linked then c.max_linked = linked end
         end)
         return gr(self, products, amount, associated_orders, current_recipe)
      end
      r.craft = true
   end
   -- V-1451
   local io_lib = _mod('stonehearth_ace.lib.item_io.item_io_lib')
   local to = io_lib.try_output
   cs.io_restore = function() io_lib.try_output = to end
   io_lib.try_output = function(items, inputs, options)
      pcall(function()
         local n = 0
         for _ in pairs(items or {}) do n = n + 1 end
         local c = cs.io
         c.calls = c.calls + 1
         c.items = c.items + n
         if not inputs or next(inputs) == nil then c.empty = c.empty + 1; c.empty_items = c.empty_items + n end
      end)
      return to(items, inputs, options)
   end
   r.io = true
   local a, b = _mod('patches.v1447_empty_aggro').counters, _mod('patches.v1448_restock_done').counters
   cs.a0 = { calls = a.calls, skipped = a.skipped, passed = a.passed }
   cs.b0 = { calls = b.calls, skipped = b.skipped, passed = b.passed }
   return r
end

local function census_read()
   local cs = fx.census
   assert(cs, 'census not started')
   for _, k in ipairs({ 'phys_restore', 'craft_restore', 'io_restore' }) do if cs[k] then pcall(cs[k]) end end
   local r = { game_s = stonehearth.calendar:get_elapsed_time() - cs.t0 }
   for k, v in pairs(cs.phys) do r['phys_' .. k] = v end
   for k, v in pairs(cs.craft) do r['craft_' .. k] = v end
   for k, v in pairs(cs.io) do r['io_' .. k] = v end
   local a, b = _mod('patches.v1447_empty_aggro').counters, _mod('patches.v1448_restock_done').counters
   r.aggro_calls, r.aggro_skipped, r.aggro_passed = a.calls - cs.a0.calls, a.skipped - cs.a0.skipped, a.passed - cs.a0.passed
   r.restock_calls, r.restock_skipped, r.restock_passed = b.calls - cs.b0.calls, b.skipped - cs.b0.skipped, b.passed - cs.b0.passed
   fx.census = nil
   return r
end

-- ---- V-1417
local function turkey()
   local r = {}
   local made = {}
   local ok, err = pcall(function()
      local o = _origin()
      for _, k in ipairs({ { 'turkey', 'stonehearth_ace:turkey:wild:young' }, { 'moomoo', 'stonehearth_ace:moomoo:wild:young' } }) do
         local e = radiant.entities.create_entity(k[2], { owner = 'animals' })
         made[#made + 1] = e
         radiant.terrain.place_entity(e, _ground(o, 36 + #made * 3, 36))
         local ev = e:get_component('stonehearth:evolve')
         r[k[1] .. '_evolve'] = ev ~= nil
         local d = radiant.entities.get_entity_data(e, 'stonehearth:evolve_data')
         r[k[1] .. '_evolve_data'] = d ~= nil
         r[k[1] .. '_next'] = d and tostring(d.next_stage) or ''
      end
   end)
   r.ran, r.err = ok, ok and '' or tostring(err)
   r.destroyed = _destroy(made)
   return r
end

-- ---- V-1375
local function levels(arg)
   local n = math.max(1, math.min(10, tonumber(type(arg) == 'table' and arg.n or nil) or 6))
   local citizen
   local pop = stonehearth.population:get_population('player_1')
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() and c:get_component('stonehearth_ace:titles') and c:get_component('stonehearth:job') then citizen = c; break end
   end
   assert(citizen, 'no citizen with titles and a job')
   local job = citizen:get_component('stonehearth:job')
   local titles = citizen:get_component('stonehearth_ace:titles')
   local stats = citizen:get_component('stonehearth_ace:statistics')
   local function count(t) local k = 0; for _ in pairs(t or {}) do k = k + 1 end; return k end
   local r = { level_before = citizen:get_component('stonehearth:attributes'):get_attribute('total_level'), titles_before = count(titles._sv.titles) }
   local events = 0
   local l = radiant.events.listen(citizen, 'stonehearth_ace:stat_changed', function(e)
      if e and e.category == 'totals' and e.name == 'levels' then events = events + 1 end
   end)
   local ok, err = pcall(function() for _ = 1, n do job:level_up(true) end end)
   l:destroy()
   r.ran, r.err = ok, ok and '' or tostring(err)
   r.levels_up = n
   r.level_after = citizen:get_component('stonehearth:attributes'):get_attribute('total_level')
   r.stat_levels = stats and stats:get_stat('totals', 'levels') or -1
   r.stat_events = events
   fx.v1375 = { titles = titles, count = count }
   return r
end

local function levels_read()
   local t = fx.v1375
   assert(t, 'levels not run')
   local r = { titles_after = t.count(t.titles._sv.titles) }
   local names = {}
   for k in pairs(t.titles._sv.titles or {}) do names[#names + 1] = tostring(k) end
   table.sort(names)
   r.titles = table.concat(names, '|')
   r.renown = t.titles._sv.renown or 0
   return r
end

-- ---- V-1460
local function ds_setup()
   local citizen
   local pop = stonehearth.population:get_population('player_1')
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() then citizen = c; break end
   end
   assert(citizen, 'no citizen')
   local parent = radiant.create_datastore({ items = { citizen } })
   fx.v1460 = { parent = parent, citizen = citizen, pushes = 0 }
   return { parent = parent, citizen = citizen:get_id() }
end

local function ds_push(arg)
   local t = fx.v1460
   assert(t, 'ds_setup first')
   local n = math.max(1, math.min(10, tonumber(type(arg) == 'table' and arg.n or nil) or 1))
   for _ = 1, n do
      local e = t.citizen
      local s = e:get_debug_text() or ''
      e:set_debug_text(s .. '.')
      e:set_debug_text(s)
   end
   t.pushes = t.pushes + n
   return { pushes = t.pushes }
end

local function ds_cleanup()
   local t = fx.v1460
   local n = 0
   if t then
      if pcall(function() t.parent:destroy() end) then n = n + 1 end
   end
   fx.v1460 = nil
   return { destroyed = n }
end

-- ---------------------------------------------------------------- V-1355 Reembark: a real offer from the campaign
-- reembark_spawn  finds player_1's Reembark generator in the game master's tree (a script whose spawn_edge is
--                 'reembark'), has it spawn its offer as its timer would (GeneratorEncounter:_spawn_encounter) and
--                 answers with the offer's bulletin id; V-1355 in cell mode
-- reembark_state  the offer: its bulletin, its edge, whether the arc still runs it and the generator; V-1355's counters
local function _walk_find(root, pred, limit)
   local seen, stack, steps = {}, { root }, 0
   while #stack > 0 and steps < (limit or 60000) do
      local t = table.remove(stack)
      if type(t) == 'table' and not seen[t] then
         seen[t] = true
         steps = steps + 1
         local ok, hit = pcall(pred, t)
         if ok and hit then return t, steps end
         for _, v in pairs(t) do
            if type(v) == 'table' and not seen[v] then stack[#stack + 1] = v end
         end
      end
   end
   return nil, steps
end

local function _is_reembark_generator(t)
   local sv = rawget(t, '_sv')
   return type(sv) == 'table' and sv.spawn_edge == 'reembark' and type(t._spawn_encounter) == 'function'
end

local function reembark_spawn()
   assert(not fx.reembark, 'already spawned')
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   local gen, steps = _walk_find(gm, _is_reembark_generator)
   local via = 'running'
   if not gen then
      -- no generator yet (the player has not seen the Reembark dialog): the arc that holds its node starts it through
      -- its own debug edge trigger, as the dialog's choice would
      local holder = _walk_find(gm, function(t)
         if type(t.debug_trigger_edge) ~= 'function' or type(rawget(t, '_sv')) ~= 'table' or not t._sv.encounters then return false end
         local has = false
         t._sv.encounters:elect_node(function(_, node)
            if node and node:get_in_edge() == 'reembark_generator' then has = true end
            return false
         end)
         return has
      end)
      assert(holder, 'no Reembark generator and no arc that holds one (' .. tostring(steps) .. ' tables walked)')
      holder:debug_trigger_edge('reembark_generator', holder)
      local node = holder._sv.running_encounters['reembark_generator']
      gen = node and node._sv and node._sv.script
      assert(gen and _is_reembark_generator(gen), 'the arc did not start its Reembark generator')
      via = 'started'
   end
   local arc = gen._sv.ctx and gen._sv.ctx.arc
   assert(arc and arc._sv and arc._sv.running_encounters, 'the generator has no arc')
   local V = _mod('patches.v1355_reembark_no')
   if V then V._cell_active = true end
   local before = {}
   for name in pairs(arc._sv.running_encounters) do before[name] = true end
   gen:_spawn_encounter()
   local enc = arc._sv.running_encounters['reembark']
   assert(enc, 'the generator did not start a reembark encounter (already one running: ' .. tostring(before['reembark']) .. ')')
   local script = enc._sv and enc._sv.script
   assert(script and script._sv and script._sv.bulletin, 'the offer posted no bulletin')
   fx.reembark = { gen = gen, arc = arc, enc = enc, script = script, bulletin_id = script._sv.bulletin:get_id() }
   -- every call that reaches this offer's reject handler, in both legs (an instance field shadows the class method the
   -- bulletin's call_obj dispatches to: the game's, or V-1355's wrapper in the fix leg)
   local R = fx.reembark
   R.arrived = 0
   local handler = script._on_reject
   rawset(script, '_on_reject', function(self, ...) R.arrived = R.arrived + 1; return handler(self, ...) end)
   return { spawned = 1, via = via, bulletin = fx.reembark.bulletin_id, steps = steps, had_offer = before['reembark'] and 1 or 0,
            v1355_on = (rawget(radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.reembarkation_encounter'), '_aoc_v1355_installed') == true) and 1 or 0 }
end

local function reembark_state()
   local R = assert(fx.reembark, 'reembark_spawn first')
   local s = R.script._sv
   local out = { bulletin_left = s.bulletin and 1 or 0, edge = tostring(s.resolved_out_edge), celebrating = s.is_celebrating and 1 or 0,
                 offer_running = (R.arc._sv.running_encounters['reembark'] == R.enc) and 1 or 0,
                 generator_running = (R.arc._sv.running_encounters['reembark_generator'] ~= nil) and 1 or 0, arrived = R.arrived }
   local V = _mod('patches.v1355_reembark_no')
   local c = V and V.counters or {}
   for _, k in ipairs({ 'calls', 'passed', 'ignored', 'cell_ignored', 'mp' }) do out['g_' .. k] = c[k] or 0 end
   return out
end

local function reembark_cleanup()
   if fx.reembark then pcall(function() rawset(fx.reembark.script, '_on_reject', nil) end) end
   local V = _mod('patches.v1355_reembark_no')
   if V then V._cell_active = false end
   fx.reembark = nil
   return { cleaned = 1 }
end

-- ---------------------------------------------------------------- V-1452 split search, in the game's own Lua
-- splitbfs  the installed method (V-1452's copy behind its wrapper) and ACE's body kept at install run on identical
--           synthetic networks (an 8 x 8 grid after a cut spur, a 64-node line, a 6 x 6 grid) through the live
--           PlayerConnections class; graph ids come from a recording stand-in for the connection service, restored
--           after. Answers whether every result matched and the repeat queue entries the copy left out.
local function splitbfs()
   local V = _mod('patches.v1452_splitbfs')
   assert(V and V._original, 'V-1452 is not installed')
   local PC = radiant.mods.require('stonehearth_ace.services.server.connection.player_connections')
   local function same(a, b)
      if type(a) ~= type(b) then return false end
      if type(a) ~= 'table' then return a == b end
      for k, v in pairs(a) do if not same(v, b[k]) then return false end end
      for k in pairs(b) do if a[k] == nil then return false end end
      return true
   end
   local saved_net = stonehearth_ace.connection
   local function run(method, n, edges, targets)
      local graphs, events = {}, {}
      local net = setmetatable({}, { __index = saved_net })
      function net:_create_new_graph(t) local i = #graphs + 1; local x = { id = i, type = t, nodes = {} }; graphs[i] = x; return x end
      stonehearth_ace.connection = net
      local g = { id = 1, type = 'mechanical', nodes = {} }
      graphs[1] = g
      local pc = setmetatable({ _sv = { player_id = 'aoc_cell' }, _entities = {} }, { __index = PC })
      for i = 1, n do g.nodes[i] = { entity_id = i, connected_nodes = {} }; pc._entities[i] = { entity = i } end
      for _, e in ipairs(edges) do g.nodes[e[1]].connected_nodes[e[2]] = true; g.nodes[e[2]].connected_nodes[e[1]] = true end
      function pc:_update_entity_changes_connector(id, t, _, __, gid) events[#events + 1] = { id, t, gid } end
      local tset = {}
      for _, k in ipairs(targets) do tset[k] = true end
      local index = { [1] = true }
      local ok, changed = pcall(method, pc, index, g, tset)
      stonehearth_ace.connection = saved_net
      assert(ok, tostring(changed))
      return { graphs = graphs, index = index, targets = tset, events = events, changed = changed }
   end
   local function grid(w, spur)
      local ed = {}
      for i = 1, w * w do
         if i % w ~= 0 then ed[#ed + 1] = { i, i + 1 } end
         if i + w <= w * w then ed[#ed + 1] = { i, i + w } end
      end
      if spur then ed[#ed + 1] = { w * w + 1, w * w + 2 } end
      return ed
   end
   local line = {}
   for i = 1, 63 do line[#line + 1] = { i, i + 1 } end
   local cases = { { 8 * 8 + 2, grid(8, true), { 1, 8 * 8 + 1 } }, { 64, line, { 1, 64 } }, { 36, grid(6, false), { 1, 36 } } }
   local cell_was = V._cell_active
   V._cell_active = true
   local d0 = V.counters.skipped_dupes
   local matched = 0
   for _, c in ipairs(cases) do
      local a = run(V._original, c[1], c[2], c[3])
      local b = run(PC._split_graph_deep_disconnected, c[1], c[2], c[3])
      if same(a, b) then matched = matched + 1 end
   end
   local left_out = V.counters.skipped_dupes - d0
   V._cell_active = cell_was
   return { cases = #cases, matched = matched, left_out = left_out, cell_calls = V.counters.cell_calls,
            installed = (rawget(PC, '_aoc_v1452_installed') == true) and 1 or 0 }
end

-- ---------------------------------------------------------------- 2026-11-29 batch (tools/cells/b1129.ps1)
-- craftchain  V-1443: one real order of player_1 through ACE's add_order_command (the crafter window's call), for a
--             recipe with two craftable ingredients and amount 400, so ACE's ingredient chain requests child orders with
--             linked orders through the live _get_recipe_info_from_products; every order the call created is removed
--             again through delete_order_command in the same call, before any crafter can take it
local function craftchain()
   local V = _mod('patches.v1443_recipe_ancestry')
   local PJC = _mod('stonehearth.services.server.job.player_jobs_controller')
   local pid = 'player_1'
   local ci = stonehearth_ace.crafter_info:get_crafter_info(pid)
   assert(ci, 'no crafter info')
   local function n_possible(tag)
      local n = 0
      pcall(function() for _ in pairs(ci:get_possible_recipes(tag) or {}) do n = n + 1 end end)
      return n
   end
   local best, best_score, best_ri
   for _, f in pairs(rawget(ci, '_formatted_recipes') or {}) do
      if type(f) == 'table' and not f.is_auto_craft and type(f.ingredients) == 'table' and type(f.products) == 'table' then
         local craftable, later_multi = 0, 0
         for i, ing in ipairs(f.ingredients) do
            local n = n_possible(ing.uri or ing.material)
            if n >= 1 then craftable = craftable + 1 end
            if i >= 2 and n >= 2 then later_multi = later_multi + 1 end
         end
         if craftable >= 2 and later_multi >= 1 and n_possible(f.ingredients[1].uri or f.ingredients[1].material) >= 1 then
            local ri
            for key in pairs(f.products) do
               for r in pairs(ci:get_possible_recipes(key) or {}) do if r.recipe == f then ri = r break end end
               if ri then break end
            end
            local score = craftable * 10 + later_multi
            if ri and ri.job_info:is_recipe_unlocked(f.recipe_key) and (not best_score or score > best_score) then
               best, best_score, best_ri = f, score, ri
            end
         end
      end
   end
   assert(best, 'no unlocked recipe with two craftable ingredients')
   local function reserved()
      local s = 0
      for _, ing in ipairs(best.ingredients) do s = s + (tonumber(ci:get_reserved_ingredients(ing.uri or ing.material)) or 0) end
      return s
   end
   local reserved0 = reserved()
   local lists = ci:get_order_lists()
   local next0 = {}
   for i, ol in ipairs(lists) do next0[i] = ol._sv.next_order_id or 1 end
   local c = V.counters
   local c0 = { cell = c.cell_calls, reads = c.order_reads, left = c.reads_left_out, calls = c.calls }
   local was = V._cell_active
   V._cell_active = true
   local session = { player_id = pid }
   -- the player's gameplay setting auto_craft_recipe_dependencies (ACE's default: on) stands in as on for this one call;
   -- the harness inherits the owner's settings, where it is off (ACE's own add_order reads it per order list)
   local setting = stonehearth.client_state:get_client_gameplay_setting(pid, 'stonehearth_ace', 'auto_craft_recipe_dependencies', true)
   local function on() return true end
   for _, ol in ipairs(lists) do rawset(ol, '_should_auto_queue_recipe_dependencies', on) end
   local okA, added = pcall(function() return best_ri.order_list:add_order_command(session, nil, best, { type = 'make', amount = 400 }) end)
   local via = 'add_order_command'
   if okA and added == false then
      via = 'add_order (the list is at its cap)'
      okA, added = pcall(function() return best_ri.order_list:add_order(pid, best, { type = 'make', amount = 400 }) end)
   end
   for _, ol in ipairs(lists) do rawset(ol, '_should_auto_queue_recipe_dependencies', nil) end
   V._cell_active = was
   local created, deleted, left = 0, 0, 0
   for i, ol in ipairs(lists) do
      for id = (ol._sv.next_order_id or next0[i]) - 1, next0[i], -1 do
         created = created + 1
         if ol:get_order(id) then
            if pcall(function() ol:delete_order_command(session, nil, id, false) end) then deleted = deleted + 1 end
         end
      end
   end
   for i, ol in ipairs(lists) do
      for id = next0[i], (ol._sv.next_order_id or next0[i]) - 1 do if ol:get_order(id) then left = left + 1 end end
   end
   return { recipe = tostring(best.recipe_key or best.recipe_name), ingredients = #best.ingredients, via = via,
            added_n = okA and 1 or 0, add_err = okA and '' or tostring(added),
            cell_calls = c.cell_calls - c0.cell, natural_calls = c.calls - c0.calls, order_reads = c.order_reads - c0.reads,
            reads_left_out = c.reads_left_out - c0.left, created = created, deleted = deleted, left = left,
            reserved_before = reserved0, reserved_after = reserved(), player_setting = tostring(setting),
            stand_in_removed = (rawget(lists[1], '_should_auto_queue_recipe_dependencies') == nil) and 1 or 0,
            installed = rawget(PJC, '_aoc_v1443_installed') == true and 1 or 0 }
end

-- trader_offers  V-1457: the real returning trader class (ACE's methods, V-1457's wrappers) on a bare instance loaded
--                with the game's own encounter data for each returning trader encounter, one _get_desired_items per
--                encounter against player_1's real inventory and jobs; then, on the same storage, every wanted item's
--                _is_item_craftable through the installed path under one keep against ACE's body kept at install
local TRADER_FILES = {
   '/stonehearth/data/gm/campaigns/trader/arcs/encounters/returning_trader_encounter.json',
   '/stonehearth/data/gm/campaigns/trader/arcs/encounters/returning_trader_encounter_2.json',
   '/stonehearth/data/gm/campaigns/trader/arcs/encounters/returning_collector_encounter.json',
   '/stonehearth/data/gm/campaigns/trader/arcs/encounters/returning_crop_trader_encounter.json',
   '/stonehearth/data/gm/campaigns/trader/arcs/encounters/na_returning_crop_trader_encounter.json',
   '/stonehearth_ace/data/gm/campaigns/trader/arcs/encounters/na_returning_collector_encounter.json',
   '/stonehearth_ace/data/gm/campaigns/trader/arcs/rc_encounters/returning_collector_encounter.json',
}
local function trader_offers()
   local V = _mod('patches.v1457_trader_memo')
   assert(V._original, 'V-1457 is not installed')
   local RT = radiant.mods.require('stonehearth.services.server.game_master.controllers.script_encounters.returning_trader_script')
   local pid = 'player_1'
   local inv = stonehearth.inventory:get_inventory(pid)
   local jobs = stonehearth.job:get_jobs_controller(pid)
   local c = V.counters
   local c0 = { offers = c.cell_offers, asked = c.asked, reused = c.reused }
   local files, offers, kept_left, wanted, same, differ = 0, 0, 0, 0, 0, 0
   local picks, errs = {}, {}
   local was = V._cell_active
   V._cell_active = true
   for _, f in ipairs(TRADER_FILES) do
      local ok, err = pcall(function()
         local j = radiant.resources.load_json(f, true, false)
         local data = j and j.script_info and j.script_info.data
         assert(type(data) == 'table' and type(data.wants) == 'table' and type(data.rewards) == 'table', 'no wants')
         files = files + 1
         local t = setmetatable({ _sv = {} }, { __index = RT })
         RT.initialize(t)
         t._sv._player_id = pid
         t:_load_data(data)
         local uri, n = t:_get_desired_items()
         offers = offers + 1
         picks[#picks + 1] = tostring(uri) .. ' x' .. tostring(n)
         if rawget(t, '_aoc_v1457_memo') ~= nil then kept_left = kept_left + 1 end
         -- the same storage questions under one keep against ACE's body, item by item
         rawset(t, '_aoc_v1457_memo', { inventory = inv, amounts = {}, reused = 0 })
         for wuri in pairs(data.wants) do
            wanted = wanted + 1
            local a = V._original.craftable(t, inv, jobs, wuri)
            local b = t:_is_item_craftable(inv, jobs, wuri)
            if a == b then same = same + 1 else differ = differ + 1 end
         end
         rawset(t, '_aoc_v1457_memo', nil)
      end)
      if not ok then errs[#errs + 1] = tostring(f:match('[^/]+$')) .. ': ' .. tostring(err) end
   end
   V._cell_active = was
   return { files = files, offers = offers, cell_offers = c.cell_offers - c0.offers, asked = c.asked - c0.asked,
            reused = c.reused - c0.reused, kept_left = kept_left, wanted = wanted, same = same, differ = differ,
            picks = table.concat(picks, '; '), errs = table.concat(errs, ' | '),
            installed = rawget(RT, '_aoc_v1457_installed') == true and 1 or 0 }
end

-- pasture_any  V-1459: every pasture of player_1: V-1459's one-trough check (V1109._any_fed) against the pasture's own
--              get_fed_troughs; then the live _rethink of ACE's EatTroughFeed (V-1109's replica with V-1459 inside) on a
--              ready, hungry stand-in animal of each pasture (its consumption only: hunger 1, minimum 0): it marks ready
--              exactly when the pasture has a fed trough, and it took the one-trough path
-- pasture_setup / pasture_cleanup  two real wooden troughs of player_1 placed inside the first pasture of player_1 (the
--              town registers them when they land, a trace later), one filled through the trough's own set_trough_feed
--              with real fodder, one empty; removed again by the cleanup
local TROUGH_URI = 'stonehearth_ace:containers:food_trough_wood'
local function pasture_setup()
   local pasture
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e:get_uri() == 'stonehearth:shepherd:shepherd_pasture' and radiant.entities.get_player_id(e) == 'player_1' then pasture = e break end
   end
   assert(pasture, 'no pasture of player_1')
   local loc = radiant.entities.get_world_grid_location(pasture)
   -- the town takes a trough only when its whole footprint lies inside the pasture; the wooden trough's runs from
   -- x -3 to 2 and z -1 to 0 around its origin (cells_fix_20261129_113429 placed it two tiles in: one tile outside)
   local b = pasture:get_component('region_collision_shape'):get_region():get():get_bounds()
   local w, d0 = b.max.x - b.min.x, b.max.z - b.min.z
   assert(w >= 6 and d0 >= 6, 'pasture too small for two troughs: ' .. w .. ' x ' .. d0)
   fx.troughs = {}
   local placed = 0
   for i, d in ipairs({ { b.min.x + 3, b.min.z + 1 }, { b.min.x + 3, b.min.z + 4 } }) do
      local t = radiant.entities.create_entity(TROUGH_URI, { owner = 'player_1' })
      fx.troughs[#fx.troughs + 1] = t
      radiant.terrain.place_entity_at_exact_location(t, Point3(loc.x + d[1], loc.y, loc.z + d[2]))
      placed = placed + 1
      if i == 1 then
         local feed = radiant.entities.create_entity('stonehearth:food:feed:fodder', { owner = 'player_1' })
         fx.troughs[#fx.troughs + 1] = feed
         t:get_component('stonehearth_ace:pasture_item'):set_trough_feed(feed)
      end
   end
   fx.trough_pasture = pasture
   return { placed = placed, pasture = pasture:get_id(), size = w .. 'x' .. d0 }
end
-- whether each placed trough was taken by the pasture (read a trace after the setup)
local function pasture_registered()
   local n = 0
   for _, t in ipairs(fx.troughs or {}) do
      local pi = t:is_valid() and t:get_component('stonehearth_ace:pasture_item')
      local p = pi and pi:get_pasture()
      if p and fx.trough_pasture and p:get_id() == fx.trough_pasture:get_id() then n = n + 1 end
   end
   return n
end
local function pasture_cleanup()
   return { destroyed = _destroy(fx.troughs or {}) }
end

local function pasture_any()
   local V = _mod('patches.v1109_troughfirst')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.pasture_animal.eat_from_trough_action')
   local C = type(factory) == 'table' and (factory._base_action or factory)
   local out = { pastures = 0, troughs = 0, fed_pastures = 0, same = 0, differ = 0, nil_answers = 0, rethinks = 0,
                 ready_ok = 0, ready_bad = 0, exists_on = V._exists_on and 1 or 0, exists_calls = 0, errs = '' }
   local errs = {}
   local e0 = V.counters.exists
   local was = V._cell_active
   V._cell_active = true
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local ok, err = pcall(function()
         if e:get_uri() ~= 'stonehearth:shepherd:shepherd_pasture' or radiant.entities.get_player_id(e) ~= 'player_1' then return end
         local pc = e:get_component('stonehearth:shepherd_pasture')
         if not pc then return end
         out.pastures = out.pastures + 1
         for _ in pairs(rawget(pc, '_troughs') or {}) do out.troughs = out.troughs + 1 end
         local list = pc:get_fed_troughs()
         local any = V._any_fed(pc)
         if any == nil then out.nil_answers = out.nil_answers + 1
         elseif any == (#list > 0) then out.same = out.same + 1 else out.differ = out.differ + 1 end
         if #list > 0 then out.fed_pastures = out.fed_pastures + 1 end
         local marked
         local stand_in = { get_component = function(_, name)
            if name == 'stonehearth:consumption' then
               return { get_hunger_score = function() return 1 end, get_min_hunger_to_eat_now = function() return 0 end }
            end
         end }
         local self = setmetatable({ _entity = stand_in, _pasture = e, _ready = true,
                                     _ai = { set_debug_progress = function() end, set_utility = function() end },
                                     _mark_ready = function(_, t) marked = #t > 0 and 'ready' or 'ready-empty' end,
                                     _mark_unready = function() marked = 'unready' end }, { __index = C })
         C._rethink(self, nil)
         out.rethinks = out.rethinks + 1
         if marked == ((#list > 0) and 'ready' or 'unready') then out.ready_ok = out.ready_ok + 1 else out.ready_bad = out.ready_bad + 1 end
      end)
      if not ok then errs[#errs + 1] = tostring(err) end
   end
   V._cell_active = was
   out.exists_calls = V.counters.exists - e0
   out.registered = pasture_registered()
   out.errs = table.concat(errs, ' | '):sub(1, 400)
   return out
end

-- g87_start / g87_read  Codex G-1387's carriers counted in a real town (tools/cells/g1387census.ps1), read only:
--            recorders beside ACE's WaterSignalService:_update_signal_region (calls, and those that left the signal in
--            the same chunks: V-1469) and the physics service's _bump_to_standable_location (V-1470) for the window,
--            removed at the read; V-1326's appeal counters (V-1468)
local function g87_start()
   local out = { water = 0, bump = 0 }
   fx.g87 = { water = { calls = 0, same = 0, changed = 0 }, bump = { calls = 0 } }
   local g = fx.g87
   local ws = rawget(_G, 'stonehearth_ace') and stonehearth_ace.water_signal
   if ws and type(ws._update_signal_region) == 'function' then
      local had = rawget(ws, '_update_signal_region')
      local orig = ws._update_signal_region
      g.water_restore = function() rawset(ws, '_update_signal_region', had) end
      rawset(ws, '_update_signal_region', function(self, signal)
         local before = {}
         pcall(function() for k in pairs(signal.chunks or {}) do before[k] = true end end)
         local r = { orig(self, signal) }
         pcall(function()
            g.water.calls = g.water.calls + 1
            local same = true
            local n = 0
            for k in pairs(signal.chunks or {}) do n = n + 1; if not before[k] then same = false end end
            for k in pairs(before) do if not (signal.chunks or {})[k] then same = false end end
            if same then g.water.same = g.water.same + 1 else g.water.changed = g.water.changed + 1 end
         end)
         return unpack(r)
      end)
      out.water = 1
   end
   local ph = stonehearth.physics
   if ph and type(ph._bump_to_standable_location) == 'function' then
      local had = rawget(ph, '_bump_to_standable_location')
      local orig = ph._bump_to_standable_location
      g.bump_restore = function() rawset(ph, '_bump_to_standable_location', had) end
      rawset(ph, '_bump_to_standable_location', function(self, ...)
         g.bump.calls = g.bump.calls + 1
         return orig(self, ...)
      end)
      out.bump = 1
   end
   -- V-1472: lease components in the live town after the load's cleanup, and how many hold no lease
   pcall(function()
      local n, empty = 0, 0
      for _, e in pairs(_radiant.sim.get_all_entities()) do
         local lc = e:get_component('stonehearth:lease')
         if lc then
            n = n + 1
            local held = false
            for _, leases in pairs(rawget(lc, '_factions') or {}) do
               if next(leases) ~= nil then held = true break end
            end
            if not held then empty = empty + 1 end
         end
      end
      out.lease_components, out.lease_empty = n, empty
   end)
   local V = _mod('patches.v1326_recurring')
   g.a0 = { calls = V.counters.appeal_calls, inline = V.counters.liked_inline }
   g.t0 = stonehearth.calendar:get_elapsed_time()
   return out
end
local function g87_read()
   local g = fx.g87
   assert(g, 'g87 not started')
   for _, k in ipairs({ 'water_restore', 'bump_restore' }) do if g[k] then pcall(g[k]) end end
   local V = _mod('patches.v1326_recurring')
   fx.g87 = nil
   return { game_s = math.floor(stonehearth.calendar:get_elapsed_time() - g.t0), water_calls = g.water.calls, water_same = g.water.same,
            water_changed = g.water.changed, bump_calls = g.bump.calls, appeal_calls = V.counters.appeal_calls - g.a0.calls,
            appeal_inline = V.counters.liked_inline - g.a0.inline, v1468_on = V.on.v1468_fix and 1 or 0 }
end

-- v1421_make {mode, count}  V-1421's question (tools/cells/v1421probe.ps1): {count} ladder requests made as the ladder
--            manager makes one for a refused point (radiant.create_controller('stonehearth:build:ladder_builder:destructor',
--            nil, point)), then let go ('drop') or destroyed ('destroy'), and a full collection; the next save shows whether
--            they were written. 'real_drop' / 'real_destroy': {count} real requests through stonehearth.build:request_ladder_to
--            at ground points {dx} east of a grid (each with its own builder, so request and builder point at each other as
--            in a building); the builder is destroyed as Building does (get_builder():destroy()) and the request let go
--            ('real_drop') or destroyed after it ('real_destroy', the V-1421 fix's order)
local function v1421_make(arg)
   local mode = arg and arg.mode or 'drop'
   local n = (arg and tonumber(arg.count)) or 150
   if mode == 'real_drop' or mode == 'real_destroy' then
      local o = _origin()
      local dx = (arg and tonumber(arg.dx)) or 0
      local real, empty, failed, err = 0, 0, 0, nil
      for i = 1, n do
         local p = _ground(o, 40 + dx + ((i - 1) % 15) * 3, 40 + math.floor((i - 1) / 15) * 3)
         local ok, e = pcall(function()
            local req = stonehearth.build:request_ladder_to('player_1', Point3(p.x, p.y + 3, p.z), Point3(0, 0, 1), { ignore_scaffolding = true })
            local b = req and req:get_builder()
            if b then
               real = real + 1
               b:destroy()
            else
               empty = empty + 1
            end
            if req and mode == 'real_destroy' then req:destroy() end
         end)
         if not ok then
            failed = failed + 1
            err = err or tostring(e)
         end
      end
      collectgarbage('collect')
      return { made = real + empty, real = real, empty = empty, failed = failed, err = err, mode = mode }
   end
   local made = 0
   for i = 1, n do
      local c = radiant.create_controller('stonehearth:build:ladder_builder:destructor', nil, Point3(0, 0, 0))
      if c then
         made = made + 1
         if mode == 'destroy' then c:destroy() end
      end
   end
   collectgarbage('collect')
   return { made = made, mode = mode }
end

-- lease_mem    V-1472 (tools/cells/memprobe.ps1): a full collection, the server Lua heap in KB, and the lease components
--              (all, empty)
-- lease_strip  V-1472: removes every lease component that holds no lease (form (a)'s effect, harness copy only), then
--              a full collection; the heap before and after
local function _lease_census()
   local n, empty, list = 0, 0, {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local lc = e:get_component('stonehearth:lease')
      if lc then
         n = n + 1
         local held = false
         for _, leases in pairs(rawget(lc, '_factions') or {}) do
            if next(leases) ~= nil then held = true break end
         end
         if not held then
            empty = empty + 1
            list[#list + 1] = e
         end
      end
   end
   return n, empty, list
end
local function lease_mem()
   collectgarbage('collect')
   local n, empty = _lease_census()
   return { kb = math.floor(collectgarbage('count')), lease_components = n, lease_empty = empty }
end
local function lease_strip()
   collectgarbage('collect')
   local kb0 = collectgarbage('count')
   local _, _, list = _lease_census()
   local removed, failed, err = 0, 0, nil
   for _, e in ipairs(list) do
      local ok, e2 = pcall(function() e:remove_component('stonehearth:lease') end)
      if ok then removed = removed + 1 else failed = failed + 1; err = err or tostring(e2) end
   end
   list = nil
   collectgarbage('collect')
   local n, empty = _lease_census()
   collectgarbage('collect')
   return { kb0 = math.floor(kb0), kb1 = math.floor(collectgarbage('count')), removed = removed, failed = failed, err = err,
            lease_components = n, lease_empty = empty }
end

-- citizens_n  up to {n} citizen addresses of player_1 for real selections (V-1453, V-1454)
local function citizens_n(arg)
   local want = (arg and tonumber(arg.count)) or 6
   local uris = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if #uris >= want then break end
      if c and c:is_valid() then uris[#uris + 1] = 'object://game/' .. c:get_id() end
   end
   return { count = #uris, uris = table.concat(uris, ',') }
end

-- v1475_roll {count, kind}  V-1475 (tools/cells/v1475.ps1): {count} mining rolls of {kind} through the live
--                           stonehearth.mining:roll_loot (the wrapper), the golem spawns that came back (and every
--                           spawn that came back by its name: spawned), and every roll
--                           with spawns output the way the mining zone does (output_items with its spawns, no items) at
--                           a point near the town; then one hostile golem find that is not a mining roll (an iron golem,
--                           which rock never rolls) at another point. Warnings are counted on
--                           game_master_lib.create_zoom_bulletin while the cell runs.
-- v1475_count               the golems that are new in the whole world since v1475_roll (golems walk off a spawn point),
--                           stone golems from mining and iron golems from the other find, destroyed after counting
local V1475_OTHER = 'stonehearth_ace:monsters:forest:little_iron_golem'
local function _golems_now(V)
   local ids = {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() and V.GOLEMS[e:get_uri()] then ids[e:get_id()] = e end
   end
   return ids
end
local function v1475_roll(arg)
   local V = _mod('patches.v1475_miningenemies')
   local n = (arg and tonumber(arg.count)) or 20000
   local kind = (arg and arg.kind) or 'rock'
   local gml = require 'stonehearth.lib.game_master.game_master_lib'
   local f = { warnings = 0, gml = gml, had = rawget(gml, 'create_zoom_bulletin'), before = _golems_now(V),
               made_mine = 0, made_other = 0, re = radiant.entities, had_ce = rawget(radiant.entities, 'create_entity') }
   fx.v1475 = f
   local orig = gml.create_zoom_bulletin
   rawset(gml, 'create_zoom_bulletin', function(...) f.warnings = f.warnings + 1; return orig(...) end)
   -- every golem the spawn path creates, by kind (a golem that walks off or is killed later is still counted)
   local orig_ce = radiant.entities.create_entity
   rawset(radiant.entities, 'create_entity', function(uri, ...)
      if uri == V1475_OTHER then f.made_other = f.made_other + 1 elseif V.GOLEMS[uri] then f.made_mine = f.made_mine + 1 end
      return orig_ce(uri, ...)
   end)
   local c0 = { dropped = V.counters.dropped, on = V.counters.on, rolls = V.counters.rolls }
   local o = _origin()
   f.mine_at = _ground(o, -24, -24)
   f.other_at = _ground(o, 24, -24)
   local returned, outputs, by_uri = 0, 0, {}
   for _ = 1, n do
      local _, spawns = stonehearth.mining:roll_loot(kind)
      if type(spawns) == 'table' and next(spawns) ~= nil then
         for _, s in ipairs(spawns) do
            if V.GOLEMS[s.uri] then returned = returned + 1 end
            local short = tostring(s.uri):match('([^:]+)$') or tostring(s.uri)
            by_uri[short] = (by_uri[short] or 0) + 1
         end
         radiant.entities.output_items({}, f.mine_at, 1, 3, { owner = 'player_1', spawns = spawns })
         outputs = outputs + 1
      end
   end
   radiant.entities.output_items({}, f.other_at, 1, 3, { owner = 'player_1', spawns = { { uri = V1475_OTHER,
      options = { owner = 'forest', hostile = true, override_spawn_chance_multiplier = 1, bulletin = { title = 'aoc v1475 cell' } } } } })
   local names = {}
   for u, c in pairs(by_uri) do names[#names + 1] = u .. '=' .. c end
   table.sort(names)
   return { rolls = n, kind = kind, golems_returned = returned, outputs = outputs, dropped = V.counters.dropped - c0.dropped,
            spawned = table.concat(names, ','),
            on = V.counters.on - c0.on, spawn_rolls = V.counters.rolls - c0.rolls, blocking = V.blocking() and 1 or 0 }
end
local function v1475_count()
   local V = _mod('patches.v1475_miningenemies')
   local f = assert(fx.v1475, 'v1475_roll first')
   rawset(f.re, 'create_entity', f.had_ce)
   rawset(f.gml, 'create_zoom_bulletin', f.had)
   local r = { made_mine = f.made_mine, made_other = f.made_other, mine_golems = 0, other_golems = 0, warnings = f.warnings }
   for id, e in pairs(_golems_now(V)) do
      if not f.before[id] then
         if e:get_uri() == V1475_OTHER then r.other_golems = r.other_golems + 1 else r.mine_golems = r.mine_golems + 1 end
         radiant.entities.destroy_entity(e)
      end
   end
   fx.v1475 = nil
   return r
end

-- v1421_read  V-1421's counters (tools/cells/v1421.ps1): buildings that let ladder requests go and the requests destroyed
local function v1421_read()
   local V = _mod('patches.v1421_ladderhandles')
   local c = V.counters
   local B = radiant.mods.require('stonehearth.components.building2.building')
   return { calls = c.calls, destroyed = c.destroyed, kept = c.kept, skipped = c.skipped, failed = c.failed, mp = c.mp,
            delivered = c.delivered, installed = (type(B) == 'table' and rawget(B, '_aoc_v1421_installed') == true) and 1 or 0 }
end

-- add_citizens {count}  Codex G-1388 track 3 (tools/cells/addcit.ps1): {count} new traitless citizens of player_1 placed
--                       on the ground near the landing location, so the UI census's open/close cycles run at a fixed,
--                       larger population; the citizen count before and after
local function _citizen_count(pop)
   local n = 0
   for _ in pop:get_citizens():each() do n = n + 1 end
   return n
end
local function add_citizens(arg)
   local n = (arg and tonumber(arg.count)) or 50
   local pop = stonehearth.population:get_population('player_1')
   local before = _citizen_count(pop)
   local o = _origin()
   local made, err = 0, nil
   for i = 1, n do
      local ok, e = pcall(function()
         local c = pop:create_new_citizen_traitless()
         radiant.terrain.place_entity(c, _ground(o, 6 + (i % 10) * 2, 6 + math.floor(i / 10) * 2))
      end)
      if ok then made = made + 1 else err = err or tostring(e) end
   end
   return { made = made, err = err, before = before, after = _citizen_count(pop) }
end

-- ipf_start  item search census (tools/cells/ipfcensus.ps1, the 0.98.9 release gate): every
--            PathFinderComponent:find_path_to_entity_type call counted by its description, with how often the same
--            entity asked the same description again within 1 s and 5 s (a search restarted before it could matter)
-- ipf_read   the counts so far, the top descriptions first
-- searches registered for this filter at this location: AOC's keyed table (v130_wins K6c) or stock's flat one
local function _ipf_searches(pfc, filter_fn, location)
   local n = 0
   local root = rawget(pfc, '_sperf_ipf_searches')
   if root then
      local by_loc = root[filter_fn]
      local by_lease = by_loc and by_loc[tostring(location)]
      if by_lease then for _ in pairs(by_lease) do n = n + 1 end end
   end
   local flat = rawget(pfc, '_item_searches')
   if flat then for _ in pairs(flat) do n = n + 1 end end
   return n
end
local function ipf_start()
   local PFC = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PFC) == 'table' and type(PFC.find_path_to_entity_type) == 'function', 'PathFinderComponent missing')
   if fx.ipf then return { already = 1 } end
   local f = { by = {}, last = {}, calls = 0, t0 = stonehearth.calendar:get_elapsed_time(), had = rawget(PFC, 'find_path_to_entity_type'), C = PFC }
   fx.ipf = f
   local orig = PFC.find_path_to_entity_type
   rawset(PFC, 'find_path_to_entity_type', function(self, location, filter_fn, description, ...)
      local now = stonehearth.calendar:get_elapsed_time()
      local d = tostring(description)
      local row = f.by[d]
      if not row then row = { n = 0, r1 = 0, r5 = 0, new = 0, ents = {}, uris = {} }; f.by[d] = row end
      row.n = row.n + 1
      f.calls = f.calls + 1
      local e = self._entity
      local id = e and e:is_valid() and e:get_id() or 0
      if not row.ents[id] then
         local u = e and e:is_valid() and e:get_uri() or '?'
         row.uris[u] = (row.uris[u] or 0) + 1
      end
      row.ents[id] = true
      local key = id .. '|' .. d
      local prev = f.last[key]
      if prev then
         local dt = now - prev   -- game seconds
         if dt <= 1 then row.r1 = row.r1 + 1 end
         if dt <= 5 then row.r5 = row.r5 + 1 end
      end
      f.last[key] = now
      -- a call that created a search (and its spatial cache) rather than joining one already running
      local n0 = _ipf_searches(self, filter_fn, location)
      local r = orig(self, location, filter_fn, description, ...)
      if _ipf_searches(self, filter_fn, location) > n0 then row.new = row.new + 1 end
      return r
   end)
   return { started = 1 }
end
local function ipf_read()
   local f = assert(fx.ipf, 'ipf_start first')
   local list = {}
   for d, row in pairs(f.by) do
      local ne = 0
      for _ in pairs(row.ents) do ne = ne + 1 end
      local us = {}
      for u, k in pairs(row.uris) do us[#us + 1] = { u = u, k = k } end
      table.sort(us, function(a, b) return a.k > b.k end)
      local ut = {}
      for i = 1, math.min(#us, 3) do ut[i] = us[i].u .. 'x' .. us[i].k end
      list[#list + 1] = { d = d, n = row.n, r1 = row.r1, r5 = row.r5, ne = ne, new = row.new, who = table.concat(ut, '/') }
   end
   table.sort(list, function(a, b) return a.n > b.n end)
   local parts = {}
   for i = 1, math.min(#list, 20) do
      local x = list[i]
      parts[#parts + 1] = string.format('%s:%d(new=%d,r1=%d,r5=%d,ents=%d %s)', (x.d:gsub('[%s|;]', '_')), x.n, x.new, x.r1, x.r5, x.ne, (x.who:gsub('[|;]', '_')))
   end
   local game_s = stonehearth.calendar:get_elapsed_time() - f.t0
   return { calls = f.calls, descriptions = #list, game_s = math.floor(game_s), top = table.concat(parts, '; ') }
end

-- ipf_cost  the synchronous price of one item search: n times create and drop a search with the real ladder-proxy
--           filter for a citizen where it stands (a new search each time), then n times join and leave one held open
--           (what a same-tick restart would cost if the search lived until the next game loop); microseconds on the
--           host clock (radiant.get_realtime does not move inside a tick)
local function ipf_cost(arg)
   local n = type(arg) == 'table' and tonumber(arg.count) or 300
   local host = rawget(_G, '_host')
   assert(host and type(host.get_realtime_us) == 'function', 'no microsecond clock')
   local function now() return host:get_realtime_us() end
   local pop = stonehearth.population:get_population('player_1')
   local who, loc
   for _, c in pop:get_citizens():each() do
      local l = c:is_valid() and radiant.entities.get_world_grid_location(c)
      if l then who, loc = c, l; break end
   end
   assert(who, 'no citizen in the world')
   local pfc = who:add_component('stonehearth:pathfinder')
   local filter = stonehearth.ai:filter_from_key('stonehearth:build_ladder', 'player_1:building', function() return false end)
   local cb = function() return false end
   local t0 = now()
   for _ = 1, n do pfc:find_path_to_entity_type(loc, filter, 'ipfcost', cb, false, 'player_1'):destroy() end
   local t_new = now() - t0
   local hold = pfc:find_path_to_entity_type(loc, filter, 'ipfcost', function() return false end, false, 'player_1')
   local t1 = now()
   for _ = 1, n do pfc:find_path_to_entity_type(loc, filter, 'ipfcost', cb, false, 'player_1'):destroy() end
   local t_join = now() - t1
   hold:destroy()
   return { count = n, us_new = math.floor(t_new / n + 0.5), us_join = math.floor(t_join / n + 0.5), who = tostring(who:get_uri()) }
end

-- gold_start  gold coin recipes (tools/cells/goldcraft.ps1, a player report 2026-11-30: a crafter fetches the coins,
--             stops, drops everything and starts over): queues each product in arg.products for player_1's carpenters the
--             way the workshop UI sends it (an ingredient with min_stacks arrives with count * min_stacks and
--             original_count, ace_show_team_workshop.js:1188-1190), first in the list, and counts the gold pickups, the
--             collect runs and how they ended, the missing ingredient each failed check named, and the products made
-- gold_read   the counts so far
local function _gold_count_of(inv, product)
   local n = 0
   local uris = { product }
   local forms = radiant.entities.get_component_data(product, 'stonehearth:entity_forms')
   if forms and forms.iconic_form then uris[#uris + 1] = forms.iconic_form end
   for _, u in ipairs(uris) do
      local t = inv:get_items_of_type(u)
      if t and t.items then for _ in pairs(t.items) do n = n + 1 end end
   end
   return n
end
local function _gold_wrap(C, name, fn)
   assert(type(C) == 'table' and type(C[name]) == 'function', name .. ' missing')
   local orig = C[name]
   rawset(C, name, fn(orig))
end
local function gold_start(arg)
   if fx.gold then return { already = 1 } end
   local P = 'player_1'
   local g = { pickups = 0, picked = 0, pick_aborts = 0, collects = 0, collect_true = 0, collect_false = 0, missing = {},
               orders = {}, inv0 = {}, trace = {}, ev = {} }
   fx.gold = g
   local GOLD = 'stonehearth:loot:gold'
   -- the first 80 steps of the carpenters' gold chain in order, and every step counted
   local function carpenter(e)
      local j = e and e:is_valid() and e:get_component('stonehearth:job')
      return j and j:get_job_uri() == 'stonehearth:jobs:carpenter'
   end
   local function step(e, what)
      g.ev[what:match('^[%w_]+')] = (g.ev[what:match('^[%w_]+')] or 0) + 1
      if #g.trace < 80 then
         g.trace[#g.trace + 1] = string.format('%d:%s:%s', math.floor(stonehearth.calendar:get_elapsed_time()), tostring(e and e:get_id()), what)
      end
   end
   local function carried(e)
      local c = radiant.entities.get_carrying(e)
      if not c then return 'none' end
      local sc = c:get_component('stonehearth:stacks')
      return c:get_uri() .. (sc and ('x' .. sc:get_stacks()) or '')
   end
   local function gold_row(args) return type(args) == 'table' and type(args.ingredient) == 'table' and args.ingredient.uri == GOLD end
   local CIf = radiant.mods.require('stonehearth.ai.actions.collect_ingredient')
   local CI = rawget(CIf, '_base_action') or CIf
   _gold_wrap(CI, 'start_thinking', function(orig) return function(self, ai, entity, args, ...)
      if gold_row(args) and carpenter(entity) then step(entity, 'ci_think carrying=' .. carried(entity)) end
      return orig(self, ai, entity, args, ...) end end)
   _gold_wrap(CI, 'stop', function(orig) return function(self, ai, entity, args, ...)
      if gold_row(args) and carpenter(entity) then step(entity, 'ci_stop carrying=' .. carried(entity)) end
      return orig(self, ai, entity, args, ...) end end)
   _gold_wrap(CI, '_stop_searching', function(orig) return function(self, ...)
      if carpenter(self._entity) then step(self._entity, 'ci_stop_searching') end
      return orig(self, ...) end end)
   local PGIf = radiant.mods.require('stonehearth_ace.ai.actions.pickup_gold_coins_ingredient_action')
   local PGI = rawget(PGIf, '_base_action') or PGIf
   _gold_wrap(PGI, 'start_thinking', function(orig) return function(self, ai, entity, args, ...)
      local r = orig(self, ai, entity, args, ...)
      if gold_row(args) and carpenter(entity) then step(entity, 'pgi_think gold=' .. tostring(self._inventory and self._inventory:get_gold_count()) .. ' traced=' .. tostring(self._gold_trace ~= nil)) end
      return r end end)
   _gold_wrap(PGI, 'stop_thinking', function(orig) return function(self, ai, entity, args, ...)
      if gold_row(args) and carpenter(entity) then step(entity, 'pgi_stop_thinking') end
      return orig(self, ai, entity, args, ...) end end)
   _gold_wrap(radiant.mods.require('stonehearth.components.crafter.crafter_component'), 'add_carrying_to_crafting_items', function(orig) return function(self, ...)
      if carpenter(self._entity) then step(self._entity, 'pack carrying=' .. carried(self._entity)) end
      return orig(self, ...) end end)
   _gold_wrap(radiant.mods.require('stonehearth.components.workshop.ingredient_list'), 'check_off_ingredient', function(orig) return function(self, ing, ...)
      if type(ing) == 'table' and ing.uri == GOLD then step(nil, 'check_off_gold') end
      return orig(self, ing, ...) end end)
   _gold_wrap(radiant.mods.require('stonehearth.ai.actions.drop_carrying_now_action'), 'run', function(orig) return function(self, ai, entity, args, ...)
      if carpenter(entity) and radiant.entities.get_carrying(entity) then step(entity, 'drop_now carrying=' .. carried(entity)) end
      return orig(self, ai, entity, args, ...) end end)
   local inv = stonehearth.inventory:get_inventory(P)
   g.gold0 = inv:get_gold_count()
   local job_info = stonehearth.job:get_job_info(P, 'stonehearth:jobs:carpenter')
   local order_list = job_info:get_order_list()
   local maxlvl, ncarp = 0, 0
   for _, c in stonehearth.population:get_population(P):get_citizens():each() do
      local j = c:is_valid() and c:get_component('stonehearth:job')
      if j and j:get_job_uri() == 'stonehearth:jobs:carpenter' then
         ncarp = ncarp + 1
         maxlvl = math.max(maxlvl, j:get_current_job_level() or 0)
      end
   end
   g.carpenters, g.max_level = ncarp, maxlvl
   -- the live pickup, collect and missing-ingredient bodies, counted (no pcall: these run inside AI coroutines)
   _gold_wrap(radiant.mods.require('stonehearth_ace.ai.actions.pickup_gold_coins_adjacent_action'), 'run', function(orig)
      return function(self, ai, entity, args, ...)
         g.pickups = g.pickups + 1
         local inv2 = stonehearth.inventory:get_inventory(args and args.owner_player_id or P)
         if not (inv2 and inv2:get_gold_count() >= (args and args.amount or 0)) then g.pick_aborts = g.pick_aborts + 1 end
         if carpenter(entity) then step(entity, 'pick amount=' .. tostring(args and args.amount) .. ' carrying=' .. carried(entity)) end
         local r = orig(self, ai, entity, args, ...)
         g.picked = g.picked + 1
         if carpenter(entity) then step(entity, 'picked carrying=' .. carried(entity)) end
         return r
      end
   end)
   _gold_wrap(radiant.mods.require('stonehearth.services.server.town.orchestrators.collect_ingredients_orchestrator'), 'run', function(orig)
      return function(self, town, args, ...)
         local mine = args and args.order and g.orders[args.order:get_id()] ~= nil
         if mine then g.collects = g.collects + 1 end
         local r = orig(self, town, args, ...)
         if mine then
            if r then g.collect_true = g.collect_true + 1 else g.collect_false = g.collect_false + 1 end
         end
         return r
      end
   end)
   _gold_wrap(radiant.mods.require('stonehearth.components.workshop.craft_order'), 'is_missing_ingredient', function(orig)
      return function(self, ...)
         local r = orig(self, ...)
         if r and g.orders[self:get_id()] ~= nil then
            local k = tostring(type(r) == 'table' and (r.uri or r.material) or r)
            g.missing[k] = (g.missing[k] or 0) + 1
         end
         return r
      end
   end)
   -- the orders
   local wanted = type(arg) == 'table' and arg.products or { 'stonehearth_ace:furniture:candledark:bookcase_short', 'stonehearth_ace:decoration:frostfeast:present:small' }
   local queued = {}
   for _, product in ipairs(wanted) do
      local recipe
      for _, cat in pairs(job_info:get_recipe_list() or {}) do
         for _, rd in pairs(cat.recipes or {}) do
            local r = rd.recipe
            if r and r.produces and r.produces[1] and r.produces[1].item == product then recipe = r end
         end
      end
      if not recipe then
         queued[#queued + 1] = product .. ':no_recipe'
      elseif (recipe.level_requirement or 1) > maxlvl then
         queued[#queued + 1] = product .. ':level' .. tostring(recipe.level_requirement) .. '>' .. maxlvl
      else
         if recipe.manual_unlock then job_info:manually_unlock_recipe(recipe.recipe_key, true) end
         local ui = radiant.deep_copy(recipe)
         for _, ing in ipairs(ui.ingredients or {}) do
            if ing.min_stacks then ing.original_count = ing.count; ing.count = ing.count * ing.min_stacks end
         end
         local order = order_list:add_order(P, ui, { type = 'make', amount = 1 })
         if order and order ~= true then
            g.orders[order:get_id()] = product
            order_list:change_order_position(1, order:get_id())
            g.inv0[product] = _gold_count_of(inv, product)
            for _, ing in ipairs(recipe.ingredients or {}) do
               if ing.uri == GOLD then g.expected_gold = (g.expected_gold or 0) + (ing.min_stacks or 0) * (ing.count or 1) end
            end
            queued[#queued + 1] = product .. ':order' .. order:get_id()
         else
            queued[#queued + 1] = product .. ':add_order=' .. tostring(order)
         end
      end
   end
   g.queued = table.concat(queued, ',')
   -- V-1484's counters before the cell's orders: orders > 0 means the save's loaded orders went through its wrapper
   local ok84, c84 = pcall(function() return _mod('patches.v1484_goldcount').counters end)
   local v84 = ok84 and type(c84) == 'table' and string.format('orders=%d fixed_orders=%d fixed_rows=%d', c84.orders, c84.fixed_orders, c84.fixed_rows) or 'absent'
   return { queued = g.queued, gold = g.gold0, carpenters = ncarp, max_level = maxlvl, v1484_at_start = v84 }
end
local function gold_read()
   local g = assert(fx.gold, 'gold_start first')
   local P = 'player_1'
   local inv = stonehearth.inventory:get_inventory(P)
   local job_info = stonehearth.job:get_job_info(P, 'stonehearth:jobs:carpenter')
   local order_list = job_info:get_order_list()
   local made, open = {}, 0
   for id, product in pairs(g.orders) do
      made[#made + 1] = product .. '+' .. (_gold_count_of(inv, product) - (g.inv0[product] or 0))
      if order_list:get_order(id) then open = open + 1 end
   end
   local miss = {}
   for k, v in pairs(g.missing) do miss[#miss + 1] = k .. 'x' .. v end
   local ev = {}
   for k, v in pairs(g.ev) do ev[#ev + 1] = k .. '=' .. v end
   table.sort(ev)
   return { pickups = g.pickups, picked = g.picked, pick_aborts = g.pick_aborts, collects = g.collects,
            collect_true = g.collect_true, collect_false = g.collect_false, missing = table.concat(miss, ','),
            made = table.concat(made, ','), open_orders = open, gold0 = g.gold0, gold = inv:get_gold_count(),
            expected_gold = g.expected_gold or 0,
            queued = g.queued, carpenters = g.carpenters, max_level = g.max_level, events = table.concat(ev, ','),
            v1484 = (function()
               local ok, c = pcall(function() return _mod('patches.v1484_goldcount').counters end)
               return ok and type(c) == 'table' and string.format('orders=%d fixed_orders=%d fixed_rows=%d', c.orders, c.fixed_orders, c.fixed_rows) or 'absent'
            end)(),
            trace = table.concat(g.trace, ' | ') }
end

-- rest_start  injured rest census (tools/cells/restloop.ps1, Alviun 2026-11-30: do hearthlings lie down and get up over
--             and over, maybe injured ones?): ACE starts a combat job's rest below COMBAT_REST_WHEN_INJURED_PERCENTAGE
--             (0.9, rest_when_injured_action.lua) and the rest effect stops at STOP_RESTING_PERCENTAGE (0.85,
--             ace_run_rest_effect_action.lua), so a soldier between the two may lie down and get up at once, again and
--             again. Sets up to 3 combat and 2 other citizens of player_1 to arg.pct of their health and counts every
--             rest effect run per citizen with its length in game seconds
-- rest_read   the counts so far
local function rest_start(arg)
   if fx.rest then return { already = 1 } end
   local pct = type(arg) == 'table' and tonumber(arg.pct) or 0.87
   local r = { who = {}, order = {} }
   fx.rest = r
   local combat, other = 0, 0
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      local j = c:is_valid() and c:get_component('stonehearth:job')
      local info = j and j:get_job_info()
      local er = c:is_valid() and c:get_component('stonehearth:expendable_resources')
      local inc = c:is_valid() and c:get_component('stonehearth:incapacitation')
      if info and er and radiant.entities.get_world_grid_location(c) and not (inc and inc.is_incapacitated and inc:is_incapacitated()) then
         local is_combat = info:is_combat_job() and true or false
         if (is_combat and combat < 3) or (not is_combat and other < 2) then
            if is_combat then combat = combat + 1 else other = other + 1 end
            local max = er:get_max_value('health')
            er:set_value('health', max * pct)
            r.who[c:get_id()] = { e = c, job = j:get_job_uri(), combat = is_combat, runs = 0, short = 0, game_s = 0, early = 0, ends = {} }
            r.order[#r.order + 1] = c:get_id()
         end
      end
   end
   local RRE = radiant.mods.require('stonehearth.ai.actions.health.run_rest_effect_action')
   assert(type(RRE) == 'table' and type(RRE.run) == 'function', 'RunRestEffect.run missing')
   local orig = RRE.run
   rawset(RRE, 'run', function(self, ai, entity, args, ...)
      local w = entity and r.who[entity:get_id()]
      local t0 = stonehearth.calendar:get_elapsed_time()
      local res = orig(self, ai, entity, args, ...)
      if w then
         local dt = stonehearth.calendar:get_elapsed_time() - t0
         w.runs = w.runs + 1
         w.game_s = w.game_s + dt
         if dt < 60 then w.short = w.short + 1 end
         -- a run that ends below the job's own start threshold leaves the citizen to lie down again
         local hp = entity:is_valid() and radiant.entities.get_health_percentage(entity) or -1
         local H = stonehearth.constants.health
         local start = w.combat and H.COMBAT_REST_WHEN_INJURED_PERCENTAGE or H.REST_WHEN_INJURED_PERCENTAGE
         if hp < start - 1e-9 then w.early = w.early + 1 end
         if #w.ends < 6 then w.ends[#w.ends + 1] = string.format('%.2f@%ds', hp, math.floor(dt)) end
      end
      return res
   end)
   return { combat = combat, other = other, pct = pct,
            stop = stonehearth.constants.health.STOP_RESTING_PERCENTAGE,
            start_combat = stonehearth.constants.health.COMBAT_REST_WHEN_INJURED_PERCENTAGE,
            start_other = stonehearth.constants.health.REST_WHEN_INJURED_PERCENTAGE }
end
local function rest_read()
   local r = assert(fx.rest, 'rest_start first')
   local parts, cruns, cshort, oruns, cearly = {}, 0, 0, 0, 0
   for _, id in ipairs(r.order) do
      local w = r.who[id]
      local hp = w.e:is_valid() and radiant.entities.get_health_percentage(w.e) or -1
      parts[#parts + 1] = string.format('%d:%s:%s:hp=%.2f:runs=%d:short=%d:early=%d:rest_s=%d:ends=%s', id, (w.job:gsub('^.*:', '')), w.combat and 'combat' or 'other', hp, w.runs, w.short, w.early, math.floor(w.game_s), table.concat(w.ends, '/'))
      if w.combat then cruns = cruns + w.runs; cshort = cshort + w.short; cearly = cearly + w.early else oruns = oruns + w.runs end
   end
   local ok85, c85 = pcall(function() return _mod('patches.v1485_restband').counters end)
   return { combat_runs = cruns, combat_short = cshort, combat_early = cearly, other_runs = oruns, who = table.concat(parts, ' ; '),
            v1485 = ok85 and type(c85) == 'table' and string.format('calls=%d held=%d', c85.calls, c85.held) or 'absent' }
end

-- alarms      V-1420 (tools/cells/v1420.ps1): the calendar's alarms as they stand, read only (the future heap and the
--             past list, alive and dead), V-1420's and V-952's counters when they are installed, and the calls of ACE's
--             GoToSleep:_rethink for a task that is not thinking (_bedtime_start nil: its alarms and listener are gone),
--             counted by a recorder on the live _rethink from the first read on; ACE's own alarms never make one
local _stray = { n = 0, on = false }
local function alarms()
   local cal = stonehearth.calendar
   local f = radiant.mods.load_script('stonehearth:actions:goto_sleep')
   local GS = type(f) == 'table' and rawget(f, '_base_action')
   if GS and not _stray.on then
      _stray.on = true
      local old = GS._rethink
      GS._rethink = function(self, ...)
         if rawget(self, '_bedtime_start') == nil then _stray.n = _stray.n + 1 end
         return old(self, ...)
      end
   end
   local out = { future = 0, future_dead = 0, past = 0, past_dead = 0, installed = 0, stray = _stray.n,
                 game_s = math.floor(cal:get_elapsed_time()), sod = cal._sv.seconds_today }
   local h = cal._sv._future_alarms
   for i = 1, (h and h.size or 0) do
      local a = h._heap[i] and h._heap[i].data
      if type(a) == 'table' then
         out.future = out.future + 1
         if a:is_dead() then out.future_dead = out.future_dead + 1 end
      end
   end
   for _, a in ipairs(cal._sv._past_alarms or {}) do
      if type(a) == 'table' then
         out.past = out.past + 1
         if a:is_dead() then out.past_dead = out.past_dead + 1 end
      end
   end
   out.installed = (GS and rawget(GS, '_aoc_v1420_installed') == true) and 1 or 0
   local ok, V = pcall(function() local m = require('patches.v1420_sleep_alarms'); return m end)
   if ok and type(V) == 'table' and V.counters then
      for k, v in pairs(V.counters) do out['v1420_' .. k] = v end
   end
   local ok2, S = pcall(function() local m = require('patches.v952_sleepcensus'); return m end)
   if ok2 and type(S) == 'table' and S.counters then
      for _, k in ipairs({ 'sleeps', 'slept', 'desired', 'short', 'ground', 'ready_to_bed' }) do out['sleep_' .. k] = S.counters[k] end
   end
   return out
end

-- counters    a module's counters table as numbers ('patches.<name>'): fix cells read what a fix did in the town
local function counters(arg)
   local name = type(arg) == 'table' and tostring(arg.module) or ''
   assert(name:match('^patches%.[%w_]+$'), 'module must be patches.<name>')
   local c = _mod(name).counters
   assert(type(c) == 'table', name .. ' has no counters')
   local parts = {}
   for k, v in pairs(c) do if type(v) == 'number' then parts[#parts + 1] = k .. '=' .. v end end
   table.sort(parts)
   local out = { text = table.concat(parts, ' ') }
   for k, v in pairs(c) do if type(v) == 'number' then out['c_' .. k] = v end end
   return out
end

-- live_set    the flip bench (tools/cells/flipbench.ps1): sets every registered live switch (lib/live_switch.lua), or the
--             keys in arg.keys, to arg.on, holds them from the config while arg.hold is true, and answers the game time
--             at the switch
-- live_state  the registered keys and their state
local function live_set(arg)
   local LS = require 'lib.live_switch'
   arg = type(arg) == 'table' and arg or {}
   local want = {}
   if type(arg.keys) == 'table' then for _, k in ipairs(arg.keys) do want[k] = true end end
   if arg.hold ~= nil then LS.hold(arg.hold == true) end
   -- the bench's sampler stops on this row (load_sampler.py --stop-pattern)
   if arg.hold == false then pcall(function() require('lib.quiet_log').wrap(radiant.log.create_logger('flipbench')):always('AOC FLIPBENCH END') end) end
   local n, names = 0, {}
   if arg.on ~= nil then
      for _, row in ipairs(LS.keys()) do
         if next(want) == nil or want[row.key] then
            if LS.set(row.key, arg.on == true) then n = n + 1; names[#names + 1] = row.key end
         end
      end
   end
   return { set = n, keys = table.concat(names, ','), game_s = stonehearth.calendar:get_elapsed_time() }
end
local function live_state()
   local LS = require 'lib.live_switch'
   local parts = {}
   for _, row in ipairs(LS.keys()) do parts[#parts + 1] = row.key .. '=' .. tostring(row.on) end
   -- 'count', not 'n': the reply encoder reads a field n as an array length
   return { keys = table.concat(parts, ','), count = #parts, game_s = stonehearth.calendar:get_elapsed_time() }
end

-- merch_start  merchant selection census (tools/cells/ipfcensus.ps1):
--              every PlayerMercantile:_get_merchants_to_spawn and _get_available_category_merchants call, its caller and
--              the merchants it chose
-- merch_read   the calls so far and V-1284's counters since the boot (selections made before the census started)
local function merch_start()
   local PMC = radiant.mods.require('stonehearth_ace.services.server.mercantile.player_mercantile_controller')
   assert(type(PMC) == 'table' and type(PMC._get_merchants_to_spawn) == 'function', 'PlayerMercantile missing')
   if fx.merch then return { already = 1 } end
   local f = { sel = 0, cat = 0, callers = {}, chosen = {}, t0 = stonehearth.calendar:get_elapsed_time() }
   fx.merch = f
   local osel, ocat = PMC._get_merchants_to_spawn, PMC._get_available_category_merchants
   rawset(PMC, '_get_merchants_to_spawn', function(self, num, ...)
      f.sel = f.sel + 1
      local tb = debug.traceback('', 2):gsub('\n%s*', ' < ')
      f.callers[tb:sub(1, 300)] = (f.callers[tb:sub(1, 300)] or 0) + 1
      local list = osel(self, num, ...)
      local names = {}
      for _, m in ipairs(type(list) == 'table' and list or {}) do names[#names + 1] = tostring(type(m) == 'table' and m.key or m) end
      f.chosen[#f.chosen + 1] = string.format('%s:n=%s:[%s]', tostring(self._sv and self._sv.player_id), tostring(num), table.concat(names, ','))
      return list
   end)
   rawset(PMC, '_get_available_category_merchants', function(self, ...)
      f.cat = f.cat + 1
      return ocat(self, ...)
   end)
   return { started = 1 }
end
local function merch_read()
   local f = assert(fx.merch, 'merch_start first')
   local callers = {}
   for tb, n in pairs(f.callers) do callers[#callers + 1] = n .. 'x ' .. (tb:gsub('[|;]', '_')) end
   local c = _mod('patches.v1284_merch').state()
   local cal = stonehearth.calendar:get_time_and_date()
   return { selections = f.sel, category_lists = f.cat, chosen = table.concat(f.chosen, '; '), callers = table.concat(callers, ' || '),
            boot_selections = c.selections,
            game_s = math.floor(stonehearth.calendar:get_elapsed_time() - f.t0),
            clock = string.format('d%s %02d:%02d', tostring(cal.day), cal.hour or 0, cal.minute or 0) }
end

-- v1472_read  V-1472's counters (tools/cells/v1472.ps1) and the lease components in the live town (all, empty)
local function v1472_read()
   local V = _mod('patches.v1472_emptylease')
   local c = V.counters
   local n, empty = _lease_census()
   local LC = radiant.mods.require('stonehearth.components.lease.lease_component')
   return { noted = c.noted, removed = c.removed, kept = c.kept, gone = c.gone, failed = c.failed, mp = c.mp, passes = c.passes,
            delivered = c.delivered, lease_components = n, lease_empty = empty,
            installed = (type(LC) == 'table' and rawget(LC, '_aoc_v1472_installed') == true) and 1 or 0 }
end

-- equip_start  V-454 (tools/cells/v454.ps1): puts a helmet whose value is negative in the current season on up to
--              arg.n (default 3) workers of player_1 (ACE's sunstroke field-work hat in winter, autumn and spring, the
--              freezing one in summer: ilevel 1 / 2 with -3 for those seasons, equipment_piece get_value < 0). The
--              fix judges it at the next think after the equipment change and run takes it off; the control
--              (v454_fix=false) keeps it: ACE's own check waits for a 2h+20m interval that the think's restarts reset
-- equip_read   per worker: still wearing it, its value now; V-454's counters
local function equip_start(arg)
   if fx.equip then return { already = 1 } end
   local season = stonehearth.seasons:get_current_season()
   local sid = season and season.id or 'none'
   local uri = (sid == 'summer') and 'stonehearth_ace:field_work:outfit:freezing' or 'stonehearth_ace:field_work:outfit:sunstroke'
   local want = type(arg) == 'table' and tonumber(arg.n) or 3
   local r = { uri = uri, season = sid, who = {}, order = {}, values = {} }
   fx.equip = r
   local ok54, c54 = pcall(function() return _mod('patches.v454_unequipcheck').counters end)
   r.found0 = (ok54 and type(c54) == 'table') and c54.found or -1
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if #r.order >= want then break end
      local eq = c:is_valid() and c:get_component('stonehearth:equipment')
      local j = c:is_valid() and c:get_component('stonehearth:job')
      if eq and j and j:get_job_uri() == 'stonehearth:jobs:worker' and radiant.entities.get_world_grid_location(c) then
         eq:equip_item(uri)
         local item = eq:get_item_in_slot('helmet')
         if item and item:get_uri() == uri then
            local v = item:get_component('stonehearth:equipment_piece'):get_value(j)
            r.who[c:get_id()] = { e = c, item_id = item:get_id(), value = v }
            r.order[#r.order + 1] = c:get_id()
            r.values[#r.values + 1] = string.format('%.2f', v or 0)
         end
      end
   end
   return { season = sid, uri = uri, equipped = #r.order, values = table.concat(r.values, ','),
            negative = (function() local k = 0; for _, id in ipairs(r.order) do if (r.who[id].value or 0) < 0 then k = k + 1 end end; return k end)() }
end

local function equip_read()
   local r = assert(fx.equip, 'equip_start first')
   local wearing, removed, parts = 0, 0, {}
   for _, id in ipairs(r.order) do
      local w = r.who[id]
      local eq = w.e:is_valid() and w.e:get_component('stonehearth:equipment')
      local cur = eq and eq:get_item_in_slot('helmet')
      local on = cur ~= nil and cur:is_valid() and cur:get_id() == w.item_id
      if on then wearing = wearing + 1 else removed = removed + 1 end
      parts[#parts + 1] = string.format('%d:%s', id, on and 'wearing' or 'removed')
   end
   local ok54, c54 = pcall(function() return _mod('patches.v454_unequipcheck').counters end)
   local has = ok54 and type(c54) == 'table'
   local CU = radiant.mods.require('stonehearth_ace.ai.actions.consider_unequipping_action')
   return { equipped = #r.order, wearing = wearing, removed = removed, who = table.concat(parts, ' '),
            installed = (type(CU) == 'table' and rawget(CU, '_aoc_v454_installed') == true) and 1 or 0,
            found_delta = has and (c54.found - r.found0) or -1,
            v454 = has and string.format('starts=%d checks=%d clean=%d found=%d skipped=%d watched=%d seasons=%d', c54.starts,
               c54.checks, c54.clean, c54.found, c54.skipped, c54.watched, c54.seasons) or 'absent' }
end

-- skycheck    V-1482 (tools/cells/perfseen2.ps1): runs every player_1 farm field's own _check_sky_visibility once (the
--             three-hourly check, ACE ace_farmer_field_component.lua:823-839) and returns the fields and V-1482's counters
local function skycheck()
   local fields, rows = 0, 0
   local c0 = _mod('patches.v1482_skyrays').counters
   local calls0 = c0.calls
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local comp = e:is_valid() and e:get_player_id() == 'player_1' and e:get_component('stonehearth:farmer_field')
      if comp and type(comp._check_sky_visibility) == 'function' then
         fields = fields + 1
         local size = comp._sv and comp._sv.size
         rows = rows + (size and size.y or 0)
         comp:_check_sky_visibility()
      end
   end
   local c = _mod('patches.v1482_skyrays').counters
   return { fields = fields, rows = rows, calls = c.calls - calls0, rays_reused = c.rays_reused, builds = c.builds, uncached = c.uncached }
end

-- bump_probe  V-1470 (tools/cells/perfseen2.ps1): a disposable oak log placed 2 blocks from a citizen of player_1 is
--             pushed loose by the physics service's own _bump_to_standable_location; returns where it was and where it
--             went, and V-1470's counters; the log is destroyed
local function bump_probe()
   local who
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c:is_valid() and radiant.entities.get_world_grid_location(c) then who = c; break end
   end
   assert(who, 'no citizen in the world')
   local at = radiant.entities.get_world_grid_location(who) + Point3(2, 0, 0)
   local log_e = radiant.entities.create_entity('stonehearth:resources:wood:oak_log')
   radiant.terrain.place_entity_at_exact_location(log_e, at)
   local before = radiant.entities.get_world_location(log_e)
   local c0 = _mod('patches.v1470_bumpindex').counters.calls
   local ok, err = pcall(function() stonehearth.physics:_bump_to_standable_location(log_e) end)
   local after = radiant.entities.get_world_location(log_e)
   radiant.entities.destroy_entity(log_e)
   local c = _mod('patches.v1470_bumpindex').counters
   return { ok_n = ok and 1 or 0, err = ok and '' or tostring(err), before = tostring(before), after = tostring(after),
            calls = c.calls - c0, tables_saved = c.tables_saved }
end

-- grasspar    V-1492 (tools/cells/perfseen3.ps1): on every player_1 pasture, ACE's own _find_grass_spawn_points (the
--             pinned original V-1492 keeps) and V-1492's replica at the same instant: the same points in the same order
local function grasspar()
   local V = _mod('patches.v1492_grassslice')
   assert(type(V.orig) == 'function', 'v1492 not installed')
   local pastures, same, points, diff = 0, 0, 0, ''
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      local comp = e:is_valid() and e:get_player_id() == 'player_1' and e:get_component('stonehearth:shepherd_pasture')
      if comp and radiant.entities.get_world_grid_location(e) then
         pastures = pastures + 1
         local a, b = V.orig(comp), V._replica(comp)
         local sa, sb = {}, {}
         for i, p in ipairs(a) do sa[i] = tostring(p) end
         for i, p in ipairs(b) do sb[i] = tostring(p) end
         local ta, tb = table.concat(sa, ';'), table.concat(sb, ';')
         points = points + #a
         if ta == tb then same = same + 1 elseif diff == '' then diff = tostring(e:get_id()) .. ': ' .. ta:sub(1, 80) .. ' || ' .. tb:sub(1, 80) end
         comp:_find_grass_spawn_points()   -- the live wrapper on the real path (counted)
      end
   end
   local c = V.counters
   return { pastures = pastures, same = same, points = points, diff = diff, calls = c.calls, queries_saved = c.queries_saved }
end

-- vinebump   V-1347 (tools/cells/vineseen.ps1): up to 20 vines with faces lower their growth budget by one through the
--             component's own set_num_growths_remaining (what try_grow does; the drawn faces stay), so each client
--             renderer gets a datastore update that draws the same faces; a disposable session, never saved
local function vinebump()
   local n, faces = 0, 0
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if n >= 20 then break end
      local v = e:is_valid() and e:get_component('stonehearth_ace:vine')
      if v and type(v.set_num_growths_remaining) == 'function' then
         local sv = v._sv
         if sv and type(sv.render_directions) == 'table' and next(sv.render_directions) then faces = faces + 1 end
         local left = tonumber(sv and sv.num_growths_remaining) or 1
         v:set_num_growths_remaining(math.max(0, left - 1))
         n = n + 1
      end
   end
   return { vines = n, with_faces = faces }
end

-- presence_box  V-140 (tools/cells/v140mp.ps1): a player's presence (arg.player, default player_1) gets a box selection as
--               set_xz_selection_command stores it (region {min, max}, Region2, no tool)
-- presence_cam  one camera move of that player as set_camera_state_command stores it (arg.i: a step)
local function presence_box(arg)
   local pid = (type(arg) == 'table' and arg.player) or 'player_1'
   local at = nil
   for _, c in stonehearth.population:get_population(pid):get_citizens():each() do
      at = c:is_valid() and radiant.entities.get_world_grid_location(c)
      if at then break end
   end
   at = at or Point3(0, 0, 0)
   stonehearth.presence:update_presence_for_player(pid, { region = { min = { x = at.x, y = at.y, z = at.z }, max = { x = at.x + 4, y = at.y + 1, z = at.z + 3 } },
      region_type = 'Region2', tool_type = '' })
   return { ok_n = 1, player = pid }
end
local function presence_cam(arg)
   local i = type(arg) == 'table' and tonumber(arg.i) or 1
   local pid = (type(arg) == 'table' and arg.player) or 'player_1'
   stonehearth.presence:update_presence_for_player(pid, { camera_position = Point3(10 + i, 60, 10 + i) })
   return { ok_n = 1 }
end

function CELL.drive(cmd, arg)
   if cmd == 'v1472_read' then return v1472_read() end
   if cmd == 'ipf_start' then return ipf_start() end
   if cmd == 'ipf_read' then return ipf_read() end
   if cmd == 'merch_start' then return merch_start() end
   if cmd == 'live_set' then return live_set(type(arg) == 'table' and arg or nil) end
   if cmd == 'counters' then return counters(type(arg) == 'table' and arg or nil) end
   if cmd == 'alarms' then return alarms() end
   if cmd == 'ladders' then
      local ok, C = pcall(function() local m = require('patches.v1421_census'); return m end)
      if not ok or type(C) ~= 'table' or not C.read then return { err = 'census not loaded' } end
      return C.read()
   end
   if cmd == 'live_state' then return live_state() end
   if cmd == 'rest_start' then return rest_start(type(arg) == 'table' and arg or nil) end
   if cmd == 'rest_read' then return rest_read() end
   if cmd == 'equip_start' then return equip_start(type(arg) == 'table' and arg or nil) end
   if cmd == 'equip_read' then return equip_read() end
   if cmd == 'skycheck' then return skycheck() end
   if cmd == 'bump_probe' then return bump_probe() end
   if cmd == 'grasspar' then return grasspar() end
   if cmd == 'vinebump' then return vinebump() end
   if cmd == 'presence_box' then return presence_box(type(arg) == 'table' and arg or nil) end
   if cmd == 'presence_cam' then return presence_cam(type(arg) == 'table' and arg or nil) end
   if cmd == 'gold_start' then return gold_start(type(arg) == 'table' and arg or nil) end
   if cmd == 'gold_read' then return gold_read() end
   if cmd == 'ipf_cost' then return ipf_cost(type(arg) == 'table' and arg or nil) end
   if cmd == 'merch_read' then return merch_read() end
   if cmd == 'v1475_roll' then return v1475_roll(type(arg) == 'table' and arg or nil) end
   if cmd == 'v1475_count' then return v1475_count() end
   if cmd == 'v1421_read' then return v1421_read() end
   if cmd == 'add_citizens' then return add_citizens(type(arg) == 'table' and arg or nil) end
   if cmd == 'v1420diag_install' then return _mod('patches.v1420diag_cell').install_now() end
   if cmd == 'v1420diag_read' then
      local c = _mod('patches.v1420diag_cell').counters
      return { starts = c.starts, reused = c.reused, created = c.created, refused = c.refused, stray = c.stray,
               start_while_thinking = c.start_while_thinking, stop_while_idle = c.stop_while_idle }
   end
   if cmd == 'v1421_make' then return v1421_make(type(arg) == 'table' and arg or nil) end
   if cmd == 'lease_mem' then return lease_mem() end
   if cmd == 'lease_strip' then return lease_strip() end
   if cmd == 'v1474_read' then
      -- V-1474's counters (tools/cells/v1474.ps1): real collectors' drop-off registrations in the harness village
      local c = _mod('patches.v203_material').c1474 or {}
      local drop = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.register_building_material_drop_off')
      return { think = c.think or -1, start = c.start or -1, stock = c.stock or -1, mp = c.mp or -1, delivered = c.delivered or -1,
               installed = (type(drop) == 'table' and rawget(drop, '_aoc_v1474') == true) and 1 or 0 }
   end
   if cmd == 'g87_start' then return g87_start() end
   if cmd == 'g87_read' then return g87_read() end
   if cmd == 'craftchain' then return craftchain() end
   if cmd == 'trader_offers' then return trader_offers() end
   if cmd == 'pasture_any' then return pasture_any() end
   if cmd == 'pasture_setup' then return pasture_setup() end
   if cmd == 'pasture_cleanup' then return pasture_cleanup() end
   if cmd == 'citizens_n' then return citizens_n(type(arg) == 'table' and arg or nil) end
   if cmd == 'ds_setup' then return ds_setup() end
   if cmd == 'ds_push' then return ds_push(type(arg) == 'table' and arg or nil) end
   if cmd == 'ds_cleanup' then return ds_cleanup() end
   if cmd == 'turkey' then return turkey() end
   if cmd == 'levels' then return levels(type(arg) == 'table' and arg or nil) end
   if cmd == 'levels_read' then return levels_read() end
   if cmd == 'census_start' then return census_start() end
   if cmd == 'census_read' then return census_read() end
   if cmd == 'aggro_spawn' then return aggro_spawn() end
   if cmd == 'aggro_read' then return aggro_read(type(arg) == 'table' and arg or nil) end
   if cmd == 'restock_setup' then return restock_setup() end
   if cmd == 'restock_read' then return restock_read() end
   if cmd == 'restock_cleanup' then return restock_cleanup() end
   if cmd == 'taskmsg' then return taskmsg() end
   if cmd == 'diagworld' then return diagworld() end
   if cmd == 'reembark_spawn' then return reembark_spawn() end
   if cmd == 'reembark_state' then return reembark_state() end
   if cmd == 'reembark_cleanup' then return reembark_cleanup() end
   if cmd == 'splitbfs' then return splitbfs() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8bc01c37
