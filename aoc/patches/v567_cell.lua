--[[
   V-567 harness fixture (route aoc:drive_v567 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A disposable RestockDirector on player_1's real inventory (its storage predicate refuses every storage,
   so it never starts a finder; its inventory listeners are released at once and the cell hands it one destination
   entry) runs the LIVE _generate_next_errand once:
   V-567's replica in the fix leg, ACE's original in the control leg. The primary log and three extra logs sit in a
   disposable source crate whose filter accepts nothing, so the logs are restockable for this director and the village
   director never queues them; the destination crate also accepts nothing, so the village never routes items into it.
   The real NearbyItemSearch finds the extras through its real storage phase. A cell-scoped wrap on
   NearbyItemSearch._done_searching (this search only, removed at cleanup) records V-417/V-334 ownership, makes one
   extra covered by another errand or invalid between the results and done, and snapshots the errand right after the
   real callback returned.
     setup {mode, dx, dz}  fixtures + one generation; mode = dense | covered_first | invalid_middle | reserve_nil
                           (V-779: the destination's capacity is 0 only while the callback runs, so it publishes nothing)
     state                 the snapshot (done_n = 1 once the callback ran)
     cancel                mark_errand_failed through the director: survivors released once, reservation returned
     cleanup               wrap removed, director destroyed, every fixture entity destroyed
   Natural delivery (deliver_*, below): the village's own RESTOCK director, no disposable director, no wrap.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v567_cell'))
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local CRATE_URI = 'stonehearth:containers:small_crate'
local KEY = 'player_1/aoc_v567_cell'
local OTHER_ERRAND = 999999
local S = nil

local function V()
   local m = require 'patches.v567_restockholes'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _classes()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local NIS = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   return RD, NIS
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

local function _crate(p)
   local c = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
   radiant.terrain.place_entity(c, p, { force_iconic = false })
   local sc = c:get_component('stonehearth:storage')
   sc:set_filter({})
   return c, sc
end

local function _log_into(sc)
   local l = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
   S.logs[#S.logs + 1] = l
   sc:add_item(l, true)
   return l
end

local function _nvis(list)
   local n = 0
   for _ in ipairs(list or {}) do n = n + 1 end
   return n
end

-- the cell-scoped wrap: only the fixture's search is observed and injected, every other search delegates
local function _hook(NIS, real_done, src_id)
   return function(self, ...)
      local mine = S ~= nil and not S.hooked and self._entity ~= nil and self._entity:is_valid() and self._entity:get_id() == src_id
      if not mine then
         return real_done(self, ...)
      end
      S.hooked = true
      local snap = S.snap
      local fn = self._filter_fn
      local v417 = require 'patches.v417_fix'
      local v334 = require 'patches.v334_searchowner'
      snap.results_n = #self._results
      snap.v417_during_n = v417._private[fn] ~= nil and 1 or 0
      snap.v334_during_n = (v334._owned and v334._owned[fn] ~= nil) and 1 or 0
      snap.target_n = v417._is_target(fn) == true and 1 or 0
      snap.minted_n = (V()._minted and V()._minted[fn] == true) and 1 or 0
      -- entity identity by id only: luabind cannot compare two different native objects
      local victim_id = nil
      if S.mode == 'covered_first' and self._results[1] then
         victim_id = self._results[1]:get_id()
         S.d._covered_items[victim_id] = OTHER_ERRAND
      elseif S.mode == 'invalid_middle' and self._results[2] then
         local victim = self._results[2]
         victim_id = victim:get_id()
         S.src_sc:remove_item(victim_id)
         radiant.entities.destroy_entity(victim)
      end
      snap.victim = victim_id and S.ids[victim_id] or 0
      -- V-779: the destination has no room when the callback reserves (capacity restored right after it returns)
      local cap = nil
      if S.mode == 'reserve_nil' then
         cap = S.dst_sc:get_capacity()
         S.dst_sc:change_max_capacity(-cap)
      end
      local rets = { pcall(real_done, self, ...) }
      if cap then
         S.dst_sc:change_max_capacity(cap)
         snap.cap_restored_n = S.dst_sc:get_capacity() == cap and 1 or 0
      end
      local pid = S.primary:get_id()
      snap.primary_cov = S.d._covered_items[pid] or 0
      snap.primary_failed_n = S.d._failed_items[pid] ~= nil and 1 or 0
      snap.next_id = S.d._current_errand_id
      snap.errand_id = S.errand_id
      local errand = S.d._errands[S.errand_id]
      snap.errand_n = errand and 1 or 0
      if errand then
         snap.visible = _nvis(errand.extra_items)
         snap.size = radiant.size(errand.extra_items)
         snap.q = errand.storage_space_lease and errand.storage_space_lease.quantity or -1
         local cov = 0
         for _, e in ipairs(S.extras) do
            if e:is_valid() and S.d._covered_items[e:get_id()] == S.errand_id then cov = cov + 1 end
         end
         snap.covered = cov
      end
      local left = 0
      for i = 1, 3 do if self._results[i] ~= nil then left = left + 1 end end
      snap.results_left = left
      snap.v417_after_n = v417._private[fn] ~= nil and 1 or 0
      snap.v334_after_n = (v334._owned and v334._owned[fn] ~= nil) and 1 or 0
      local intact = 0
      local src_id2 = S.src:get_id()
      for _, e in ipairs(S.extras) do
         if e:is_valid() and e:get_id() ~= victim_id then
            local c = S.inv:container_for(e)
            if c and c:get_id() == src_id2 then intact = intact + 1 end
         end
      end
      snap.intact = intact
      snap.done_n = 1
      if not rets[1] then
         snap.err = tostring(rets[2])
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end
end

function CELL.setup(arg)
   assert(S == nil, 'already set up')
   local mode = tostring(arg and arg.mode or 'covered_first')
   local out = { mode = mode, ok_n = 0 }
   local RD, NIS = _classes()
   out.fix_live_n = rawget(RD, '_aoc_v567') == true and 1 or 0
   S = { mode = mode, logs = {}, crates = {}, ids = {}, snap = { done_n = 0 } }
   V()._cell_active = true
   local ok, err = pcall(function()
      local o = _origin()
      local dx, dz = tonumber(arg and arg.dx) or 45, tonumber(arg and arg.dz) or -45
      local src, ssc = _crate(_ground(o, dx, dz))
      local dst, dsc = _crate(_ground(o, dx + 6, dz))
      S.crates = { src, dst }
      S.src, S.src_sc, S.dst, S.dst_sc = src, ssc, dst, dsc
      S.inv = stonehearth.inventory:get_inventory('player_1')
      if mode == 'offworld' then
         -- V-783: the primary sits in a crate that is not in the world (a carried or off-world box), so the search
         -- source (the container, restock_director.lua:168-173) has no world location and the real NearbyItemSearch
         -- finishes inside its constructor (nearby_item_search.lua:77-80)
         local off = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
         local osc = off:get_component('stonehearth:storage')
         osc:set_filter({})
         S.crates[#S.crates + 1] = off
         S.off = off
         S.primary = _log_into(osc)
         if S.inv:container_for(S.primary) ~= off then S.inv:add_item(S.primary, off) end
         assert(S.inv:container_for(S.primary) == off, 'fixture: the off-world crate is not tracked as the primary\'s container')
      else
         S.primary = _log_into(ssc)
      end
      S.extras = {}
      local fixture = { [S.primary:get_id()] = true }
      for i = 1, 3 do
         local e = _log_into(ssc)
         S.extras[i] = e
         S.ids[e:get_id()] = i
         fixture[e:get_id()] = true
      end
      local passed = 0
      for id in pairs(fixture) do if ssc:get_passed_items()[id] then passed = passed + 1 end end
      out.src_passed = passed
      local filter = function(item) return fixture[item:get_id()] == true end
      local d = RD(S.inv, false, function() return false end)
      S.d = d
      -- The fixture director never follows the real inventory's storage events: the crates' set_filter({}) above
      -- queues async storage_filter_changed events (ace_inventory.lua:366) that its own listener (restock_director.lua
      -- :100-101) would route through _on_storage_removed (:507-521) into the hand-built entry below. Its three inventory
      -- listeners (:94-102) are released here; destroy() (:115-118) stays idempotent over the empty list.
      for _, l in ipairs(d._storage_listeners) do l:destroy() end
      d._storage_listeners = {}
      -- the entry has the shape _on_storage_added builds (:458-472), including a fullness handle (inert: this
      -- destination is never filled), so no removal path can index a missing listener (:514)
      d._storage_filters[dst:get_id()] = KEY
      d._storages_by_filter[KEY] = { filter_fn = filter, storages = { [dst:get_id()] = dst }, high_quality_storages = {},
                                     fullness_listeners = { [dst:get_id()] = { destroy = function() end } } }
      local used = false
      rawset(d, '_get_next_restockable_item', function()
         if used then return nil end
         used = true
         return S.primary, dst, filter
      end)
      S.unreserved0 = dsc:get_unreserved_space()
      S.real_done = rawget(NIS, '_done_searching')
      S.hook = _hook(NIS, S.real_done, src:get_id())
      NIS._done_searching = S.hook
      S.errand_id = d._current_errand_id
      local c0 = V().counters
      local sync0, unstuck0 = c0.sync_done or 0, c0.cell_unstuck or 0
      d:_generate_next_errand()
      out.searching_n = d._active_nearby_item_search ~= nil and 1 or 0
      out.sync_done = (V().counters.sync_done or 0) - sync0
      out.cell_unstuck = (V().counters.cell_unstuck or 0) - unstuck0
      out.v783_on_n = V()._v783s == true and 1 or 0
      out.primary_in_world_n = radiant.entities.get_world_location(S.primary) ~= nil and 1 or 0
      if S.off then
         local cf = S.inv:container_for(S.primary)
         out.container_is_offworld_crate_n = (cf == S.off and radiant.entities.get_world_location(S.off) == nil) and 1 or 0
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V567CELL setup mode=%s ok=%d fix_live=%d src_passed=%s err=%s', mode, out.ok_n, out.fix_live_n, tostring(out.src_passed), tostring(out.err))
   return out
end

function CELL.state()
   assert(S ~= nil, 'not set up')
   local out = {}
   for k, v in pairs(S.snap) do out[k] = v end
   local c = V().counters
   out.cell_revealed = c.cell_revealed
   out.revealed = c.revealed
   out.delivered = c.delivered
   out.dense = c.dense
   out.cell_orphan_released = c.cell_orphan_released or -1
   out.orphan_released = c.orphan_released or -1
   out.v779_on_n = V()._v779 == true and 1 or 0
   return out
end

function CELL.cancel()
   assert(S ~= nil and S.snap.done_n == 1, 'nothing to cancel')
   local RD = _classes()
   local out = { ok_n = 0 }
   local adds = {}
   local ok, err = pcall(function()
      rawset(S.d, '_on_item_added', function(self, item, first)
         if item and item:is_valid() then adds[item:get_id()] = (adds[item:get_id()] or 0) + 1 end
         return RD._on_item_added(self, item, first)
      end)
      out.unreserved_held = S.dst_sc:get_unreserved_space()
      S.d:mark_errand_failed(S.errand_id)
      local once, twice, still = 0, 0, 0
      for _, e in ipairs(S.extras) do
         if e:is_valid() then
            local n = adds[e:get_id()] or 0
            if n == 1 then once = once + 1 elseif n > 1 then twice = twice + 1 end
            if S.d._covered_items[e:get_id()] == S.errand_id then still = still + 1 end
         end
      end
      out.released_once = once
      out.released_twice = twice
      out.still_covered = still
      out.errand_gone_n = S.d._errands[S.errand_id] == nil and 1 or 0
      out.unreserved_after = S.dst_sc:get_unreserved_space()
      out.unreserved0 = S.unreserved0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { destroyed = 0, hook_removed_n = 0 }
   if S == nil then return out end
   local _, NIS = _classes()
   if rawget(NIS, '_done_searching') == S.hook then
      NIS._done_searching = S.real_done
   end
   out.hook_removed_n = rawget(NIS, '_done_searching') == S.real_done and 1 or 0
   V()._cell_active = false
   pcall(function() S.d:destroy() end)
   for _, l in ipairs(S.logs) do
      pcall(function()
         if l:is_valid() then
            local c = S.inv:container_for(l)
            local sc = c and c:get_component('stonehearth:storage')
            if sc then sc:remove_item(l:get_id()) end
            radiant.entities.destroy_entity(l)
         end
         if not l:is_valid() then out.destroyed = out.destroyed + 1 end
      end)
   end
   for _, c in ipairs(S.crates) do
      pcall(function()
         if c:is_valid() then radiant.entities.destroy_entity(c) end
         if not c:is_valid() then out.destroyed = out.destroyed + 1 end
      end)
   end
   out.expected = #S.logs + #S.crates
   S = nil
   return out
end

-- ---- natural delivery (G-963/G-994 shape) ----------------------------------------------------------------------------
-- The village's own RESTOCK director (the inventory's live instance) restocks three ground items of a uri the village
-- does not hold into a fixture crate whose exact filter accepts only that uri. The items are placed only after the
-- director registered the crate. Whichever item the director pops becomes the primary; its real NearbyItemSearch finds
-- the other two through the ground phase (two extras < MAX_EXTRA_ITEMS, so done waits for the asynchronous storage
-- phase). A read-only game-loop observer reads the director's active search (stock fields only; nothing is wrapped and
-- neither the product nor the search is called) and, as soon as the first extra is in the results and the search is not
-- done, destroys it, as the player's destroy command does (place_item_call_handler.lua:284-294). The search's own
-- done then runs the director's live _generate_next_errand callback over a list with a hole before a valid extra: the
-- product keeps that extra visible and books its bounded `V567 DELIVERED #1`. The cell flag stays down. The observer
-- records the errand, the village's own hauler (errand_started/canceled) and the crate's contents. A window that closed
-- inside one game loop is reported as missed; deliver_next lays out a fresh attempt (new uri, crate and place), at most
-- three. Cleanup removes the listeners, fails a still-open fixture errand through the director's mark_errand_failed and
-- destroys every fixture entity with exact accounting.
--   deliver_setup      precheck (nothing is created on refusal), then the first crate and the observer
--   deliver_state      the observer's record of the current attempt, live crate contents, product counter deltas
--   deliver_next       a fresh attempt after a missed window or a host timeout
--   deliver_cleanup    listeners off, open fixture errands failed, every fixture entity destroyed
local MPGate = require 'lib.mp_gate'
local PLAYER = 'player_1'
local DV_URIS = { 'stonehearth:resources:beetle_chitin', 'stonehearth:resources:doodles_chitin', 'stonehearth:resources:bitsy_ant_chitin' }
local DV_DX = 45
local DV_DZ = { -35, -15, 5 }
local DV_ITEM_OFFSETS = { { 2, 1 }, { 4, -1 }, { 6, 1 } }
local DV_NO_ERRAND_LOOPS = 30
local DV_COUNTERS = { 'generated', 'searches', 'dense', 'stock_trim', 'revealed', 'cell_revealed', 'delegated_mp' }
local DV_FIELDS = { 'attempt', 'uri', 'phase', 'dst_id', 'dst_filter_exact', 'placed_loop', 'seen_search', 'results_max', 'results_at_hole', 'primary_id',
                    'errand_pre', 'victim_id', 'survivor_id', 'victim_valid_after', 'hole_loop', 'errand_id', 'main_id', 'visible',
                    'size', 'extra_ids', 'survivor_visible', 'survivor_covered', 'q', 'dst_match', 'results_left', 'started_n',
                    'started_by', 'canceled', 'settled_loop', 'snapshot_loop' }
local dv = {}

local function _dv_director()
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   local types = stonehearth.constants.inventory.restock_director.types
   return inv and inv:get_restock_director(types.RESTOCK), inv
end

local function _dv_id(e)
   return (e ~= nil and e:is_valid()) and e:get_id() or -1
end

-- an errand of the director whose main item is one of this attempt's items
local function _dv_fixture_errand(d, a)
   for id in pairs(a.ids) do
      local eid = d._covered_items[id]
      local e = eid and d._errands[eid]
      if e and e.main_item and e.main_item:is_valid() and a.ids[e.main_item:get_id()] then
         return eid, e
      end
   end
end

local function _dv_snapshot(a, d, eid, e)
   a.errand_id = eid
   a.main_id = _dv_id(e.main_item)
   local ids = {}
   for _, x in ipairs(e.extra_items or {}) do ids[#ids + 1] = _dv_id(x) end
   a.visible = #ids
   a.size = radiant.size(e.extra_items or {})
   a.extra_ids = table.concat(ids, ',')
   a.survivor_visible = (a.survivor_id ~= nil and #ids == 1 and ids[1] == a.survivor_id) and 1 or 0
   a.survivor_covered = (a.survivor_id ~= nil and d._covered_items[a.survivor_id] == eid) and 1 or 0
   a.q = e.storage_space_lease and e.storage_space_lease.quantity or -1
   a.dst_match = (_dv_id(e.storage) == a.dst_id) and 1 or 0
   -- the product leaves the search's own result table untouched: the hole stays a reference, not a nil
   if a.search then
      local r = a.search._results or {}
      a.results_left = (r[1] ~= nil and 1 or 0) + (r[2] ~= nil and 1 or 0)
   end
   a.snapshot_loop = dv.loops
end

local function _dv_place(a)
   local o = _origin()
   for i, off in ipairs(DV_ITEM_OFFSETS) do
      local e = radiant.entities.create_entity(a.uri, { owner = PLAYER })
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
      -- the inventory's watchdog rebooted the director (ace_inventory.lua:180-187; at the harness clock its 3 h idle limit
      -- is ~25 real s). Before the hole the new director simply re-discovers the crate and the items, so the fixture
      -- follows it; after the hole the attempt is lost and a new one may be laid out.
      dv.director_reboots = (dv.director_reboots or 0) + 1
      if d and (a.phase == 'wait_storage' or a.phase == 'watch') then
         dv.director = d
         a.phase = 'wait_storage'
         return
      end
      dv.director = d
      dv.director_changed = 1
      if a.phase == 'holed' or a.phase == 'errand' then a.phase = 'director_rebooted' end
      return
   end
   if a.phase == 'wait_storage' then
      if d._storage_filters[a.dst_id] == a.dst_key then
         if not a.placed_loop then _dv_place(a) end
         a.phase = 'watch'
      end
   elseif a.phase == 'watch' then
      local s = d._active_nearby_item_search
      local src = s and s._entity
      -- a finished search can stay referenced when its done ran inside the constructor; it is never this window
      if src and src:is_valid() and a.ids[src:get_id()] and s._done_cb ~= nil then
         a.seen_search = 1
         a.search = s
         a.primary_id = src:get_id()
         a.errand_pre = d._covered_items[a.primary_id]
         local res = s._results or {}
         if #res > a.results_max then a.results_max = #res end
         -- the earliest hole: the first found extra goes as soon as it is in the results and the search is not done;
         -- the third fixture item (found before or after) is the valid suffix
         local r1 = res[1]
         local third = nil
         for id in pairs(a.ids) do
            if id ~= a.primary_id and r1 and id ~= _dv_id(r1) then third = id end
         end
         local third_ok = false
         for _, e in ipairs(a.items) do
            if third and e:is_valid() and e:get_id() == third then third_ok = true end
         end
         if #res >= 1 and s._done_cb ~= nil and r1 and r1:is_valid() and a.ids[r1:get_id()] and third_ok then
            a.victim_id = r1:get_id()
            a.survivor_id = third
            a.results_at_hole = #res
            a.hole_loop = dv.loops
            radiant.entities.destroy_entity(r1)
            a.victim_valid_after = r1:is_valid() and 1 or 0
            a.phase = 'holed'
         end
      else
         -- an errand from the fixture without the observer's hole: the window closed inside one game loop
         local eid, e = _dv_fixture_errand(d, a)
         if e then
            _dv_snapshot(a, d, eid, e)
            a.phase = 'missed'
         end
      end
   elseif a.phase == 'holed' then
      local eid = d._covered_items[a.primary_id]
      local e = eid and d._errands[eid]
      if e and _dv_id(e.main_item) == a.primary_id then
         _dv_snapshot(a, d, eid, e)
         a.phase = 'errand'
      elseif a.search._done_cb == nil and d._active_nearby_item_search ~= a.search then
         a.after_done = a.after_done + 1
         if a.after_done >= DV_NO_ERRAND_LOOPS then a.phase = 'no_errand' end
      end
   elseif a.phase == 'errand' then
      if d._errands[a.errand_id] == nil then
         a.phase = 'settled'
         a.settled_loop = dv.loops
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

local function _dv_attempt_of(errand_id)
   for _, a in ipairs(dv.attempts or {}) do
      if errand_id ~= nil and (a.errand_pre == errand_id or a.errand_id == errand_id) then return a end
   end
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

local function _dv_new_attempt(k)
   local a = { attempt = k, uri = DV_URIS[k], dx = DV_DX, dz = DV_DZ[k], phase = 'wait_storage', items = {}, ids = {}, seen_search = 0,
               results_max = 0, after_done = 0, started_n = 0, started_by = 0, canceled = 0 }
   a.dst_key = PLAYER .. '/filter:exact:' .. a.uri   -- restock_director.lua:1102-1105
   dv.attempts[k] = a
   dv.cur = a
   local c = radiant.entities.create_entity(CRATE_URI, { owner = PLAYER })
   a.dst = c
   dv.mutated = 1
   radiant.terrain.place_entity(c, _ground(_origin(), a.dx, a.dz), { force_iconic = false })
   a.dst_id = c:get_id()
   local sc = c:get_component('stonehearth:storage')
   assert(sc, 'the fixture crate has no storage component')
   sc:set_exact_filter(a.uri)
   a.dst_filter_exact = ((sc:get_filter() or {}).is_exact_filter == true) and 1 or 0
end

-- read-only; returns the refusal reason or nil
local function _dv_precheck(out, k)
   local RD = _classes()
   local Vm = V()
   local d, inv = _dv_director()
   local rdc = stonehearth.constants.inventory.restock_director
   local uri = DV_URIS[k]
   out.uri = uri
   out.fix_live_n = rawget(RD, '_aoc_v567') == true and 1 or 0
   out.cell_flag_n = Vm._cell_active and 1 or 0
   out.delivered = Vm.counters.delivered or 0
   out.mp_latched_n = MPGate.latched() and 1 or 0
   out.director_started_n = (d ~= nil and d._started == true) and 1 or 0
   out.max_extra = tonumber(rdc and rdc.MAX_EXTRA_ITEMS) or -1
   local cat = stonehearth.catalog:get_catalog_data(uri)
   out.catalog_item_n = (cat and cat.is_item) and 1 or 0
   local held = inv and inv:get_items_of_type(uri)
   out.village_held = held and (tonumber(held.count) or radiant.size(held.items or {})) or 0
   if S ~= nil then return 'the fix/control cell fixture is armed' end
   if out.fix_live_n ~= 1 then return 'v567_fix is not installed' end
   if out.cell_flag_n ~= 0 then return 'the cell flag is up' end
   if out.delivered ~= 0 then return 'the product receipt is already booked' end
   if out.mp_latched_n ~= 0 then return 'MPGate latched' end
   if out.director_started_n ~= 1 then return 'the village restock director is absent or not started' end
   if out.max_extra < 3 then return 'MAX_EXTRA_ITEMS < 3: two extras would end the search synchronously' end
   if out.catalog_item_n ~= 1 then return uri .. ' is not a catalog item' end
   if out.village_held ~= 0 then return 'the village already holds ' .. uri end
   return nil
end

local function _dv_state(out)
   local Vm = V()
   local c = Vm.counters
   for _, k in ipairs(DV_COUNTERS) do out['d_' .. k] = (c[k] or 0) - ((dv.c0 and dv.c0[k]) or 0) end
   out.delivered = c.delivered or 0
   out.cell_flag_n = Vm._cell_active and 1 or 0
   out.loops = dv.loops or 0
   out.obs_err = dv.obs_err or ''
   out.observer_n = dv.loop and 1 or 0
   out.director_changed = dv.director_changed or 0
   out.attempts_used = #(dv.attempts or {})
   local hist = {}
   for i, a in ipairs(dv.attempts or {}) do hist[#hist + 1] = i .. ':' .. tostring(a.phase) end
   out.history = table.concat(hist, ',')
   local a = dv.cur
   if not a then return end
   for _, k in ipairs(DV_FIELDS) do
      if a[k] ~= nil then out[k] = a[k] end
   end
   local sc = a.dst and a.dst:is_valid() and a.dst:get_component('stonehearth:storage')
   out.dst_items = sc and sc:get_num_items() or -1
   out.main_in_dst = (sc and a.main_id and sc:contains_item(a.main_id)) and 1 or 0
   out.survivor_in_dst = (sc and a.survivor_id and sc:contains_item(a.survivor_id)) and 1 or 0
   local d = _dv_director()
   local failed, foreign = 0, 0
   if d then
      for id in pairs(a.ids) do
         if d._failed_items[id] or d._reconsidering_items[id] then failed = failed + 1 end
         local eid = d._covered_items[id]
         local e = eid and d._errands[eid]
         if e and not a.ids[_dv_id(e.main_item)] then foreign = foreign + 1 end
      end
   end
   out.failed_items = failed
   out.covered_foreign = foreign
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
      dv = { attempts = {}, loops = 0, inv = inv, director = d, c0 = {}, mutated = 0 }
      for _, k in ipairs(DV_COUNTERS) do dv.c0[k] = V().counters[k] or 0 end
      dv.on_started = radiant.events.listen(d, 'stonehearth:restock:errand_started', function(errand_id, entity) _dv_on_started(errand_id, entity) end)
      dv.on_canceled = radiant.events.listen(d, 'stonehearth:restock:errand_canceled', function(errand_id) _dv_on_canceled(errand_id) end)
      dv.loop = radiant.on_game_loop('v567 delivery observer', _dv_tick)
      _dv_new_attempt(1)
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   out.mutated_n = (dv.mutated == 1) and 1 or 0
   log:always('V567DELIVERCELL setup ok=%d uri=%s refused=%s err=%s', out.ok_n, tostring(out.uri), tostring(out.refused), tostring(out.err))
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
      -- an attempt lost to a director reboot after its hole is retired; the next attempt follows the current director
      if a.phase == 'director_rebooted' then dv.director_changed = 0 end
      if a.phase == 'holed' or a.phase == 'errand' or a.phase == 'settled' then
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
      if a.phase ~= 'missed' and a.phase ~= 'no_errand' then
         a.phase = 'abandoned_' .. tostring(arg and arg.reason or 'host')
      end
      _dv_new_attempt(k)
      out.mutated_n = 1
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V567DELIVERCELL next ok=%d uri=%s refused=%s err=%s', out.ok_n, tostring(out.uri), tostring(out.refused), tostring(out.err))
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
      for _, a in ipairs(dv.attempts) do for id in pairs(a.ids) do all_ids[id] = true end end
      -- a search the director runs right now from a fixture item keeps that item's coverage until its own done, which
      -- stock resolves for a destroyed source (restock_director.lua:858-861); it is reported, not touched
      out.search_on_fixture = 0
      out.search_src_covered = 0
      if d then
         local s = d._active_nearby_item_search
         local src_id = s and s._entity and _dv_id(s._entity)
         if src_id and all_ids[src_id] then
            out.search_on_fixture = 1
            out.search_src_covered = d._covered_items[src_id] and 1 or 0
         end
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
      for _, a in ipairs(dv.attempts) do
         for _, e in ipairs(a.items) do
            out.created = out.created + 1
            if not e:is_valid() then
               out.already_invalid = out.already_invalid + 1
            else
               local okd, ed = pcall(function()
                  local container = dv.inv and dv.inv:container_for(e)
                  local sc = container and container:is_valid() and container:get_component('stonehearth:storage')
                  if sc and sc:remove_item(e:get_id()) then out.removed_from_storage = out.removed_from_storage + 1 end
                  radiant.entities.destroy_entity(e)
               end)
               if okd and not e:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'item: ' .. tostring(ed) end
            end
         end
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
      out.covered_unexplained = out.covered_left - out.search_src_covered
      _dv_state(out)
   end)
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and #errs == 0 and out.still_valid == 0 and out.listeners_left == 0 and out.errands_left == 0 then out.ok_n = 1 end
   dv = {}
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v567_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 74cc1bb8
