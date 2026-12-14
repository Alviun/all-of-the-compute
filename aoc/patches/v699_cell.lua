--[[
   V-699 census cell (route aoc:drive_v699 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). Legs: census on (v699_census=true) and census off (positive control: the same
   probe runs and the stock service builds the same full-bounds chunk set).
     begin     attaches the census if it is installed but not yet attached (its own idempotent attach), then snapshots
               the natural counters, histogram, row sequence and both clocks
     window    natural deltas since begin: hydrology triggers, arms and their outcomes (processed / gated / skew /
               dropped / pending), replaced sets, k / s / empty / alloc / departed sums, replay walls, the largest rows
     probe     controlled water change, one synchronous RPC, torn down before it returns:
                 1. an L-shaped wetting puddle (height 0, hydrology:create_water_body_with_region) of two one-block
                    arms of length L on flat ground with watertight ground below: large X/Z bounds, small real area;
                 2. two REAL WaterSignals (stonehearth_ace:water_signal on transient entities) on the arm tips, each in
                    its own chunk: few signals inside the bounds;
                 3. the creation tick, then `pulses` re-notifications through the service's own
                    water_component_modified(entity) (the call ACE's set_region makes), each processed by one service
                    tick; in the census leg every tick is bracketed by the census's cell_arm / cell_harvest;
                 4. both signals destroyed (unregister), the puddle destroyed, its destruction ticked through.
               Oracle in both legs, from the cell's own arithmetic: the stock chunk formula over the puddle's bounds
               (k_formula), the live _water_chunks set equal to it, and the buckets present over it (s / alloc).
               Service ticks run with V617._cell_active and V618._cell_active raised (cell provenance).
     cleanup   destroys anything a failed probe left and lowers the cell flags
   The V-699 fix-leg commands (fix_begin / fix_window / fix_probe / fix_cleanup, tools/cells/v699fix.ps1) follow the
   census commands and reuse their fixture helpers.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v699_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local MONITORS = { 'water_exists', 'water_surface_level' }
local ARMS = { 41, 31, 21 }
local DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local OFFS = { { 18, 18 }, { 18, -18 }, { -18, 18 }, { -18, -18 }, { 30, 0 }, { -30, 0 }, { 0, 30 }, { 0, -30 } }
-- water_signal_service.lua:14-16, 489-495: the stock chunk formula (float divisor kept for negative coordinates)
local DIV = 1 / 10
local floor = math.floor

local function C()
   local m = require 'patches.v699_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function V617()
   local m = require 'patches.v617_departed'
   return m
end

-- V-618 is retired with ACE 0.9.6.22 (ACE prunes the empty buckets itself): no module, the cell's V-618 fields stay empty
local function V618()
   return nil
end

local st = nil
local PR = {}

local function _rt()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end

local function _now()
   local ok, v = pcall(function() return radiant.gamestate.now() end)
   return (ok and tonumber(v)) or -1
end

local function count(t)
   local c = 0
   for _ in pairs(t or {}) do c = c + 1 end
   return c
end

local function _round(x, d) local m = 10 ^ (d or 1); return floor((tonumber(x) or 0) * m + 0.5) / m end

local function chunk_set(minx, minz, maxx, maxz)
   local out, c = {}, 0
   for x = floor((minx + 1) * DIV), floor(maxx * DIV) do
      for z = floor((minz + 1) * DIV), floor(maxz * DIV) do
         out[string.format('%d,%d', x, z)] = true
         c = c + 1
      end
   end
   return out, c
end

local function same_set(a, b)
   if a == nil or b == nil then return false end
   for k in pairs(a) do if not b[k] then return false end end
   for k in pairs(b) do if not a[k] then return false end end
   return true
end

-- the L: corner (a, zz), an x-arm of L blocks along sx and a z-arm of L - 1 more blocks along sz
local function l_blocks(a, zz, L, sx, sz)
   local out = {}
   for i = 0, L - 1 do out[#out + 1] = { a + sx * i, zz } end
   for j = 1, L - 1 do out[#out + 1] = { a, zz + sz * j } end
   return out
end

local function block_bounds(blocks)
   local x0, x1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge
   for _, b in ipairs(blocks) do
      x0, x1 = math.min(x0, b[1]), math.max(x1, b[1] + 1)
      z0, z1 = math.min(z0, b[2]), math.max(z1, b[2] + 1)
   end
   return x0, x1, z0, z1
end

local function find_site(arms)
   local town = stonehearth.town:get_town('player_1')
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   local wt = stonehearth.hydrology:get_water_tight_region()
   local tried = 0
   for _, L in ipairs(arms) do
      for _, off in ipairs(OFFS) do
         for _, dir in ipairs(DIRS) do
            tried = tried + 1
            local a, zz = o.x + off[1], o.z + off[2]
            local p = radiant.terrain.get_point_on_terrain(Point3(a, o.y, zz))
            local y0 = p and p.y
            local ok = y0 ~= nil
            local blocks = l_blocks(a, zz, L, dir[1], dir[2])
            for _, b in ipairs(blocks) do
               if not ok then break end
               local q = radiant.terrain.get_point_on_terrain(Point3(b[1], o.y, b[2]))
               ok = q ~= nil and q.y == y0 and not wt:contains(Point3(b[1], y0, b[2])) and wt:contains(Point3(b[1], y0 - 1, b[2]))
            end
            if ok then
               local x0, x1, z0, z1 = block_bounds(blocks)
               local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(x0 - 2, y0 - 2, z0 - 2), Point3(x1 + 2, y0 + 4, z1 + 2)))
               for _, e in pairs(near or {}) do
                  if e:get_component('stonehearth:water') or e:get_component('stonehearth_ace:water_signal') then
                     ok = false
                     break
                  end
               end
            end
            if ok then
               return { a = a, y0 = y0, z = zz, L = L, sx = dir[1], sz = dir[2], blocks = blocks, tried = tried }
            end
         end
      end
   end
   error('no flat dry L site with watertight ground around the landing location (' .. tried .. ' tried)')
end

local function make_signal(p, calls)
   local e = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v699 signal' })
   radiant.terrain.place_entity_at_exact_location(e, p)
   local comp = e:add_component('stonehearth_ace:water_signal')
   local s = comp:set_signal('v699', Region3(Cube3(Point3(0, 0, 0), Point3(1, 1, 1))), MONITORS, function()
      calls.count = calls.count + 1
   end)
   return e, s
end

-- the buckets the service holds over the oracle set: non-empty, present-empty, absent
local function over(svc, exp)
   local s, se, alloc = 0, 0, 0
   for id in pairs(exp) do
      local b = svc._signals_by_chunk[id]
      if b == nil then alloc = alloc + 1 elseif next(b) == nil then se = se + 1 else s = s + 1 end
   end
   return s, se, alloc
end

-- Ticks the service while the water is pending (bounded like the V-617/V-618 cells); each tick is bracketed by the
-- census in the census leg. The row for `wid` comes from the processed harvest.
local function drive(svc, Cm, live, wid)
   local rec = { ticks = 0, gated = 0, skew = 0, processed = 0 }
   local limit = (tonumber(svc._update_frequency) or 10) + 1
   local before = svc._water_chunks[wid]
   while rec.ticks < limit and (svc._changed_waters[wid] ~= nil or svc._changed_water_volumes[wid] ~= nil) do
      local stc = live and Cm.cell_arm(svc) or nil
      svc:_on_tick()
      rec.ticks = rec.ticks + 1
      if stc then
         local sum, rows = Cm.cell_harvest(svc, stc)
         if sum.outcome == 'processed' then
            rec.processed = rec.processed + 1
            for _, r in ipairs(rows) do
               if r.water == tostring(wid) then rec.row = r end
            end
         elseif sum.outcome == 'gated' then
            rec.gated = rec.gated + 1
         else
            rec.skew = rec.skew + 1
         end
      end
   end
   local after = svc._water_chunks[wid]
   rec.pending_n = (svc._changed_waters[wid] ~= nil) and 1 or 0
   rec.replaced_n = (after ~= nil and not rawequal(before, after)) and 1 or 0
   rec.dropped_n = (before ~= nil and after == nil) and 1 or 0
   rec.set = after
   return rec
end

local function ri(v) if v == nil then return -1 end return v end

local function row_str(r)
   if not r then return 'none' end
   return string.format('%s:k=%d,s=%d,se=%d,alloc=%d,kold=%d,dep=%d,depalloc=%d,parity=%d,b=%s,sw=%s,d=%s',
      tostring(r.kind), ri(r.k), ri(r.s), ri(r.se), ri(r.alloc), ri(r.kold), ri(r.dep), ri(r.dep_alloc), ri(r.parity),
      tostring(r.build_us), tostring(r.sweep_us), tostring(r.dep_us))
end

function CELL.begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Cm = C()
      if Cm.installed() and not Cm.live() then Cm.attach() end
      out.installed_n = Cm.installed() and 1 or 0
      out.census_live_n = Cm.live() and 1 or 0
      out.tick_owner = tostring(Cm.owner())
      out.every = tonumber(Cm.every()) or -1
      out.nonce = tostring(radiant.util.get_config('v699_nonce', 'none'))
      local svc = stonehearth_ace.water_signal
      out.update_frequency = tonumber(svc._update_frequency) or -1
      out.service_ticking_n = svc._tick_listener ~= nil and 1 or 0
      out.water_sets = count(svc._water_chunks)
      out.signals = count(svc._signals)
      out.buckets = count(svc._signals_by_chunk)
      local h = Cm.hist()
      st = { c0 = Cm.snapshot(), h0 = h, seq0 = Cm.rowseq(), pend0 = Cm.pending(), tick0 = _now(), rt0 = _rt() }
      out.triggers_so_far = st.c0.triggers
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V699CELL begin ok=%d installed=%s live=%s owner=%s every=%s nonce=%s err=%s', out.ok_n, tostring(out.installed_n),
      tostring(out.census_live_n), tostring(out.tick_owner), tostring(out.every), tostring(out.nonce), out.err)
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local Cm = C()
      local c = Cm.snapshot()
      for _, k in ipairs(Cm.KEYS) do out['d_' .. k] = (c[k] or 0) - (st.c0[k] or 0) end
      out.k_max_session = c.k_max
      out.pending_delta = Cm.pending() - st.pend0
      local h = Cm.hist()
      local hd = {}
      for i = 1, #h do hd[i] = tostring((h[i] or 0) - (st.h0[i] or 0)) end
      out.hist = table.concat(hd, ',')   -- k <=9, <=36, <=144, <=576, <=2304, <=9216, >9216
      out.game_elapsed = _now() - st.tick0
      out.real_elapsed_ms = floor((_rt() - st.rt0) / 1000)
      local real_s = out.real_elapsed_ms / 1000
      local p = out.d_processed
      out.triggers_per_real_s = real_s > 0 and _round(out.d_triggers / real_s, 2) or -1
      out.rebuilt_per_kprocessed = p > 0 and floor(1000 * out.d_rebuilt / p) or -1
      out.k_per_rebuilt = out.d_rebuilt > 0 and _round(out.d_k_sum / out.d_rebuilt, 1) or -1
      out.empty_permille = out.d_k_sum > 0 and floor(1000 * out.d_empty_sum / out.d_k_sum) or -1
      out.alloc_permille = out.d_k_sum > 0 and floor(1000 * out.d_alloc_sum / out.d_k_sum) or -1
      out.build_ns_per_k = out.d_build_k_sum > 0 and floor(1000 * out.d_build_us_sum / out.d_build_k_sum) or -1
      out.sweep_ns_per_k = out.d_sweep_k_sum > 0 and floor(1000 * out.d_sweep_us_sum / out.d_sweep_k_sum) or -1
      out.dep_ns_per_k = out.d_dep_k_sum > 0 and floor(1000 * out.d_dep_us_sum / out.d_dep_k_sum) or -1
      -- estimates from the sampled ticks: per processed tick x processed ticks per real second (every tick processes at
      -- update_frequency 1); not a measured rate of every tick
      local freq = tonumber(stonehearth_ace.water_signal._update_frequency) or 1
      out.update_frequency = freq
      local ticks_per_s = (real_s > 0) and (out.d_triggers / real_s / freq) or 0
      out.est_rebuilt_per_real_s = p > 0 and _round(out.d_rebuilt / p * ticks_per_s, 3) or -1
      out.est_k_per_real_s = p > 0 and _round(out.d_k_sum / p * ticks_per_s, 1) or -1
      out.est_empty_per_real_s = p > 0 and _round(out.d_empty_sum / p * ticks_per_s, 1) or -1
      -- the largest row per water (the ring keeps the most recent rows only)
      local rows = Cm.rows_since(st.seq0, 0)
      local best, list = {}, {}
      for _, r in ipairs(rows) do
         local size = r.k or r.kold or 0
         local cur = best[r.water]
         if not cur then list[#list + 1] = r.water end
         if not cur or size > (cur.k or cur.kold or 0) then best[r.water] = r end
      end
      table.sort(list, function(a, b)
         local sa, sb = best[a].k or best[a].kold or 0, best[b].k or best[b].kold or 0
         if sa ~= sb then return sa > sb end
         return a < b
      end)
      local parts = {}
      for i = 1, math.min(8, #list) do parts[#parts + 1] = list[i] .. ':' .. row_str(best[list[i]]) end
      out.top = table.concat(parts, ' ; ')
      out.natural_rows = #rows
      out.natural_waters = #list
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V699CELL window ok=%d triggers=%s arms=%s processed=%s gated=%s skew=%s rebuilt=%s k_sum=%s s_sum=%s empty=%s real_ms=%s game=%s err=%s',
      out.ok_n, tostring(out.d_triggers), tostring(out.d_arms), tostring(out.d_processed), tostring(out.d_gated), tostring(out.d_skew),
      tostring(out.d_rebuilt), tostring(out.d_k_sum), tostring(out.d_s_sum), tostring(out.d_empty_sum), tostring(out.real_elapsed_ms),
      tostring(out.game_elapsed), out.err)
   return out
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local pulses = math.max(1, math.min(8, tonumber(arg and arg.pulses) or 3))
   local Cm = C()
   local live = Cm.live()
   out.census_live_n = live and 1 or 0
   local ok7, V7 = pcall(V617)
   if not ok7 then V7 = nil end
   local ok8, V8 = pcall(V618)
   if not ok8 then V8 = nil end
   local svc = stonehearth_ace.water_signal
   local cc0, nat0, seq0 = Cm.snapshot_cell(), Cm.snapshot(), Cm.rowseq()
   local p7 = V7 and { revoked = V7.counters.revoked, delivered = V7.counters.delivered } or nil
   local p8 = V8 and { pruned = V8.counters.pruned, delivered = V8.counters.delivered } or nil
   local f7, f8 = V7 and V7._cell_active, V8 and V8._cell_active
   out.flags_up_before_n = ((f7 == true) or (f8 == true)) and 1 or 0
   if V7 then V7._cell_active = true end
   if V8 then V8._cell_active = true end
   local calls = { count = 0 }
   local okP, errP = pcall(function()
      assert(PR.water == nil, 'probe fixture exists; cleanup first')
      local site = find_site(ARMS)
      out.a, out.y0, out.z, out.arm, out.sx, out.sz, out.sites_tried = site.a, site.y0, site.z, site.L, site.sx, site.sz, site.tried
      local y0 = site.y0
      local region = Region3()
      for _, b in ipairs(site.blocks) do
         region:add_cube(Cube3(Point3(b[1], y0, b[2]), Point3(b[1] + 1, y0 + 1, b[2] + 1)))
      end
      local x0, x1, z0, z1 = block_bounds(site.blocks)
      out.bounds = string.format('%d..%d,%d..%d', x0, x1, z0, z1)
      out.area = #site.blocks
      local exp, kf = chunk_set(x0, z0, x1, z1)
      out.k_formula = kf
      -- 1. the puddle; 2. the two tip signals
      PR.water = stonehearth.hydrology:create_water_body_with_region(region, 0)
      PR.wid = PR.water:get_id()
      local wc = PR.water:get_component('stonehearth:water')
      local loc = wc:get_location()
      local b = wc:get_region():get():translated(loc):get_bounds()
      out.bounds_live = string.format('%d..%d,%d..%d', b.min.x, b.max.x, b.min.z, b.max.z)
      out.bounds_eq_n = (b.min.x == x0 and b.max.x == x1 and b.min.z == z0 and b.max.z == z1) and 1 or 0
      local tipx = site.blocks[site.L]
      local tipz = site.blocks[#site.blocks]
      PR.e1, PR.s1 = make_signal(Point3(tipx[1], y0, tipx[2]), calls)
      PR.e2, PR.s2 = make_signal(Point3(tipz[1], y0, tipz[2]), calls)
      local c1 = chunk_set(tipx[1], tipx[2], tipx[1] + 1, tipx[2] + 1)
      local c2 = chunk_set(tipz[1], tipz[2], tipz[1] + 1, tipz[2] + 1)
      local in1, in2 = 0, 0
      for id in pairs(c1) do if exp[id] and svc._signals_by_chunk[id] ~= nil then in1 = 1 end end
      for id in pairs(c2) do if exp[id] and svc._signals_by_chunk[id] ~= nil then in2 = 1 end end
      out.sig_chunks_in = in1 + in2
      -- 3a. the creation tick
      local pr = drive(svc, Cm, live, PR.wid)
      out.prime_ticks, out.prime_gated, out.prime_skew, out.prime_processed = pr.ticks, pr.gated, pr.skew, pr.processed
      out.prime_replaced_n, out.prime_pending_n = pr.replaced_n, pr.pending_n
      out.k_live = count(pr.set)
      out.set_eq_n = same_set(pr.set, exp) and 1 or 0
      out.s_or, out.se_or, out.alloc_or = over(svc, exp)
      out.empty_or = kf - out.s_or
      local r = pr.row
      out.prime_row_n = r and 1 or 0
      out.prime_kind = r and r.kind or 'none'
      out.prime_k, out.prime_s, out.prime_se, out.prime_alloc = ri(r and r.k), ri(r and r.s), ri(r and r.se), ri(r and r.alloc)
      out.prime_empty, out.prime_kold, out.prime_parity = ri(r and r.empty), ri(r and r.kold), ri(r and r.parity)
      out.prime_build_us, out.prime_sweep_us = ri(r and r.build_us), ri(r and r.sweep_us)
      -- 3b. re-notifications through the service's own entry point
      local trace = {}
      out.pulses, out.pulse_replaced, out.pulse_rows, out.pulse_match, out.pulse_ticks = pulses, 0, 0, 0, 0
      for i = 1, pulses do
         svc:water_component_modified(PR.water)
         local pp = drive(svc, Cm, live, PR.wid)
         out.pulse_ticks = out.pulse_ticks + pp.ticks
         out.pulse_replaced = out.pulse_replaced + pp.replaced_n
         local s_now, _, alloc_now = over(svc, exp)
         local q = pp.row
         if q then
            out.pulse_rows = out.pulse_rows + 1
            if q.kind == 'rebuilt' and q.k == kf and q.s == s_now and q.alloc == alloc_now and q.kold == kf and q.dep == 0
               and q.dep_alloc == 0 and q.parity == 1 and same_set(pp.set, exp) then
               out.pulse_match = out.pulse_match + 1
            end
         end
         trace[#trace + 1] = string.format('%d:t=%d,g=%d,rep=%d,%s', i, pp.ticks, pp.gated, pp.replaced_n, row_str(q))
      end
      out.pulse_trace = table.concat(trace, ' | ')
      out.signal_calls = calls.count
   end)
   if okP then out.ok_n = 1 else out.err = tostring(errP) end

   -- 4. teardown: the signals (their WaterSignals unregister), the puddle, then its destruction ticked through
   out.teardown_ok_n, out.entities_gone, out.water_destroyed_n, out.signals_left = 0, 0, 0, -1
   local okT, errT = pcall(function()
      local ids = {}
      for _, s in ipairs({ PR.s1, PR.s2 }) do if s then ids[#ids + 1] = s:get_id() end end
      for _, e in ipairs({ PR.e1, PR.e2 }) do
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
         if e and not e:is_valid() then out.entities_gone = out.entities_gone + 1 end
      end
      local left = 0
      for _, id in ipairs(ids) do if svc._signals[id] ~= nil then left = left + 1 end end
      out.signals_left = left
      if PR.water and PR.water:is_valid() then stonehearth.hydrology:destroy_water_body(PR.water) end
      out.water_destroyed_n = (PR.water and not PR.water:is_valid()) and 1 or 0
      if PR.wid then
         local dd = drive(svc, Cm, live, PR.wid)
         out.destroy_ticks, out.destroy_dropped_n = dd.ticks, dd.dropped_n
         out.destroy_row = row_str(dd.row)
         out.chunks_left_n = svc._water_chunks[PR.wid] ~= nil and 1 or 0
      end
   end)
   out.teardown_ok_n = okT and 1 or 0
   if not okT then out.teardown_err = tostring(errT) end
   PR = {}
   if V7 then V7._cell_active = f7 or false end
   if V8 then V8._cell_active = f8 or false end
   out.flags_restored_n = ((not V7 or V7._cell_active == (f7 or false)) and (not V8 or V8._cell_active == (f8 or false))) and 1 or 0

   -- census books: the cell book moved, the natural book did not
   local cc1, nat1 = Cm.snapshot_cell(), Cm.snapshot()
   for _, k in ipairs({ 'arms', 'processed', 'gated', 'skew', 'rebuilt', 'appeared', 'departed', 'replays', 'parity_bad',
                        'replay_err', 'replay_no_region', 'drift', 'k_sum' }) do
      out['cc_' .. k] = (cc1[k] or 0) - (cc0[k] or 0)
   end
   out.nat_samples_delta = (nat1.processed + nat1.gated + nat1.skew) - (nat0.processed + nat0.gated + nat0.skew)
   out.nat_rows_delta = #Cm.rows_since(seq0, 0)
   out.cell_rows_delta = #Cm.rows_since(seq0, 1)
   out.census_live_after_n = Cm.live() and 1 or 0
   out.v617_revoked_delta, out.v617_delivered_delta, out.v618_pruned_delta, out.v618_delivered_delta = 0, 0, 0, 0
   if V7 and p7 then
      out.v617_revoked_delta = V7.counters.revoked - p7.revoked
      out.v617_delivered_delta = V7.counters.delivered - p7.delivered
   end
   if V8 and p8 then
      out.v618_pruned_delta = V8.counters.pruned - p8.pruned
      out.v618_delivered_delta = V8.counters.delivered - p8.delivered
   end
   log:always('V699CELL probe ok=%d live=%d arm=%s k_formula=%s k_live=%s s=%s alloc=%s prime=%s/%s pulses=%s/%s/%s cell_processed=%s nat=%s err=%s',
      out.ok_n, out.census_live_n, tostring(out.arm), tostring(out.k_formula), tostring(out.k_live), tostring(out.s_or), tostring(out.alloc_or),
      tostring(out.prime_kind), tostring(out.prime_k), tostring(out.pulse_replaced), tostring(out.pulse_rows), tostring(out.pulse_match),
      tostring(out.cc_processed), tostring(out.nat_samples_delta), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', destroyed_n = 0 }
   local ok, err = pcall(function()
      for _, e in ipairs({ PR.e1, PR.e2 }) do
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            out.destroyed_n = out.destroyed_n + 1
         end
      end
      if PR.water and PR.water:is_valid() then
         stonehearth.hydrology:destroy_water_body(PR.water)
         out.destroyed_n = out.destroyed_n + 1
      end
      PR = {}
      st = nil
      local ok7, V7 = pcall(V617)
      if ok7 and V7 then V7._cell_active = false end
      local ok8, V8 = pcall(V618)
      if ok8 and V8 then V8._cell_active = false end
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V699CELL cleanup ok=%d destroyed=%d err=%s', out.ok_n, out.destroyed_n, out.cleanup_err)
   return out
end

--[[
   V-699 fix cell (tools/cells/v699fix.ps1; same route aoc:drive_v699). Legs: v699_fix=true (fix) and v699_fix=false
   (control); V-617 at its default (on) in both, since the hook rides its replica.
     fix_begin    module/hook/replica state, product and cell book snapshots, both clocks
     fix_window   product-book deltas since fix_begin (recorded magnitude only: missing reads per site, ticks that used
                  the stand-in, refused ticks, the largest tick, histogram), V-617 v699_err delta, real/game time
     fix_probe    the census probe's L-shaped wetting puddle with two tip signals, one synchronous RPC:
                    1. every check and the site search first; then natural pending water/waterfall changes are ticked
                       through (bounded) so each measured tick processes the puddle alone;
                    2. the creation tick(s), `pulses` re-notifications through water_component_modified, then the
                       teardown: both signal entities destroyed, the puddle destroyed and its destruction ticked through;
                    3. per measured _on_tick call the cell's own oracle from the pre-call bucket index over the old set
                       and the bounds-formula set: missing reads over the new set and over the chunks the puddle left.
                       Fix: the module's cell-book deltas equal it. Control (hook absent): the books stay zero and the
                       oracle shows the replica's `or {}` allocations (the positive control);
                    4. behaviour read in both legs after the creation and every pulse: the live set equals the bounds
                       formula, both tip memberships are true and both signals report water.
                  V-617/V-618/V-699 cell flags are raised only around the cell's own _on_tick calls.
     fix_cleanup  destroys what a failed probe left and lowers the flags
]]
local FST = nil
local FPR = {}

local function FIX()
   local m = require 'patches.v699_nilbucket'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function fix_flags(V7, V8, V9, up)
   V7._cell_active = up
   if V8 then V8._cell_active = up end
   V9._cell_active = up
end

local function pending_other(svc, wid)
   local n = 0
   for id in pairs(svc._changed_waters) do if id ~= wid then n = n + 1 end end
   for id in pairs(svc._changed_water_volumes) do if id ~= wid then n = n + 1 end end
   for _ in pairs(svc._changed_waterfalls) do n = n + 1 end
   for _ in pairs(svc._changed_waterfall_volumes) do n = n + 1 end
   return n
end

local function book_delta(a, b)
   local d = {}
   for k, v in pairs(b) do d[k] = v - (a[k] or 0) end
   return d
end

-- One measured _on_tick call: the oracle from the pre-call index over old and expected chunks, the cell-book delta.
local function fix_tick(svc, wid, exp, mods, tot)
   local V7, V8, V9 = mods.V7, mods.V8, mods.V9
   local old = svc._water_chunks[wid]
   local idx = {}
   for c in pairs(old or {}) do idx[c] = svc._signals_by_chunk[c] and true or false end
   for c in pairs(exp) do idx[c] = svc._signals_by_chunk[c] and true or false end
   local sole = pending_other(svc, wid) == 0
   local cc0 = V9.snapshot_cell()
   fix_flags(V7, V8, V9, true)
   local ok, err = pcall(svc._on_tick, svc)
   fix_flags(V7, V8, V9, false)
   local d = book_delta(cc0, V9.snapshot_cell())
   local new = svc._water_chunks[wid]
   local o1, o2, unknown = 0, 0, 0
   if new ~= nil and not rawequal(new, old) then
      for c in pairs(new) do
         if idx[c] == nil then unknown = unknown + 1 elseif not idx[c] then o1 = o1 + 1 end
      end
   end
   if not rawequal(new, old) then
      for c in pairs(old or {}) do
         if not (new and new[c]) and not idx[c] then o2 = o2 + 1 end
      end
   end
   tot.calls = tot.calls + 1
   if not sole then tot.not_sole = tot.not_sole + 1 end
   if not ok then tot.errs = tot.errs + 1; tot.err = tostring(err) end
   tot.unknown = tot.unknown + unknown
   tot.o1, tot.o2 = tot.o1 + o1, tot.o2 + o2
   tot.d_new, tot.d_left = tot.d_new + (d.miss_new or 0), tot.d_left + (d.miss_left or 0)
   tot.d_wf = tot.d_wf + (d.miss_wf_new or 0) + (d.miss_wf_left or 0)
   tot.d_used, tot.d_refused = tot.d_used + (d.used or 0), tot.d_refused + (d.refused or 0)
   if (d.miss_new or 0) ~= o1 or (d.miss_left or 0) ~= o2 then tot.mismatch = tot.mismatch + 1 end
end

-- Tick the puddle until its pending entries are consumed (bounded like the census probe).
local function fix_drive(svc, wid, exp, mods, tot)
   local limit = (tonumber(svc._update_frequency) or 10) + 1
   local before = svc._water_chunks[wid]
   local n = 0
   while n < limit and (svc._changed_waters[wid] ~= nil or svc._changed_water_volumes[wid] ~= nil) do
      fix_tick(svc, wid, exp, mods, tot)
      n = n + 1
   end
   local after = svc._water_chunks[wid]
   return n, (after ~= nil and not rawequal(before, after)) and 1 or 0, (before ~= nil and after == nil) and 1 or 0
end

local function fix_read(svc, wid, exp, out, prefix)
   out[prefix .. 'set_eq_n'] = same_set(svc._water_chunks[wid], exp) and 1 or 0
   local m, e = 0, 0
   for _, s in ipairs({ FPR.s1, FPR.s2 }) do
      local r = s and svc._signals[s:get_id()]
      if r and r.waters[wid] == true then m = m + 1 end
      if s and s:get_water_exists() == true then e = e + 1 end
   end
   out[prefix .. 'members'], out[prefix .. 'exists'] = m, e
end

function CELL.fix_begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Fm, V7 = FIX(), V617()
      local WS = radiant.mods.require('stonehearth_ace.services.server.water_signal.water_signal_service')
      local svc = stonehearth_ace.water_signal
      out.installed_n = Fm.installed() and 1 or 0
      out.attached_n = Fm.attached() and 1 or 0
      out.hook_n = V7.v699_state() ~= nil and 1 or 0
      out.sentinel_n = rawget(WS, '_aoc_v699') == true and 1 or 0
      out.v617_live_n = (rawget(WS, '_aoc_v617') == true and V7.fixed ~= nil and rawequal(svc._on_tick, V7.fixed)) and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v699_nonce', 'none'))
      out.update_frequency = tonumber(svc._update_frequency) or -1
      out.service_ticking_n = svc._tick_listener ~= nil and 1 or 0
      out.water_sets = count(svc._water_chunks)
      out.signals = count(svc._signals)
      out.buckets = count(svc._signals_by_chunk)
      local c0 = Fm.snapshot()
      out.delivered0, out.used0, out.skipped0 = c0.delivered, c0.used, c0.skipped
      FST = { c0 = c0, cc0 = Fm.snapshot_cell(), e0 = V7.counters.v699_err, tick0 = _now(), rt0 = _rt() }
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V699FIX begin ok=%d installed=%s attached=%s v617_live=%s err=%s', out.ok_n, tostring(out.installed_n),
      tostring(out.attached_n), tostring(out.v617_live_n), out.err)
   return out
end

function CELL.fix_window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(FST ~= nil, 'no fix_begin state')
      local Fm, V7 = FIX(), V617()
      local d = book_delta(FST.c0, Fm.snapshot())
      for k, v in pairs(d) do out['d_' .. k] = v end
      out.d_cell_used = Fm.snapshot_cell().used - FST.cc0.used
      out.d_v699_err = V7.counters.v699_err - FST.e0
      out.game_elapsed = _now() - FST.tick0
      out.real_elapsed_ms = floor((_rt() - FST.rt0) / 1000)
      local real_s = out.real_elapsed_ms / 1000
      out.skipped_per_real_s = real_s > 0 and _round(d.skipped / real_s, 2) or -1
      out.used_per_real_s = real_s > 0 and _round(d.used / real_s, 3) or -1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V699FIX window ok=%d used=%s skipped=%s refused=%s delivered=%s real_ms=%s game=%s err=%s', out.ok_n, tostring(out.d_used),
      tostring(out.d_skipped), tostring(out.d_refused), tostring(out.d_delivered), tostring(out.real_elapsed_ms), tostring(out.game_elapsed), out.err)
   return out
end

function CELL.fix_probe(arg)
   local out = { ok_n = 0, err = '' }
   local pulses = math.max(1, math.min(8, tonumber(arg and arg.pulses) or 3))
   local Fm, V7 = FIX(), V617()
   local ok8, V8 = pcall(V618)
   if not ok8 then V8 = nil end
   local mods = { V7 = V7, V8 = V8, V9 = Fm }
   local svc = stonehearth_ace.water_signal
   out.attached_n = Fm.attached() and 1 or 0
   out.flags_up_before_n = (V7._cell_active == true or (V8 and V8._cell_active == true) or Fm._cell_active == true) and 1 or 0
   local c0, e0 = Fm.snapshot(), V7.counters.v699_err
   local p7 = { revoked = V7.counters.revoked, delivered = V7.counters.delivered }
   local p8 = V8 and { pruned = V8.counters.pruned, delivered = V8.counters.delivered } or nil
   local tot = { calls = 0, not_sole = 0, errs = 0, unknown = 0, o1 = 0, o2 = 0, d_new = 0, d_left = 0, d_wf = 0, d_used = 0,
                 d_refused = 0, mismatch = 0 }
   local calls = { count = 0 }
   local okP, errP = pcall(function()
      assert(FPR.water == nil, 'probe fixture exists; fix_cleanup first')
      assert(out.flags_up_before_n == 0, 'a cell flag is already up')
      -- every precondition before the first world mutation
      local site = find_site(ARMS)
      out.a, out.y0, out.z, out.arm, out.sites_tried = site.a, site.y0, site.z, site.L, site.tried
      local y0 = site.y0
      local region = Region3()
      for _, b in ipairs(site.blocks) do
         region:add_cube(Cube3(Point3(b[1], y0, b[2]), Point3(b[1] + 1, y0 + 1, b[2] + 1)))
      end
      local x0, x1, z0, z1 = block_bounds(site.blocks)
      out.bounds = string.format('%d..%d,%d..%d', x0, x1, z0, z1)
      local exp, kf = chunk_set(x0, z0, x1, z1)
      out.k_formula = kf
      FPR.exp = exp
      -- 1. natural pending changes first, as cell traffic
      local settle = { calls = 0, not_sole = 0, errs = 0, unknown = 0, o1 = 0, o2 = 0, d_new = 0, d_left = 0, d_wf = 0, d_used = 0,
                       d_refused = 0, mismatch = 0 }
      local limit = 2 * (tonumber(svc._update_frequency) or 10) + 2
      local n = 0
      while n < limit and pending_other(svc, nil) > 0 do
         fix_flags(V7, V8, Fm, true)
         local okS, errS = pcall(svc._on_tick, svc)
         fix_flags(V7, V8, Fm, false)
         if not okS then settle.errs = settle.errs + 1; out.settle_err = tostring(errS) end
         n = n + 1
      end
      out.settle_ticks, out.settle_left = n, pending_other(svc, nil)
      assert(out.settle_left == 0, 'natural water changes still pending after the settle ticks')
      -- 2. the puddle and the two tip signals
      FPR.water = stonehearth.hydrology:create_water_body_with_region(region, 0)
      FPR.wid = FPR.water:get_id()
      local tipx = site.blocks[site.L]
      local tipz = site.blocks[#site.blocks]
      FPR.e1, FPR.s1 = make_signal(Point3(tipx[1], y0, tipx[2]), calls)
      FPR.e2, FPR.s2 = make_signal(Point3(tipz[1], y0, tipz[2]), calls)
      local c1 = chunk_set(tipx[1], tipx[2], tipx[1] + 1, tipx[2] + 1)
      local c2 = chunk_set(tipz[1], tipz[2], tipz[1] + 1, tipz[2] + 1)
      local in1, in2 = 0, 0
      for id in pairs(c1) do if exp[id] and svc._signals_by_chunk[id] ~= nil then in1 = 1 end end
      for id in pairs(c2) do if exp[id] and svc._signals_by_chunk[id] ~= nil then in2 = 1 end end
      out.sig_chunks_in = in1 + in2
      -- 3. the creation tick(s) and the pulses, each measured
      local t1, rep1 = fix_drive(svc, FPR.wid, exp, mods, tot)
      out.prime_ticks, out.prime_replaced_n = t1, rep1
      local s_or, se_or, alloc_or = over(svc, exp)
      out.s_or, out.se_or, out.alloc_or, out.empty_or = s_or, se_or, alloc_or, kf - s_or
      fix_read(svc, FPR.wid, exp, out, 'prime_')
      out.pulse_replaced, out.pulse_ok = 0, 0
      for i = 1, pulses do
         svc:water_component_modified(FPR.water)
         local _, rep = fix_drive(svc, FPR.wid, exp, mods, tot)
         out.pulse_replaced = out.pulse_replaced + rep
         local r = {}
         fix_read(svc, FPR.wid, exp, r, '')
         if r.set_eq_n == 1 and r.members == 2 and r.exists == 2 then out.pulse_ok = out.pulse_ok + 1 end
      end
      out.pulses = pulses
      out.signal_calls = calls.count
   end)
   if okP then out.ok_n = 1 else out.err = tostring(errP) end

   -- 4. teardown: the signals (their WaterSignals unregister), the puddle, then its destruction ticked through
   out.teardown_ok_n, out.entities_gone, out.water_destroyed_n, out.signals_left = 0, 0, 0, -1
   local okT, errT = pcall(function()
      local ids = {}
      for _, s in ipairs({ FPR.s1, FPR.s2 }) do if s then ids[#ids + 1] = s:get_id() end end
      for _, e in ipairs({ FPR.e1, FPR.e2 }) do
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
         if e and not e:is_valid() then out.entities_gone = out.entities_gone + 1 end
      end
      local left = 0
      for _, id in ipairs(ids) do if svc._signals[id] ~= nil then left = left + 1 end end
      out.signals_left = left
      if FPR.water and FPR.water:is_valid() then stonehearth.hydrology:destroy_water_body(FPR.water) end
      out.water_destroyed_n = (FPR.water and not FPR.water:is_valid()) and 1 or 0
      if FPR.wid then
         local o1, o2 = tot.o1, tot.o2
         local dt, _, dropped = fix_drive(svc, FPR.wid, FPR.exp or {}, mods, tot)
         out.destroy_ticks, out.destroy_dropped_n = dt, dropped
         out.destroy_o_new, out.destroy_o_left = tot.o1 - o1, tot.o2 - o2
         out.chunks_left_n = svc._water_chunks[FPR.wid] ~= nil and 1 or 0
      end
   end)
   out.teardown_ok_n = okT and 1 or 0
   if not okT then out.teardown_err = tostring(errT) end
   FPR = {}
   fix_flags(V7, V8, Fm, false)
   out.flags_restored_n = (V7._cell_active == false and (not V8 or V8._cell_active == false) and Fm._cell_active == false) and 1 or 0

   -- the measured calls against the oracle; the product book did not move inside this RPC
   for k, v in pairs(tot) do out['t_' .. k] = v end
   local d = book_delta(c0, Fm.snapshot())
   out.product_used_delta, out.product_skipped_delta, out.product_delivered_delta = d.used, d.skipped, d.delivered
   out.product_refused_delta, out.product_held_delta = d.refused, d.receipt_held
   out.v699_err_delta = V7.counters.v699_err - e0
   out.v617_revoked_delta = V7.counters.revoked - p7.revoked
   out.v617_delivered_delta = V7.counters.delivered - p7.delivered
   out.v618_pruned_delta, out.v618_delivered_delta = 0, 0
   if V8 and p8 then
      out.v618_pruned_delta = V8.counters.pruned - p8.pruned
      out.v618_delivered_delta = V8.counters.delivered - p8.delivered
   end
   log:always('V699FIX probe ok=%d attached=%d k=%s calls=%s oracle=%s/%s cell=%s/%s used=%s refused=%s mismatch=%s not_sole=%s err=%s',
      out.ok_n, out.attached_n, tostring(out.k_formula), tostring(tot.calls), tostring(tot.o1), tostring(tot.o2), tostring(tot.d_new),
      tostring(tot.d_left), tostring(tot.d_used), tostring(tot.d_refused), tostring(tot.mismatch), tostring(tot.not_sole), out.err)
   return out
end

function CELL.fix_cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', destroyed_n = 0 }
   local ok, err = pcall(function()
      for _, e in ipairs({ FPR.e1, FPR.e2 }) do
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            out.destroyed_n = out.destroyed_n + 1
         end
      end
      if FPR.water and FPR.water:is_valid() then
         stonehearth.hydrology:destroy_water_body(FPR.water)
         out.destroyed_n = out.destroyed_n + 1
      end
      FPR = {}
      FST = nil
      local ok7, V7 = pcall(V617)
      if ok7 and V7 then V7._cell_active = false end
      local ok8, V8 = pcall(V618)
      if ok8 and V8 then V8._cell_active = false end
      local ok9, V9 = pcall(FIX)
      if ok9 and V9 then V9._cell_active = false end
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V699FIX cleanup ok=%d destroyed=%d err=%s', out.ok_n, out.destroyed_n, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v699_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b4d78e4c
