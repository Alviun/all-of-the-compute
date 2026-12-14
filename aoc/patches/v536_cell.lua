--[[
   V-536 cell (route aoc:drive_v536 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server). A real ACE power network on flat ground, joined by ACE's own connection service:
      mill  stonehearth_ace:cook:mill_powered       nominal g            (consumes 40, workshop_powered script)
      axle2 stonehearth_ace:gizmos:axles:horizontal nominal g + (0,1,1)  (zlow onto the mill's input)
      axle1 stonehearth_ace:gizmos:axles:horizontal nominal g + (0,1,2)  (zlow onto axle2's zhigh)
      wheel stonehearth_ace:gizmos:sources:water_wheel_wooden nominal g + (0,1,4)  (zlow onto axle1's zhigh)
   ACE connects two connectors only when their world boxes coincide (rank 1 on both sides, player_connections.lua
   :964-974), and computes those boxes with radiant.entities.local_to_world (:1014). R28 (cells_fix_20261005_064446)
   placed all four in one call at hand-derived positions and the wheel never joined a graph. Placement is now staged
   (one entity per RPC, as a player places them) and each entity is aligned on its anchor through the same live
   local_to_world: an integral offset is corrected by a move, anything else is reported. The mill's input sits one
   voxel above the ground, so the axles and the wheel hang in the air; R30 (cells_fix_20261005_072438) showed axle2
   dropped to the ground on the next game loop (physics_service.lua:59-64, :180-187 'fall', :337-344) and the chain
   followed it. A player's wall or structure placement keeps such an item up by setting the mob's ignore_gravity
   (entity_forms_lib.lua:186-190 / ace_entity_forms_lib.lua:97-101, then place_carrying_on_structure_adjacent_action
   .lua:103-104), which the physics service never unsticks (physics_service.lua:146-149); the floating fixture
   entities are created with that flag (radiant/modules/entities.lua:46-48). `heights` checks every placed entity's
   live grid location against the spot it was placed at; `place` refuses to align on an anchor that moved. `links` records ACE's own
   view per entity (registered, connector boxes, connected_to, graph); if the chain is still open it can run ACE's own
   update_entity/_perform_update for the fixture (the path a moved entity's transform trace takes, connection_service
   .lua:309-315) and says so. The fixture ids are registered in V536._cell_ids BEFORE placement, so every pass on this
   network books cell_* and never the receipt.
   Drives enter at the wheel's own water-signal callbacks (_clockwise_changed / _counterclockwise_changed with a
   change payload, exactly what WaterSignal:_on_tick_water_signal hands them); the hydrology/WaterSignal half is not
   used. Everything after that is the live path: WaterWheel -> MechanicalComponent -> event -> S10 -> next frame flush.
     probe     composition and counters
     setup     { dx, dz } verify the sites, register ids, create all four, place the mill; an instance observer on
               the service's _enable_network counts the calls for the fixture network (both legs)
     place     { key } places axle2, axle1 or the wheel aligned on its anchor's connector
     heights   every placed entity's live grid location against its placement spot, and its ignore_gravity flag
     links     { relink } ACE's connection records per fixture entity and per expected link
     state     the fixture network, members, sums, power, info rows, mill modifier, digests and deltas since the last
               event; would_skip on the current state
     event     { kind = cw|ccw|enable, value } one real event
     replay    the pinned stock body once more on the current state, observed: digest before/after, publications,
               effect starts and script calls (a skipped pass must have been a no-op)
     forms     (G-1043) read-only on a no-op state: the native components' own form against the class, the predicate
               on it, on axle1 with a delegating instance slot (method) and with a chained metatable (form), and
               restored; the predicate's allocation; no pass runs
     topology  destroys axle2: ACE splits the network, the mill leaves it
     fault     { value } one cw drive and, in this RPC, a synchronous _update_network with a throwing publication on
               the wheel's ComponentInfo (cell-scoped instance override, removed before return)
     cleanup   destroys the fixture, removes the observer and the ids
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v536_cell'))
local Point3 = _radiant.csg.Point3
local MECH = 'stonehearth_ace:mechanical'
local MS_PATH = 'stonehearth_ace.services.server.mechanical.mechanical_service'
local MC_PATH = 'stonehearth_ace.components.mechanical.mechanical_component'
local ORDER = { 'mill', 'axle2', 'axle1', 'wheel' }
-- float: hangs in the air at the mill input's height, so it is created with ignore_gravity like a wall placement
local PLAN = {
   mill = { uri = 'stonehearth_ace:cook:mill_powered', dy = 0, dz = 0 },
   axle2 = { uri = 'stonehearth_ace:gizmos:axles:horizontal', dy = 1, dz = 1, conn = 'zlow', anchor = 'mill', anchor_conn = 'input', float = true },
   axle1 = { uri = 'stonehearth_ace:gizmos:axles:horizontal', dy = 1, dz = 2, conn = 'zlow', anchor = 'axle2', anchor_conn = 'zhigh', float = true },
   wheel = { uri = 'stonehearth_ace:gizmos:sources:water_wheel_wooden', dy = 1, dz = 4, conn = 'zlow', anchor = 'axle1', anchor_conn = 'zhigh', float = true },
}
local LINKS = { 'axle2', 'axle1', 'wheel' }
local ALL_PLAYERS = '_all_players_'   -- connection_service.lua:18; mechanical is not separated by player

local fx = {}

local function V()
   local m = require 'patches.v536_noopnet'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function V130m()
   local m = require 'patches.v130_wins'
   return m
end

local function _service()
   local ms = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mechanical or nil
   assert(ms, 'stonehearth_ace.mechanical missing')
   return ms
end

local function _live(Vm)
   local MS = radiant.mods.require(MS_PATH)
   return type(MS) == 'table' and rawget(MS, '_aoc_v536') == true and rawget(MS, '_enable_network') == Vm.enable_network
end

-- The module's predicate; in a leg without the install the pins are bound read-only first.
local function _predicate(ms, net, graph)
   local Vm = V()
   if not _live(Vm) then Vm.bind() end
   return Vm.would_skip(ms, net, graph)
end

local function _r(x)
   if type(x) == 'number' then return string.format('%.17g', x) end
   return tostring(x)
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _valid(e)
   local ok, v = pcall(function() return e ~= nil and e:is_valid() end)
   return ok and v == true
end

-- The live network that holds the wheel (and how many do).
local function _net()
   local ms = _service()
   local e = fx.ents and fx.ents.wheel
   if not _valid(e) then return nil, nil, 0 end
   local wid = e:get_id()
   local found, count = nil, 0
   for nid in pairs(ms._networks_by_entity[wid] or {}) do
      local net = ms._networks[nid]
      if net and net.entities[wid] then
         found, count = net, count + 1
      end
   end
   return found, found and ms._graphs and ms._graphs[found.id] or nil, count
end

local function _member_digest(key, with_reverse)
   local e = fx.ents[key]
   if not _valid(e) then return key .. '=gone' end
   local mc = e:get_component(MECH)
   local sv = mc and mc._sv or {}
   local parts = { key, _r(sv.produces), _r(sv.consumes), _r(sv.resistance), tostring(sv.enabled), _r(sv.power_percentage) }
   if with_reverse then parts[#parts + 1] = tostring(sv.should_reverse_override) end
   local ci = e:get_component('stonehearth_ace:component_info')
   local comps = ci and ci._sv and ci._sv.components
   local d = comps and comps[MECH] and comps[MECH].details
   if d then
      for _, name in ipairs({ 'produces', 'consumes', 'resistance', 'power_percentage' }) do
         local row = d[name]
         if row then
            local fields = {}
            for k, v in pairs(row.i18n_data or {}) do fields[#fields + 1] = tostring(k) .. ':' .. _r(v) end
            table.sort(fields)
            parts[#parts + 1] = name .. '{' .. table.concat(fields, ',') .. '}'
         end
      end
   end
   if key == 'mill' then
      local ws = e:get_component('stonehearth:workshop')
      parts[#parts + 1] = 'mod=' .. _r(ws and ws:get_crafting_time_modifier())
   end
   return table.concat(parts, '|')
end

local function _digest(with_reverse)
   local ms = _service()
   local net = _net()
   local parts = {}
   if net then
      local ids = {}
      for id in pairs(net.entities) do ids[#ids + 1] = id end
      table.sort(ids)
      parts[#parts + 1] = string.format('net=%s p=%s c=%s r=%s pct=%s members=%s', tostring(net.id), _r(net.produced),
         _r(net.consumed), _r(net.resistance), _r(net.power_percentage), table.concat(ids, ','))
   else
      parts[#parts + 1] = 'net=none'
   end
   for _, key in ipairs(ORDER) do parts[#parts + 1] = _member_digest(key, with_reverse) end
   for _, key in ipairs(ORDER) do
      local id = fx.idmap[key]
      local nets = {}
      for nid in pairs(ms._networks_by_entity[id] or {}) do nets[#nets + 1] = tostring(nid) end
      table.sort(nets)
      parts[#parts + 1] = key .. ':rows=' .. table.concat(nets, ',') .. ':listener=' .. (ms._entity_listeners[id] and 1 or 0)
   end
   return table.concat(parts, ' ; ')
end

local function _marks()
   local c = V().counters
   local v540 = V130m()._v540 or {}
   return { calls = fx.obs and fx.obs.calls or 0, cell_skipped = c.cell_skipped, cell_passes = c.cell_passes,
            skipped = c.skipped, passes = c.passes, registrations = v540.registrations or 0 }
end

local function _counters(out)
   for k, v in pairs(V().counters) do out['v536_' .. k] = v end
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local MS = radiant.mods.require(MS_PATH)
      local MC = radiant.mods.require('stonehearth_ace.components.mechanical.mechanical_component')
      out.module_live_n = _live(Vm) and 1 or 0
      out.live_stock_pinned_n = (type(MS) == 'table' and Vm._matches(rawget(MS, '_enable_network'), Vm.PINS.enable_network)
         and Vm._matches(rawget(MS, '_update_graphs'), Vm.PINS.update_graphs)
         and Vm._matches(rawget(MC, 'set_power_percentage'), Vm.PINS.set_power_percentage)) and 1 or 0
      out.s10a_n = (type(MS) == 'table' and rawget(MS, '_sperf_old__on_entity_changed') ~= nil) and 1 or 0
      out.v541_n = (type(MC) == 'table' and rawget(MC, '_aoc_v541') == true) and 1 or 0
      out.mp_n = require('lib.mp_gate').latched() and 1 or 0
      out.service_n = (rawget(_G, 'stonehearth_ace') and stonehearth_ace.mechanical) and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v536_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- connection geometry and ACE's connection records ----

local function _cube_str(b)
   return string.format('%s,%s,%s..%s,%s,%s', _r(b.min.x), _r(b.min.y), _r(b.min.z), _r(b.max.x), _r(b.max.y), _r(b.max.z))
end

-- The world box ACE computes for one of an entity's JSON connectors (connection_component.lua:254-258, then
-- player_connections.lua:1014).
local function _world_box(e, conn_name)
   local data = radiant.entities.get_component_data(e, 'stonehearth_ace:connection')
   local c = data and data.mechanical and data.mechanical.connectors and data.mechanical.connectors[conn_name]
   assert(c and c.region, 'no mechanical connector ' .. tostring(conn_name) .. ' on ' .. tostring(e))
   local r = _radiant.csg.Region3()
   r:load(c.region)
   return radiant.entities.local_to_world(r, e):get_bounds()
end

local function _same_cube(a, b)
   return a.min.x == b.min.x and a.min.y == b.min.y and a.min.z == b.min.z and a.max.x == b.max.x and a.max.y == b.max.y and a.max.z == b.max.z
end

local function _integral(v) return v == math.floor(v) end

local function _apc()
   local svc = rawget(_G, 'stonehearth_ace') and stonehearth_ace.connection
   assert(svc, 'stonehearth_ace.connection missing')
   return svc, svc:get_player_connections(ALL_PLAYERS)
end

local function _cid(key, name) return tostring(fx.idmap[key]) .. '|mechanical|' .. name end   -- player_connections.lua:401-403

-- ACE's records for one fixture entity, flattened into out under the entity key.
local function _record(out, key, apc, ms)
   local e = fx.ents[key]
   if not _valid(e) then
      out[key .. '_reg'] = -1
      return
   end
   local id = e:get_id()
   local es = apc:get_entity_struct(id)
   local conn = es and es.connections and es.connections.mechanical
   out[key .. '_reg'] = conn and 1 or 0
   out[key .. '_conn'] = conn and string.format('%s/%s', tostring(conn.num_connections), tostring(conn.max_connections)) or 'none'
   local parts = {}
   for name, cid in pairs(conn and conn.connectors or {}) do
      local c = apc:get_entity_connector(cid)
      local to = {}
      for tid in pairs(c and c.connected_to or {}) do to[#to + 1] = tostring(tid) end
      table.sort(to)
      parts[#parts + 1] = string.format('%s[%s n=%s to=%s]', name, (c and c.trans_region) and _cube_str(c.trans_region:get_bounds()) or 'nil',
         tostring(c and c.num_connections), table.concat(to, '+'))
   end
   table.sort(parts)
   out[key .. '_connectors'] = table.concat(parts, ' ')
   local tables = rawget(apc, '_connection_tables')
   local tbl = tables and tables.mechanical
   out[key .. '_graph'] = tostring(tbl and tbl.entities_in_graphs and tbl.entities_in_graphs[id])
   local nets = {}
   for nid in pairs(ms._networks_by_entity[id] or {}) do
      local net = ms._networks[nid]
      if net and net.entities[id] then nets[#nets + 1] = tostring(nid) end
   end
   table.sort(nets)
   out[key .. '_nets'] = table.concat(nets, ',')
   out[key .. '_loc'] = tostring(radiant.entities.get_world_grid_location(e))
   out[key .. '_facing'] = tostring(radiant.entities.get_facing(e))
end

-- Expected links: boxes equal in ACE's records and both sides naming each other.
local function _links(out, apc)
   local all = true
   for i, key in ipairs(LINKS) do
      local p = PLAN[key]
      local a = apc:get_entity_connector(_cid(key, p.conn))
      local b = apc:get_entity_connector(_cid(p.anchor, p.anchor_conn))
      local eq = a and b and a.trans_region and b.trans_region and _same_cube(a.trans_region:get_bounds(), b.trans_region:get_bounds()) or false
      local joined = a and b and a.connected_to[b.id] ~= nil and b.connected_to[a.id] ~= nil or false
      out['link' .. i] = string.format('%s.%s->%s.%s', key, p.conn, p.anchor, p.anchor_conn)
      out['link' .. i .. '_box_eq_n'] = eq and 1 or 0
      out['link' .. i .. '_joined_n'] = joined and 1 or 0
      all = all and joined
   end
   out.chain_joined_n = all and 1 or 0
   local g, same = nil, true
   for _, key in ipairs(ORDER) do
      local gk = out[key .. '_graph']
      if gk == 'nil' or (g ~= nil and gk ~= g) then same = false end
      g = g or gk
   end
   out.same_graph_n = same and 1 or 0
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents == nil, 'fixture already armed; cleanup first')
      local ms = _service()
      local MS = radiant.mods.require(MS_PATH)
      local o = _origin()
      local g = _ground(o.x + (tonumber(arg and arg.dx) or -20), o.z + (tonumber(arg and arg.dz) or -20))
      -- every nominal column flat with the mill site and empty before the first mutation
      local occupants = 0
      for _, key in ipairs(ORDER) do
         local p = _ground(g.x, g.z + PLAN[key].dz)
         assert(p.y == g.y, key .. ' column not flat with the mill site: ' .. tostring(p) .. ' vs ' .. tostring(g))
         for _, ent in pairs(radiant.terrain.get_entities_at_point(Point3(g.x, g.y + PLAN[key].dy, g.z + PLAN[key].dz)) or {}) do
            if ent:get_id() ~= 1 then occupants = occupants + 1 end
         end
      end
      out.occupants = occupants
      local Vm = V()
      -- natural (G-1132 delivery): no cell id and no observer, so the product's passes on this network are its own
      local natural = arg and arg.natural == true
      fx.natural = natural
      out.natural_n = natural and 1 or 0
      fx.ents, fx.idmap, fx.ids, fx.align, fx.intended = {}, {}, {}, {}, {}
      for _, key in ipairs(ORDER) do
         local e = radiant.entities.create_entity(PLAN[key].uri, { owner = 'player_1', ignore_gravity = PLAN[key].float == true })
         if not natural then Vm._cell_ids[e:get_id()] = true end
         fx.ids[#fx.ids + 1] = e:get_id()
         fx.idmap[key] = e:get_id()
         fx.ents[key] = e
      end
      -- the observer: every _enable_network call on the fixture network, in both legs
      if not natural then
         fx.obs = { calls = 0, prev = rawget(ms, '_enable_network') }
         local obs = fx.obs
         rawset(ms, '_enable_network', function(self, network, graph)
            local ents = type(network) == 'table' and network.entities
            if ents and ents[fx.idmap.wheel] then obs.calls = obs.calls + 1 end
            return MS._enable_network(self, network, graph)
         end)
      end
      radiant.terrain.place_entity_at_exact_location(fx.ents.mill, Point3(g.x, g.y, g.z), { force_iconic = false })
      fx.intended.mill = Point3(g.x, g.y, g.z)
      fx.site = g
      out.site = tostring(g)
      out.ids = table.concat(fx.ids, ',')
      out.mill_input = _cube_str(_world_box(fx.ents.mill, 'input'))
      fx.mark = _marks()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Places one entity at its nominal spot, then moves it by the integral offset that makes its connector's live world
-- box coincide with its anchor's. A shape mismatch or a fractional offset is reported, never forced.
function CELL.place(arg)
   local out = { ok_n = 0, err = '', match_n = 0, moved_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ents and fx.site, 'no fixture; setup first')
      local key = tostring(arg and arg.key)
      local p = PLAN[key]
      assert(p and p.anchor, 'not a placeable link: ' .. key)
      local e, anchor = fx.ents[key], fx.ents[p.anchor]
      assert(_valid(e) and _valid(anchor), 'fixture entity missing for ' .. key)
      -- never align on an anchor that left the spot it was placed at (R30: axle2 fell, the chain followed it)
      local alive = radiant.entities.get_world_grid_location(anchor)
      local aint = fx.intended[p.anchor]
      out.anchor_live = tostring(alive)
      assert(alive and aint and alive.x == aint.x and alive.y == aint.y and alive.z == aint.z,
         'anchor ' .. p.anchor .. ' is not at its placement spot: live ' .. tostring(alive) .. ' placed ' .. tostring(aint))
      local g = fx.site
      local at = Point3(g.x, g.y + p.dy, g.z + p.dz)
      radiant.terrain.place_entity_at_exact_location(e, at, { force_iconic = false })
      -- both boxes from the live transforms, right after placement
      local target = _world_box(anchor, p.anchor_conn)
      local mine = _world_box(e, p.conn)
      out.key = key
      out.anchor_box = _cube_str(target)
      out.nominal_box = _cube_str(mine)
      local dx, dy, dz = target.min.x - mine.min.x, target.min.y - mine.min.y, target.min.z - mine.min.z
      local same_size = (target.max.x - target.min.x) == (mine.max.x - mine.min.x) and (target.max.y - target.min.y) == (mine.max.y - mine.min.y)
         and (target.max.z - target.min.z) == (mine.max.z - mine.min.z)
      out.delta = string.format('%s,%s,%s', _r(dx), _r(dy), _r(dz))
      out.same_size_n = same_size and 1 or 0
      if same_size and (dx ~= 0 or dy ~= 0 or dz ~= 0) and _integral(dx) and _integral(dy) and _integral(dz) then
         at = Point3(at.x + dx, at.y + dy, at.z + dz)
         radiant.entities.move_to(e, at)
         mine = _world_box(e, p.conn)
         out.moved_n = 1
      end
      out.final_box = _cube_str(mine)
      local live = radiant.entities.get_world_grid_location(e)
      out.loc = tostring(live)
      out.intended = tostring(at)
      out.facing = tostring(radiant.entities.get_facing(e))
      out.match_n = (_same_cube(target, mine) and live ~= nil and live.x == at.x and live.y == at.y and live.z == at.z) and 1 or 0
      fx.intended[key] = at
      fx.align[key] = out.match_n == 1 and ('ok' .. (out.moved_n == 1 and ' moved ' .. out.delta or '')) or ('miss ' .. out.delta)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL place %s ok=%d match=%s moved=%s delta=%s anchor=%s anchor_live=%s final=%s live=%s intended=%s err=%s',
      tostring(arg and arg.key), out.ok_n, tostring(out.match_n), tostring(out.moved_n), tostring(out.delta), tostring(out.anchor_box),
      tostring(out.anchor_live), tostring(out.final_box), tostring(out.loc), tostring(out.intended), out.err)
   return out
end

-- Every placed fixture entity's live grid location against the spot it was placed at, and its ignore_gravity flag.
function CELL.heights(arg)
   local out = { ok_n = 0, err = '', checked = 0, all_ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ents and fx.intended, 'no fixture; setup first')
      local all = true
      for _, key in ipairs(ORDER) do
         local want = fx.intended[key]
         if want then
            local e = fx.ents[key]
            local live = _valid(e) and radiant.entities.get_world_grid_location(e) or nil
            local okG, ig = pcall(function() return e:get_component('mob'):get_ignore_gravity() end)
            local good = live ~= nil and live.x == want.x and live.y == want.y and live.z == want.z
            out[key .. '_intended'] = tostring(want)
            out[key .. '_live'] = tostring(live)
            out[key .. '_y_ok_n'] = good and 1 or 0
            out[key .. '_ignore_gravity'] = okG and tostring(ig) or 'na'
            out.checked = out.checked + 1
            all = all and good
         end
      end
      out.all_ok_n = (all and out.checked == #ORDER) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL heights ok=%d all=%s checked=%s mill=%s/%s axle2=%s/%s axle1=%s/%s wheel=%s/%s err=%s', out.ok_n, tostring(out.all_ok_n),
      tostring(out.checked), tostring(out.mill_live), tostring(out.mill_intended), tostring(out.axle2_live), tostring(out.axle2_intended),
      tostring(out.axle1_live), tostring(out.axle1_intended), tostring(out.wheel_live), tostring(out.wheel_intended), out.err)
   return out
end

-- ACE's connection records per fixture entity and per expected link. With relink, an open chain gets ACE's own
-- update_entity + _perform_update per entity (what a moved entity's transform trace runs) and is read again.
function CELL.links(arg)
   local out = { ok_n = 0, err = '', relinked_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local svc, apc = _apc()
      for _, key in ipairs(ORDER) do _record(out, key, apc, ms) end
      _links(out, apc)
      out.natural_chain_joined_n = out.chain_joined_n
      if arg and arg.relink and out.chain_joined_n ~= 1 then
         for _, key in ipairs(ORDER) do
            local e = fx.ents[key]
            if _valid(e) then
               local res = apc:update_entity(e:get_id())
               svc:_perform_update(radiant.entities.get_player_id(e), nil, res)
            end
         end
         out.relinked_n = 1
         for _, key in ipairs(ORDER) do _record(out, key, apc, ms) end
         _links(out, apc)
      end
      local align = {}
      for _, key in ipairs(LINKS) do align[#align + 1] = key .. '=' .. tostring(fx.align and fx.align[key]) end
      out.align = table.concat(align, ' ')
      local _, _, count = _net()
      out.networks_with_wheel = count
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL links ok=%d chain=%s natural=%s relinked=%s same_graph=%s align={%s} graphs=%s/%s/%s/%s err=%s', out.ok_n,
      tostring(out.chain_joined_n), tostring(out.natural_chain_joined_n), tostring(out.relinked_n), tostring(out.same_graph_n),
      tostring(out.align), tostring(out.mill_graph), tostring(out.axle2_graph), tostring(out.axle1_graph), tostring(out.wheel_graph), out.err)
   for _, key in ipairs(ORDER) do
      log:always('V536CELL links %s reg=%s conn=%s graph=%s nets=%s loc=%s facing=%s %s', key, tostring(out[key .. '_reg']),
         tostring(out[key .. '_conn']), tostring(out[key .. '_graph']), tostring(out[key .. '_nets']), tostring(out[key .. '_loc']),
         tostring(out[key .. '_facing']), tostring(out[key .. '_connectors']))
   end
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local net, graph, count = _net()
      out.networks_with_wheel = count
      out.members = 0
      if net then
         for _ in pairs(net.entities) do out.members = out.members + 1 end
         out.net_id = tostring(net.id)
         out.produced = net.produced
         out.consumed = net.consumed
         out.resistance = net.resistance
         out.pct = net.power_percentage
         local same, why = _predicate(ms, net, graph)
         out.would_skip_n = same and 1 or 0
         out.would_skip_why = tostring(why)
         local st = V().state(ms)
         out.disq_n = st.disq[net.id] and 1 or 0
         out.cert_n = st.certs[net.id] and 1 or 0
      end
      for _, key in ipairs(ORDER) do
         out['in_' .. key] = (net and net.entities[fx.idmap[key]]) and 1 or 0
         local e = fx.ents[key]
         if _valid(e) then
            local sv = e:get_component(MECH)._sv
            out[key .. '_pct'] = sv.power_percentage
         end
      end
      if _valid(fx.ents.mill) then
         out.mill_mod = fx.ents.mill:get_component('stonehearth:workshop'):get_crafting_time_modifier()
      end
      if _valid(fx.ents.wheel) then
         local sv = fx.ents.wheel:get_component(MECH)._sv
         out.wheel_produces = sv.produces
         out.wheel_reverse = (sv.should_reverse_override == true and 1) or (sv.should_reverse_override == false and 0) or -1
      end
      out.digest = _digest(true)
      out.digest_nr = _digest(false)
      out.digest_len = #out.digest
      local now, m = _marks(), fx.mark or _marks()
      for k, v in pairs(now) do out['d_' .. k] = v - (m[k] or 0) end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.event(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local kind = tostring(arg and arg.kind)
      local value = tonumber(arg and arg.value) or 0
      out.before = _digest(true)
      fx.mark = _marks()
      if kind == 'cw' or kind == 'ccw' then
         local ww = fx.ents.wheel:get_component('stonehearth_ace:water_wheel')
         assert(ww, 'wheel has no water_wheel component')
         if kind == 'cw' then
            ww:_clockwise_changed({ waterfall_volume = { value = value } })
         else
            ww:_counterclockwise_changed({ waterfall_volume = { value = value } })
         end
      elseif kind == 'enable' then
         fx.ents.mill:get_component(MECH):set_enabled(value == 1)
      else
         error('unknown drive kind ' .. kind)
      end
      out.kind, out.value = kind, value
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Runs fn with cell-only observers on the fixture: publications, effect starts and script calls.
local function _observed(fn)
   local pubs, effects, scripts = 0, 0, 0
   local undo, seen = {}, {}
   local ids = {}
   for _, key in ipairs(ORDER) do
      local e = fx.ents[key]
      if _valid(e) then
         ids[e:get_id()] = true
         local ci = e:get_component('stonehearth_ace:component_info')
         if ci then
            local real = ci.set_component_detail
            rawset(ci, 'set_component_detail', function(self, ...) pubs = pubs + 1; return real(self, ...) end)
            undo[#undo + 1] = function() rawset(ci, 'set_component_detail', nil) end
         end
         local mc = e:get_component(MECH)
         local s = mc and mc._set_power_script
         if type(s) == 'table' and type(s.set_power_percentage) == 'function' and not seen[s] then
            local real = s.set_power_percentage
            s.set_power_percentage = function(...) scripts = scripts + 1; return real(...) end
            seen[s] = true
            undo[#undo + 1] = function() s.set_power_percentage = real end
         end
      end
   end
   local real_run = radiant.effects.run_effect
   radiant.effects.run_effect = function(entity, ...)
      local okI, id = pcall(function() return entity:get_id() end)
      if okI and ids[id] then effects = effects + 1 end
      return real_run(entity, ...)
   end
   local Vm = V()
   Vm._in_cell = true
   local ok, err = pcall(fn)
   Vm._in_cell = false
   radiant.effects.run_effect = real_run
   for i = #undo, 1, -1 do pcall(undo[i]) end
   return ok, err, pubs, effects, scripts
end

function CELL.replay(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local net, graph = _net()
      assert(net and graph, 'no fixture network')
      local Vm = V()
      if not _live(Vm) then Vm.bind() end
      local stock = Vm.orig.enable_network
      assert(Vm._matches(stock, Vm.PINS.enable_network), 'bound original is not the pinned ACE body')
      local same, why = Vm.would_skip(ms, net, graph)
      out.would_skip_n = same and 1 or 0
      out.would_skip_why = tostring(why)
      local d1 = _digest(true)
      local okR, errR, pubs, effects, scripts = _observed(function() stock(ms, net, graph) end)
      local d2 = _digest(true)
      out.replay_ok_n = okR and 1 or 0
      out.replay_err = okR and '' or tostring(errR)
      out.replay_equal_n = (d1 == d2) and 1 or 0
      out.publications = pubs
      out.effects = effects
      out.scripts = scripts
      if d1 ~= d2 then out.before = d1:sub(1, 400); out.after = d2:sub(1, 400) end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL replay ok=%d equal=%s publications=%s effects=%s scripts=%s would_skip=%s err=%s', out.ok_n,
      tostring(out.replay_equal_n), tostring(out.publications), tostring(out.effects), tostring(out.scripts),
      tostring(out.would_skip_n), out.err)
   return out
end

-- G-1041: the inclusive cost on a real no-op state (reached by the driver's repeated identical events). Interleaved
-- blocks of (a) the live _enable_network slot (fix: check + skip; control: the stock pass), (b) the bound stock body
-- and (c) the check alone, timed with the certified host clock, with Lua allocation per call (GC stopped for the
-- blocks and restarted after). The state must stay identical and the stock passes must publish, start and script
-- nothing (the replay arm's no-op facts). Recorded, never a speed claim.
function CELL.bench(arg)
   local out = { ok_n = 0, err = '' }
   local Clock = require 'lib.host_clock'
   local gc_stopped = false
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local net, graph = _net()
      assert(net and graph, 'no fixture network')
      local Vm = V()
      if not _live(Vm) then Vm.bind() end
      local stock = Vm.orig.enable_network
      assert(Vm._matches(stock, Vm.PINS.enable_network), 'bound original is not the pinned ACE body')
      local same, why = Vm.would_skip(ms, net, graph)
      out.would_skip_n = same and 1 or 0
      out.would_skip_why = tostring(why)
      assert(same, 'the bench needs a no-op state')
      local blocks = 5
      local per = math.max(2, math.floor(math.min(500, tonumber(arg and arg.reps) or 200) / blocks))
      out.reps = per * blocks
      local timed = Clock.certify()
      out.clock_res_us = Clock.resolution_us()
      local acc = { live = { us = 0, kb = 0 }, stock = { us = 0, kb = 0 }, check = { us = 0, kb = 0 } }
      local function run(slot, fn)
         local k0 = collectgarbage('count')
         local t0 = Clock.now_us()
         for _ = 1, per do fn() end
         local d = Clock.elapsed_us(t0)
         acc[slot].kb = acc[slot].kb + (collectgarbage('count') - k0)
         if d then acc[slot].us = acc[slot].us + d else timed = false end
      end
      local d1 = _digest(true)
      local okB, errB, pubs, effects, scripts = _observed(function()
         collectgarbage('stop')
         gc_stopped = true
         for _ = 1, blocks do
            run('live', function() ms:_enable_network(net, graph) end)
            run('stock', function() stock(ms, net, graph) end)
            run('check', function() Vm.would_skip(ms, net, graph) end)
         end
      end)
      collectgarbage('restart')
      gc_stopped = false
      assert(okB, 'bench body failed: ' .. tostring(errB))
      out.state_equal_n = (_digest(true) == d1) and 1 or 0
      out.publications, out.effects, out.scripts = pubs, effects, scripts
      out.timing = timed and 'host_us' or 'unavailable'
      local n = out.reps
      for slot, a in pairs(acc) do
         out[slot .. '_us_per'] = timed and (math.floor(a.us / n * 100 + 0.5) / 100) or -1
         out[slot .. '_bytes_per'] = math.floor(a.kb * 1024 / n + 0.5)
      end
      out.live_kind = _live(Vm) and 'fix' or 'stock'
      _counters(out)
      out.ok_n = 1
   end)
   if gc_stopped then collectgarbage('restart') end
   if not ok then out.err = tostring(err) end
   log:always('V536CELL bench ok=%d live=%s timing=%s reps=%s live_us=%s stock_us=%s check_us=%s live_b=%s stock_b=%s check_b=%s equal=%s pubs=%s err=%s',
      out.ok_n, tostring(out.live_kind), tostring(out.timing), tostring(out.reps), tostring(out.live_us_per), tostring(out.stock_us_per),
      tostring(out.check_us_per), tostring(out.live_bytes_per), tostring(out.stock_bytes_per), tostring(out.check_bytes_per),
      tostring(out.state_equal_n), tostring(out.publications), out.err)
   return out
end

-- G-1043, read-only and alike in both legs (control binds the predicate read-only): the live components' own form,
-- then the predicate on the current no-op state as it is, with axle1 carrying a delegating instance slot, with axle1
-- on a chained metatable that reaches the class, and restored. Each change is undone before the next step and on
-- any error. No pass runs, so the network is not disqualified.
function CELL.forms(arg)
   local out = { ok_n = 0, err = '', restored_n = 0 }
   local mc, mt0, slot_set, gc_stopped = nil, nil, false, false
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local net, graph = _net()
      assert(net and graph, 'no fixture network')
      local Vm = V()
      if not _live(Vm) then Vm.bind() end
      local MC = radiant.mods.require(MC_PATH)
      assert(type(MC) == 'table', 'ACE MechanicalComponent missing')
      out.class_self_index_n = rawequal(rawget(MC, '__index'), MC) and 1 or 0
      out.members, out.genuine = 0, 0
      for _, e in pairs(net.entities) do
         out.members = out.members + 1
         local c = e:get_component(MECH)
         if c ~= nil and rawequal(getmetatable(c), MC) and type(rawget(c, '_sv')) == 'table'
               and c.get_power_produced == rawget(MC, 'get_power_produced') and c.get_power_consumed == rawget(MC, 'get_power_consumed')
               and c.get_resistance == rawget(MC, 'get_resistance') and c.set_power_percentage == rawget(MC, 'set_power_percentage') then
            out.genuine = out.genuine + 1
         end
      end
      local d0, m0 = _digest(true), _marks()
      local s1, w1 = Vm.would_skip(ms, net, graph)
      out.base_skip_n, out.base_why = s1 and 1 or 0, tostring(w1)
      mc = _valid(fx.ents.axle1) and fx.ents.axle1:get_component(MECH) or nil
      assert(mc ~= nil and rawget(mc, 'get_resistance') == nil, 'axle1 has no plain mechanical component')
      local gr = rawget(MC, 'get_resistance')
      rawset(mc, 'get_resistance', function(self) return gr(self) end)
      slot_set = true
      local s2, w2 = Vm.would_skip(ms, net, graph)
      rawset(mc, 'get_resistance', nil)
      slot_set = false
      out.method_skip_n, out.method_why = s2 and 1 or 0, tostring(w2)
      assert(rawequal(getmetatable(mc), MC), 'axle1 component is not a plain instance of the class')
      mt0 = MC
      local Sub = setmetatable({}, { __index = MC })
      Sub.__index = Sub
      setmetatable(mc, Sub)
      local s3, w3 = Vm.would_skip(ms, net, graph)
      setmetatable(mc, mt0)
      mt0 = nil
      out.form_skip_n, out.form_why = s3 and 1 or 0, tostring(w3)
      local s4, w4 = Vm.would_skip(ms, net, graph)
      out.restored_skip_n, out.restored_why = s4 and 1 or 0, tostring(w4)
      out.restored_n = (rawget(mc, 'get_resistance') == nil and rawequal(getmetatable(mc), MC)) and 1 or 0
      -- the predicate alone on this state, GC stopped for the loop only (recorded)
      local reps = 50
      collectgarbage('stop')
      gc_stopped = true
      local k0 = collectgarbage('count')
      for _ = 1, reps do Vm.would_skip(ms, net, graph) end
      local k1 = collectgarbage('count')
      collectgarbage('restart')
      gc_stopped = false
      out.check_alloc_bytes_per = math.floor((k1 - k0) * 1024 / reps + 0.5)
      local m1 = _marks()
      out.d_calls = m1.calls - m0.calls
      out.d_passes = (m1.passes + m1.cell_passes) - (m0.passes + m0.cell_passes)
      out.d_skipped = (m1.skipped + m1.cell_skipped) - (m0.skipped + m0.cell_skipped)
      out.state_equal_n = (_digest(true) == d0) and 1 or 0
      out.ok_n = 1
   end)
   if gc_stopped then collectgarbage('restart') end
   if mc ~= nil and slot_set then pcall(rawset, mc, 'get_resistance', nil) end
   if mc ~= nil and mt0 ~= nil then pcall(setmetatable, mc, mt0) end
   if not ok then out.err = tostring(err) end
   log:always('V536CELL forms ok=%d genuine=%s/%s base=%s method=%s/%s form=%s/%s restored=%s/%s alloc=%s equal=%s err=%s', out.ok_n,
      tostring(out.genuine), tostring(out.members), tostring(out.base_skip_n), tostring(out.method_skip_n), tostring(out.method_why),
      tostring(out.form_skip_n), tostring(out.form_why), tostring(out.restored_skip_n), tostring(out.restored_n),
      tostring(out.check_alloc_bytes_per), tostring(out.state_equal_n), out.err)
   return out
end

function CELL.topology(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local key = tostring(arg and arg.which or 'axle2')
      local e = fx.ents[key]
      assert(_valid(e) and key ~= 'wheel', 'no removable fixture entity ' .. key)
      fx.mark = _marks()
      radiant.entities.destroy_entity(e)
      out.removed = key
      out.gone_n = _valid(e) and 0 or 1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.fault(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents, 'no fixture; setup first')
      local ms = _service()
      local V130 = V130m()
      local wheel = fx.ents.wheel
      local value = tonumber(arg and arg.value) or 0
      local ci = wheel:add_component('stonehearth_ace:component_info')
      local real = ci.set_component_detail
      local armed = true
      rawset(ci, 'set_component_detail', function(self, ...)
         if armed then
            armed = false
            error('v536 cell injected publication fault', 0)
         end
         return real(self, ...)
      end)
      fx.mark = _marks()
      local okF, errF
      local okRun, errRun = pcall(function()
         wheel:get_component('stonehearth_ace:water_wheel'):_clockwise_changed({ waterfall_volume = { value = value } })
         local net = _net()
         assert(net, 'no fixture network')
         out.net_id = tostring(net.id)
         V130._v541_cell_active = true
         okF, errF = pcall(ms._update_network, ms, net.id)
         V130._v541_cell_active = false
      end)
      V130._v541_cell_active = false
      rawset(ci, 'set_component_detail', nil)
      -- the fixture's own V-541 retry record is dropped so no later identical publication books a product retry
      local mc = wheel:get_component(MECH)
      if mc and rawget(mc, '_aoc_v541_failed') ~= nil then rawset(mc, '_aoc_v541_failed', nil) end
      assert(okRun, errRun)
      out.threw_n = okF and 0 or 1
      out.fault_err = okF and '' or tostring(errF)
      out.fault_consumed_n = armed and 0 or 1
      out.override_removed_n = rawget(ci, 'set_component_detail') == nil and 1 or 0
      local net = _net()
      out.disq_n = (net and V().state(ms).disq[net.id]) and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL fault ok=%d threw=%s consumed=%s disq=%s err=%s', out.ok_n, tostring(out.threw_n),
      tostring(out.fault_consumed_n), tostring(out.disq_n), out.err)
   return out
end

-- ---- natural delivery (G-1132): real water through the wheel's clockwise region ----

local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local TERRAIN_TAG = 200   -- the hills tag the shipped water tests build with (stonehearth_tests/water_test.lua:60)

-- The wheel's clockwise signal region in the world exactly as ACE places it: translated by the grid location, not
-- rotated (water_signal.lua:109).
local function _cw_world()
   local e = fx.ents.wheel
   local data = radiant.entities.get_component_data(e, 'stonehearth_ace:water_wheel')
   assert(data and data.signal_regions and data.signal_regions.clockwise, 'wheel has no clockwise signal region')
   local r = Region3()
   r:load(data.signal_regions.clockwise)
   local loc = radiant.entities.get_world_grid_location(e)
   assert(loc, 'wheel not in the world')
   return r:translated(loc):get_bounds()
end

-- A sealed reservoir on a one-voxel slab right above the clockwise columns, extending away from the wheel (-x), D water
-- layers deep, filled through hydrology's own create_water_body_with_region. The whole box must be air first.
function CELL.basin(arg)
   local out = { ok_n = 0, err = '', box_empty_n = 0, body = -1 }
   local ok, err = pcall(function()
      assert(fx.ents and fx.natural and _valid(fx.ents.wheel), 'no natural fixture; setup { natural = true } first')
      assert(fx.basin == nil, 'basin already built')
      local D = math.max(4, math.min(16, tonumber(arg and arg.depth) or 12))
      local b = _cw_world()
      local sy = b.max.y
      local x0, x1 = b.min.x - 8, b.max.x
      local z0, z1 = b.min.z - 1, b.max.z + 1
      local box = Cube3(Point3(x0 - 1, sy, z0 - 1), Point3(x1 + 1, sy + D + 2, z1 + 1))
      out.cw = _cube_str(b)
      out.slab_y = sy
      out.box = _cube_str(box)
      out.box_empty_n = radiant.terrain.intersect_cube(box):empty() and 1 or 0
      assert(out.box_empty_n == 1, 'reservoir box is not empty')
      fx.basin = { box = box, cw = b, sy = sy }
      radiant.terrain.add_cube(Cube3(Point3(x0 - 1, sy, z0 - 1), Point3(x1 + 1, sy + 1, z1 + 1), TERRAIN_TAG))
      radiant.terrain.add_cube(Cube3(Point3(x0 - 1, sy + 1, z0 - 1), Point3(x0, sy + D + 2, z1 + 1), TERRAIN_TAG))
      radiant.terrain.add_cube(Cube3(Point3(x1, sy + 1, z0 - 1), Point3(x1 + 1, sy + D + 2, z1 + 1), TERRAIN_TAG))
      radiant.terrain.add_cube(Cube3(Point3(x0, sy + 1, z0 - 1), Point3(x1, sy + D + 2, z0), TERRAIN_TAG))
      radiant.terrain.add_cube(Cube3(Point3(x0, sy + 1, z1), Point3(x1, sy + D + 2, z1 + 1), TERRAIN_TAG))
      local water = Region3(Cube3(Point3(x0, sy + 1, z0), Point3(x1, sy + 1 + D, z1)))
      local body = stonehearth.hydrology:create_water_body_with_region(water, D - 0.5)
      fx.basin.body_id = body and body:get_id() or nil
      out.body = fx.basin.body_id or -1
      out.water_level = body and body:get_component('stonehearth:water'):get_water_level() or -1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL basin ok=%d cw=%s slab_y=%s box=%s empty=%s body=%s level=%s err=%s', out.ok_n, tostring(out.cw),
      tostring(out.slab_y), tostring(out.box), tostring(out.box_empty_n), tostring(out.body), tostring(out.water_level), out.err)
   return out
end

-- Removes the slab voxels over the clockwise columns: a terrain change like digging; hydrology does the rest.
function CELL.open(arg)
   local out = { ok_n = 0, err = '', holes = 0 }
   local ok, err = pcall(function()
      assert(fx.basin and fx.basin.body_id, 'no basin')
      local b, sy = fx.basin.cw, fx.basin.sy
      out.holes = (b.max.x - b.min.x) * (b.max.z - b.min.z)
      fx.mark = _marks()
      radiant.terrain.subtract_cube(Cube3(Point3(b.min.x, sy, b.min.z), Point3(b.max.x, sy + 1, b.max.z)))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V536CELL open ok=%d holes=%s err=%s', out.ok_n, tostring(out.holes), out.err)
   return out
end

-- The wheel's own signal values and output, and the product counters since 'open' (read only).
function CELL.water(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.ents and _valid(fx.ents.wheel), 'no wheel')
      local wheel = fx.ents.wheel
      local ww = wheel:get_component('stonehearth_ace:water_wheel')
      local sv = ww and ww._sv or {}
      out.bottom_percent = sv.bottom_percent
      out.clockwise_percent = sv.clockwise_percent
      out.counterclockwise_percent = sv.counterclockwise_percent
      local ws = wheel:get_component('stonehearth_ace:water_signal')
      local sig = ws and ws:get_signal('water_wheel:clockwise')
      out.cw_waterfall_volume = sig and sig:get_waterfall_volume() or -1
      local n = 0
      if fx.basin then
         for _, e in pairs(radiant.terrain.get_entities_in_cube(fx.basin.cw) or {}) do
            if e:get_component('stonehearth:waterfall') then n = n + 1 end
         end
      end
      out.cw_waterfalls = n
      local mc = wheel:get_component(MECH)
      out.wheel_produces = mc and mc._sv.produces
      out.wheel_reverse = mc and tostring(mc._sv.should_reverse_override)
      local now, m = _marks(), fx.mark or _marks()
      out.d_skipped = now.skipped - (m.skipped or 0)
      out.d_passes = now.passes - (m.passes or 0)
      out.d_cell_skipped = now.cell_skipped - (m.cell_skipped or 0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Water bodies located in the fixture area (the reservoir first, so nothing flows while the rest goes), then the added
-- terrain box (verified empty before 'basin', so removing it restores the air).
local function _teardown_basin(out)
   local site, basin = fx.site, fx.basin
   if not (site and basin) then return end
   local bx = basin.box
   local area = Cube3(Point3(math.min(bx.min.x, site.x - 4) - 12, site.y - 4, math.min(bx.min.z, site.z - 4) - 12),
                      Point3(math.max(bx.max.x, site.x + 4) + 12, bx.max.y + 1, math.max(bx.max.z, site.z + 8) + 12))
   local first, rest = nil, {}
   for id, e in pairs(stonehearth.hydrology._sv._water_bodies or {}) do
      local loc = _valid(e) and radiant.entities.get_world_grid_location(e)
      if loc and area:contains(loc) then
         if id == basin.body_id then first = e else rest[#rest + 1] = e end
      end
   end
   if first then table.insert(rest, 1, first) end
   for _, e in ipairs(rest) do
      if _valid(e) then
         stonehearth.hydrology:destroy_water_body(e)
         out.water_destroyed = out.water_destroyed + 1
      end
   end
   radiant.terrain.subtract_cube(bx)
   out.terrain_removed = 1
   out.terrain_left = radiant.terrain.intersect_cube(bx):empty() and 0 or 1
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', destroyed = 0, left = 0, networks_left = 0, listeners_left = 0, water_destroyed = 0,
                 terrain_removed = 0, terrain_left = 0 }
   local ok, err = pcall(function()
      local Vm = V()
      local ms = _service()
      _teardown_basin(out)
      for _, key in ipairs(ORDER) do
         local e = fx.ents and fx.ents[key]
         if _valid(e) then
            radiant.entities.destroy_entity(e)
            out.destroyed = out.destroyed + 1
            if _valid(e) then out.left = out.left + 1 end
         end
      end
      for _, id in ipairs(fx.ids or {}) do
         for _, net in pairs(ms._networks) do
            if net.entities[id] then out.networks_left = out.networks_left + 1 end
         end
         if ms._entity_listeners[id] then out.listeners_left = out.listeners_left + 1 end
      end
      if fx.obs then rawset(ms, '_enable_network', fx.obs.prev) end
      out.observer_removed_n = (fx.obs == nil or rawget(ms, '_enable_network') == fx.obs.prev) and 1 or 0
      for _, id in ipairs(fx.ids or {}) do Vm._cell_ids[id] = nil end
      Vm._in_cell = false
      _counters(out)
   end)
   if not ok then out.err = tostring(err) end
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v536_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 65222a46
