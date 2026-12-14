--[[
   V-408 harness fixture (route aoc:drive_v408 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds; the dug pit stays). One synchronous RPC, torn down before it returns:
     1. a 4x4 pit three blocks deep in flat ground whose walls and floor are watertight terrain;
     2. a REAL water body in its two lower layers at height 1.5 (hydrology:create_water_body_with_region);
     3. two REAL water_volume signals (stonehearth_ace:water_signal, the FarmerField monitor) on transient entities:
        F over a 2x2 corner, G over the whole pit, both three layers high;
     4. REAL pumped pulses through ACE hydrology:add_water (height only: the pit walls leave no edge): six, then one that
        crosses into the third layer (_raise_layer), two more, then F moves one block through its component's own
        location handler (a small move: no immediate read) and one more pulse. The live service is ticked until each
        pulse is consumed.
   Transient counters (both legs, restored before the RPC returns): every rebuild of this water's volume info (full
   or with the previous Region3 objects) and every F/G area read of this water (an intersection pair or a reuse). After
   each pulse F and G must equal a fresh build of the original formula from the current geometry.
   The service ticks run with V408._cell_active and V617._cell_active raised (cell provenance).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v408_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local function V()
   local m = require 'patches.v408_pairarea'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function V617()
   local m = require 'patches.v617_departed'
   return m
end

local function find_site()
   local town = stonehearth.town:get_town('player_1')
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   local wt = stonehearth.hydrology:get_water_tight_region()
   local tried = 0
   for _, off in ipairs({ { 18, 18 }, { 18, -22 }, { -22, 18 }, { -22, -22 }, { 28, 0 }, { -28, 0 }, { 0, 28 }, { 0, -28 } }) do
      tried = tried + 1
      local a, zz = o.x + off[1], o.z + off[2]
      local p = radiant.terrain.get_point_on_terrain(Point3(a, o.y, zz))
      local y0 = p and p.y
      local ok = y0 ~= nil
      for x = a - 1, a + 4 do
         for z = zz - 1, zz + 4 do
            if ok then
               local q = radiant.terrain.get_point_on_terrain(Point3(x, o.y, z))
               ok = q ~= nil and q.y == y0
               for k = 1, 4 do
                  ok = ok and wt:contains(Point3(x, y0 - k, z))
               end
            end
         end
      end
      if ok then
         local near = radiant.terrain.get_entities_in_cube(Cube3(Point3(a - 3, y0 - 5, zz - 3), Point3(a + 7, y0 + 4, zz + 7)))
         for _, e in pairs(near or {}) do
            if e:get_component('stonehearth:water') or e:get_component('stonehearth_ace:water_signal') then ok = false end
         end
      end
      if ok then return a, y0, zz, tried end
   end
   error('no flat solid 6x6 site without water around the landing location (' .. tried .. ' tried)')
end

local function make_signal(p, size, calls)
   local e = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v408 signal' })
   radiant.terrain.place_entity_at_exact_location(e, p)
   local comp = e:add_component('stonehearth_ace:water_signal')
   local s = comp:set_signal('v408', Region3(Cube3(Point3(0, 0, 0), Point3(size, 3, size))), { 'water_volume' }, function()
      calls.count = calls.count + 1
   end)
   return e, comp, s
end

local function drive(svc, wid)
   local limit = (tonumber(svc._update_frequency) or 10) + 1
   local ticks = 0
   while ticks < limit and (svc._changed_waters[wid] ~= nil or svc._changed_water_volumes[wid] ~= nil) do
      svc:_on_tick()
      ticks = ticks + 1
   end
   return ticks
end

-- The original formula on a fresh build from the current geometry.
local function oracle(s, wc)
   local S = s:get_world_signal_region()
   local loc = wc:get_location()
   local T = wc._sv._top_layer:get():translated(loc)
   local Bv = wc._sv.region:get():translated(loc) - T
   return S:intersect_region(Bv):get_area() + S:intersect_region(T):get_area() * (wc._sv.height % 1)
end

-- The pit is dug in its own RPC: the water-tight region follows dirty navgrid tiles only at the end of a game loop
-- (hydrology_service.lua:41-43), so run() checks and uses it at least one loop later.
local _site = nil

function CELL.dig()
   local out = { dug_n = 0 }
   local ok, err = pcall(function()
      local a, y0, zz, tried = find_site()
      radiant.terrain.subtract_cube(Cube3(Point3(a, y0 - 3, zz), Point3(a + 4, y0, zz + 4)))
      _site = { a = a, y0 = y0, zz = zz, tried = tried }
      out.a, out.y0, out.z, out.sites_tried = a, y0, zz, tried
   end)
   if ok then out.dug_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local ok7, V7 = pcall(V617)
   if not ok7 then V7 = nil end
   local WC = radiant.mods.require('stonehearth.components.water.water_component')
   local W = radiant.mods.require('stonehearth_ace.components.signals.water_signal')
   local svc = stonehearth_ace.water_signal
   out.fix_live_n = (rawget(WC, '_aoc_v408') == true and rawget(W, '_aoc_v408') == true) and 1 or 0
   local c0 = {}
   for k, v in pairs(Vm.counters) do c0[k] = v end
   local c7 = V7 and { revoked = V7.counters.revoked, delivered = V7.counters.delivered } or nil
   local water, wid, wcomp, eF, eG, F, G, compF, compG
   local fcalls, gcalls = { count = 0 }, { count = 0 }
   local cur = nil   -- the current pulse record the transient counters write into
   -- transient counters on the live class slots (in front of the fix in the fix leg)
   local vi_slot = rawget(WC, 'get_volume_info')
   local area_slot = rawget(W, '_get_intersection_volume')
   local vi_wrap = function(self)
      if cur and rawequal(self, wcomp) and not self._calculated_up_to_date then
         local prev = self._calculated_volume_info
         local vi = vi_slot(self)
         if prev ~= nil and rawequal(prev.base_region, vi.base_region) and rawequal(prev.top_region, vi.top_region) then
            cur.reused = cur.reused + 1
         else
            cur.full = cur.full + 1
         end
         return vi
      end
      return vi_slot(self)
   end
   local area_wrap = function(self, wc)
      if cur and rawequal(wc, wcomp) and (rawequal(self, F) or rawequal(self, G)) then
         local m0 = Vm.counters.misses
         local v = area_slot(self, wc)
         local miss = (out.fix_live_n == 0) or Vm.counters.misses > m0
         local tag = rawequal(self, F) and 'F' or 'G'
         cur.reads = cur.reads + 1
         if miss then cur.misses = cur.misses + 1; cur[tag .. '_miss'] = (cur[tag .. '_miss'] or 0) + 1
         else cur[tag .. '_hit'] = (cur[tag .. '_hit'] or 0) + 1 end
         return v
      end
      return area_slot(self, wc)
   end
   local function new_pulse(kind) cur = { kind = kind, full = 0, reused = 0, reads = 0, misses = 0 }; return cur end
   local pulses = {}
   Vm._cell_active = true
   if V7 then V7._cell_active = true end
   rawset(WC, 'get_volume_info', vi_wrap)
   rawset(W, '_get_intersection_volume', area_wrap)
   local ok, err = pcall(function()
      assert(_site, 'dig first: the pit is dug one game loop before run')
      local a, y0, zz, tried = _site.a, _site.y0, _site.zz, _site.tried
      _site = nil
      out.a, out.y0, out.z, out.sites_tried = a, y0, zz, tried
      -- 1. the pit (dug by dig()): x a..a+3, z zz..zz+3, y y0-3..y0-1
      local wt = stonehearth.hydrology:get_water_tight_region()
      out.pit_open_n = (not wt:contains(Point3(a + 1, y0 - 1, zz + 1)) and not wt:contains(Point3(a + 2, y0 - 3, zz + 2))
                        and wt:contains(Point3(a - 1, y0 - 2, zz)) and wt:contains(Point3(a, y0 - 4, zz))) and 1 or 0
      assert(out.pit_open_n == 1, 'pit not open or walls not watertight')
      -- 2-3. the water, the signals (their activation reads first), the creation tick
      local prime = new_pulse('prime')
      water = stonehearth.hydrology:create_water_body_with_region(Region3(Cube3(Point3(a, y0 - 3, zz), Point3(a + 4, y0 - 1, zz + 4))), 1.5)
      wid = water:get_id()
      wcomp = water:get_component('stonehearth:water')
      eF, compF, F = make_signal(Point3(a, y0 - 3, zz), 2, fcalls)
      eG, compG, G = make_signal(Point3(a, y0 - 3, zz), 4, gcalls)
      out.signals_made_n = (compF ~= nil and compG ~= nil) and 1 or 0
      prime.ticks = drive(svc, wid)
      pulses[#pulses + 1] = prime
      -- 4. pulses
      local function pulse(kind, vol)
         local p = new_pulse(kind)
         local idx0, area0 = wcomp._sv._top_layer_index, wcomp._sv.region:get():get_area()
         stonehearth.hydrology:add_water(vol, nil, water)
         p.ticks = drive(svc, wid)
         p.geometry_same = (wcomp._sv._top_layer_index == idx0 and wcomp._sv.region:get():get_area() == area0)
         p.f, p.g = F:get_water_volume(), G:get_water_volume()
         p.of, p.og = oracle(F, wcomp), oracle(G, wcomp)
         pulses[#pulses + 1] = p
         return p
      end
      for _ = 1, 6 do pulse('ho', 0.5) end
      pulse('layer', 7)
      for _ = 1, 2 do pulse('ho', 0.5) end
      radiant.terrain.place_entity_at_exact_location(eF, Point3(a + 1, y0 - 3, zz))
      compF:_location_changed()
      pulse('move', 0.5)
      out.height = wcomp:get_height()
      out.top_index = wcomp._sv._top_layer_index
   end)
   cur = nil
   if ok then out.ok_n = 1 else out.err = tostring(err) end

   -- teardown: restore the slots (only while they still hold the transient counters), signals, then the water
   out.slots_restored_n = 0
   if rawget(WC, 'get_volume_info') == vi_wrap and rawget(W, '_get_intersection_volume') == area_wrap then
      rawset(WC, 'get_volume_info', vi_slot)
      rawset(W, '_get_intersection_volume', area_slot)
      out.slots_restored_n = 1
   end
   out.teardown_ok_n, out.entities_gone, out.water_destroyed_n, out.signals_left = 0, 0, 0, -1
   local okT, errT = pcall(function()
      local ids = {}
      for _, s in ipairs({ F, G }) do if s then ids[#ids + 1] = s:get_id() end end
      for _, e in ipairs({ eF, eG }) do
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
         if e and not e:is_valid() then out.entities_gone = out.entities_gone + 1 end
      end
      if water and water:is_valid() then stonehearth.hydrology:destroy_water_body(water) end
      out.water_destroyed_n = (water and not water:is_valid()) and 1 or 0
      if wid then out.destroy_ticks = drive(svc, wid) end
      local left = 0
      for _, id in ipairs(ids) do if svc._signals[id] ~= nil then left = left + 1 end end
      out.signals_left = left
   end)
   out.teardown_ok_n = okT and 1 or 0
   if not okT then out.teardown_err = tostring(errT) end
   Vm._cell_active = false
   if V7 then V7._cell_active = false end

   -- summary
   local s = { ho = 0, ho_full = 0, ho_reused = 0, ho_reads = 0, ho_misses = 0, ho_geometry_changed = 0, parity_bad = 0 }
   local trace = {}
   for i, p in ipairs(pulses) do
      if p.kind == 'ho' then
         s.ho = s.ho + 1
         s.ho_full, s.ho_reused, s.ho_reads, s.ho_misses = s.ho_full + p.full, s.ho_reused + p.reused, s.ho_reads + p.reads, s.ho_misses + p.misses
         if not p.geometry_same then s.ho_geometry_changed = s.ho_geometry_changed + 1 end
      end
      if p.f ~= nil and (p.f ~= p.of or p.g ~= p.og) then s.parity_bad = s.parity_bad + 1 end
      trace[#trace + 1] = string.format('%d:%s full=%d reused=%d reads=%d misses=%d F=%s/%s G=%s/%s', i, p.kind, p.full, p.reused, p.reads, p.misses,
         tostring(p.f), tostring(p.of), tostring(p.g), tostring(p.og))
   end
   for k, v in pairs(s) do out[k] = v end
   local layer, move, prime = nil, nil, pulses[1]
   for _, p in ipairs(pulses) do
      if p.kind == 'layer' then layer = p end
      if p.kind == 'move' then move = p end
   end
   out.pulses = #pulses
   out.prime_full = prime and prime.full or -1
   out.layer_full = layer and layer.full or -1
   out.layer_reused = layer and layer.reused or -1
   out.layer_misses = layer and layer.misses or -1
   out.layer_geometry_changed_n = (layer and not layer.geometry_same) and 1 or 0
   out.move_reused = move and move.reused or -1
   out.move_f_miss = move and (move.F_miss or 0) or -1
   out.move_g_hit = move and (move.G_hit or 0) or -1
   out.move_g_miss = move and (move.G_miss or 0) or -1
   out.f_calls, out.g_calls = fcalls.count, gcalls.count
   out.trace = table.concat(trace, ' | ')
   out.cell_hits = Vm.counters.cell_hits - (c0.cell_hits or 0)
   out.hits_delta = Vm.counters.hits - (c0.hits or 0)
   out.delivered_delta = Vm.counters.delivered - (c0.delivered or 0)
   out.tripwire_delta = Vm.counters.tripwire - (c0.tripwire or 0)
   local st = Vm.state()
   out.depth, out.poison_n = st.depth, st.poison and 1 or 0
   out.v617_revoked_delta, out.v617_delivered_delta = 0, 0
   if V7 and c7 then
      out.v617_revoked_delta = V7.counters.revoked - c7.revoked
      out.v617_delivered_delta = V7.counters.delivered - c7.delivered
   end
   log:always('V408CELL run ok=%d fix_live=%d ho=%d ho_full=%d ho_reused=%d ho_misses=%d layer_full=%s parity_bad=%d err=%s',
      out.ok_n, out.fix_live_n, s.ho, s.ho_full, s.ho_reused, s.ho_misses, tostring(out.layer_full), s.parity_bad, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v408_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8af58ba0
