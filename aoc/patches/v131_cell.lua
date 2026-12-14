--[[
   V-131 cell (route aoc:drive_v131 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server). Fixture on player_1's real equipment tracker: a disposable citizen A promoted to footman with its
   gear stripped, real wooden swords (no equipment roles: statically rejected for every job) and real cloth padded
   vests (roles footman_job: static candidates for A), all placed on the ground through Inventory:add_item. Every
   fixture item is AI-leased to an unplaced fixture log, so neither A's own AI nor a hauler can take one; `free` arms
   release the vest leases and re-acquire them inside the same RPC. A and the log are registered in V131._cell_ids
   before anything is placed, and V131._in_cell stays set from setup to cleanup: every scan in that window, natural
   ones included, iterates a tracker the fixture filled, so all of them book cell_* counters and none the receipt.

   Legs. Fix: the live slot is the module and V219's body its pinned replaced body; each comparison runs the pinned
   stock scan, V219 and the module. Control: the live default composition only (V219 live, V517's guard over the V-071
   tracker bodies); the module is never bound or run there (R32: binding at call time meets V517's later wrapper and
   the module's install-time pin refuses it), so each comparison runs stock and V219, and the arms record the carrier
   (V219 rebuilding after a no-op reevaluate) on the composition that ships without the fix.

   Cadence: the module and V219 each audit every 16th scan through a counter natural traffic shares, so a judged scan
   could land on an audit (R30). Every command that judges a scan path first runs V219's body for A until one is a V219
   audit (`align219_n`) and, in the fix leg, the module's scan until one is a module audit (`align_n`); the next 15
   scans of each in that RPC are then not audits. Comparisons report `v219_path` and, in the fix leg, `ours_path`.
     probe    composition (live slot, pinned V219 and stock bodies) + counters
     setup    { swords, vests } verify the inventory and every site first, then create, place, add and lease
     strip    unequip A's starting gear (promotion equips it asynchronously; the driver waits first)
     compare  { free } the bodies of the leg on fresh action instances for A: chosen item, outputs, ready and the
              _check_equipment_piece id sequence
     reeval   { kind, index, compare } the real container-change path Inventory:update_item_container(id, container, true)
     add      { kind, compare } one more leased item through Inventory:add_item;  remove { index, compare } Inventory:remove_item
              (compare: a comparison before and after inside the same RPC)
     wakes    real ACE start_thinking on one instance of the live slot, three _on_job_changed wakes, stop_thinking
     audit    (fix) the next scan of the module is an audit, then compare
     timing   { reps } fix: no-op reevaluate + V219 (its rebuild) vs no-op reevaluate + the module (its list);
              control: no-op reevaluate + V219 (rebuild) vs V219 again (its list)
     ghost    (fix) the runtime guard's positive control (closes the module for the session; run last)
     cleanup  releases the leases and destroys every fixture entity
     lifecycle (after cleanup) Inventory:recompute_item_tracker on the equipment tracker: the old tracker's module
              listeners are released by its real destroy (fix); the stock path alike (control)
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local SWORD = 'stonehearth:weapons:wooden_sword'
local VEST = 'stonehearth:armor:cloth_padded_vest'
local OWNER_URI = 'stonehearth:resources:wood:oak_log'
local FEU_PATH = 'stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action'

local fx = nil

local function V()
   local m = require 'patches.v131_membergen'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function K29()
   local m = require 'patches.k29_shadow'
   return m
end

local function V219()
   local m = require 'patches.v219_survivors'
   return m
end

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return os.clock() * 1000000
end

local function _median(t)
   if #t == 0 then return -1 end
   local c = {}
   for i, v in ipairs(t) do c[i] = v end
   table.sort(c)
   return c[math.floor((#c + 1) / 2)]
end

local function _counters(out)
   for k, v in pairs(V().counters) do out['v131_' .. k] = v end
   local c219 = V219().counters
   out.v219_scans, out.v219_hits, out.v219_misses, out.v219_gen_bumps = c219.scans, c219.hits, c219.misses, c219.gen_bumps
end

local function _snap(t)
   local c = {}
   for k, v in pairs(t) do c[k] = v end
   return c
end

-- stock (nil when K29 kept no pinned original), the V219 body, the module's scan (nil in a leg without the install), live?
local function _bodies()
   local Vm = V()
   local F = radiant.mods.require(FEU_PATH)
   local slot = rawget(F, '_check_all_tracker_equipment')
   local live = rawget(F, '_aoc_v131') == true and slot == Vm.scan
   local v219 = live and Vm.prev or slot
   assert(Vm._matches(v219, Vm.PINS.v219_scan), 'the V219 body is not the pinned V219 scan')
   local stock = rawget(F, '_sperf_old__check_all')
   if not Vm._matches(stock, Vm.PINS.stock_scan) then stock = nil end
   return stock, v219, live and Vm.scan or nil, live, F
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

local function _fixture()
   assert(fx and fx.a and fx.a:is_valid(), 'no fixture; setup first')
   return fx
end

local function _lease(item, on)
   if on then
      return stonehearth.ai:acquire_ai_lease(item, fx.owner) ~= nil
   end
   stonehearth.ai:release_ai_lease(item, fx.owner)
   return true
end

local function _make_item(uri, site)
   local root = radiant.entities.create_entity(uri, { owner = 'player_1' })
   local forms = root:get_component('stonehearth:entity_forms')
   local iconic = forms and forms:get_iconic_entity()
   assert(iconic, uri .. ' has no iconic form')
   radiant.entities.set_player_id(iconic, 'player_1')
   radiant.terrain.place_entity(iconic, site)
   fx.inv:add_item(iconic)
   assert(_lease(iconic, true), 'lease refused for ' .. uri)
   -- ids are kept: a destroyed entity's native get_id throws (R30 cleanup)
   local rec = { root = root, iconic = iconic, uri = uri, id = iconic:get_id(), key = tostring(iconic:get_id()) }
   fx.items[#fx.items + 1] = rec
   return rec
end

local function _entries(tracker)
   local n = 0
   for _, piece in tracker:get_tracking_data():each() do
      if piece and piece:is_valid() then n = n + 1 end
   end
   return n
end

-- One scan body on a fresh action instance for A.
local function _run(body, F)
   local outs, seq = {}, {}
   local inst = setmetatable({
      _ai = { set_think_output = function(_, o) outs[#outs + 1] = o end },
      _entity = fx.a, _ready = false, _tracker = fx.tracker, _inventory = fx.inv,
   }, { __index = F })
   rawset(inst, '_check_equipment_piece', function(self, item)
      seq[#seq + 1] = item:get_id()
      return F._check_equipment_piece(self, item)
   end)
   local ok, err = pcall(body, inst)
   local out = outs[1] and outs[1].item
   return { ok = ok, err = ok and '' or tostring(err), out = out and out:get_id() or 0, nout = #outs, seq = seq,
            ready = inst._ready and 1 or 0, inst = inst }
end

-- A cadence as its owner reads it (v131_membergen _read_audit_n; v219_survivors.lua:115-119).
local function _cadence(key)
   local n = radiant.util.get_config(key, 16)
   if type(n) ~= 'number' or n < 2 then
      n = 16
   end
   return math.floor(n)
end

-- Runs `body` for A until one run raised `counters.audits`; the next cadence - 1 runs of that body in this RPC are then
-- not audits whatever natural traffic did before. Returns the runs it took, -1 when none audited (closed or delegated).
local function _align(body, counters, cadence, F)
   for i = 1, cadence + 1 do
      local a0 = counters.audits
      _run(body, F)
      if counters.audits > a0 then
         return i
      end
   end
   return -1
end

local function _align_all(out, v219, ours, F)
   out.align219_n = _align(v219, V219().counters, _cadence('v219_audit_n'), F)
   if ours then
      out.align_n = _align(ours, V().counters, _cadence('v131_audit_n'), F)
   end
end

local function _path(c, c0)
   if c.audits > c0.audits then return 'audit' end
   if c.cell_hits > c0.cell_hits or c.hits > c0.hits then return 'hit' end
   if c.cell_misses > c0.cell_misses or c.misses > c0.misses then return 'miss' end
   return 'delegated'
end

local function _path219(c, c0)
   if c.audits > c0.audits then return 'audit' end
   if c.hits > c0.hits then return 'hit' end
   if c.misses > c0.misses then return 'miss' end
   if c.stock_scans > c0.stock_scans then return 'stock' end
   return 'none'
end

local function _join(seq)
   local p = {}
   for i, id in ipairs(seq) do p[i] = tostring(id) end
   local s = table.concat(p, ',')
   if #s > 300 then s = s:sub(1, 300) .. '...' end
   return s
end

local function _same(a, b)
   if #a ~= #b then return false end
   for i = 1, #a do if a[i] ~= b[i] then return false end end
   return true
end

local function _set_vest_leases(on)
   for _, rec in ipairs(fx.items) do
      if rec.uri == VEST and rec.iconic:is_valid() and not rec.removed then _lease(rec.iconic, on) end
   end
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local F = radiant.mods.require(FEU_PATH)
      local slot = rawget(F, '_check_all_tracker_equipment')
      out.scan_live_n = (rawget(F, '_aoc_v131') == true and slot == Vm.scan) and 1 or 0
      out.prev_pinned_n = (Vm.prev ~= nil and Vm._matches(Vm.prev, Vm.PINS.v219_scan)) and 1 or 0
      out.live_v219_pinned_n = Vm._matches(slot, Vm.PINS.v219_scan) and 1 or 0
      out.stock_pinned_n = Vm._matches(rawget(F, '_sperf_old__check_all'), Vm.PINS.stock_scan) and 1 or 0
      out.open_n = Vm.is_open() and 1 or 0
      out.k29_open_n = K29().is_filter_open() and 1 or 0
      -- the shipped InventoryTracker bodies: V517's guard over the V-071 replicas in the default composition
      local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
      out.v517_guard_n = (type(IT) == 'table' and rawget(IT, '_aoc_v517_guard') == true) and 1 or 0
      out.v071_add_pinned_n = (type(IT) == 'table' and Vm._matches(IT.add_item, Vm.PINS.add_item)) and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v131_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx == nil, 'fixture already armed; cleanup first')
      local swords = tonumber(arg and arg.swords) or 24
      local vests = tonumber(arg and arg.vests) or 3
      local inv = stonehearth.inventory:get_inventory('player_1')
      assert(inv, 'player_1 inventory missing')
      local tracker = inv:add_item_tracker('stonehearth:equipment_tracker')
      assert(tracker and tracker.get_tracking_data, 'equipment tracker missing')
      local pop = stonehearth.population:get_population('player_1')
      assert(pop, 'player_1 population missing')
      -- every site resolves before the first mutation
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or 14), o.z + (tonumber(arg and arg.dz) or 14))
      local sites = {}
      for i = 1, swords + vests + 2 do
         sites[i] = _ground(base.x + (i % 8) * 2, base.z + math.floor(i / 8) * 2)
      end
      local Vm = V()
      fx = { inv = inv, tracker = tracker, items = {}, ids = {} }
      fx.entries0 = _entries(tracker)
      Vm._in_cell = true   -- until cleanup
      fx.delivered0 = Vm.counters.delivered
      out.delivered_at_setup = fx.delivered0
      fx.owner = radiant.entities.create_entity(OWNER_URI, { owner = 'player_1' })
      fx.ids[#fx.ids + 1] = fx.owner:get_id()
      Vm._cell_ids[fx.owner:get_id()] = true
      local a = pop:create_new_citizen()
      assert(a, 'no citizen')
      fx.a = a
      fx.ids[#fx.ids + 1] = a:get_id()
      Vm._cell_ids[a:get_id()] = true
      radiant.terrain.place_entity(a, sites[1])
      a:add_component('stonehearth:job'):promote_to('stonehearth:jobs:footman')
      local k = 2
      for _ = 1, swords do k = k + 1; _make_item(SWORD, sites[k]) end
      for _ = 1, vests do k = k + 1; _make_item(VEST, sites[k]) end
      out.items = #fx.items
      out.entries_before = fx.entries0
      out.entries = _entries(tracker)
      out.a_id = a:get_id()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.strip(arg)
   local out = { ok_n = 0, err = '', unequipped = 0 }
   local ok, err = pcall(function()
      _fixture()
      local eq = fx.a:get_component('stonehearth:equipment')
      local uris = {}
      for _, it in pairs(eq and eq:get_all_items() or {}) do
         local u = it:get_uri()
         if u then uris[#uris + 1] = u end
      end
      for _, u in ipairs(uris) do
         local old = eq:unequip_item(u)
         if old then
            out.unequipped = out.unequipped + 1
            pcall(radiant.entities.destroy_entity, old)
         end
      end
      local torso = eq and eq:get_item_in_slot('torso')
      out.torso_empty_n = (torso == nil or not torso:is_valid()) and 1 or 0
      -- static verdicts of the fixture for A (K29's predicate)
      local F = radiant.mods.require(FEU_PATH)
      local probe = setmetatable({ _entity = fx.a }, { __index = F })
      out.sword_false, out.vest_true = 0, 0
      local mine = {}
      for _, rec in ipairs(fx.items) do
         mine[rec.key] = true
         local v = K29().verdict_or_nil(probe, rec.iconic)
         if rec.uri == SWORD and v == false then out.sword_false = out.sword_false + 1 end
         if rec.uri == VEST and v == true then out.vest_true = out.vest_true + 1 end
      end
      -- colony entries A could take: an unleased one would end every scan early (nothing stored, no hits)
      out.colony_candidates = 0
      for key, piece in fx.tracker:get_tracking_data():each() do
         if not mine[key] and piece and piece:is_valid() and K29().verdict_or_nil(probe, piece) ~= false then
            out.colony_candidates = out.colony_candidates + 1
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- One comparison at the current state. The caller aligned the cadences first.
local function _compare(free)
   local out = {}
   local stock, v219, ours, live, F = _bodies()
   local Vm = V()
   local c0 = _snap(Vm.counters)
   local w0 = _snap(V219().counters)
   if free then _set_vest_leases(false) end
   local okRun, errRun = pcall(function()
      out.rs = stock and _run(stock, F) or nil
      out.r2 = _run(v219, F)
      out.r1 = ours and _run(ours, F) or nil
   end)
   if free then _set_vest_leases(true) end
   assert(okRun, errRun)
   local rs, r2, r1 = out.rs, out.r2, out.r1
   local res = { live_n = live and 1 or 0, stock_n = rs and 1 or 0, ours_n = r1 and 1 or 0 }
   res.v219_path = _path219(V219().counters, w0)
   res.v219_out, res.stock_out = r2.out, rs and rs.out or -1
   res.v219_nout, res.stock_nout = r2.nout, rs and rs.nout or -1
   res.v219_err, res.stock_err = r2.err, rs and rs.err or ''
   res.v219_seq = _join(r2.seq)
   res.v219_len, res.stock_len = #r2.seq, rs and #rs.seq or -1
   -- stock against V219: the outcome, and V219's sequence is stock's without K29-false items
   res.v219_out_equal_n = (rs and rs.out == r2.out and rs.nout == r2.nout and rs.err == r2.err and rs.ready == r2.ready) and 1 or 0
   local kept, dropped = {}, 0
   if rs then
      local probe = setmetatable({ _entity = fx.a }, { __index = F })
      local td = fx.tracker:get_tracking_data()
      for _, id in ipairs(rs.seq) do
         local item = td:contains(tostring(id)) and td:get(tostring(id))
         local v = item and K29().verdict_or_nil(probe, item)
         if v == false then dropped = dropped + 1 else kept[#kept + 1] = id end
      end
   end
   res.static_false = dropped
   res.v219_filtered_equal_n = (rs and _same(kept, r2.seq)) and 1 or 0
   if r1 then
      res.ours_path = _path(Vm.counters, c0)
      res.ours_out, res.ours_nout, res.ours_err = r1.out, r1.nout, r1.err
      res.ours_seq, res.ours_len = _join(r1.seq), #r1.seq
      res.seq_equal_n = _same(r1.seq, r2.seq) and 1 or 0
      res.out_equal_n = (r1.out == r2.out and r1.nout == r2.nout and r1.ready == r2.ready and r1.err == r2.err
                         and (not rs or (rs.out == r1.out and rs.nout == r1.nout and rs.err == r1.err))) and 1 or 0
      res.stock_filtered_equal_n = (rs and _same(kept, r1.seq)) and 1 or 0
      res.stock_seq_equal_n = (rs and _same(rs.seq, r1.seq)) and 1 or 0   -- an audit checks every entry, as stock does
      local c = Vm.counters
      res.ours_hit = c.cell_hits - c0.cell_hits
      res.ours_miss = c.cell_misses - c0.cell_misses
      res.ours_audit = c.audits - c0.audits
      res.ours_mismatch = c.mismatch - c0.mismatch
      res.ours_false_neg = c.false_neg - c0.false_neg
      res.ours_reeval_survived = c.cell_reeval_survived - c0.cell_reeval_survived
      res.ours_saved = c.cell_saved_outer - c0.cell_saved_outer
   end
   res.v219_miss = V219().counters.misses - w0.misses
   res.v219_hit = V219().counters.hits - w0.hits
   res.entries = _entries(fx.tracker)
   local vests = 0
   for _, rec in ipairs(fx.items) do if rec.uri == VEST and not rec.removed then vests = vests + 1 end end
   res.fixture_vests = vests
   return res
end

function CELL.compare(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local _, v219, ours, _, F = _bodies()
      _align_all(out, v219, ours, F)
      for k, v in pairs(_compare(arg and arg.free)) do out[k] = v end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- { compare = true }: a comparison before and after the mutation inside the same RPC, so no natural world event can
-- land between them (the post comparison's fields are the reply's, the pre one's are pre_*).
local function _around(arg, out, fn)
   local pre = nil
   if arg and arg.compare then
      local _, v219, ours, _, F = _bodies()
      _align_all(out, v219, ours, F)
      pre = _compare(false)
   end
   fn()
   if pre then
      for k, v in pairs(_compare(false)) do out[k] = v end
      out.pre_len, out.pre_hit, out.pre_miss, out.pre_out_equal_n = pre.ours_len, pre.ours_hit, pre.ours_miss, pre.out_equal_n
      out.pre_seq_equal_n, out.pre_stock_filtered_equal_n, out.pre_path = pre.seq_equal_n, pre.stock_filtered_equal_n, pre.ours_path
      out.pre_v219_path, out.pre_v219_len, out.pre_v219_out_equal_n = pre.v219_path, pre.v219_len, pre.v219_out_equal_n
      out.pre_v219_filtered_equal_n = pre.v219_filtered_equal_n
   end
end

function CELL.reeval(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local kind = (arg and arg.kind == 'vest') and VEST or SWORD
      local idx = tonumber(arg and arg.index) or 1
      local rec, seen = nil, 0
      for _, r in ipairs(fx.items) do
         if r.uri == kind and not r.removed then
            seen = seen + 1
            if seen == idx then rec = r; break end
         end
      end
      assert(rec, 'no fixture item ' .. kind .. ' #' .. idx)
      _around(arg, out, function()
         local st = V()._state[fx.tracker]
         local r0, b0 = st and st.reevals or -1, V().counters.bumps
         local g0 = V219().counters.gen_bumps
         local e0 = _entries(fx.tracker)
         fx.inv:update_item_container(rec.id, fx.inv:container_for(rec.iconic), true)
         st = V()._state[fx.tracker]
         out.reevals = (st and r0 >= 0) and (st.reevals - r0) or -1
         out.bumps = V().counters.bumps - b0
         out.v219_gen_bumps = V219().counters.gen_bumps - g0
         out.entries_equal_n = (_entries(fx.tracker) == e0) and 1 or 0
      end)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.add(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      _around(arg, out, function()
         local kind = (arg and arg.kind == 'sword') and SWORD or VEST
         local b0 = V().counters.bumps
         local g0 = V219().counters.gen_bumps
         local e0 = _entries(fx.tracker)
         local o = radiant.entities.get_world_grid_location(fx.items[1].iconic) or _origin()
         local site = _ground(o.x - 2, o.z - 2)
         local rec = _make_item(kind, site)
         out.added = rec.id
         out.bumps = V().counters.bumps - b0
         out.v219_gen_bumps = V219().counters.gen_bumps - g0
         out.entries_delta = _entries(fx.tracker) - e0
      end)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.remove(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local idx = tonumber(arg and arg.index) or 1
      local rec, seen = nil, 0
      for _, r in ipairs(fx.items) do
         if r.uri == VEST and not r.removed then
            seen = seen + 1
            if seen == idx then rec = r; break end
         end
      end
      assert(rec, 'no fixture vest #' .. idx)
      _around(arg, out, function()
         local b0 = V().counters.bumps
         local g0 = V219().counters.gen_bumps
         local e0 = _entries(fx.tracker)
         fx.inv:remove_item(rec.id)
         out.removed = rec.id
         out.bumps = V().counters.bumps - b0
         out.v219_gen_bumps = V219().counters.gen_bumps - g0
         out.entries_delta = _entries(fx.tracker) - e0
      end)
      _lease(rec.iconic, false)
      rec.removed = true
      radiant.entities.destroy_entity(rec.iconic)
      if rec.root:is_valid() then radiant.entities.destroy_entity(rec.root) end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Real ACE start_thinking on the live slot (the module in the fix leg, V219 in control) and three wakes.
function CELL.wakes(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local _, v219, ours, live, F = _bodies()
      _align_all(out, v219, ours, F)   -- four scans follow
      local c = live and V().counters or V219().counters
      local c0 = _snap(c)
      out.body = live and 'v131' or 'v219'
      local outs = {}
      local inst = setmetatable({}, { __index = F })
      local ai = { set_think_output = function(_, o) outs[#outs + 1] = o end }
      local okW, errW = pcall(function()
         inst:start_thinking(ai, fx.a, {})
         for _ = 1, 3 do inst:_on_job_changed() end
      end)
      pcall(function() inst:stop_thinking(ai, fx.a) end)
      assert(okW, errW)
      if live then
         out.scans = c.cell_scans - c0.cell_scans
         out.hits = c.cell_hits - c0.cell_hits
         out.misses = c.cell_misses - c0.cell_misses
      else
         out.scans = c.scans - c0.scans
         out.hits = c.hits - c0.hits
         out.misses = c.misses - c0.misses
      end
      out.audits = c.audits - c0.audits
      out.outputs = #outs
      out.listeners_cleared_n = (inst._added_listener == nil and inst._job_changed_listener == nil
         and inst._job_level_changed_listener == nil and inst._role_changed_listener == nil) and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.audit(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local _, v219, ours, _, F = _bodies()
      assert(ours, 'the module is not installed in this leg')
      _align_all(out, v219, ours, F)
      V()._force_audit = true
      for k, v in pairs(_compare(false)) do out[k] = v end
      V()._force_audit = false
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.timing(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _fixture()
      local _, v219, ours, _, F = _bodies()
      local reps = math.max(1, math.min(200, tonumber(arg and arg.reps) or 31))
      local rec = fx.items[1]
      local function noop_reeval()
         fx.inv:update_item_container(rec.id, fx.inv:container_for(rec.iconic), true)
      end
      local W = V219().counters
      local Mc = V().counters
      local a, b = {}, {}
      local sa, sb, la, lb = 0, 0, -1, -1
      out.list_hits, out.v219_rebuilds, out.align_min = 0, 0, 1000
      for i = 1, reps do
         -- each rep's timed scans are the first after an alignment: never a cadence audit
         local al = {}
         _align_all(al, v219, ours, F)
         local m = math.min(al.align219_n, al.align_n or al.align219_n)
         if m < out.align_min then out.align_min = m end
         noop_reeval()
         local w0 = W.misses
         local t0 = _now_us()
         local r2 = _run(v219, F)
         local d2 = _now_us() - t0
         if W.misses > w0 then out.v219_rebuilds = out.v219_rebuilds + 1 end
         -- the list path: the module after another no-op reevaluate (fix), V219 again with nothing in between (control)
         local h0 = ours and Mc.cell_hits or W.hits
         if ours then noop_reeval() end
         local t1 = _now_us()
         local r1 = _run(ours or v219, F)
         local d1 = _now_us() - t1
         if (ours and Mc.cell_hits or W.hits) > h0 then out.list_hits = out.list_hits + 1 end
         a[i], b[i] = d2, d1
         sa, sb = sa + d2, sb + d1
         la, lb = #r2.seq, #r1.seq
      end
      out.list_body = ours and 'v131' or 'v219'
      out.reps = reps
      out.rebuild_us_median, out.list_us_median = _median(a), _median(b)
      out.rebuild_us_sum, out.list_us_sum = sa, sb
      out.rebuild_checked, out.list_checked = la, lb
      out.entries = _entries(fx.tracker)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Positive control of the runtime guard: one leased vest written into the tracker map WITHOUT its sync event (the
-- assumption the module relies on, broken on purpose). A hit misses it; the next audit sees it and closes the module
-- for the session (the driver runs this last). The entry has no reverse-index record, so it is removed the same way.
function CELL.ghost(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local f = _fixture()
      local _, v219, ours, live, F = _bodies()
      assert(ours, 'the module is not installed in this leg')
      local Vm = V()
      local m0 = Vm.counters.mismatch
      local root = radiant.entities.create_entity(VEST, { owner = 'player_1' })
      local iconic = root:get_component('stonehearth:entity_forms'):get_iconic_entity()
      radiant.entities.set_player_id(iconic, 'player_1')
      local o = radiant.entities.get_world_grid_location(fx.items[1].iconic) or _origin()
      radiant.terrain.place_entity(iconic, _ground(o.x - 3, o.z - 3))
      local gid = iconic:get_id()
      f.ghost = { root = root, iconic = iconic, key = tostring(gid) }
      assert(_lease(iconic, true), 'ghost lease refused')
      local okG, errG = pcall(function()
         _align_all(out, v219, ours, F)    -- leaves a stored list (every fixture item is leased) and no cadence audit ahead
         _run(ours, F)
         fx.tracker:get_tracking_data():add(f.ghost.key, iconic)
         local stale = _run(ours, F)
         Vm._force_audit = true
         local au = _run(ours, F)
         Vm._force_audit = false
         local d0 = Vm.counters.delegated_closed
         _run(ours, F)
         out.delegated = Vm.counters.delegated_closed - d0
         local seen = 0
         for _, id in ipairs(stale.seq) do if id == gid then seen = seen + 1 end end
         out.stale_has_ghost_n = seen
         seen = 0
         for _, id in ipairs(au.seq) do if id == gid then seen = seen + 1 end end
         out.audit_has_ghost_n = seen
      end)
      Vm._force_audit = false
      pcall(function() fx.tracker:get_tracking_data():remove(f.ghost.key) end)
      pcall(_lease, iconic, false)
      pcall(radiant.entities.destroy_entity, iconic)
      if root:is_valid() then pcall(radiant.entities.destroy_entity, root) end
      out.ghost_left_n = (fx.tracker:get_tracking_data():contains(f.ghost.key) or iconic:is_valid()) and 1 or 0
      f.ghost = nil
      assert(okG, errG)
      out.mismatch = Vm.counters.mismatch - m0
      out.open_n = Vm.is_open() and 1 or 0
      out.live_n = live and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Every fixture read here uses the ids kept at creation: a destroyed entity's native get_id throws (R30).
function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', destroyed = 0, left = 0 }
   local ok, err = pcall(function()
      if not fx then return end
      local Vm = V()
      local live = false
      pcall(function()
         local F = radiant.mods.require(FEU_PATH)
         live = rawget(F, '_aoc_v131') == true
      end)
      for _, rec in ipairs(fx.items) do
         if rec.iconic:is_valid() then
            pcall(_lease, rec.iconic, false)
            radiant.entities.destroy_entity(rec.iconic)
            out.destroyed = out.destroyed + 1
            if rec.iconic:is_valid() then out.left = out.left + 1 end
         end
         if rec.root:is_valid() then
            radiant.entities.destroy_entity(rec.root)
            if rec.root:is_valid() then out.left = out.left + 1 end
         end
      end
      for _, key in ipairs({ 'a', 'owner' }) do
         local e = fx[key]
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            out.destroyed = out.destroyed + 1
            if e:is_valid() then out.left = out.left + 1 end
         end
      end
      out.entries_after = _entries(fx.tracker)
      out.entries_before = fx.entries0
      local td = fx.tracker:get_tracking_data()
      out.fixture_left = 0
      for _, rec in ipairs(fx.items) do
         if td:contains(rec.key) then out.fixture_left = out.fixture_left + 1 end
      end
      -- the receipt never moved while the fixture filled the tracker
      out.delivered_window = Vm.counters.delivered - (fx.delivered0 or Vm.counters.delivered)
      -- the module never ran in a leg without the install, so it holds no state on the player's tracker there
      out.module_state_n = Vm._state[fx.tracker] ~= nil and 1 or 0
      out.live_n = live and 1 or 0
   end)
   if not ok then out.err = tostring(err) end
   -- the window always closes, also after a failed step above
   pcall(function()
      local Vm = V()
      for _, id in ipairs((fx and fx.ids) or {}) do Vm._cell_ids[id] = nil end
      Vm._in_cell = false
      Vm._force_audit = false
   end)
   fx = nil
   out.ok_n = ok and 1 or 0
   return out
end

-- G-1035: the tracker's real lifecycle, after cleanup. Inventory:recompute_item_tracker (inventory.lua:685-691, the stock
-- path the town bonuses use for their tracker) destroys player_1's equipment tracker through its live destroy slot and
-- adds a fresh one, which serves the colony from then on. Fix: that destroy releases the module's two listeners on the
-- old tracker (no state, nothing pending). Control: the module holds no state and the stock path runs alike.
function CELL.lifecycle(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local inv = stonehearth.inventory:get_inventory('player_1')
      assert(inv, 'no player_1 inventory')
      local name = 'stonehearth:equipment_tracker'
      local old = inv:get_item_tracker(name)
      assert(old, 'no equipment tracker')
      local st = Vm._state[old]
      local function handles() return st and (((st.h_add and 1) or 0) + ((st.h_rem and 1) or 0)) or 0 end
      out.state_before_n = st and 1 or 0
      out.handles_before = handles()
      local r0, e0 = Vm.counters.retired or 0, Vm.counters.release_err or 0
      inv:recompute_item_tracker(name)
      local new = inv:get_item_tracker(name)
      out.replaced_n = (new ~= nil and not rawequal(new, old)) and 1 or 0
      out.state_after_n = Vm._state[old] ~= nil and 1 or 0
      out.pending_n = (Vm._pending and Vm._pending[old] ~= nil) and 1 or 0
      out.dead_n = (Vm._dead and Vm._dead[old] == true) and 1 or 0
      out.handles_after = handles()
      out.retired_delta = (Vm.counters.retired or 0) - r0
      out.release_err_delta = (Vm.counters.release_err or 0) - e0
      out.new_entries = new and _entries(new) or -1
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v131_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7dcc3841
