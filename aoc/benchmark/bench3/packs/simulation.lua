--[[
   Benchmark v3 simulation pack (server VM only). Fixed-work scenarios over the simulation subsystems: hydrology and
   the ACE water-signal service, the ACE mechanical power network, build2 plans, effect tracks, calendar and realtime
   timers, buffs and attribute recomputation, craft orders, farm fields and the player score.

   Every scenario
     - builds its fixture at fixed coordinates of benchmark:world:bench3 (flat 128x128, town at 0,0) in setup, from
       fixed tables or ctx.rng streams; the game RNG is never an input;
     - starts and ends every rep in the same state, so the work and the fingerprint repeat exactly; fingerprints hold
       outcomes only (no entity ids, bids, order ids or game time);
     - destroys everything it made in teardown and asserts that none of it is left; a setup that fails part-way tears
       down what it built before rethrowing (the core skips teardown when setup throws).

   Water: the water-tight region follows terrain edits only at the end of a game loop (hydrology_service.lua:41-43), so
   a pit dug inside this RPC would still read as solid for every rep. Nothing is dug: each body sits inside solid ground
   below the surface. Every block around it is solid, as around a pond in a pit dug one loop earlier, so the in-layer
   add/remove path, the edge-region test (ace_water_component.lua:758-779) and the signal intersections take the same
   branches; the only difference is the wetting layer (solid under the top layer here), which no measured path reads.
   Pulses are dyadic fractions of a layer and never cross a layer, so heights return exactly to their start.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local PLAYER = 'player_1'
local TRANSIENT = 'stonehearth:object:transient'

---------------------------------------------------------------------------------------------------------------------
-- shared helpers

local function noop() end

local function valid(e)
   return e ~= nil and e:is_valid()
end

local function destroy(e)
   if valid(e) then radiant.entities.destroy_entity(e) end
   return not valid(e)
end

local function copy(v)
   if type(v) ~= 'table' then return v end
   local c = {}
   for k, x in pairs(v) do c[k] = copy(x) end
   return c
end

local function sorted_keys(t)
   local keys = {}
   for k in pairs(t) do keys[#keys + 1] = k end
   table.sort(keys)
   return keys
end

-- Runs build(st); on an error it tears down whatever st already holds and rethrows.
local function guarded(st, build, teardown)
   local ok, err = pcall(build, st)
   if not ok then
      pcall(teardown, st)
      error(err, 0)
   end
   return st
end

-- y of the first open block above the terrain at (x, z)
local function ground(x, z)
   local p = radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
   assert(p, 'no terrain at ' .. x .. ',' .. z)
   return p.y
end

-- The w x l footprint and its one-block rim are flat at one height, solid `depth` blocks down, and hold no water.
local function solid_site(x0, z0, w, l, depth)
   local y0 = ground(x0, z0)
   local wt = stonehearth.hydrology:get_water_tight_region()
   for x = x0 - 1, x0 + w do
      for z = z0 - 1, z0 + l do
         assert(ground(x, z) == y0, 'site not flat at ' .. x .. ',' .. z)
         for k = 1, depth do
            assert(wt:contains(Point3(x, y0 - k, z)), 'site not solid at ' .. x .. ',' .. (y0 - k) .. ',' .. z)
         end
      end
   end
   local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(x0 - 2, y0 - depth - 1, z0 - 2), Point3(x0 + w + 2, y0 + 3, z0 + l + 2)))
   for _, e in pairs(near or {}) do
      assert(not e:get_component('stonehearth:water'), 'water already at the site')
   end
   return y0
end

local function make_holder(p, debug_text)
   local e = radiant.entities.create_entity(TRANSIENT, { debug_text = debug_text })
   radiant.terrain.place_entity_at_exact_location(e, p)
   return e
end

-- A water signal on a transient holder at p: a w x 3 x l box with the given monitor types and a counting callback.
local function make_signal(p, w, l, types, hits)
   local e = make_holder(p, 'aoc bench3 water signal')
   local comp = e:add_component('stonehearth_ace:water_signal')
   local s = comp:set_signal('bench3', Region3(Cube3(Point3(0, 0, 0), Point3(w, 3, l))), types, function()
      hits.count = hits.count + 1
   end)
   return { e = e, s = s, id = s:get_id() }
end

local function pending_water(svc, ids)
   for i = 1, #ids do
      local id = ids[i]
      if svc._changed_waters[id] ~= nil or svc._changed_water_volumes[id] ~= nil then return true end
   end
   return false
end

-- Ticks the live water-signal service until no body in `ids` has a pending change (bounded by its update frequency,
-- as v408_cell drives it).
local function drive_signals(svc, ids)
   local limit = (tonumber(svc._update_frequency) or 1) + 1
   local ticks = 0
   while ticks < limit and pending_water(svc, ids) do
      svc:_on_tick()
      ticks = ticks + 1
   end
   return ticks
end

local function body_ids(bodies)
   local ids = {}
   for _, b in ipairs(bodies) do
      if valid(b) then ids[#ids + 1] = b:get_id() end
   end
   return ids
end

-- Signals first, then the bodies, then the service tick the next hydrology tick would run (the v408_cell teardown order).
local function teardown_water(st)
   local hs, svc = stonehearth.hydrology, stonehearth_ace.water_signal
   local ids = body_ids(st.bodies)
   drive_signals(svc, ids)
   local sig_ids = {}
   for _, s in ipairs(st.sigs) do
      sig_ids[#sig_ids + 1] = s.id
      destroy(s.e)
   end
   for _, b in ipairs(st.bodies) do
      if valid(b) then hs:destroy_water_body(b) end
   end
   drive_signals(svc, ids)
   local left = 0
   local bodies = hs:get_water_bodies()
   for _, id in ipairs(ids) do
      if bodies[id] ~= nil then left = left + 1 end
   end
   for _, b in ipairs(st.bodies) do
      if valid(b) then left = left + 1 end
   end
   for _, id in ipairs(sig_ids) do
      if svc._signals[id] ~= nil then left = left + 1 end
   end
   for _, s in ipairs(st.sigs) do
      if valid(s.e) then left = left + 1 end
   end
   assert(left == 0, 'water fixture left behind: ' .. left)
end

---------------------------------------------------------------------------------------------------------------------
-- water: in-layer pumped pulses through hydrology add/remove_water, the signal service ticked after each pulse

local PULSE = { x = -48, z = -48, w = 6, l = 6, up = 12, h0 = 1.25 }

local function register_water_pulse(Core)
   local vol = PULSE.w * PULSE.l / 32   -- exactly 1/32 of a layer per pulse
   Core.register({
      name = 'sim_water_pulse', group = 'water', ops = 2 * PULSE.up,
      setup = function()
         local st = { bodies = {}, sigs = {}, trace = {}, hits = { count = 0 } }
         return guarded(st, function()
            local x0, z0, w, l = PULSE.x, PULSE.z, PULSE.w, PULSE.l
            local y0 = solid_site(x0, z0, w, l, 4)
            st.y0 = y0
            local water = stonehearth.hydrology:create_water_body_with_region(
               Region3(Cube3(Point3(x0, y0 - 3, z0), Point3(x0 + w, y0 - 1, z0 + l))), PULSE.h0)
            st.bodies[1] = water
            st.wc = water:get_component('stonehearth:water')
            local base = Point3(x0, y0 - 3, z0)
            st.sigs[1] = make_signal(base, 2, 2, { 'water_volume' }, st.hits)
            st.sigs[2] = make_signal(base, w, l, { 'water_volume' }, st.hits)
            st.sigs[3] = make_signal(Point3(x0 + 3, y0 - 3, z0), 3, l, { 'water_volume', 'water_surface_level', 'water_exists' }, st.hits)
            st.ids = body_ids(st.bodies)
            drive_signals(stonehearth_ace.water_signal, st.ids)
            assert(st.wc:get_height() == PULSE.h0, 'unexpected start height ' .. tostring(st.wc:get_height()))
         end, teardown_water)
      end,
      rep = function(st)
         local hs, svc, water, ids, trace = stonehearth.hydrology, stonehearth_ace.water_signal, st.bodies[1], st.ids, st.trace
         local f, g, h = st.sigs[1].s, st.sigs[2].s, st.sigs[3].s
         st.hits.count = 0
         for i = 1, 2 * PULSE.up do
            if i <= PULSE.up then hs:add_water(vol, nil, water) else hs:remove_water(vol, nil, water) end
            drive_signals(svc, ids)
            trace[i] = { f:get_water_volume(), g:get_water_volume(), h:get_water_volume(), (h:get_water_surface_level() or 0) - st.y0 }
         end
         assert(st.wc:get_height() == PULSE.h0, 'height did not return to its start')
      end,
      check = function(st)
         return Core.fingerprint({ t = st.trace, h = st.wc:get_height(), hits = st.hits.count })
      end,
      teardown = teardown_water,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- water: the full hydrology tick (ACE _on_tick and its tick event into the signal service) over four pumped pools

local POOLS = { x = -48, z = -30, n = 4, step = 6, w = 4, up = 8, h0 = 1.25 }

local function register_hydro_tick(Core)
   local vol = POOLS.w * POOLS.w / 16   -- exactly 1/16 of a layer per tick
   Core.register({
      name = 'sim_hydro_tick', group = 'water', ops = 2 * POOLS.up,
      setup = function()
         local st = { bodies = {}, sigs = {}, wcs = {}, trace = {}, hits = { count = 0 } }
         return guarded(st, function()
            local w = POOLS.w
            local y0 = solid_site(POOLS.x, POOLS.z, (POOLS.n - 1) * POOLS.step + w, w, 4)
            for k = 1, POOLS.n do
               local x = POOLS.x + (k - 1) * POOLS.step
               local b = stonehearth.hydrology:create_water_body_with_region(
                  Region3(Cube3(Point3(x, y0 - 3, POOLS.z), Point3(x + w, y0 - 1, POOLS.z + w))), POOLS.h0)
               st.bodies[k] = b
               st.wcs[k] = b:get_component('stonehearth:water')
               st.sigs[k] = make_signal(Point3(x, y0 - 3, POOLS.z), w, w, { 'water_volume' }, st.hits)
            end
            st.ids = body_ids(st.bodies)
            drive_signals(stonehearth_ace.water_signal, st.ids)
         end, teardown_water)
      end,
      rep = function(st)
         local hs, bodies, wcs, trace = stonehearth.hydrology, st.bodies, st.wcs, st.trace
         st.hits.count = 0
         for t = 1, 2 * POOLS.up do
            for k = 1, #bodies do
               if t <= POOLS.up then hs:add_water(vol, nil, bodies[k]) else hs:remove_water(vol, nil, bodies[k]) end
            end
            hs:_on_tick()
            local row = {}
            for k = 1, #wcs do row[k] = wcs[k]:get_height() end
            trace[t] = row
            if t == POOLS.up then
               -- volumes at the peak, after whatever the service's update frequency left pending
               drive_signals(stonehearth_ace.water_signal, st.ids)
               local peak = {}
               for k = 1, #st.sigs do peak[k] = st.sigs[k].s:get_water_volume() end
               st.peak = peak
            end
         end
         for k = 1, #wcs do
            assert(wcs[k]:get_height() == POOLS.h0, 'pool height did not return to its start')
         end
      end,
      check = function(st)
         return Core.fingerprint({ t = st.trace, peak = st.peak })
      end,
      teardown = teardown_water,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- mechanical: an ACE power network (mill, two axles, water wheel) driven through the wheel's own signal callback

local MECH_SITE = { x = -48, z = -8 }
local MECH_ORDER = { 'mill', 'axle2', 'axle1', 'wheel' }
-- the v536_cell layout; the axles and the wheel hang at the mill input's height, so they ignore gravity
local MECH_PLAN = {
   mill = { uri = 'stonehearth_ace:cook:mill_powered', dy = 0, dz = 0 },
   axle2 = { uri = 'stonehearth_ace:gizmos:axles:horizontal', dy = 1, dz = 1, conn = 'zlow', anchor = 'mill', anchor_conn = 'input' },
   axle1 = { uri = 'stonehearth_ace:gizmos:axles:horizontal', dy = 1, dz = 2, conn = 'zlow', anchor = 'axle2', anchor_conn = 'zhigh' },
   wheel = { uri = 'stonehearth_ace:gizmos:sources:water_wheel_wooden', dy = 1, dz = 4, conn = 'zlow', anchor = 'axle1', anchor_conn = 'zhigh' },
}
local MECH_SEQ = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0 }   -- ends at the settled state (0)
local ALL_PLAYERS = '_all_players_'   -- connection_service.lua:18; mechanical is not separated by player

-- The world box ACE computes for one of an entity's connectors (connection_component.lua, player_connections.lua:1014).
local function world_box(e, conn_name)
   local data = radiant.entities.get_component_data(e, 'stonehearth_ace:connection')
   local c = data and data.mechanical and data.mechanical.connectors and data.mechanical.connectors[conn_name]
   assert(c and c.region, 'no mechanical connector ' .. tostring(conn_name))
   local r = Region3()
   r:load(c.region)
   return radiant.entities.local_to_world(r, e):get_bounds()
end

local function same_box(a, b)
   return a.min.x == b.min.x and a.min.y == b.min.y and a.min.z == b.min.z and a.max.x == b.max.x and a.max.y == b.max.y
      and a.max.z == b.max.z
end

-- Places e at its nominal spot; when its connector box is off its anchor's by a whole offset, moves it by that offset.
local function place_aligned(e, at, conn, anchor, anchor_conn)
   radiant.terrain.place_entity_at_exact_location(e, at, { force_iconic = false })
   if not conn then return end
   local target, mine = world_box(anchor, anchor_conn), world_box(e, conn)
   local dx, dy, dz = target.min.x - mine.min.x, target.min.y - mine.min.y, target.min.z - mine.min.z
   if dx ~= 0 or dy ~= 0 or dz ~= 0 then
      assert(dx == math.floor(dx) and dy == math.floor(dy) and dz == math.floor(dz), 'fractional connector offset for ' .. conn)
      radiant.entities.move_to(e, Point3(at.x + dx, at.y + dy, at.z + dz))
      mine = world_box(e, conn)
   end
   assert(same_box(target, mine), 'connector ' .. conn .. ' does not meet ' .. anchor_conn)
end

-- The network that holds every fixture entity.
local function mech_network(ms, ents)
   for nid in pairs(ms._networks_by_entity[ents.wheel:get_id()] or {}) do
      local net = ms._networks[nid]
      if net then
         local all = true
         for _, key in ipairs(MECH_ORDER) do
            if not net.entities[ents[key]:get_id()] then all = false end
         end
         if all then return net end
      end
   end
   return nil
end

local function teardown_mech(st)
   local ms = stonehearth_ace.mechanical
   for i = #MECH_ORDER, 1, -1 do destroy(st.ents[MECH_ORDER[i]]) end
   local left = 0
   for _, id in ipairs(st.ids) do
      for _, net in pairs(ms._networks) do
         if net.entities[id] then left = left + 1 end
      end
      if ms._entity_listeners[id] then left = left + 1 end
      -- ACE keeps the last members' rows when a graph disappears (_disable_network does not clear them); these rows
      -- name only fixture ids, so dropping them returns the service to its state before setup
      ms._networks_by_entity[id] = nil
   end
   for _, key in ipairs(MECH_ORDER) do
      if valid(st.ents[key]) then left = left + 1 end
   end
   assert(left == 0, 'mechanical fixture left behind: ' .. left)
end

local function register_mech_network(Core)
   Core.register({
      name = 'sim_mech_network', group = 'mechanical', ops = #MECH_SEQ,
      setup = function()
         local st = { ents = {}, ids = {}, trace = {} }
         return guarded(st, function()
            local ms, svc = stonehearth_ace.mechanical, stonehearth_ace.connection
            assert(ms and svc, 'ACE mechanical or connection service missing')
            local g = Point3(MECH_SITE.x, ground(MECH_SITE.x, MECH_SITE.z), MECH_SITE.z)
            for _, key in ipairs(MECH_ORDER) do
               local p = MECH_PLAN[key]
               assert(ground(g.x, g.z + p.dz) == g.y, key .. ' column not flat with the mill site')
               local e = radiant.entities.create_entity(p.uri, { owner = PLAYER, ignore_gravity = p.dy > 0 })
               st.ents[key] = e
               st.ids[#st.ids + 1] = e:get_id()
            end
            for _, key in ipairs(MECH_ORDER) do
               local p = MECH_PLAN[key]
               place_aligned(st.ents[key], Point3(g.x, g.y + p.dy, g.z + p.dz), p.conn, p.anchor and st.ents[p.anchor], p.anchor_conn)
            end
            -- join now: each entity's async transform trace would run the same update later (connection_service.lua:309-315)
            local apc = svc:get_player_connections(ALL_PLAYERS)
            for _, key in ipairs(MECH_ORDER) do
               local e = st.ents[key]
               svc:_perform_update(radiant.entities.get_player_id(e), nil, apc:update_entity(e:get_id()))
            end
            local net = mech_network(ms, st.ents)
            assert(net, 'the fixture chain did not join one mechanical network')
            st.nid = net.id
            st.ww = st.ents.wheel:get_component('stonehearth_ace:water_wheel')
            st.ws = st.ents.mill:get_component('stonehearth:workshop')
            assert(st.ww and st.ws, 'wheel or mill components missing')
            -- settle at the sequence's end state so every rep starts from it
            st.ww:_clockwise_changed({ waterfall_volume = { value = 0 } })
            ms:_update_network(st.nid)
         end, teardown_mech)
      end,
      rep = function(st)
         local ms, ww, ws, nid, trace = stonehearth_ace.mechanical, st.ww, st.ws, st.nid, st.trace
         for i = 1, #MECH_SEQ do
            ww:_clockwise_changed({ waterfall_volume = { value = MECH_SEQ[i] } })
            ms:_update_network(nid)
            local net = ms._networks[nid]
            assert(net, 'fixture network vanished')
            trace[i] = { net.produced, net.consumed, net.resistance, net.power_percentage, ws:get_crafting_time_modifier() }
         end
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_mech,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- build2: one 8x8 room plus peaked roof per rep through the mutation commands (village_setup.lua recipe), its cost
-- and blueprint census, then destroy_building (never build(): no plan job, no tasks)

local HOUSE = { x1 = -48, z1 = 12, x2 = -41, z2 = 19 }
local WALL_BRUSH = 'stonehearth:build:brushes:wall:wooden_wall'
local COLUMN_BRUSH = '#332B1F'
local FLOOR_BRUSH = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local ROOF_BRUSH = 'stonehearth:build:brushes:roof:wooden_peaked_roof'
local ROOF_OPTIONS = {   -- complete table: a partial one fails in _format_options (research/roof_building.md)
   gradient = { left = true, right = true },
   margin = { left = 1, right = 1, front = 1, back = 1 },
   y_offset = 0,
   slope = 1,
   max_height = 5,
   drop_walls = true,
}

local function teardown_build(st)
   local bs = stonehearth.building
   if st.live and bs:get_building(st.live) then bs:destroy_building(st.live) end
   assert(st.live == nil or bs:get_building(st.live) == nil, 'building left behind')
   st.live = nil
end

local function register_build2_plan(Core)
   Core.register({
      name = 'sim_build2_plan', group = 'build2', ops = 1,
      setup = function()
         local st = { trace = {} }
         return guarded(st, function()
            st.RoomData = require('stonehearth.lib.building.room_data')
            st.RoofData = require('stonehearth.lib.building.roof_data')
            st.mutation_utils = require('stonehearth.lib.building.mutation_utils')
            st.y = ground(HOUSE.x1, HOUSE.z1)
            for x = HOUSE.x1 - 2, HOUSE.x2 + 2, 2 do
               for z = HOUSE.z1 - 2, HOUSE.z2 + 2, 2 do
                  assert(ground(x, z) == st.y, 'house site not flat at ' .. x .. ',' .. z)
               end
            end
         end, teardown_build)
      end,
      rep = function(st)
         local bs, y = stonehearth.building, st.y
         local id = bs:_create_new_building(PLAYER)
         st.live = id
         bs:_begin_command(id)
         local room = st.RoomData.Make(id, bs:get_next_bid(), Point3(HOUSE.x1, y, HOUSE.z1), Point3(HOUSE.x2, y, HOUSE.z2),
            WALL_BRUSH, COLUMN_BRUSH, FLOOR_BRUSH, false)
         st.mutation_utils.create(room)
         bs:_commit_data(id)   -- the room's blueprints exist before the roof reads them for support
         bs:_end_command(id)
         bs:_begin_command(id)
         local roof = st.RoofData.Make(id, bs:get_next_bid(), Point3(HOUSE.x1, y + 7, HOUSE.z1), Point3(HOUSE.x2, y + 7, HOUSE.z2),
            copy(ROOF_OPTIONS), false, ROOF_BRUSH, WALL_BRUSH, COLUMN_BRUSH)
         st.mutation_utils.create(roof)
         bs:_commit_data(id)
         bs:_end_command(id)
         local bc = bs:get_building(id):get('stonehearth:build2:building')
         local resources, items = bc:get_costs()
         local blueprints = 0
         for _ in bc:get_blueprints():each() do blueprints = blueprints + 1 end
         bs:destroy_building(id)
         assert(bs:get_building(id) == nil, 'destroy_building left the building')
         st.live = nil
         st.trace = { resources = resources, items = items, blueprints = blueprints }
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_build,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- effects: start and stop effect tracks on transient entities (finish timers, looping tracks, trigger timers)

local FX = { x = 20, z = -48, n = 32 }
local FX_NAMES = {
   'stonehearth:effects:level_up',             -- cubemitters + sound, finish timer
   'stonehearth:effects:candle_single',        -- looping cubemitters + light, no finish timer
   'stonehearth:effects:fursplosion_effect',   -- cubemitters + a trigger_effect track timer
   'stonehearth:effects:hit_sparks:hit_effect',
}

local function teardown_holders(st)
   local left = 0
   for _, e in ipairs(st.ents) do
      if not destroy(e) then left = left + 1 end
   end
   assert(left == 0, 'entities left behind: ' .. left)
end

local function register_effects(Core)
   Core.register({
      name = 'sim_effects', group = 'effects', ops = FX.n * #FX_NAMES,
      setup = function()
         local st = { ents = {}, handles = {}, trace = {} }
         return guarded(st, function()
            for i = 0, FX.n - 1 do
               local x, z = FX.x + 2 * (i % 4), FX.z + 2 * math.floor(i / 4)
               st.ents[#st.ents + 1] = make_holder(Point3(x, ground(x, z), z), 'aoc bench3 effects')
            end
         end, teardown_holders)
      end,
      rep = function(st)
         local ents, hs, n = st.ents, st.handles, 0
         for i = 1, #ents do
            for k = 1, #FX_NAMES do
               n = n + 1
               hs[n] = radiant.effects.run_effect(ents[i], FX_NAMES[k])
            end
         end
         local running = 0
         for i = 1, n do
            if not hs[i]:is_finished() then running = running + 1 end
         end
         for i = 1, n do
            hs[i]:stop()
            hs[i] = nil
         end
         local left = 0
         for i = 1, #ents do
            if next(radiant.effects.get_effect_mgr(ents[i])._effects) ~= nil then left = left + 1 end
         end
         st.trace = { started = n, running = running, left = left }
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_holders,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- timers: create and destroy calendar and realtime timers (TimeTracker buckets, native NonPersistentTimer)

local TIMER_N, INTERVAL_N = 768, 256
local CAL_STRINGS = { '10m', '30m', '1h', '2h', '6h', '1d', '1h30m', '45m' }

-- Timer handles are destroyed in the rep; a destroyed timer stays in its TimeTracker bucket until that bucket is
-- processed, which the time tracker does on its own (short durations keep that within the next game hour).
local function timer_rep(st, make_timer, make_interval)
   local h = st.h
   local total = TIMER_N + INTERVAL_N
   for i = 1, TIMER_N do h[i] = make_timer(st.dur[i]) end
   for i = 1, INTERVAL_N do h[TIMER_N + i] = make_interval(i) end
   -- deadlines relative to each other: the durations used, independent of the current time
   local lo, hi = h[1]:get_expire_time(), h[1]:get_expire_time()
   for i = 2, TIMER_N do
      local t = h[i]:get_expire_time()
      if t < lo then lo = t end
      if t > hi then hi = t end
   end
   local active = 0
   for i = 1, total do
      if h[i]:is_active() then active = active + 1 end
   end
   for i = 1, total do h[i]:destroy() end
   local still = 0
   for i = 1, total do
      if h[i]:is_active() then still = still + 1 end
      h[i] = nil
   end
   st.trace = { active = active, still = still, span = hi - lo }
end

local function teardown_timers(st)
   for i, t in pairs(st.h) do
      pcall(function() t:destroy() end)
      st.h[i] = nil
   end
end

local function register_timers(Core)
   Core.register({
      name = 'sim_timer_calendar', group = 'timers', ops = TIMER_N + INTERVAL_N,
      setup = function(ctx)
         local st = { h = {}, dur = {}, trace = {} }
         for i = 1, TIMER_N do st.dur[i] = ctx.rng.int(30, 3600) end   -- game seconds
         return st
      end,
      rep = function(st)
         local cal = stonehearth.calendar
         timer_rep(st,
            function(d) return cal:set_timer('aoc bench3 timer', d, noop) end,
            function(i) return cal:set_interval('aoc bench3 interval', CAL_STRINGS[(i - 1) % #CAL_STRINGS + 1], noop) end)
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_timers,
   })

   Core.register({
      name = 'sim_timer_realtime', group = 'timers', ops = TIMER_N + INTERVAL_N,
      setup = function(ctx)
         local st = { h = {}, dur = {}, trace = {} }
         for i = 1, TIMER_N do st.dur[i] = ctx.rng.int(100, 60000) end   -- milliseconds
         return st
      end,
      rep = function(st)
         timer_rep(st,
            function(d) return radiant.set_realtime_timer('aoc bench3 timer', d, noop) end,
            function(i) return radiant.set_realtime_interval('aoc bench3 interval', 250 * i, noop) end)
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_timers,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- buffs: add, repeat-add and remove buffs whose effect is attribute modifiers only (no scripts, thoughts, timers,
-- leftover RNG or AI injection), on a transient entity with attributes

local BUFFS = {
   'stonehearth:buffs:defender',              -- courage +70, muscle +20 (renew_duration)
   'stonehearth:buffs:minor_courage_buff',    -- courage +40 (renew_duration)
   'stonehearth:buffs:celebrating',           -- speed x0.8, invisible
   'stonehearth:buffs:devoted',               -- speed +20
   'stonehearth:buffs:patrolling',            -- speed max 30, debuff axis
   'stonehearth:buffs:game_mode:hard',        -- damage, armor, max_health
}
local BUFF_REPEAT = { 'stonehearth:buffs:defender', 'stonehearth:buffs:minor_courage_buff' }
local BUFF_BASE = { courage = 10, muscle = 10, speed = 50, max_health = 100, multiplicative_dmg_modifier = 1, additive_armor_modifier = 2 }
local BUFF_WATCH = sorted_keys(BUFF_BASE)
local BUFF_ROUNDS = 6

local function snapshot(ac, names)
   local row = {}
   for i, name in ipairs(names) do row[i] = ac:get_attribute(name) end
   return row
end

local function register_buffs(Core)
   Core.register({
      name = 'sim_buffs', group = 'buffs', ops = BUFF_ROUNDS * #BUFFS,
      setup = function()
         local st = { ents = {}, trace = {} }
         return guarded(st, function()
            local e = radiant.entities.create_entity(TRANSIENT, { owner = PLAYER, debug_text = 'aoc bench3 buffs' })
            st.ents[1] = e
            st.ac = e:add_component('stonehearth:attributes')
            for _, name in ipairs(BUFF_WATCH) do st.ac:set_attribute(name, BUFF_BASE[name]) end
            st.bc = e:add_component('stonehearth:buffs')
            st.base = snapshot(st.ac, BUFF_WATCH)
         end, teardown_holders)
      end,
      rep = function(st)
         local ac, bc, trace = st.ac, st.bc, st.trace
         for r = 1, BUFF_ROUNDS do
            for i = 1, #BUFFS do bc:add_buff(BUFFS[i]) end
            for i = 1, #BUFF_REPEAT do bc:add_buff(BUFF_REPEAT[i]) end
            trace[r] = snapshot(ac, BUFF_WATCH)
            for i = 1, #BUFFS do bc:remove_buff(BUFFS[i], true) end
         end
         for i = 1, #BUFFS do
            assert(not bc:has_buff(BUFFS[i]), 'buff left on the entity: ' .. BUFFS[i])
         end
         local after = snapshot(ac, BUFF_WATCH)
         for i = 1, #after do
            assert(after[i] == st.base[i], 'attribute did not return to its base: ' .. BUFF_WATCH[i])
         end
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_holders,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- attributes: basic attributes driving a derived chain (equation evaluation per dependency) plus modifiers

local ATTR_BASE = { body = 3, mind = 4, spirit = 5 }
local ATTR_BASIC = { 'body', 'mind', 'spirit' }
-- loaded the way AttributesComponent:create() loads entity JSON (_create_attribute); order respects dependencies
local ATTR_DERIVED = {
   { 'muscle', 'body * 3' },
   { 'willpower', 'spirit * 2 + mind' },
   { 'max_health', 'muscle + willpower * 2' },
   { 'speed', '60 + mind * 2' },
}
local ATTR_WATCH = { 'muscle', 'willpower', 'max_health', 'speed' }
local ATTR_ROUNDS = 24

local function register_attributes(Core)
   Core.register({
      name = 'sim_attributes', group = 'buffs', ops = ATTR_ROUNDS * 6,
      setup = function(ctx)
         local st = { ents = {}, trace = {}, vals = {} }
         for r = 1, ATTR_ROUNDS do
            st.vals[r] = { ctx.rng.int(1, 20), ctx.rng.int(1, 20), ctx.rng.int(1, 20) }
         end
         return guarded(st, function()
            local e = radiant.entities.create_entity(TRANSIENT, { owner = PLAYER, debug_text = 'aoc bench3 attributes' })
            st.ents[1] = e
            local ac = e:add_component('stonehearth:attributes')
            st.ac = ac
            for _, name in ipairs(ATTR_BASIC) do ac:set_attribute(name, ATTR_BASE[name]) end
            for _, d in ipairs(ATTR_DERIVED) do ac:_create_attribute(d[1], { type = 'derived', equation = d[2] }) end
            st.base = snapshot(ac, ATTR_WATCH)
         end, teardown_holders)
      end,
      rep = function(st)
         local ac, trace = st.ac, st.trace
         for r = 1, ATTR_ROUNDS do
            local v = st.vals[r]
            for k = 1, #ATTR_BASIC do ac:set_attribute(ATTR_BASIC[k], v[k]) end
            local m1 = ac:modify_attribute('muscle', { add = 5 })
            local m2 = ac:modify_attribute('speed', { multiply = 1.25 })
            local m3 = ac:modify_attribute('max_health', { max = 60 })
            trace[r] = snapshot(ac, ATTR_WATCH)
            m1:destroy()
            m2:destroy()
            m3:destroy()
         end
         for k = 1, #ATTR_BASIC do ac:set_attribute(ATTR_BASIC[k], ATTR_BASE[ATTR_BASIC[k]]) end
         local after = snapshot(ac, ATTR_WATCH)
         for i = 1, #after do
            assert(after[i] == st.base[i], 'derived attribute did not return to its base: ' .. ATTR_WATCH[i])
         end
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_holders,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- crafting: carpenter make orders through the ACE add_order path (ingredient census, reservations, dependency
-- lookup and any auto-queued child orders), evaluated (index, craftability, reservation) and removed again

local CRAFT_JOB = 'stonehearth:jobs:carpenter'
local CRAFT_K = 12
local CRAFT_AMOUNT = 2
local ORDER_FIELDS = { 'orders', 'secondary_orders', 'auto_craft_orders' }

local function order_lists()
   local ci = stonehearth_ace.crafter_info:get_crafter_info(PLAYER)
   return ci, ci:get_order_lists()
end

-- Every order of the player's crafters (read-only): a set of order objects, their number, and the list in list order.
local function order_set()
   local _, lists = order_lists()
   local set, seq = {}, {}
   for _, ol in ipairs(lists) do
      for _, field in ipairs(ORDER_FIELDS) do
         for _, order in ipairs(ol._sv[field] or {}) do
            set[order] = true
            seq[#seq + 1] = order
         end
      end
   end
   return set, #seq, seq
end

-- Removes, in list order, every order that is not in `keep` (child orders ACE queued for missing ingredients and did
-- not remove with their parent); returns how many it found.
local function remove_new_orders(keep)
   local _, _, seq = order_set()
   local extra = 0
   for _, order in ipairs(seq) do
      if not keep[order] then
         order:get_order_list():remove_order(order:get_id())
         extra = extra + 1
      end
   end
   return extra
end

local function first_ingredient(recipe)
   local ing = recipe.ingredients and recipe.ingredients[1]
   return ing and (ing.uri or ing.material)
end

local function teardown_craft(st)
   if st.base_set then
      remove_new_orders(st.base_set)
      local _, n = order_set()
      assert(n == st.base_count, 'craft orders left behind')
   end
end

local function register_craft_orders(Core)
   Core.register({
      name = 'sim_craft_orders', group = 'crafting', ops = CRAFT_K,
      setup = function()
         local st = { trace = {} }
         return guarded(st, function()
            local ji = stonehearth.job:get_job_info(PLAYER, CRAFT_JOB)
            assert(ji and ji.foreach_available_recipes and ji.job_can_craft, 'ACE carpenter job info missing')
            st.ji = ji
            st.ol = ji:get_order_list()
            local all, seen = {}, {}
            ji:foreach_available_recipes(function(r)   -- a recipe with several products is listed once per product
               if r.recipe_key and not seen[r.recipe_key] and r.product_uri and r.ingredients and not r.is_auto_craft then
                  seen[r.recipe_key] = true
                  all[#all + 1] = r
               end
            end)
            table.sort(all, function(a, b) return a.recipe_key < b.recipe_key end)
            assert(#all >= CRAFT_K, 'carpenter has only ' .. #all .. ' recipes')
            st.recipes = {}
            for i = 1, CRAFT_K do st.recipes[i] = copy(all[i]) end   -- the UI sends its own copy too
            st.base_set, st.base_count = order_set()
         end, teardown_craft)
      end,
      rep = function(st)
         local ol, ji, recipes = st.ol, st.ji, st.recipes
         local ci = order_lists()
         local orders, rows = {}, {}
         for i = 1, #recipes do
            local order = ol:add_order(PLAYER, recipes[i], { type = 'make', amount = CRAFT_AMOUNT })
            assert(type(order) == 'table' and order.get_id, 'add_order returned no order for ' .. recipes[i].recipe_key)
            orders[i] = order:get_id()
         end
         local _, n_added = order_set()
         for i = 1, #recipes do
            local r = recipes[i]
            local idx = ol:find_index_of(orders[i])
            local ing = first_ingredient(r)
            rows[i] = { r.recipe_key, idx and 1 or 0, ji:job_can_craft(r.product_uri) and 1 or 0, ing and ci:get_reserved_ingredients(ing) or -1 }
         end
         for i = 1, #recipes do ol:remove_order(orders[i]) end   -- ACE removes their associated child orders too
         local extra = remove_new_orders(st.base_set)
         local _, n_left = order_set()
         assert(n_left == st.base_count, 'orders left after removal: ' .. (n_left - st.base_count))
         st.trace = { rows = rows, added = n_added - st.base_count, extra = extra }
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_craft,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- farming: create an 8x8 farm field (layers, town registration, water and climate signals), set its crop, destroy it

local FARM = { x = 20, z = -20, w = 8, l = 8, crop = 'stonehearth:crops:turnip_crop' }

local function teardown_farm(st)
   if st.live then destroy(st.live) end
   assert(not valid(st.live), 'farm field left behind')
   st.live = nil
end

local function register_farm_field(Core)
   Core.register({
      name = 'sim_farm_field', group = 'farming', ops = 1,
      setup = function()
         local st = { trace = {} }
         return guarded(st, function()
            st.y = ground(FARM.x, FARM.z)
            for x = FARM.x, FARM.x + FARM.w - 1 do
               for z = FARM.z, FARM.z + FARM.l - 1 do
                  assert(ground(x, z) == st.y, 'farm site not flat at ' .. x .. ',' .. z)
               end
            end
         end, teardown_farm)
      end,
      rep = function(st)
         local field = stonehearth.farming:create_new_field({ player_id = PLAYER }, { x = FARM.x, y = st.y, z = FARM.z },
            { x = FARM.w, y = FARM.l }, 'farm', 0)
         st.live = field
         local fc = field:get_component('stonehearth:farmer_field')
         fc:set_crop(nil, nil, FARM.crop)
         local b = fc:get_bounds()
         local details = fc:get_crop_details()
         st.trace = { sx = b.max.x - b.min.x, sz = b.max.z - b.min.z, crop = details and details.uri or '',
                      max_crops = fc._sv.max_num_crops or -1 }
         radiant.entities.destroy_entity(field)
         assert(not field:is_valid(), 'farm field survived destroy')
         st.live = nil
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_farm,
   })
end

---------------------------------------------------------------------------------------------------------------------
-- score: per-entity score contributions added, updated and removed again (player score data, string maps)

local SCORE_N = 128
-- (category, reason) pairs the game itself reports. Only pairs already present for the player are used, so the
-- player's score maps gain no key; the town banner's inventory score makes the first pair present in bench3. Without
-- any, the first pair is used anyway and the trace says so (its keys then stay behind at their base of 0).
local SCORE_PAIRS = {
   { 'net_worth', 'inventory' },
   { 'net_worth', 'buildings' },
   { 'net_worth', 'agriculture' },
   { 'edibles', 'food_inventory' },
   { 'military_strength', 'equipment' },
}

local function score_get(map, key)
   if map:contains(key) then return map:get(key) end
   return 0
end

local function score_totals(data, pairs_used)
   local row = {}
   for i, p in ipairs(pairs_used) do
      row[2 * i - 1] = score_get(data.total_scores, p[1])
      row[2 * i] = score_get(data.category_scores, p[2])
   end
   return row
end

local function teardown_score(st)
   for _, e in ipairs(st.ents) do
      if valid(e) then stonehearth.score:remove_entity_from_all_scores(e) end
   end
   teardown_holders(st)
   if st.base then
      local now = score_totals(st.data, st.used)
      for i = 1, #now do
         assert(now[i] == st.base[i], 'score totals did not return to their base')
      end
   end
end

local function register_score(Core)
   Core.register({
      name = 'sim_score', group = 'score', ops = SCORE_N,
      setup = function(ctx)
         local st = { ents = {}, trace = {}, v1 = {}, v2 = {} }
         return guarded(st, function()
            st.data = stonehearth.score:get_scores_for_player(PLAYER):get_score_data()
            st.used = {}
            for _, p in ipairs(SCORE_PAIRS) do
               if st.data.total_scores:contains(p[1]) and st.data.category_scores:contains(p[2]) then st.used[#st.used + 1] = p end
            end
            if #st.used == 0 then
               st.used[1] = SCORE_PAIRS[1]
               st.fallback = true
            end
            for i = 1, SCORE_N do
               st.ents[i] = radiant.entities.create_entity(TRANSIENT, { owner = PLAYER, debug_text = 'aoc bench3 score' })
               local a, b = {}, {}
               for k = 1, #st.used do
                  a[k] = ctx.rng.int(1, 50)
                  b[k] = ctx.rng.int(1, 50)
               end
               st.v1[i], st.v2[i] = a, b
            end
            st.base = score_totals(st.data, st.used)
         end, teardown_score)
      end,
      rep = function(st)
         local score, ents, used = stonehearth.score, st.ents, st.used
         for i = 1, #ents do
            for k = 1, #used do score:change_score(ents[i], used[k][1], used[k][2], st.v1[i][k]) end
         end
         local added = score_totals(st.data, used)
         for i = 1, #ents do
            for k = 1, #used do score:change_score(ents[i], used[k][1], used[k][2], st.v2[i][k]) end
         end
         local updated = score_totals(st.data, used)
         for i = 1, #ents do score:remove_entity_from_all_scores(ents[i]) end
         local removed = score_totals(st.data, used)
         local base = st.base
         for i = 1, #base do
            added[i], updated[i] = added[i] - base[i], updated[i] - base[i]
            assert(removed[i] == base[i], 'score totals did not return to their base')
         end
         st.trace = { added = added, updated = updated, pairs = #used, fallback = st.fallback == true }
      end,
      check = function(st)
         return Core.fingerprint(st.trace)
      end,
      teardown = teardown_score,
   })
end

---------------------------------------------------------------------------------------------------------------------

local REGISTRARS = {
   register_water_pulse,
   register_hydro_tick,
   register_mech_network,
   register_build2_plan,
   register_effects,
   register_timers,
   register_buffs,
   register_attributes,
   register_craft_orders,
   register_farm_field,
   register_score,
}

return function(Core, vm)
   if vm ~= 'server' then return end
   for _, reg in ipairs(REGISTRARS) do reg(Core) end
end
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17b49f52
