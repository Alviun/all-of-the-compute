--[[
   V-564 harness fixture (route aoc:drive_v564 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC. A disposable player_1 citizen is the worker. Per arm: a disposable source crate
   whose filter accepts nothing (its logs are restockable and the village director never queues them) holds a primary
   log and three extra logs; a destination crate, also accepting nothing, is pre-filled so that a REAL
   reserve_space(1 + 3) is capped to the arm's total q. A disposable RestockDirector carries one errand built from those
   real objects and that lease, as _generate_next_errand stores it. The LIVE ExecuteRestockErrand._try_take_errand
   (R275's replica with the V-564 hook, the ACE-form replica, or the original in the control leg) takes it for the
   citizen; the REAL PutAnother think chain (7 thinks, as FillBackpackFromItems runs it, through the live
   _find_path_to_item chain) then plans the extra pickups with the citizen's REAL sync pathfinder and real AI leases.
   The planned backpack (ai.CURRENT.storage) is the AI frame's state, modelled as in the offline test. Teardown in the
   same RPC: every think through its own stop_thinking (leases released), the errand action through stop_thinking
   (listeners, timer, give_up), the reservation lease destroyed, the director destroyed, every fixture entity and the
   citizen destroyed.
     run {arms}   arms = 'n1,n2,n3,f1': n<q> destination 12 voxels away with total q; f1 110 voxels away with total 1
   Natural delivery (deliver_*, below): the village's own RESTOCK director and hauler, no disposable director.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v564_cell'))
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local CRATE_URI = 'stonehearth:containers:small_crate'
local KEY = 'player_1/aoc_v564_cell'
local EXEC = 'stonehearth.ai.actions.execute_restock_errand_action'
local PUT = 'stonehearth.ai.actions.put_another_restockable_item_into_backpack_action'
local ARMS = {
   n1 = { q = 1, dist = 12, sz = 0 },
   n2 = { q = 2, dist = 12, sz = 8 },
   n3 = { q = 3, dist = 12, sz = 16 },
   f1 = { q = 1, dist = 110, sz = 24 },
}

local function V()
   local m = require 'patches.v564_nearcap'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _arm(name, spec, worker, o, base_x)
   local r = { name = name, q_want = spec.q, ok_n = 0, took_n = 0 }
   local made, crates = {}, {}
   local d, act, act_ai, lease = nil, nil, nil, nil
   local thinks = {}
   local inv = stonehearth.inventory:get_inventory('player_1')
   local function crate(p)
      local c = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
      radiant.terrain.place_entity(c, p, { force_iconic = false })
      crates[#crates + 1] = c
      local sc = c:get_component('stonehearth:storage')
      sc:set_filter({})
      return c, sc
   end
   local function log_into(sc)
      local l = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
      made[#made + 1] = l
      sc:add_item(l, true)
      return l
   end
   local ok, err = pcall(function()
      local sp = _ground(o, base_x, spec.sz)
      local src, ssc = crate(sp)
      local dst, dsc = crate(_ground(o, base_x + spec.dist, spec.sz))
      radiant.terrain.place_entity(worker, _ground(o, base_x - 2, spec.sz))
      local primary = log_into(ssc)
      local extras = {}
      local fixture = { [primary:get_id()] = true }
      for i = 1, 3 do extras[i] = log_into(ssc); fixture[extras[i]:get_id()] = true end
      for _ = 1, dsc:get_capacity() - spec.q do log_into(dsc) end
      local passed = 0
      for id in pairs(fixture) do if ssc:get_passed_items()[id] then passed = passed + 1 end end
      r.src_passed = passed
      r.unreserved0 = dsc:get_unreserved_space()
      local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
      d = RD(inv, false, function() return false end)
      local filter = function(item) return fixture[item:get_id()] == true end
      d._storage_filters[dst:get_id()] = KEY
      d._storages_by_filter[KEY] = { filter_fn = filter, storages = { [dst:get_id()] = dst }, high_quality_storages = {}, fullness_listeners = {} }
      lease = dsc:reserve_space(nil, 'aoc v564 cell', 1 + #extras)
      assert(lease, 'destination refused the reservation')
      r.q = lease.quantity
      local errand = { id = 1, filter_fn = filter, filter_key = KEY, main_item = primary, item_location = radiant.entities.get_world_location(src),
                       extra_items = extras, storage = dst, storage_space_lease = lease }
      d._errands[1] = errand
      errand.score = d:_rate_errand(errand)
      -- the live producer
      local cls = radiant.mods.require(EXEC)._base_action
      act = setmetatable({}, { __index = cls })
      local think = nil
      act_ai = { set_utility = function() end, set_think_output = function(_, t) think = t end,
                 set_debug_progress = function() end, reject = function() r.rejected_n = 1 end }
      local took = act:_try_take_errand(act_ai, worker, d, 'player_1')
      r.took_n = took and 1 or 0
      assert(took and think, 'the live producer did not take the errand')
      r.max_items = think.max_items
      -- the real PutAnother think chain over the planned backpack
      local PA = radiant.mods.require(PUT)
      local cap = stonehearth.constants.backpack.MAX_CAPACITY
      local items = { [primary:get_id()] = primary }
      local planned = { items = items, full = false }
      planned.add_item = function(self, it) self.items[it:get_id()] = it; self.full = radiant.size(self.items) >= cap end
      local ai2 = { CURRENT = { storage = planned, location = radiant.entities.get_world_grid_location(worker), self_reserved = {} },
                    set_debug_progress = function() end, set_think_output = function() end }
      local args = { range = 32, candidates = think.extra_items, storage = think.storage, owner_player_id = think.owner_player_id,
                     reserve_space = false, max_items = think.max_items, filter_fn = think.fill_backpack_filter_fn }
      for _ = 1, cap - 1 do
         local a = setmetatable({}, { __index = PA })
         thinks[#thinks + 1] = a
         a:start_thinking(ai2, worker, args)
      end
      r.total = radiant.size(items)
      r.thinks_ai, r.thinks_args = ai2, args
      r.ok_n = 1
   end)
   if not ok then r.err = tostring(err) end
   -- owned teardown, every step through the owning method
   for _, a in ipairs(thinks) do pcall(function() a:stop_thinking(r.thinks_ai, worker, r.thinks_args) end) end
   r.thinks_ai, r.thinks_args = nil, nil
   local leased = 0
   for _, l in ipairs(made) do
      pcall(function() if l:is_valid() and stonehearth.ai:get_ai_lease_owner(l, 'player_1') ~= nil then leased = leased + 1 end end)
   end
   r.leases_left = leased
   if act then pcall(function() act:stop_thinking(act_ai, worker, {}) end) end
   if lease then pcall(function() lease:destroy() end) end
   pcall(function() r.unreserved_after = crates[2] and crates[2]:get_component('stonehearth:storage'):get_unreserved_space() or -1 end)
   if d then pcall(function() d:destroy() end) end
   local destroyed = 0
   for _, l in ipairs(made) do
      pcall(function()
         if l:is_valid() then
            local c = inv:container_for(l)
            local sc = c and c:get_component('stonehearth:storage')
            if sc then sc:remove_item(l:get_id()) end
            radiant.entities.destroy_entity(l)
         end
         if not l:is_valid() then destroyed = destroyed + 1 end
      end)
   end
   for _, c in ipairs(crates) do
      pcall(function()
         if c:is_valid() then radiant.entities.destroy_entity(c) end
         if not c:is_valid() then destroyed = destroyed + 1 end
      end)
   end
   r.destroyed = destroyed
   r.expected = #made + #crates
   return r
end

function CELL.run(arg)
   local out = { ok_n = 0, arms = {} }
   local cls = radiant.mods.require(EXEC)._base_action
   out.fix_mode = tostring(rawget(cls, '_aoc_v564') or 'none')
   local Vm = V()
   local c0 = { capped = Vm.counters.capped, cell_capped = Vm.counters.cell_capped, prevented = Vm.counters.prevented }
   Vm._cell_active = true
   local worker = nil
   local ok, err = pcall(function()
      local o = _origin()
      worker = stonehearth.population:get_population('player_1'):create_new_citizen()
      local list = tostring(arg and arg.arms or 'n1,n2,n3,f1')
      local x = tonumber(arg and arg.dx) or -60
      for name in list:gmatch('[^,]+') do
         local spec = ARMS[name]
         assert(spec, 'unknown arm ' .. name)
         local r = _arm(name, spec, worker, o, x)
         out.arms[#out.arms + 1] = r
         out[name .. '_total'] = r.total or -1
         out[name .. '_max'] = r.max_items or -1
         out[name .. '_q'] = r.q or -1
         out[name .. '_took'] = r.took_n
         out[name .. '_passed'] = r.src_passed or -1
         out[name .. '_leases_left'] = r.leases_left
         out[name .. '_reserved_back'] = (r.unreserved_after ~= nil and r.unreserved_after == r.unreserved0) and 1 or 0
         out[name .. '_destroyed'] = (r.destroyed == r.expected) and 1 or 0
         out[name .. '_err'] = r.err
      end
      out.ok_n = 1
   end)
   Vm._cell_active = false
   if not ok then out.err = tostring(err) end
   pcall(function() if worker and worker:is_valid() then radiant.entities.destroy_entity(worker) end end)
   out.worker_destroyed_n = (worker == nil or not worker:is_valid()) and 1 or 0
   out.cell_capped = Vm.counters.cell_capped - c0.cell_capped
   out.capped = Vm.counters.capped - c0.capped
   out.prevented = Vm.counters.prevented - c0.prevented
   out.delivered = Vm.counters.delivered
   log:always('V564CELL run ok=%d mode=%s n1=%s/%s n2=%s/%s n3=%s/%s f1=%s/%s err=%s', out.ok_n, out.fix_mode,
      tostring(out.n1_max), tostring(out.n1_total), tostring(out.n2_max), tostring(out.n2_total), tostring(out.n3_max), tostring(out.n3_total),
      tostring(out.f1_max), tostring(out.f1_total), tostring(out.err))
   out.arms = nil   -- the flat fields above carry the verdict; nested entity rows are not serializable
   return out
end

-- ---- natural delivery (G-963/G-994 shape) ----------------------------------------------------------------------------
--[[
   The default composition: v564_fix at its default, V564._cell_active never raised, nothing wrapped, no director made by
   the cell. Per attempt the fixture is one crate whose exact filter accepts a uri the village does not hold, pre-filled
   with that uri up to DV_Q free slots, and -- once the village's own RESTOCK director has registered the crate -- four
   ground items of the uri a few blocks from it (a primary plus MAX_EXTRA_ITEMS extras). The director pops one, its real
   NearbyItemSearch finds the others and its real reserve_space(1 + extras) is capped to DV_Q (restock_director.lua:805-846),
   so the errand is near with a reserved total below its extras. A village hauler takes it through the live
   _try_take_errand (R275's replica with the V-564 near cap): max_items = DV_Q - 1, and its PutAnother think at the reserved
   total stops where the original would have searched once more over the remaining extras; the product books its bounded
   `V564 DELIVERED #1` there (v564_nearcap.lua:272-303). The hauler then carries the errand.
   A read-only game-loop observer follows the inventory's live director (ace_inventory.lua:180-187 reboots an idle one
   with a queue after 3 game hours, ~25 real s at the harness clock: the fixture follows the new director and a lost
   errand is regenerated from the same items), places the items, snapshots the fixture errand, and records which fixture
   items were ever carried (neither in the world nor in the crate) and how many reached the crate. Nothing is called on
   the director, the action or the product.
     deliver_setup      precheck (nothing is created on refusal), then the first crate and the observer
     deliver_state      the observer's record of the current attempt and the product counter deltas
     deliver_next       a fresh attempt (new uri, crate and place) after an unsuitable errand or a host timeout
     deliver_cleanup    listeners off, open fixture errands failed through the director, every fixture entity destroyed
]]
local MPGate = require 'lib.mp_gate'
local DV_PLAYER = 'player_1'
local DV_URIS = { 'stonehearth:resources:feathers:ostrich_feathers', 'stonehearth:resources:feathers:duckduck_feathers',
                  'stonehearth_ace:resources:feathers:duck_feathers' }
local DV_Q = 2
local DV_DX = 45
local DV_DZ = { -35, -15, 5 }
local DV_ITEM_OFFSETS = { { 2, 1 }, { 3, -1 }, { 4, 1 }, { 5, -1 } }
local DV_COUNTERS = { 'capped', 'kept', 'cell_capped', 'prevented', 'probe_err', 'delegated_mp', 'delivered' }
local DV_FIELDS = { 'attempt', 'uri', 'phase', 'dst_id', 'dst_filter_exact', 'prefill', 'free0', 'placed_loop', 'errand_id', 'main_id', 'q', 'extras',
                    'extra_ids', 'dst_match', 'near_n', 'taken_by', 'started_n', 'started_by', 'canceled', 'settled_loop', 'errands_seen' }
local dv = {}

local function _dv_director()
   local inv = stonehearth.inventory:get_inventory(DV_PLAYER)
   local types = stonehearth.constants.inventory.restock_director.types
   return inv and inv:get_restock_director(types.RESTOCK), inv
end

local function _dv_id(e)
   return (e ~= nil and e:is_valid()) and e:get_id() or -1
end

local function _dv_attempt_of(errand_id)
   local a = dv.cur
   if a and errand_id ~= nil and a.errand_id == errand_id then return a end
end

local function _dv_on_started(errand_id, entity)
   local a = _dv_attempt_of(errand_id)
   if a then
      a.started_n = a.started_n + 1
      a.started_by = _dv_id(entity)
   end
end

local function _dv_on_canceled(errand_id)
   local a = _dv_attempt_of(errand_id)
   if a then a.canceled = a.canceled + 1 end
end

local function _dv_listen(d)
   for _, key in ipairs({ 'on_started', 'on_canceled' }) do
      if dv[key] then
         dv[key]:destroy()
         dv[key] = nil
      end
   end
   if d then
      dv.on_started = radiant.events.listen(d, 'stonehearth:restock:errand_started', function(errand_id, entity) _dv_on_started(errand_id, entity) end)
      dv.on_canceled = radiant.events.listen(d, 'stonehearth:restock:errand_canceled', function(errand_id) _dv_on_canceled(errand_id) end)
   end
end

-- an errand of the director whose main item is one of this attempt's ground items
local function _dv_fixture_errand(d, a)
   for id in pairs(a.ids) do
      local eid = d._covered_items[id]
      local e = eid and d._errands[eid]
      if e and e.main_item and e.main_item:is_valid() and a.ids[e.main_item:get_id()] then
         return eid, e
      end
   end
end

local function _dv_snapshot(a, eid, e)
   a.errand_id = eid
   a.main_id = _dv_id(e.main_item)
   local ids = {}
   for _, x in ipairs(e.extra_items or {}) do ids[#ids + 1] = _dv_id(x) end
   a.extras = #ids
   a.extra_ids = table.concat(ids, ',')
   a.q = e.storage_space_lease and tonumber(e.storage_space_lease.quantity) or -1
   a.dst_match = (_dv_id(e.storage) == a.dst_id) and 1 or 0
   local ml = e.main_item and radiant.entities.get_world_grid_location(e.main_item)
   local sl = e.storage and radiant.entities.get_world_grid_location(e.storage)
   local lim = stonehearth.constants.inventory.MAX_IGNORE_MAX_ITEMS_DISTANCE
   a.near_n = (ml and sl and ml:distance_to_squared(sl) < lim * lim) and 1 or 0
   a.errands_seen = a.errands_seen + 1
end

-- items of this attempt: in the crate, ever carried (valid, out of the world and not in the crate)
local function _dv_track(a)
   local sc = a.dst and a.dst:is_valid() and a.dst:get_component('stonehearth:storage')
   local in_dst, now = 0, 0
   for _, e in ipairs(a.items) do
      if e:is_valid() then
         local id = e:get_id()
         if sc and sc:contains_item(id) then
            in_dst = in_dst + 1
         elseif radiant.entities.get_world_grid_location(e) == nil then
            now = now + 1
            a.carried[id] = true
         end
      end
   end
   a.in_dst = in_dst
   a.carried_now = now
end

local function _dv_place(a)
   local o = _origin()
   for i, off in ipairs(DV_ITEM_OFFSETS) do
      local e = radiant.entities.create_entity(a.uri, { owner = DV_PLAYER })
      a.items[#a.items + 1] = e
      a.ids[e:get_id()] = i
      radiant.terrain.place_entity(e, _ground(o, a.dx + off[1], a.dz + off[2]), { force_iconic = false })
      if dv.inv and not dv.inv:contains_item(e) then dv.inv:add_item(e) end
   end
   a.placed_loop = dv.loops
end

local function _dv_step()
   local a = dv.cur
   if not a then return end
   local d = _dv_director()
   if d ~= dv.director then
      -- the watchdog rebooted the director: follow the new one; an errand it held is lost and regenerated from the items
      dv.director_reboots = dv.director_reboots + 1
      dv.director = d
      _dv_listen(d)
      if a.phase == 'errand' then
         a.errands_lost = a.errands_lost + 1
         a.errand_id = nil
         a.phase = 'watch'
      end
      if not d then return end
   end
   if a.phase ~= 'wait_storage' then _dv_track(a) end
   if a.phase == 'wait_storage' then
      if d._storage_filters[a.dst_id] == a.dst_key then
         if not a.placed_loop then _dv_place(a) end
         a.phase = 'watch'
      end
   elseif a.phase == 'watch' then
      local eid, e = _dv_fixture_errand(d, a)
      if e then
         _dv_snapshot(a, eid, e)
         -- a carrier when the cap (q - 1 extras) stops before the extras run out: q >= 1 and extras >= q, near, into the crate
         if a.q >= 1 and a.extras >= a.q and a.dst_match == 1 and a.near_n == 1 then
            a.seen[#a.seen + 1] = tostring(eid) .. '=' .. tostring(a.q)
            a.phase = 'errand'
         else
            a.phase = 'unsuitable'
         end
      end
   elseif a.phase == 'errand' then
      local e = d._errands[a.errand_id]
      if e == nil then
         a.phase = 'settled'
         a.settled_loop = dv.loops
      elseif e.executor ~= nil then
         a.taken_by = _dv_id(e.executor)
      end
   end
end

local function _dv_unlisten_loop()
   if dv.loop then
      dv.loop:destroy()
      dv.loop = nil
   end
end

-- the observer never throws into the game loop: a fault is recorded and the observer removes itself
local function _dv_tick()
   if not dv.attempts then return end
   dv.loops = dv.loops + 1
   local ok, err = pcall(_dv_step)
   if not ok then
      dv.obs_err = tostring(err)
      if dv.cur then dv.cur.phase = 'observer_fault' end
      _dv_unlisten_loop()
   end
end

local function _dv_new_attempt(k)
   local a = { attempt = k, uri = DV_URIS[k], dx = DV_DX, dz = DV_DZ[k], phase = 'wait_storage', items = {}, ids = {}, prefill_items = {}, carried = {},
               started_n = 0, started_by = 0, canceled = 0, errands_seen = 0, errands_lost = 0, in_dst = 0, carried_now = 0, seen = {} }
   a.dst_key = DV_PLAYER .. '/filter:exact:' .. a.uri   -- restock_director.lua:1092-1095
   dv.attempts[k] = a
   dv.cur = a
   local c = radiant.entities.create_entity(CRATE_URI, { owner = DV_PLAYER })
   a.dst = c
   dv.mutated = 1
   radiant.terrain.place_entity(c, _ground(_origin(), a.dx, a.dz), { force_iconic = false })
   a.dst_id = c:get_id()
   local sc = c:get_component('stonehearth:storage')
   assert(sc, 'the fixture crate has no storage component')
   sc:set_exact_filter(a.uri)
   a.dst_filter_exact = ((sc:get_filter() or {}).is_exact_filter == true) and 1 or 0
   -- pre-fill to DV_Q free slots with the crate's own uri, so the director's reservation is capped there
   for _ = 1, sc:get_capacity() - DV_Q do
      local e = radiant.entities.create_entity(a.uri, { owner = DV_PLAYER })
      a.prefill_items[#a.prefill_items + 1] = e
      sc:add_item(e, true)
   end
   a.prefill = #a.prefill_items
   a.free0 = sc:get_unreserved_space()
end

-- read-only; returns the refusal reason or nil
local function _dv_precheck(out, k)
   local Vm = V()
   local cls = radiant.mods.require(EXEC)._base_action
   local PA = radiant.mods.require(PUT)
   local d, inv = _dv_director()
   local consts = stonehearth.constants.inventory
   local uri = DV_URIS[k]
   out.uri = uri
   out.fix_mode = tostring(rawget(cls, '_aoc_v564') or 'none')
   out.fix_live_n = (out.fix_mode == 'r275' or out.fix_mode == 'ace') and 1 or 0
   out.observer_live_n = (type(PA) == 'table' and rawget(PA, '_aoc_v564') == true) and 1 or 0
   out.cell_flag_n = Vm._cell_active and 1 or 0
   out.delivered = tonumber(Vm.counters.delivered) or 0
   out.mp_latched_n = MPGate.latched() and 1 or 0
   out.director_started_n = (d ~= nil and d._started == true) and 1 or 0
   out.max_extra = tonumber(consts and consts.restock_director and consts.restock_director.MAX_EXTRA_ITEMS) or -1
   local cat = stonehearth.catalog:get_catalog_data(uri)
   out.catalog_item_n = (cat and cat.is_item) and 1 or 0
   local held = inv and inv:get_items_of_type(uri)
   out.village_held = held and (tonumber(held.count) or radiant.size(held.items or {})) or 0
   local cap = radiant.entities.get_component_data(CRATE_URI, 'stonehearth:storage')
   out.crate_capacity = tonumber(cap and cap.capacity) or -1
   if out.fix_live_n ~= 1 or out.observer_live_n ~= 1 then return 'v564_fix is not installed' end
   if out.cell_flag_n ~= 0 then return 'the cell flag is up' end
   if out.delivered ~= 0 then return 'the product receipt is already booked' end
   if out.mp_latched_n ~= 0 then return 'MPGate latched' end
   if out.director_started_n ~= 1 then return 'the village restock director is absent or not started' end
   if out.max_extra < #DV_ITEM_OFFSETS - 1 then return 'MAX_EXTRA_ITEMS below the fixture extras' end
   if out.catalog_item_n ~= 1 then return uri .. ' is not a catalog item' end
   if out.village_held ~= 0 then return 'the village already holds ' .. uri end
   if out.crate_capacity <= DV_Q then return 'the fixture crate cannot be pre-filled below its capacity' end
   return nil
end

local function _dv_state(out)
   local Vm = V()
   local c = Vm.counters
   for _, k in ipairs(DV_COUNTERS) do out['d_' .. k] = (tonumber(c[k]) or 0) - ((dv.c0 and dv.c0[k]) or 0) end
   out.delivered = tonumber(c.delivered) or 0
   out.cell_flag_n = Vm._cell_active and 1 or 0
   out.loops = dv.loops or 0
   out.obs_err = dv.obs_err or ''
   out.observer_n = dv.loop and 1 or 0
   out.director_reboots = dv.director_reboots or 0
   out.attempts_used = #(dv.attempts or {})
   local hist = {}
   for i, a in ipairs(dv.attempts or {}) do hist[#hist + 1] = i .. ':' .. tostring(a.phase) end
   out.history = table.concat(hist, ',')
   local a = dv.cur
   if not a then return end
   for _, k in ipairs(DV_FIELDS) do
      if a[k] ~= nil then out[k] = a[k] end
   end
   out.errands_lost = a.errands_lost
   out.in_dst = a.in_dst
   out.carried_now = a.carried_now
   out.ever_carried = radiant.size(a.carried)
   out.carriers = table.concat(a.seen, ';')   -- every carrier errand of this attempt as id=q (a director reboot regenerates it)
   local sc = a.dst and a.dst:is_valid() and a.dst:get_component('stonehearth:storage')
   out.dst_items = sc and sc:get_num_items() or -1
   out.dst_capacity = sc and sc:get_capacity() or -1
end

function CELL.deliver_setup()
   local out = { ok_n = 0, mutated_n = 0 }
   local ok, err = pcall(function()
      assert(dv.attempts == nil, 'a delivery fixture is armed; deliver_cleanup first')
      local why = _dv_precheck(out, 1)
      if why then
         out.refused = why
         return
      end
      local d, inv = _dv_director()
      dv = { attempts = {}, loops = 0, inv = inv, director = d, director_reboots = 0, c0 = {}, mutated = 0 }
      for _, k in ipairs(DV_COUNTERS) do dv.c0[k] = tonumber(V().counters[k]) or 0 end
      _dv_listen(d)
      dv.loop = radiant.on_game_loop('v564 delivery observer', _dv_tick)
      _dv_new_attempt(1)
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   out.mutated_n = (dv.mutated == 1) and 1 or 0
   log:always('V564DELIVERCELL setup ok=%d uri=%s refused=%s err=%s', out.ok_n, tostring(out.uri), tostring(out.refused), tostring(out.err))
   return out
end

function CELL.deliver_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.attempts, 'delivery fixture not armed')
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_next(arg)
   local out = { ok_n = 0, mutated_n = 0 }
   local ok, err = pcall(function()
      assert(dv.attempts and dv.cur, 'delivery fixture not armed')
      local a = dv.cur
      local k = a.attempt + 1
      if not dv.loop then
         out.refused = 'the observer is gone (observer fault)'
         return
      end
      if a.phase == 'errand' or a.phase == 'settled' then
         out.refused = 'the current attempt is ' .. a.phase
         return
      end
      if k > #DV_URIS then
         out.refused = 'no attempt left'
         return
      end
      local why = _dv_precheck(out, k)
      if why then
         out.refused = why
         return
      end
      a.phase = 'abandoned_' .. tostring(arg and arg.reason or 'host') .. '_' .. a.phase
      _dv_new_attempt(k)
      out.mutated_n = 1
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V564DELIVERCELL next ok=%d uri=%s refused=%s err=%s', out.ok_n, tostring(out.uri), tostring(out.refused), tostring(out.err))
   return out
end

function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, removed_from_storage = 0, errands_failed = 0,
                 errands_left = 0, covered_left = 0, foreign_in_dst = 0, listeners_removed = 0, listeners_left = 0 }
   local errs = {}
   local ok, err = pcall(function()
      if dv.attempts == nil then
         out.nothing_armed_n = 1
         return
      end
      for _, key in ipairs({ 'on_started', 'on_canceled' }) do
         if dv[key] then
            local okd, ed = pcall(function() dv[key]:destroy() end)
            if okd then dv[key] = nil; out.listeners_removed = out.listeners_removed + 1 else errs[#errs + 1] = key .. ': ' .. tostring(ed) end
         end
      end
      if dv.loop then
         local okd, ed = pcall(_dv_unlisten_loop)
         if okd then out.listeners_removed = out.listeners_removed + 1 else errs[#errs + 1] = 'loop: ' .. tostring(ed) end
      end
      out.listeners_left = (dv.on_started and 1 or 0) + (dv.on_canceled and 1 or 0) + (dv.loop and 1 or 0)
      local d = _dv_director()
      local all_ids = {}
      for _, a in ipairs(dv.attempts) do
         for _, e in ipairs(a.items) do if e:is_valid() then all_ids[e:get_id()] = true end end
         for _, e in ipairs(a.prefill_items) do if e:is_valid() then all_ids[e:get_id()] = true end end
      end
      -- an open fixture errand is failed through the director (lease, coverage and a hauler's action released by stock)
      if d then
         local open = {}
         for eid, e in pairs(d._errands) do
            if all_ids[_dv_id(e.main_item)] then open[#open + 1] = eid end
         end
         for _, eid in ipairs(open) do
            local okd, ed = pcall(function() d:mark_errand_failed(eid) end)
            if okd then out.errands_failed = out.errands_failed + 1 else errs[#errs + 1] = 'errand ' .. tostring(eid) .. ': ' .. tostring(ed) end
         end
      end
      local function destroy(e)
         out.created = out.created + 1
         if not e:is_valid() then
            out.already_invalid = out.already_invalid + 1
            return
         end
         local okd, ed = pcall(function()
            local container = dv.inv and dv.inv:container_for(e)
            local sc = container and container:is_valid() and container:get_component('stonehearth:storage')
            if sc and sc:remove_item(e:get_id()) then out.removed_from_storage = out.removed_from_storage + 1 end
            radiant.entities.destroy_entity(e)
         end)
         if okd and not e:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'item: ' .. tostring(ed) end
      end
      for _, a in ipairs(dv.attempts) do
         for _, e in ipairs(a.items) do destroy(e) end
         for _, e in ipairs(a.prefill_items) do destroy(e) end
      end
      for _, a in ipairs(dv.attempts) do
         local c = a.dst
         if c then
            out.created = out.created + 1
            if not c:is_valid() then
               out.already_invalid = out.already_invalid + 1
            else
               local okd, ed = pcall(function()
                  local sc = c:get_component('stonehearth:storage')
                  local left = sc and sc:get_num_items() or 0
                  -- items the village routed into the crate are not fixture items: they are dropped, never destroyed
                  if left > 0 then
                     out.foreign_in_dst = out.foreign_in_dst + left
                     sc:drop_all()
                  end
                  radiant.entities.destroy_entity(c)
               end)
               if okd and not c:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'crate: ' .. tostring(ed) end
            end
         end
      end
      if d then
         for id in pairs(all_ids) do
            if d._covered_items[id] then out.covered_left = out.covered_left + 1 end
         end
         for _, e in pairs(d._errands) do
            if all_ids[_dv_id(e.main_item)] then out.errands_left = out.errands_left + 1 end
         end
      end
      _dv_state(out)
   end)
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and (out.nothing_armed_n == 1 or (#errs == 0 and out.still_valid == 0 and out.listeners_left == 0 and out.errands_left == 0)) then out.ok_n = 1 end
   dv = {}
   log:always('V564DELIVERCELL cleanup ok=%d created=%d destroyed=%d already_invalid=%d still_valid=%d err=%s', out.ok_n, out.created, out.destroyed,
      out.already_invalid, out.still_valid, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v564_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cc8fcc4b
