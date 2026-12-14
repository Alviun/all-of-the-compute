--[[
   V-353 cell (route aoc:drive_v353 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server). Real ACE tier-1 stalls (stonehearth_ace:furniture:market_stall:wood:simple) placed by the cell in
   their ROOT form (radiant terrain.lua:104-117 places the iconic form unless force_iconic = false; R29 placed the
   iconic packages and no stall ever entered the world or registered) and registered by ACE's own parent trace,
   which fires after the placing call returns (market_stall_component.lua:23-34). Real merchants spawned through
   PlayerMercantile:spawn_merchant (the V-538 path: placed, AI injected) walk to the stalls and set up through their
   own WorkAtStall/Work actions. The cell detaches its merchants from the controller's active list so ACE's 20:00
   departure alarm (mercantile_service.lua:43-48, player_mercantile_controller.lua:159-197) does not send them away
   mid-cell on the fast harness clock (R29: both merchants departed and were destroyed within three real minutes).
   The merchant's first think is driven synchronously in the spawn RPC through the live WorkAtStall.start_thinking;
   departure is forced like the V-538 cleanup (MercantileService:remove_merchant + destroy_entity).

   Oracle: at the same instant as each merchant's first think, the merchant's own stock predicate (captured from the
   pinned stock body, nothing registered) is registered under aoc:cell:v353 and its native spatial cache is created:
   a fresh identity exactly as stock would create one for this merchant. A real native search with the merchant's
   think-output filter and one with its oracle, from the merchant's location, must find the same fixture stalls.

   Native facts on a probe filter (registered once under aoc:cell:v353, returns false, counts its evaluations):
   evaluations inside create_spatial_cache, evaluations explained by an observed reconsider (the callback arms one),
   evaluations before any observed one (entry, first touch: invisible to the module, which keeps such stalls unknown)
   and evaluations after an observed one without a reconsider (late: would break the module's mirror).
   Entities are identified by id; a destroyed entity is never asked for its id (R29: 'invalid reference in native
   get_id' from the state read of a departed merchant).
     probe         composition, counters, nonce
     setup         { stalls, dx, dz, gap } first flat, unoccupied row among candidate offsets; create + place root forms
     registry      per stall: in world, root (not iconic) placed, registered with the player controller, seen by the
                   module's registration wrapper; controller stall count
     native        create the probe filter's cache; arm reconsider counters; reconsider stall 1
     native_entry  take the last stall out of the world and place it again (entry evaluation, no reconsider when free)
     native_touch  one native search with the probe filter from a citizen (first-touch evaluation)
     native_report per-stall create/explained/early/late evaluations, totals, entry and touch deltas
     spawn         spawn one merchant, detach it from the departure list, drive its first think, create its oracle
     state         stalls (occupant), merchants (alive, current stall, slot)
     compare       { m, fn_of } start the think-filter (or another merchant's think filter) and oracle searches
     result        { m } found fixture stalls of both searches, exhausted flags, equality; tears the searches down
     depart        { m } remove_merchant + destroy_entity
     cleanup       destroys every fixture merchant and stall; clears the cell registrations
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353_cell'))
local Point3 = _radiant.csg.Point3
local URI = 'stonehearth_ace:furniture:market_stall:wood:simple'
local KEY = 'general_goods.container_shop_1'
local PID = 'player_1'
local ONS = 'aoc:cell:v353'

local function _fresh(probe_n)
   return { stalls = {}, sids = {}, sites = {}, merchants = {}, mids = {}, think = {}, oracle = {}, searches = {},
            watch = {}, subs = {}, probe = nil, probe_n = probe_n or 0, after_total = 0, create_total = 0, marks = {} }
end
local fx = _fresh(0)

local function V()
   local m = require 'patches.v353_stallpool'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

-- the S1 product module (patches/v353_freestall.lua); the S2 pool above is kept only for the older stock-leg ops
local function S1()
   local m = require 'patches.v353_freestall'
   return m
end

local function _s1_live(WAS)
   return WAS ~= nil and rawget(WAS, '_aoc_v353s1') == true
end

local function _alive(e)
   if e == nil then return false end
   local ok, v = pcall(function() return e:is_valid() end)
   return ok and v == true
end

-- id of a live entity, nil otherwise (never get_id on a destroyed reference)
local function _id(e)
   if not _alive(e) then return nil end
   local ok, id = pcall(function() return e:get_id() end)
   return ok and id or nil
end

local function _installed()
   local Vm = V()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.merchant.work_at_stall_action')
   local WAS = type(factory) == 'table' and rawget(factory, '_base_action') or nil
   return Vm, WAS, WAS ~= nil and rawget(WAS, '_aoc_v353') == true and WAS.start_thinking == Vm.start_thinking
end

local function _counters(out)
   for k, v in pairs(V().counters) do out['v353_' .. k] = v end
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PID)
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _merchant(i)
   local m = fx.merchants[tonumber(i) or 0]
   assert(m, 'no merchant ' .. tostring(i))
   return m
end

-- fixture stall index of a stall entity by id (0 = none, -1 = not a fixture stall)
local function _stall_index(e)
   local id = _id(e)
   if not id then return 0 end
   for i, sid in ipairs(fx.sids) do
      if sid == id then return i end
   end
   return -1
end

local function _z4_has(key)
   local ok, r = pcall(function()
      local Z = require 'patches.v290_wins'
      return Z.mirror_get('stonehearth_ace:merchant:work_at_stall', key) ~= nil
   end)
   return ok and r == true
end

local function _controller()
   return stonehearth_ace.mercantile:get_player_controller(PID)
end

local function _place(e, p)
   -- the root form: without force_iconic = false the terrain helper places the stall's iconic package instead
   radiant.terrain.place_entity_at_exact_location(e, p, { force_iconic = false })
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm, WAS, live = _installed()
      out.fix_live_n = live and 1 or 0
      out.live_stock_pinned_n = (WAS ~= nil and Vm._matches(rawget(WAS, 'start_thinking'), Vm.PINS.start_thinking)) and 1 or 0
      out.slots = Vm.slot_count()
      out.nonce = tostring(radiant.util.get_config('v353_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(#fx.stalls == 0, 'fixture already armed; cleanup first')
      local count = tonumber(arg and arg.stalls) or 3   -- never the key n in an RPC table
      local gap = tonumber(arg and arg.gap) or 8
      local o = _origin()
      -- first row of flat, unoccupied sites among candidate offsets (other cells' fixtures or village props may stand
      -- on any single fixed offset; R28 found one occupied)
      local offsets = { { tonumber(arg and arg.dx) or 14, tonumber(arg and arg.dz) or 14 }, { -40, 14 }, { 14, -40 },
                        { -40, -40 }, { 44, 0 }, { 0, 44 }, { 44, 44 }, { -60, 30 }, { 30, -60 } }
      local c, sites, tried = nil, nil, 0
      for _, off in ipairs(offsets) do
         tried = tried + 1
         local okc, c0 = pcall(_ground, o.x + off[1], o.z + off[2])
         local row, usable = {}, okc and c0 ~= nil
         for i = 1, count do
            if not usable then break end
            local okp, p = pcall(_ground, c0.x + (i - 1) * gap, c0.z)
            if not okp or not p or p.y ~= c0.y then usable = false break end
            for _, ent in pairs(radiant.terrain.get_entities_at_point(p) or {}) do
               if ent:get_id() ~= 1 then usable = false end
            end
            row[i] = p
         end
         if usable then c, sites = c0, row break end
      end
      out.sites_tried = tried
      assert(sites, 'no flat unoccupied stall row among ' .. tried .. ' candidate offsets')
      for i, p in ipairs(sites) do
         local e = radiant.entities.create_entity(URI, { owner = PID })
         _place(e, p)
         fx.stalls[i] = e
         fx.sids[i] = e:get_id()
         fx.sites[i] = p
      end
      out.stalls = #fx.stalls
      out.ids = table.concat(fx.sids, ',')
      out.first = tostring(c)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Registration is asynchronous (the stall's parent trace fires after the placing call); read it in a later RPC.
function CELL.registry(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local pc = _controller()
      local reg = pc and pc._merchant_stalls
      local subs = V()._subs
      local parts = {}
      local in_world, root, registered, seen, iconic = 0, 0, 0, 0, 0
      for i, e in ipairs(fx.stalls) do
         local sid = fx.sids[i]
         local alive = _alive(e)
         local w = alive and radiant.entities.get_world_grid_location(e) ~= nil
         local comp = alive and e:get_component('stonehearth_ace:market_stall') ~= nil
         local r = type(reg) == 'table' and reg[sid] ~= nil and _id(reg[sid]) == sid
         local m = type(subs) == 'table' and subs[sid] ~= nil
         -- the R29 failure mode: the iconic package in the world instead of the root
         local ic = false
         pcall(function()
            local ef = e:get_component('stonehearth:entity_forms')
            local icon = ef and ef:get_iconic_entity()
            ic = icon ~= nil and radiant.entities.get_world_grid_location(icon) ~= nil
         end)
         if w then in_world = in_world + 1 end
         if w and comp then root = root + 1 end
         if r then registered = registered + 1 end
         if m then seen = seen + 1 end
         if ic then iconic = iconic + 1 end
         parts[#parts + 1] = string.format('s%d:%s:world=%d comp=%d reg=%d mod=%d iconic=%d player=%s', i, tostring(sid),
            w and 1 or 0, comp and 1 or 0, r and 1 or 0, m and 1 or 0, ic and 1 or 0,
            alive and tostring(radiant.entities.get_player_id(e)) or 'dead')
      end
      out.detail = table.concat(parts, ' ')
      out.in_world = in_world
      out.root_in_world = root
      out.registered = registered
      out.module_seen = seen
      out.iconic_in_world = iconic
      out.controller_n = pc and 1 or 0
      out.controller_num_stalls = pc and pc._sv and pc._sv.num_stalls or -1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _mark(name)
   local m = {}
   for id, rec in pairs(fx.watch) do m[id] = rec.after end
   fx.marks[name] = m
end

function CELL.native(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(#fx.stalls > 0, 'setup first')
      assert(fx.probe == nil, 'probe already armed')
      local watch = {}
      for i, sid in ipairs(fx.sids) do
         watch[sid] = { i = i, create = 0, after = 0, reconsiders = 0, pending = 0, explained = 0, early = 0, late = 0 }
      end
      fx.watch = watch
      local creating = true
      local probe = function(item)
         if creating then fx.create_total = fx.create_total + 1 else fx.after_total = fx.after_total + 1 end
         local rec = watch[item:get_id()]
         if rec then
            if creating then
               rec.create = rec.create + 1
            else
               rec.after = rec.after + 1
               if rec.pending > 0 then
                  rec.pending = rec.pending - 1
                  rec.explained = rec.explained + 1
               elseif rec.explained > 0 then
                  rec.late = rec.late + 1
               else
                  rec.early = rec.early + 1
               end
            end
         end
         return false
      end
      fx.probe_n = fx.probe_n + 1
      local fn = stonehearth.ai:filter_from_key(ONS, 'probe#' .. fx.probe_n, probe)
      stonehearth.ai:create_spatial_cache(fn, tostring(fn), 'aoc v353 native probe')
      creating = false
      fx.probe = fn
      local seen = 0
      for _, rec in pairs(watch) do if rec.create > 0 then seen = seen + 1 end end
      out.create_calls = fx.create_total
      out.stalls_seen_at_create = seen
      out.stalls = #fx.stalls
      for i, e in ipairs(fx.stalls) do
         local rec = watch[fx.sids[i]]
         fx.subs[#fx.subs + 1] = stonehearth.ai:on_reconsider_specific_entity(e, function()
            rec.reconsiders = rec.reconsiders + 1
            rec.pending = rec.pending + 1
         end)
      end
      stonehearth.ai:reconsider_entity(fx.stalls[1], 'aoc v353 cell')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.native_entry(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local k = #fx.stalls
      local e = fx.stalls[k]
      assert(_alive(e), 'no stall to re-place')
      local sc = e:get_component('stonehearth_ace:market_stall')
      assert(sc and sc:get_merchant() == nil, 'the stall is occupied')
      _mark('entry')
      radiant.terrain.remove_entity(e)
      _place(e, fx.sites[k])
      out.stall = k
      out.in_world_n = radiant.entities.get_world_grid_location(e) ~= nil and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.native_touch(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.probe, 'native first')
      local cit
      for _, c in stonehearth.population:get_population(PID):get_citizens():each() do
         if _alive(c) and radiant.entities.get_world_location(c) then cit = c; break end
      end
      assert(cit, 'no citizen in the world')
      _mark('touch')
      fx.touch = { exhausted = false }
      local t = fx.touch
      t.handle = cit:add_component('stonehearth:item_finder'):find_reachable_entity_type(radiant.entities.get_world_location(cit), fx.probe,
         function() return false end,
         { description = 'aoc v353 probe touch', ignore_leases = true, should_sort = false, owner_player_id = PID,
           exhausted_cb = function() t.exhausted = true end })
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.native_report(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local parts, late, early, explained1 = {}, 0, 0, 0
      local entry_m, touch_m = fx.marks.entry, fx.marks.touch
      local entry_delta, touch_delta = -1, -1
      local last = fx.sids[#fx.sids]
      for id, rec in pairs(fx.watch) do
         parts[#parts + 1] = string.format('s%d:create=%d after=%d reconsiders=%d explained=%d early=%d late=%d', rec.i, rec.create,
            rec.after, rec.reconsiders, rec.explained, rec.early, rec.late)
         late = late + rec.late
         early = early + rec.early
         if rec.i == 1 then explained1 = rec.explained end
         if id == last and entry_m then entry_delta = (touch_m and touch_m[id] or rec.after) - entry_m[id] end
      end
      if touch_m then
         touch_delta = 0
         for id, rec in pairs(fx.watch) do touch_delta = touch_delta + (rec.after - (touch_m[id] or 0)) end
      end
      table.sort(parts)
      out.detail = table.concat(parts, ' ')
      out.create_calls = fx.create_total
      out.after_total = fx.after_total
      out.explained_stall1 = explained1
      out.early = early
      out.late = late
      out.entry_evals = entry_delta
      out.touch_evals = touch_delta
      out.touch_exhausted_n = (fx.touch and fx.touch.exhausted) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.spawn(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm, WAS, live = _installed()
      local S = S1()
      local s1 = _s1_live(WAS)
      -- the S2 binder pins the stock start_thinking; with S1 installed the live slot is S1's wrapper
      if not live and not s1 then Vm.bind() end
      local c = stonehearth_ace.mercantile:add_player_controller(PID)
      if not c._sv.enabled then c:set_enabled(true) end
      local s0, r0, x0, u0 = Vm.counters.cell_slots, Vm.counters.cell_rebinds, Vm.counters.refused_mismatch, Vm.counters.refused_unknown
      -- the cell flag covers a think the spawn itself might trigger; the id covers every later natural think
      Vm._in_cell = true
      S._in_cell = true
      local okS, m = pcall(c.spawn_merchant, c, KEY, false)
      local eid = okS and _id(m) or nil
      if eid then Vm._cell_ids[eid] = true; S._cell_ids[eid] = true end
      Vm._in_cell = false
      S._in_cell = false
      assert(okS, m)
      assert(eid, 'spawn_merchant returned no entity')
      local i = #fx.merchants + 1
      fx.merchants[i] = m
      fx.mids[i] = eid
      -- off the evening departure list (the cell departs its merchants itself)
      if c._sv.active_merchants and c._sv.active_merchants[eid] ~= nil then
         c._sv.active_merchants[eid] = nil
         c.__saved_variables:mark_changed()
         out.detached_n = 1
      else
         out.detached_n = 0
      end
      -- first think through the live slot (wrapper in the fix leg, stock in the control leg)
      local o = nil
      WAS.start_thinking({}, { set_think_output = function(_, t) o = t end }, m, {})
      assert(o and type(o.filter_fn) == 'function', 'no think output')
      fx.think[i] = o.filter_fn
      -- the oracle: the merchant's stock predicate as a fresh identity, created at this instant
      local impl, key = (s1 and S or Vm).capture_stock(m)
      assert(type(impl) == 'function', 'no stock predicate captured')
      local oracle = stonehearth.ai:filter_from_key(ONS, 'oracle#' .. eid, impl)
      stonehearth.ai:create_spatial_cache(oracle, tostring(oracle), 'aoc v353 oracle')
      fx.oracle[i] = oracle
      -- same creation instant for the control leg's stock identity (idempotent when it exists)
      stonehearth.ai:create_spatial_cache(o.filter_fn, tostring(o.filter_fn), Vm.DESC)
      local slot = Vm.slot_of(eid)
      out.m = i
      out.eid = eid
      out.tier = tostring(m:get_component('stonehearth_ace:merchant'):get_stall_tier())
      out.stock_key = tostring(key)
      out.stock_key_registered_n = _z4_has(key) and 1 or 0
      out.think_fn = tostring(o.filter_fn)
      -- S1 shape of the think output: the static identity keys the search, the stock predicate is accept/abort
      out.s1_live_n = s1 and 1 or 0
      local static_n, skey = 0, nil
      for k, fn in pairs(S._statics) do if rawequal(fn, o.filter_fn) then static_n, skey = 1, k end end
      out.think_static_n = static_n
      -- positive control for the registration mirror: the static key must be seen where the stock key is not
      local okZ, zs = pcall(function()
         local Z = require 'patches.v290_wins'
         return skey ~= nil and Z.mirror_get(S.S1NS, skey) ~= nil
      end)
      out.static_key_registered_n = (okZ and zs == true) and 1 or 0
      out.statics = S.counters.statics
      out.accept_fn_n = type(o.accept_fn) == 'function' and 1 or 0
      local ab = type(o.abort_fn) == 'function' and debug.getinfo(o.abort_fn, 'S') or nil
      out.abort_stock_pred_n = (ab ~= nil and ab.linedefined == S.PINS.tier_filter[2]) and 1 or 0
      out.slot = slot and slot.idx or 0
      out.slot_reusable_n = (slot and slot.reusable) and 1 or 0
      out.new_slot_n = Vm.counters.cell_slots - s0
      out.rebind_n = Vm.counters.cell_rebinds - r0
      out.refused_mismatch_delta = Vm.counters.refused_mismatch - x0
      out.refused_unknown_delta = Vm.counters.refused_unknown - u0
      local same = 0
      for j = 1, i - 1 do if rawequal(fx.think[j], o.filter_fn) then same = j end end
      out.shares_identity_with = same
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V353CELL spawn ok=%d m=%s eid=%s slot=%s new=%s rebind=%s shares=%s err=%s', out.ok_n, tostring(out.m), tostring(out.eid),
      tostring(out.slot), tostring(out.new_slot_n), tostring(out.rebind_n), tostring(out.shares_identity_with), tostring(out.err))
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local st = {}
      for i, s in ipairs(fx.stalls) do
         local tag = 'gone'
         if _alive(s) then
            local sc = s:get_component('stonehearth_ace:market_stall')
            local mm = sc and sc:get_merchant()
            local mid = _id(mm)
            tag = '-'
            if mm ~= nil then tag = mid and 'x' or 'x!' end
            for j, id in ipairs(fx.mids) do if mid ~= nil and id == mid then tag = 'm' .. j end end
         end
         st[#st + 1] = string.format('s%d=%s', i, tag)
      end
      local ms, holding = {}, 0
      for j, m in ipairs(fx.merchants) do
         local alive = _alive(m)
         local idx = 0
         if alive then
            local mc = m:get_component('stonehearth_ace:merchant')
            idx = _stall_index(mc and mc:get_current_stall())
         end
         if idx > 0 then holding = holding + 1 end
         local slot = V().slot_of(fx.mids[j])
         ms[#ms + 1] = string.format('m%d:%s:s%d:slot%d', j, alive and 'v' or 'dead', idx, slot and slot.idx or 0)
      end
      out.stalls = table.concat(st, ' ')
      out.merchants = table.concat(ms, ' ')
      out.holding = holding
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _start_search(m, fn, tag, rec)
   local loc = radiant.entities.get_world_location(m)
   assert(loc, 'merchant not in the world')
   local ids = {}
   for _, sid in ipairs(fx.sids) do ids[sid] = true end
   rec[tag] = { found = {}, exhausted = false }
   local r = rec[tag]
   r.handle = m:add_component('stonehearth:item_finder'):find_reachable_entity_type(loc, fn, function(item)
      local id = _id(item)
      if id and ids[id] then r.found[id] = true end
      return false
   end, { description = 'aoc v353 cell ' .. tag, ignore_leases = true, should_sort = false,
          owner_player_id = PID, exhausted_cb = function() r.exhausted = true end })
end

function CELL.compare(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local i = tonumber(arg and arg.m) or 0
      local m = _merchant(i)
      assert(_alive(m), 'merchant ' .. i .. ' is gone')
      local fn_of = tonumber(arg and arg.fn_of) or i
      local fn = fx.think[fn_of]
      assert(fn and fx.oracle[i], 'no filters for ' .. i)
      local rec = {}
      fx.searches[i] = rec
      _start_search(m, fn, 'think', rec)
      _start_search(m, fx.oracle[i], 'oracle', rec)
      out.m = i
      out.fn_of = fn_of
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _ids(t)
   local l = {}
   for i, sid in ipairs(fx.sids) do if t[sid] then l[#l + 1] = 's' .. i end end
   return table.concat(l, ',')
end

function CELL.result(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local i = tonumber(arg and arg.m) or 0
      local rec = fx.searches[i]
      assert(rec and rec.think and rec.oracle, 'no searches for ' .. i)
      out.think_found = _ids(rec.think.found)
      out.oracle_found = _ids(rec.oracle.found)
      out.think_exhausted_n = rec.think.exhausted and 1 or 0
      out.oracle_exhausted_n = rec.oracle.exhausted and 1 or 0
      out.equal_n = (out.think_found == out.oracle_found) and 1 or 0
      if rec.think.exhausted and rec.oracle.exhausted then
         for _, tag in ipairs({ 'think', 'oracle' }) do pcall(function() rec[tag].handle:destroy() end) end
         fx.searches[i] = nil
         out.done_n = 1
      else
         out.done_n = 0
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.depart(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local i = tonumber(arg and arg.m) or 0
      local m = _merchant(i)
      assert(_alive(m), 'merchant ' .. i .. ' already gone')
      local mc = m:get_component('stonehearth_ace:merchant')
      out.held = _stall_index(mc and mc:get_current_stall())
      -- stamped here, on the server, so the cell's binding window starts at the depart itself (not at a later RPC)
      if fx.wake then fx.wake.departed_at = radiant.get_realtime() - fx.wake.t0 end
      stonehearth_ace.mercantile:remove_merchant(m)
      radiant.entities.destroy_entity(m)
      out.valid_after_n = _alive(m) and 1 or 0
      out.m = i
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', destroyed = 0, left = 0 }
   local ok, err = pcall(function()
      for _, rec in pairs(fx.searches) do
         for _, tag in ipairs({ 'think', 'oracle' }) do
            if rec[tag] and rec[tag].handle then pcall(function() rec[tag].handle:destroy() end) end
         end
      end
      if fx.touch and fx.touch.handle then pcall(function() fx.touch.handle:destroy() end) end
      for _, h in ipairs(fx.subs) do pcall(function() h:destroy() end) end
      for _, m in ipairs(fx.merchants) do
         if _alive(m) then
            stonehearth_ace.mercantile:remove_merchant(m)
            radiant.entities.destroy_entity(m)
            out.destroyed = out.destroyed + 1
            if _alive(m) then out.left = out.left + 1 end
         end
      end
      for _, s in ipairs(fx.stalls) do
         if _alive(s) then
            radiant.entities.destroy_entity(s)
            out.destroyed = out.destroyed + 1
            if _alive(s) then out.left = out.left + 1 end
         end
      end
      local Vm, S = V(), S1()
      for _, id in ipairs(fx.mids) do Vm._cell_ids[id] = nil; S._cell_ids[id] = nil end
      Vm._in_cell = false
      S._in_cell = false
      S._cell_events = {}
   end)
   if not ok then out.err = tostring(err) end
   fx = _fresh(fx.probe_n)
   out.ok_n = 1
   return out
end

-- Free-wake binding (G-1103, STOCK leg): does a waiting merchant reselect a stall that goes occupied -> free WITHOUT a
-- lease, and what does the engine emit? Stall 1 is occupied by a fixture merchant X whose AI is asleep out of the world
-- (ai_component.lua:539-543), so X never leases it; waiting merchant B's own WorkAtStall search rejects the occupied
-- stall. X is then taken down (MerchantComponent:take_down_from_stall -> MarketStall:reset -> set_merchant(nil); with a
-- teardown effect set_merchant returns at :108 before its reconsider at :113). Observed, never driven: reconsiders of
-- stall 1 (stonehearth.ai:on_reconsider_specific_entity), lease-released events on it, whether B can lease it, and
-- whether B's merchant ends up at stall 1. The only mutations are the fixture's own merchant X and stall 1.
local function _stall_occupant_tag(s)
   if not _alive(s) then return 'gone' end
   local sc = s:get_component('stonehearth_ace:market_stall')
   local mm = sc and sc:get_merchant()
   if mm == nil then return '-' end
   local mid = _id(mm)
   for j, id in ipairs(fx.mids) do if mid ~= nil and id == mid then return 'm' .. j end end
   return mid and 'x' or 'x!'
end

-- Observes every fixture stall (totals keep the one-stall fields of the stock leg; per-stall counts beside them).
function CELL.wk_arm(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(_alive(fx.stalls[1]), 'setup first')
      local w = { t0 = radiant.get_realtime(), reconsiders = 0, last_reconsider = -1, lease_released = 0, per = {} }
      fx.wake = w
      for i, s in ipairs(fx.stalls) do
         w.per[i] = 0
         fx.subs[#fx.subs + 1] = stonehearth.ai:on_reconsider_specific_entity(s, function()
            w.reconsiders = w.reconsiders + 1
            w.per[i] = w.per[i] + 1
            w.last_reconsider = radiant.get_realtime() - w.t0
         end)
         fx.subs[#fx.subs + 1] = radiant.events.listen(s, 'stonehearth:lease_released_entity_provider', function()
            w.lease_released = w.lease_released + 1
         end)
      end
      out.stalls_observed = #fx.stalls
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.wk_offworld(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local m = _merchant(tonumber(arg and arg.m) or 0)
      if radiant.entities.get_world_grid_location(m) then radiant.terrain.remove_entity(m) end
      out.offworld_n = radiant.entities.get_world_grid_location(m) == nil and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- { m, s }: stall s (default 1)
function CELL.wk_occupy(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local m = _merchant(tonumber(arg and arg.m) or 0)
      local s = fx.stalls[tonumber(arg and arg.s) or 1]
      assert(_alive(s), 'no such stall')
      assert(radiant.entities.get_world_grid_location(m) == nil, 'occupier must be out of the world (no lease)')
      m:get_component('stonehearth_ace:merchant'):set_up_at_stall(s)
      out.stall = _stall_occupant_tag(s)
      out.stall1 = _stall_occupant_tag(fx.stalls[1])
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Frees the stall merchant m holds (MerchantComponent:take_down_from_stall); with { reconsider: 1 } the freed stall is
-- also reconsidered in the SAME call (the explicit-reconsider arm's fresh fixture).
function CELL.wk_free(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local m = _merchant(tonumber(arg and arg.m) or 0)
      local mc = m:get_component('stonehearth_ace:merchant')
      local held = mc and mc:get_current_stall()
      out.held = _stall_index(held)
      local w = fx.wake
      if w then w.freed_at = radiant.get_realtime() - w.t0; w.reconsiders_at_free = w.reconsiders end
      mc:take_down_from_stall()
      out.reconsiders_in_call = w and (w.reconsiders - w.reconsiders_at_free) or -1
      if tonumber(arg and arg.reconsider) == 1 then
         assert(_alive(held), 'no held stall to reconsider')
         if w then w.reconsider_driven_at = radiant.get_realtime() - w.t0; w.reconsiders_at_drive = w.reconsiders end
         stonehearth.ai:reconsider_entity(held, 'aoc v353 explicit reconsider arm')
         out.reconsider_driven_n = 1
      end
      out.stall = held and _stall_occupant_tag(held) or 'none'
      out.stall1 = _stall_occupant_tag(fx.stalls[1])
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Positive control for the wake mechanism: one explicit reconsider of stall s (default 1), exactly what set_merchant
-- does at :113 when it does not return early. Counted by the same observer.
function CELL.wk_reconsider(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local w = fx.wake
      if w then w.reconsider_driven_at = radiant.get_realtime() - w.t0; w.reconsiders_at_drive = w.reconsiders end
      stonehearth.ai:reconsider_entity(fx.stalls[tonumber(arg and arg.s) or 1], 'aoc v353 wake positive control')
      out.observed_in_call = w and (w.reconsiders - w.reconsiders_at_drive) or -1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.wk_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local s = fx.stalls[1]
      local w = fx.wake or {}
      out.stall1 = _stall_occupant_tag(s)
      out.reconsiders = w.reconsiders or -1
      out.reconsiders_after_free = (w.reconsiders_at_free and (w.reconsiders - w.reconsiders_at_free)) or -1
      out.last_reconsider = w.last_reconsider and string.format('%.2f', w.last_reconsider) or '-1'
      out.freed_at = w.freed_at and string.format('%.2f', w.freed_at) or '-1'
      out.lease_released = w.lease_released or -1
      out.now = string.format('%.2f', radiant.get_realtime() - (w.t0 or 0))
      out.reconsider_driven_at = w.reconsider_driven_at and string.format('%.2f', w.reconsider_driven_at) or '-1'
      out.departed_at = w.departed_at and string.format('%.2f', w.departed_at) or '-1'
      local st, per = {}, {}
      for i, si in ipairs(fx.stalls) do
         st[#st + 1] = 's' .. i .. '=' .. _stall_occupant_tag(si)
         per[#per + 1] = 's' .. i .. '=' .. tostring(w.per and w.per[i] or -1)
      end
      out.stalls = table.concat(st, ' ')
      out.reconsiders_by_stall = table.concat(per, ' ')
      local parts = {}
      for j, m in ipairs(fx.merchants) do
         local tag = 'dead'
         if _alive(m) then
            local mc = m:get_component('stonehearth_ace:merchant')
            local can = false
            pcall(function() can = stonehearth.ai:can_acquire_ai_lease(s, m, PID) end)
            tag = string.format('s%d:lease%d:%s', _stall_index(mc and mc:get_current_stall()), can and 1 or 0,
               radiant.entities.get_world_grid_location(m) and 'w' or 'off')
         end
         parts[#parts + 1] = 'm' .. j .. '=' .. tag
      end
      out.merchants = table.concat(parts, ' ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- S1 (G-1108): the module's counters and the live WorkAtStall compound (step 1 must be the AOC finder with S1 on and
-- the stock finder with it off). Read-only.
function CELL.s1_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local S = S1()
      local factory = radiant.mods.require('stonehearth_ace.ai.actions.merchant.work_at_stall_action')
      local WAS = type(factory) == 'table' and rawget(factory, '_base_action') or nil
      out.s1_live_n = _s1_live(WAS) and 1 or 0
      local seq = type(factory) == 'table' and rawget(factory, '_activity_sequence') or {}
      out.step1 = tostring(seq[1] and seq[1].name)
      out.step2 = tostring(seq[2] and seq[2].name)
      local k = S.counters
      for _, n in ipairs({ 'thinks', 'served', 'statics', 'idle', 'delegated_mp', 'fallback_shape',
                          'fallback_error', 'cell_served', 'cell_accept_calls', 'cell_accept_rejects', 'delivered' }) do
         out[n] = k[n]
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- S1 event log of the cell merchants (thinks and tagged accept calls), relative to the wake arm's t0; { from } skips
-- the first n events. Read-only.
function CELL.s1_events(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local S = S1()
      local ev = S._cell_events or {}
      local t0 = (fx.wake and fx.wake.t0) or 0
      local from = tonumber(arg and arg.from) or 0
      local midx, sidx = {}, {}
      for j, id in ipairs(fx.mids) do midx[id] = j end
      for i, id in ipairs(fx.sids) do sidx[id] = i end
      local parts = {}
      for i = from + 1, math.min(#ev, from + 120) do
         local e = ev[i]
         parts[#parts + 1] = string.format('%.2f/%s/m%s/s%s/%d/g%s', e.t - t0, e.kind, tostring(midx[e.eid] or '?'),
            tostring(sidx[e.item] or (e.item == -1 and '-' or '?')), e.r and 1 or 0, tostring(e.gen or '-'))
      end
      out.count = #ev
      out.events = table.concat(parts, ' ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v353_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7c5eec25
