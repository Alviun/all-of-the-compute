--[[
   V-617 harness fixture (route aoc:drive_v617 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). One synchronous RPC on the live services, torn down before it returns:
     1. a REAL water body through hydrology:create_water_body_with_region (ACE set_region schedules it): 12x2x1 at
        x a..a+11 with a = 7 (mod 10), so with the service's chunking columns a..a+1 lie in chunk c, a+2..a+11 in c+1;
     2. two REAL WaterSignals through the stonehearth_ace:water_signal component on transient entities:
        L covers column a only (chunk c), P covers a+1..a+3 (chunks c and c+1);
     3. the live service tick (svc:_on_tick: the installed replica, or the original in the control leg) until the
        creation is processed: both memberships true;
     4. a REAL shrink: WaterComponent.remove_from_region (stock :776 -> ACE _remove_from_region_impl) removes columns
        a..a+1. That path only sets _region_changed, which ACE reports as a volume pulse the service drops while the
        level is unchanged, so one REAL drain step (ACE hydrology:remove_water -> check_changed(true)) moves the level
        and the live tick runs until the water is processed: chunk c is left, c+1 kept;
     5. readings for L and P, then a fresh full query on L as the oracle;
     6. record only: the water is destroyed while the signals live and the service is ticked once more (invalid
        water, the original's same-chunk path); then both signal entities are destroyed.
   Service ticks inside the RPC run with V617._cell_active set, so revocations book cell_revoked.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v617_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local MONITORS = { 'water_exists', 'water_surface_level', 'water_volume' }

local function V()
   local m = require 'patches.v617_departed'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function tri(v)
   if v == nil then return -1 end
   return v and 1 or 0
end

local function keys(t)
   local out = {}
   for k in pairs(t or {}) do out[#out + 1] = tostring(k) end
   table.sort(out)
   return table.concat(out, ';')
end

local function subset(a, b)
   for k in pairs(a or {}) do if not (b or {})[k] then return false end end
   return true
end

local function overlaps(a, b)
   for k in pairs(a or {}) do if (b or {})[k] then return true end end
   return false
end

-- A flat 12-block strip with no water nearby; a is moved to 7 (mod 10) so the chunk boundary falls after a+1.
local function find_site()
   local town = stonehearth.town:get_town('player_1')
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   for _, off in ipairs({ { 24, 24 }, { 24, -24 }, { -24, 24 }, { -24, -24 }, { 34, 0 }, { -34, 0 }, { 0, 34 }, { 0, -34 } }) do
      local base = o.x + off[1]
      local a = base - ((base - 7) % 10)
      local zz = o.z + off[2]
      local p = radiant.terrain.get_point_on_terrain(Point3(a + 6, o.y, zz))
      local y0 = p and p.y
      local flat = y0 ~= nil
      for x = a, a + 11 do
         if flat then
            local q = radiant.terrain.get_point_on_terrain(Point3(x, o.y, zz))
            flat = q ~= nil and q.y == y0
         end
      end
      if flat then
         local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(a - 2, y0 - 2, zz - 2), Point3(a + 14, y0 + 4, zz + 3)))
         for _, e in pairs(near or {}) do
            if e:get_component('stonehearth:water') then flat = false end
         end
      end
      if flat then return a, y0, zz end
   end
   error('no flat 12-block strip without water around the landing location')
end

local function make_signal(x, y, z, width, calls)
   local e = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v617 signal' })
   radiant.terrain.place_entity_at_exact_location(e, Point3(x, y, z))
   local comp = e:add_component('stonehearth_ace:water_signal')
   local s = comp:set_signal('v617', Region3(Cube3(Point3(0, 0, 0), Point3(width, 1, 1))), MONITORS, function()
      calls.n = calls.n + 1
   end)
   return e, s
end

-- Tick the live service until the water's pending entries are consumed; `processed` is a fresh chunk table.
local function drive(svc, wid)
   local before = svc._water_chunks[wid]
   local limit = (tonumber(svc._update_frequency) or 10) + 1
   local n = 0
   while n < limit and (svc._changed_waters[wid] ~= nil or svc._changed_water_volumes[wid] ~= nil) do
      svc:_on_tick()
      n = n + 1
   end
   local after = svc._water_chunks[wid]
   return n, after ~= nil and not rawequal(before, after)
end

local function read(svc, s, wid, prefix, out)
   local rec = svc._signals[s:get_id()]
   out[prefix .. 'member'] = tri(rec and rec.waters[wid])
   out[prefix .. 'exists'] = tri(s:get_water_exists())
   local lvl = s:get_water_surface_level()
   out[prefix .. 'level_nil_n'] = lvl == nil and 1 or 0
   out[prefix .. 'level'] = lvl or -1
   out[prefix .. 'volume'] = s:get_water_volume() or -1
   out[prefix .. 'cached_n'] = s._cached_waters[wid] ~= nil and 1 or 0
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local WS = radiant.mods.require('stonehearth_ace.services.server.water_signal.water_signal_service')
   local W = radiant.mods.require('stonehearth_ace.components.signals.water_signal')
   local svc = stonehearth_ace.water_signal
   out.fix_live_n = rawget(WS, '_aoc_v617') == true and 1 or 0
   out.dispatch_n = (Vm.fixed ~= nil and svc._on_tick == Vm.fixed) and 1 or 0
   out.q4_live_n = tostring(debug.getinfo(W._on_tick_water_signal, 'S').short_src):find('quick_wins', 1, true) and 1 or 0
   local c0 = { cell = Vm.counters.cell_revoked, revoked = Vm.counters.revoked, delivered = Vm.counters.delivered }
   local water, eL, eP, L, P, wid
   local lcalls, pcalls = { n = 0 }, { n = 0 }
   Vm._cell_active = true
   local ok, err = pcall(function()
      local a, y0, zz = find_site()
      out.a, out.y0, out.z = a, y0, zz
      local full = Region3(Cube3(Point3(a, y0, zz), Point3(a + 12, y0 + 2, zz + 1)))
      local cut = Region3(Cube3(Point3(a, y0, zz), Point3(a + 2, y0 + 2, zz + 1)))
      local kept = Region3(Cube3(Point3(a + 2, y0, zz), Point3(a + 12, y0 + 2, zz + 1)))
      local cl = svc:_get_chunks(Region3(Cube3(Point3(a, y0, zz), Point3(a + 1, y0 + 1, zz + 1))))
      local cp = svc:_get_chunks(Region3(Cube3(Point3(a + 1, y0, zz), Point3(a + 4, y0 + 1, zz + 1))))
      local cfull, ckept = svc:_get_chunks(full), svc:_get_chunks(kept)
      out.geometry_n = (subset(cl, cfull) and not overlaps(cl, ckept) and overlaps(cp, ckept) and subset(cp, cfull)) and 1 or 0
      assert(out.geometry_n == 1, 'chunk geometry did not split at a+2: full=' .. keys(cfull) .. ' kept=' .. keys(ckept))

      -- 1-2. water first, then the signals (their own full query caches it)
      water = stonehearth.hydrology:create_water_body_with_region(full, 1.5)
      wid = water:get_id()
      local wc = water:get_component('stonehearth:water')
      eL, L = make_signal(a, y0, zz, 1, lcalls)
      eP, P = make_signal(a + 1, y0, zz, 3, pcalls)
      -- 3. the creation is processed by the live tick
      local n1, p1 = drive(svc, wid)
      out.prime_ticks, out.prime_processed_n = n1, p1 and 1 or 0
      out.old_chunks = keys(svc._water_chunks[wid])
      out.level0 = wc:get_water_level()
      read(svc, L, wid, 'l0_', out)
      read(svc, P, wid, 'p0_', out)
      local old = svc._water_chunks[wid]
      -- 4. real shrink, then one real drain step that moves the level
      wc:remove_from_region(cut)
      -- the cut alone schedules nothing (expected 0/0): ACE only sets _region_changed for the next hydrology tick
      out.after_cut_pending_n = svc._changed_waters[wid] ~= nil and 1 or 0
      out.after_cut_vol_pending_n = svc._changed_water_volumes[wid] ~= nil and 1 or 0
      out.drain_residual = stonehearth.hydrology:remove_water(1, nil, water) or -1
      local lc0, pc0 = lcalls.n, pcalls.n
      local n2, p2 = drive(svc, wid)
      out.shrink_ticks, out.shrink_processed_n = n2, p2 and 1 or 0
      out.new_chunks = keys(svc._water_chunks[wid])
      out.level1 = wc:get_water_level()
      local new = svc._water_chunks[wid]
      local lrec, prec = svc._signals[L:get_id()], svc._signals[P:get_id()]
      out.departed_l_n = (lrec and subset(lrec.chunks, old) and not overlaps(lrec.chunks, new)) and 1 or 0
      out.new_holds_l_n = (lrec and overlaps(lrec.chunks, new)) and 1 or 0
      out.new_holds_p_n = (prec and overlaps(prec.chunks, new)) and 1 or 0
      -- 5. readings, then the oracle
      read(svc, L, wid, 'l_', out)
      read(svc, P, wid, 'p_', out)
      out.l_calls, out.p_calls = lcalls.n - lc0, pcalls.n - pc0
      L:_on_tick_water_signal()
      out.oracle_l_exists = tri(L:get_water_exists())
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end

   -- 6. record only: invalid water while the signals live, then the owned teardown
   out.water_destroyed_n, out.unregistered_n, out.entities_destroyed_n = 0, 0, 0
   local okI, errI = pcall(function()
      if water and water:is_valid() then
         stonehearth.hydrology:destroy_water_body(water)
         out.water_destroyed_n = water:is_valid() and 0 or 1
         -- whether ACE's destroy notification reached the service (C882 question), then what P reads
         out.destroy_pending_n = svc._changed_waters[wid] ~= nil and 1 or 0
         if P then
            local n3 = drive(svc, wid)
            out.invalid_ticks = n3
            out.invalid_chunks_nil_n = svc._water_chunks[wid] == nil and 1 or 0
            out.p_after_destroy = tri(P:get_water_exists())
            out.p_member_after_destroy = tri((svc._signals[P:get_id()] or { waters = {} }).waters[wid])
         end
      end
   end)
   out.invalid_ok_n = okI and 1 or 0
   if not okI then out.invalid_err = tostring(errI) end
   Vm._cell_active = false
   local ids = {}
   for _, s in ipairs({ L, P }) do if s then ids[#ids + 1] = s:get_id() end end
   pcall(function()
      local gone = 0
      for _, e in ipairs({ eL, eP }) do
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
         if e and not e:is_valid() then gone = gone + 1 end
      end
      out.entities_destroyed_n = (gone == 2) and 1 or 0
      local left = 0
      for _, id in ipairs(ids) do if svc._signals[id] ~= nil then left = left + 1 end end
      out.unregistered_n = (#ids == 2 and left == 0) and 1 or 0
   end)
   if water and water:is_valid() then
      pcall(function() stonehearth.hydrology:destroy_water_body(water) end)
      out.water_destroyed_n = water:is_valid() and 0 or 1
   end
   out.cell_revoked = Vm.counters.cell_revoked - c0.cell
   out.revoked_delta = Vm.counters.revoked - c0.revoked
   out.delivered_delta = Vm.counters.delivered - c0.delivered
   log:always('V617CELL run ok=%d fix_live=%d L=%s/%s/%s P=%s/%s oracle=%s cell_revoked=%d err=%s',
      out.ok_n, out.fix_live_n, tostring(out.l_exists), tostring(out.l_member), tostring(out.l_cached_n),
      tostring(out.p_exists), tostring(out.p_member), tostring(out.oracle_l_exists), out.cell_revoked, tostring(out.err))
   return out
end

--[[
   Natural delivery fixture (tools/cells/v617deliver.ps1; default composition, G-963/G-994/G-1022 shape). The module's
   cell flag stays DOWN and nothing carries a cell marker. deliver_setup lays out, in one RPC and after every
   precondition is checked:
     1. a REAL wetting-mode puddle (height 0, the state stock add_water leaves on dry ground and
        _create_orphaned_water_bodies creates) through hydrology:create_water_body_with_region: a one-block tail at
        x = a+1 (chunk c), a neck at a+2..a+3 and a 3x3 pad at a+4..a+6 (chunk c+1), with a = 7 (mod 10);
     2. one REAL WaterSignal on the tail block only (chunk c).
   Nothing here ticks the service or edits the water. The hydrology service's own interval evaporates one wetting
   block per EVAPORATION_PERIOD after EVAPORATION_DELAY, the one furthest from the top-layer centroid (the tail by a
   wide margin), and its synchronous 'stonehearth:hydrology:tick' runs the signal service's own _on_tick: the first
   processing tick records the membership, the evaporation tick processes the departure. Should another block go
   first, the tail still leaves no later than the last block (the service then destroys the empty body).
   deliver_state only reads. deliver_cleanup destroys the signal entity, the puddle unless the service already
   destroyed it, and only water bodies lying wholly inside the puddle's footprint (bodies split off it).
]]
local DLV = {}   -- the one delivery fixture of this boot

-- Puddle blocks as (dx, dz) from (a, zz); the first entry is the tail.
local PUDDLE = { { 1, 0 }, { 2, 0 }, { 3, 0 } }
for px = 4, 6 do
   for pz = -1, 1 do PUDDLE[#PUDDLE + 1] = { px, pz } end
end

local function dlv_counters(out)
   local Vm = V()
   local c = Vm.counters
   out.v617_calls, out.v617_revoked, out.v617_cell_revoked = c.calls, c.revoked, c.cell_revoked
   out.v617_delivered, out.v617_delegated_mp, out.v617_receipt_err = c.delivered, c.delegated_mp, c.receipt_err
   out.cell_flag_n = Vm._cell_active and 1 or 0
end

-- ACE evaporate() skips the removal while it rains; recorded so a long wait is explained.
local function dlv_weather(out)
   local ok, rain = pcall(function()
      local w = stonehearth.weather:get_current_weather()
      return w ~= nil and w:is_rain() == true
   end)
   out.rain_n = (ok and rain) and 1 or 0
end

-- Read-only oracle: water entities the spatial index reports in the signal's block.
local function dlv_oracle(region)
   local count = 0
   for _, e in pairs(radiant.terrain.get_entities_in_region(region) or {}) do
      if e:is_valid() and e:get_component('stonehearth:water') then count = count + 1 end
   end
   return count
end

-- A flat dry site: every puddle block is open, has watertight ground below and the same terrain height; no water and
-- no other water-signal entity near (another signal touching the puddle could take the one receipt).
local function dlv_find_site()
   local town = stonehearth.town:get_town('player_1')
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   local wt = stonehearth.hydrology:get_water_tight_region()
   local tried = 0
   for _, off in ipairs({ { 24, 24 }, { 24, -24 }, { -24, 24 }, { -24, -24 }, { 34, 0 }, { -34, 0 }, { 0, 34 }, { 0, -34 },
                          { 14, 30 }, { -14, 30 }, { 14, -30 }, { -14, -30 }, { 40, 14 }, { -40, 14 }, { 40, -14 }, { -40, -14 } }) do
      tried = tried + 1
      local base = o.x + off[1]
      local a = base - ((base - 7) % 10)
      local zz = o.z + off[2]
      local p = radiant.terrain.get_point_on_terrain(Point3(a + 1, o.y, zz))
      local y0 = p and p.y
      local ok = y0 ~= nil
      for _, d in ipairs(PUDDLE) do
         if ok then
            local x, z = a + d[1], zz + d[2]
            local q = radiant.terrain.get_point_on_terrain(Point3(x, o.y, z))
            ok = q ~= nil and q.y == y0 and not wt:contains(Point3(x, y0, z)) and wt:contains(Point3(x, y0 - 1, z))
         end
      end
      if ok then
         local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(a - 2, y0 - 2, zz - 4), Point3(a + 10, y0 + 4, zz + 5)))
         for _, e in pairs(near or {}) do
            if e:get_component('stonehearth:water') or e:get_component('stonehearth_ace:water_signal') then ok = false end
         end
      end
      if ok then return a, y0, zz, tried end
   end
   error('no flat dry puddle site with watertight ground around the landing location (' .. tried .. ' tried)')
end

function CELL.deliver_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(not (DLV.water and DLV.water:is_valid()), 'delivery fixture already laid out')
      local Vm = V()
      local WS = radiant.mods.require('stonehearth_ace.services.server.water_signal.water_signal_service')
      local svc = stonehearth_ace.water_signal
      dlv_counters(out)
      dlv_weather(out)
      out.fix_live_n = rawget(WS, '_aoc_v617') == true and 1 or 0
      out.dispatch_n = (Vm.fixed ~= nil and svc._on_tick == Vm.fixed) and 1 or 0
      out.tick_listener_n = svc._tick_listener ~= nil and 1 or 0
      out.update_frequency = tonumber(svc._update_frequency) or -1
      assert(out.cell_flag_n == 0, 'V617 cell flag is up')
      assert(out.fix_live_n == 1 and out.dispatch_n == 1 and out.tick_listener_n == 1, 'fix not live or service not ticking')
      local a, y0, zz, tried = dlv_find_site()
      out.a, out.y0, out.z, out.sites_tried = a, y0, zz, tried
      local puddle, rest = Region3(), Region3()
      for i, d in ipairs(PUDDLE) do
         local c = Cube3(Point3(a + d[1], y0, zz + d[2]), Point3(a + d[1] + 1, y0 + 1, zz + d[2] + 1))
         puddle:add_cube(c)
         if i > 1 then rest:add_cube(c) end
      end
      local tail = Point3(a + 1, y0, zz)
      local sig = Region3(Cube3(Point3(a + 1, y0, zz), Point3(a + 2, y0 + 1, zz + 1)))
      local cs, cfull, crest = svc:_get_chunks(sig), svc:_get_chunks(puddle), svc:_get_chunks(rest)
      out.signal_chunks, out.puddle_chunks, out.rest_chunks = keys(cs), keys(cfull), keys(crest)
      out.geometry_n = (next(cs) ~= nil and subset(cs, cfull) and not overlaps(cs, crest)) and 1 or 0
      assert(out.geometry_n == 1, 'chunk geometry: signal=' .. out.signal_chunks .. ' rest=' .. out.rest_chunks)

      -- 1. the puddle, then 2. the signal on its tail; no tick runs inside this RPC
      local water = stonehearth.hydrology:create_water_body_with_region(puddle, 0)
      DLV.water, DLV.wid = water, water:get_id()
      DLV.puddle, DLV.tail, DLV.sig, DLV.signal_chunks = puddle, tail, sig, cs
      DLV.t0 = stonehearth.calendar:get_elapsed_time()
      DLV.calls = { n = 0 }
      DLV.entity, DLV.signal = make_signal(a + 1, y0, zz, 1, DLV.calls)
      DLV.signal_id = DLV.signal:get_id()
      out.water_id, out.signal_id = DLV.wid, tostring(DLV.signal_id)
      local wc = water:get_component('stonehearth:water')
      out.area = wc:get_region():get():get_area()
      out.wet_area = wc._sv._wetting_layer:get():get_area()
      out.wetting_n = (wc:get_height() == 0 and wc._sv._top_layer_index == 0) and 1 or 0
      out.tail_wet_n = wc._sv._wetting_layer:get():contains(tail - wc:get_location()) and 1 or 0
      local rec = svc._signals[DLV.signal_id]
      out.registered_n = rec ~= nil and 1 or 0
      out.registered_chunks = keys(rec and rec.chunks)
      out.member0 = tri(rec and rec.waters[DLV.wid])
      out.water_chunks0_n = svc._water_chunks[DLV.wid] ~= nil and 1 or 0
      out.l0_exists = tri(DLV.signal:get_water_exists())
      out.oracle0_water_count = dlv_oracle(sig)
      dlv_counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V617DELIVER setup ok=%d site=%s,%s,%s water=%s signal=%s chunks=%s|%s err=%s', out.ok_n, tostring(out.a),
      tostring(out.y0), tostring(out.z), tostring(out.water_id), tostring(out.signal_id), tostring(out.signal_chunks),
      tostring(out.rest_chunks), tostring(out.err))
   return out
end

function CELL.deliver_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      dlv_counters(out)
      dlv_weather(out)
      assert(DLV.wid, 'no delivery fixture')
      local svc = stonehearth_ace.water_signal
      out.elapsed = stonehearth.calendar:get_elapsed_time() - DLV.t0
      out.water_valid_n = (DLV.water and DLV.water:is_valid()) and 1 or 0
      out.area, out.tail_wet_n, out.evaporated_n, out.height = -1, -1, -1, -1
      if out.water_valid_n == 1 then
         local wc = DLV.water:get_component('stonehearth:water')
         local loc = wc:get_location()
         local r = wc:get_region():get()
         out.area = r:get_area()
         out.tail_wet_n = (loc and r:contains(DLV.tail - loc)) and 1 or 0
         out.height = wc:get_height()
         -- ACE evaporate() stamps this on every call of the service's own evaporation, rain or not
         out.evaporated_n = (tonumber(wc._sv._last_evaporation_time) or 0) > DLV.t0 and 1 or 0
      end
      local wch = svc._water_chunks[DLV.wid]
      out.water_chunks = keys(wch)
      out.water_in_signal_chunk_n = overlaps(wch, DLV.signal_chunks) and 1 or 0
      out.signal_alive_n = (DLV.entity and DLV.entity:is_valid()) and 1 or 0
      if out.signal_alive_n == 1 then read(svc, DLV.signal, DLV.wid, 'l_', out) end
      out.l_calls = DLV.calls.n
      out.oracle_water_count = dlv_oracle(DLV.sig)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, split_destroyed = 0, split_left = 0,
                 unregistered_n = 0 }
   local ok, err = pcall(function()
      local svc = stonehearth_ace.water_signal
      -- the signal entity first (its WaterSignal unregisters), then the puddle
      local made = {}
      if DLV.entity then made[#made + 1] = { e = DLV.entity, water = false } end
      if DLV.water then made[#made + 1] = { e = DLV.water, water = true } end
      out.created = #made
      for _, m in ipairs(made) do
         if m.e:is_valid() then
            if m.water then stonehearth.hydrology:destroy_water_body(m.e) else radiant.entities.destroy_entity(m.e) end
            if m.e:is_valid() then out.still_valid = out.still_valid + 1 else out.destroyed = out.destroyed + 1 end
         else
            out.already_invalid = out.already_invalid + 1
         end
      end
      out.unregistered_n = (DLV.signal_id ~= nil and svc._signals[DLV.signal_id] == nil) and 1 or 0
      -- a body split off the puddle lies wholly inside its footprint
      if DLV.puddle then
         local b = DLV.puddle:get_bounds()
         local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(b.min.x - 1, b.min.y - 1, b.min.z - 1),
                                                                 Point3(b.max.x + 1, b.max.y + 1, b.max.z + 1)))
         for _, e in pairs(near or {}) do
            local owc = e:is_valid() and e:get_component('stonehearth:water')
            local loc = owc and owc:get_location()
            if loc then
               local wr = owc:get_region():get():translated(loc)
               if not wr:empty() and (wr - DLV.puddle):empty() then
                  stonehearth.hydrology:destroy_water_body(e)
                  if e:is_valid() then out.split_left = out.split_left + 1 else out.split_destroyed = out.split_destroyed + 1 end
               end
            end
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   DLV = {}
   log:always('V617DELIVER cleanup ok=%d created=%d destroyed=%d already_invalid=%d still_valid=%d split=%d/%d err=%s',
      out.ok_n, out.created, out.destroyed, out.already_invalid, out.still_valid, out.split_destroyed, out.split_left, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v617_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d9f2ad91
