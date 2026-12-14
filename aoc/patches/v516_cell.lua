--[[
   V-516 cell (route aoc:drive_v516 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server). A disposable Build2 building with a real room or peaked roof through BuildingService:do_command
   (add_room_command / add_roof_command, then paint/hole/rotate), and scratch WallMaps of the live class built from the
   real room's PerimeterWallData (_new) for N scaling and competing predecessors. On each map the cell compares, per
   wall, stock's selected predecessor (full get_connected list + loop) with the module's first-match scan by identity,
   and the full apply_mask output of the pinned original and of the replica (bucket order, wall order, endpoints, ids
   and every total_mask cube with its tag). It also records stock's list entries (each wall lists itself twice) and an
   interleaved original/replica wall-clock series, which is recorded, never judged.
   In the control leg (v516_fix=false) the module is not installed; V516.bind() resolves the same pins read-only so
   the identical comparisons run against the live stock slot.
   Provenance: V516._in_cell is raised only around the cell's own command and apply_mask calls and lowered right
   after, so the cell books cell_* counters and never the receipt.
     probe        composition (replica/stock slot, pins, R366, V-366 census) + counters
     real_setup   { kind = 'room'|'roof', dx, dz, w, d } building + structure through the real command path
     parity       { mask = 'own'|'empty'|'slab' } on the live structure's wall map
     scaling      { steps, reps } a comb of 2*steps+2 real walls: parity + interleaved timing series
     competing    two predecessors at one start (a second perpendicular wall and a collinear wall)
     mutate       { op = 'paint'|'hole'|'rotate' } real command on the structure, then parity on the new map
     cleanup      destroys the building
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v516_cell'))
local Point2 = _radiant.csg.Point2
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local FLOOR = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local ROOF = 'stonehearth:build:brushes:roof:blue_slate_peaked_roof'
local SESSION = { player_id = 'player_1' }

local rl = {}

local function V()
   local m = require 'patches.v516_firstpred'   -- not a tail call: env.lua resolves the requiring module from this frame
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

local function _counters(out)
   local Vm = V()
   for k, v in pairs(Vm.counters) do out['v516_' .. k] = v end
end

-- The functions compared: the pinned original and the replica, bound read-only in a leg without the install.
local function _pair()
   local Vm = V()
   local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
   local live = rawget(WM, '_aoc_v516') == true
   if not live then Vm.bind() end
   local orig = live and Vm.orig or rawget(WM, 'apply_mask')
   assert(Vm._matches(orig, Vm.PINS.apply_mask), 'original apply_mask is not the pinned stock body')
   return Vm, orig, Vm.apply_mask, WM, live
end

local function _resp()
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   return r
end

-- Through the real command path (building_service.lua:594-620); the module flag is raised only around this call.
local function _cmd(name, ...)
   local Vm = V()
   local r = _resp()
   Vm._in_cell = true
   local ok, err = pcall(function(...) stonehearth.building:do_command(SESSION, r, name, ...) end, ...)
   Vm._in_cell = false
   assert(ok, name .. ' threw: ' .. tostring(err))
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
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

local function _rdig(r)
   if not r then return 'nil' end
   local parts = {}
   for c in r:each_cube() do
      parts[#parts + 1] = string.format('%s>%s#%s', tostring(c.min), tostring(c.max), tostring(c.tag or 0))
   end
   return table.concat(parts, ',')
end

-- apply_mask output in native order: buckets, wall order, endpoints, ids, total_mask cubes with tags.
local function _digest(m)
   local parts = {}
   for k, walls in m:each() do
      local wp = {}
      for i, w in ipairs(walls) do
         wp[#wp + 1] = string.format('%d:%s>%s id%s tm[%s]', i, tostring(w.p1), tostring(w.p2), tostring(w.wall_id), _rdig(w.total_mask))
      end
      parts[#parts + 1] = tostring(k) .. '{' .. table.concat(wp, ';') .. '}'
   end
   return table.concat(parts, ' | ') .. ' total[' .. _rdig(m.total_mask) .. ']'
end

local function _walls(m)
   local list = {}
   for _, walls in m:each() do for _, w in ipairs(walls) do list[#list + 1] = w end end
   return list
end

local function _structure()
   assert(rl.bid, 'no structure recorded; real_setup first')
   local d = stonehearth.building:get_data(rl.bid)
   assert(d and d.wall_map, 'structure data or its wall map missing for bid ' .. tostring(rl.bid))
   return d
end

-- Identity of the selected predecessor per wall, stock's list sizes, and output parity for one map and mask.
local function _parity(m, mask, out, prefix)
   local Vm, orig, fix = _pair()
   local walls, ids_equal, entries, self_twice, used, fallback = 0, 0, 0, 0, 0, 0
   for _, w in ipairs(_walls(m)) do
      walls = walls + 1
      local w2 = w:clone()
      local sp, count = Vm.stock_pick(m, w2)
      entries = entries + count
      local seen = 0
      for _, o in ipairs(m:get_connected(w2:get_start(), w2:get_end())) do if rawequal(o, w) then seen = seen + 1 end end
      if seen == 2 then self_twice = self_twice + 1 end
      if sp then used = used + 1 end
      local fp = Vm.first_predecessor(m, w2:get_start(), w2:get_end(), w2)
      if fp == Vm.FALLBACK then fallback = fallback + 1; fp = sp end
      if rawequal(sp, fp) then ids_equal = ids_equal + 1 end
   end
   local so = orig(m, mask)
   Vm._in_cell = true
   local okF, fo = pcall(fix, m, mask)
   Vm._in_cell = false
   assert(okF, 'replica threw: ' .. tostring(fo))
   local ds, df = _digest(so), _digest(fo)
   out[prefix .. 'walls'] = walls
   out[prefix .. 'ids_equal'] = ids_equal
   out[prefix .. 'ids_equal_all_n'] = (ids_equal == walls) and 1 or 0
   out[prefix .. 'digest_equal_n'] = (ds == df) and 1 or 0
   out[prefix .. 'digest_len'] = #ds
   out[prefix .. 'stock_entries'] = entries
   out[prefix .. 'self_twice'] = self_twice
   out[prefix .. 'used'] = used
   out[prefix .. 'scan_fallback'] = fallback
   if ds ~= df then
      out[prefix .. 'stock_digest'] = ds:sub(1, 600)
      out[prefix .. 'fix_digest'] = df:sub(1, 600)
   end
end

local function _slab(m)
   local u = Region3()
   for _, w in ipairs(_walls(m)) do u:add_region(w:get_shape()) end
   assert(not u:empty(), 'no wall shapes for the slab mask')
   local b = u:get_bounds()
   return Region3(Cube3(Point3(b.min.x - 1, b.min.y + 2, b.min.z - 1), Point3(b.max.x + 1, b.min.y + 4, b.max.z + 1)))
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
      local RD = radiant.mods.require('stonehearth.lib.building.roof_data')
      out.replica_live_n = (rawget(WM, '_aoc_v516') == true and WM.apply_mask == Vm.apply_mask) and 1 or 0
      out.orig_pinned_n = (Vm.orig ~= nil and Vm._matches(Vm.orig, Vm.PINS.apply_mask)) and 1 or 0
      out.live_stock_pinned_n = Vm._matches(rawget(WM, 'apply_mask'), Vm.PINS.apply_mask) and 1 or 0
      out.r366_n = (type(RD) == 'table' and rawget(RD, '_sperf_v366') == true) and 1 or 0
      out.v366_census_n = rawget(WM, '_sperf_v366c') == true and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v516_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; cleanup first')
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or -22), o.z + (tonumber(arg and arg.dz) or 18))
      local x, y, z = base.x, base.y, base.z
      local w, d = tonumber(arg and arg.w) or 7, tonumber(arg and arg.d) or 5
      local c0 = V().counters.cell_calls
      rl.building = stonehearth.building:_create_new_building('player_1')
      rl.kind = (arg and arg.kind == 'roof') and 'roof' or 'room'
      if rl.kind == 'roof' then
         -- explicit options in RoofData's default shape: do_command packs and unpacks its arguments, a nil in the
         -- middle truncates them (v365real_cell.lua)
         local roof_options = { gradient = { front = true, back = true }, y_offset = 0, slope = 1, max_height = 4,
                                margin = { front = 1, right = 1, left = 1, back = 1 }, drop_walls = true }
         local r = _cmd('add_roof_command', rl.building, { x = x, y = y, z = z }, { x = x + w, y = y, z = z + d }, roof_options, false, ROOF, WALL)
         rl.bid = r and r.structure_bid
      else
         local r = _cmd('add_room_command', rl.building, { x = x, y = y, z = z }, { x = x + w, y = y, z = z + d }, WALL, false, FLOOR, false)
         rl.bid = r and r.structure_bid
      end
      assert(rl.bid, 'no structure bid from the ' .. rl.kind .. ' command')
      rl.x, rl.y, rl.z, rl.w, rl.d = x, y, z, w, d
      local s = _structure()
      out.kind = rl.kind
      out.building = tostring(rl.building)
      out.bid = tostring(rl.bid)
      out.walls = #_walls(s.wall_map)
      out.cell_calls_delta = V().counters.cell_calls - c0
      out.base = tostring(base)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.parity(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local s = _structure()
      local which = arg and arg.mask or 'own'
      local mask
      if which == 'empty' then mask = Region3()
      elseif which == 'slab' then mask = _slab(s.wall_map)
      else mask = s.total_mask or Region3() end
      out.mask = which
      out.mask_area = mask:get_area()
      _parity(s.wall_map, mask, out, '')
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- A scratch map of the live class from real walls of the structure: a staircase polygon with 2*steps+2 edges.
local function _comb(s, steps)
   local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
   local tmpl = _walls(s.wall_map)[1]
   local m = WM(s.wall_map.room_id)
   local pts = { { 0, 0 } }
   local x, y = 0, 0
   for _ = 1, steps do x = x + 3; pts[#pts + 1] = { x, y }; y = y + 2; pts[#pts + 1] = { x, y } end
   pts[#pts + 1] = { 0, y }
   for i = 1, #pts do
      local a, b = pts[i], pts[i % #pts + 1]
      m:add_wall_data(tmpl:_new({ p1 = Point2(a[1], a[2]), p2 = Point2(b[1], b[2]) }))
   end
   return m
end

function CELL.scaling(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local s = _structure()
      local steps = tonumber(arg and arg.steps) or 4
      local reps = tonumber(arg and arg.reps) or 9
      local m = _comb(s, steps)
      local mask = Region3()
      _parity(m, mask, out, '')
      -- interleaved series, alternating which runs first per repetition; recorded only
      local Vm, orig, fix = _pair()
      local ts, tf = {}, {}
      for i = 1, reps do
         local a, b
         if i % 2 == 1 then
            local t0 = _now_us(); orig(m, mask); a = _now_us() - t0
            Vm._in_cell = true
            local t1 = _now_us(); fix(m, mask); b = _now_us() - t1
            Vm._in_cell = false
         else
            Vm._in_cell = true
            local t1 = _now_us(); fix(m, mask); b = _now_us() - t1
            Vm._in_cell = false
            local t0 = _now_us(); orig(m, mask); a = _now_us() - t0
         end
         ts[#ts + 1] = a; tf[#tf + 1] = b
      end
      table.sort(ts); table.sort(tf)
      local function sum(t) local x = 0; for _, v in ipairs(t) do x = x + v end; return x end
      out.steps = steps
      out.reps = reps
      out.stock_us_median = math.floor(ts[math.ceil(#ts / 2)] + 0.5)
      out.fix_us_median = math.floor(tf[math.ceil(#tf / 2)] + 0.5)
      out.stock_us_sum = math.floor(sum(ts) + 0.5)
      out.fix_us_sum = math.floor(sum(tf) + 0.5)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Two predecessors at the start of one real wall: a second perpendicular wall later in the same anti bucket and a
-- collinear wall in the wall's own bucket. Stock (and the scan) take the room's own perpendicular wall.
function CELL.competing(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local s = _structure()
      local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
      local m = WM(s.wall_map.room_id)
      local list = _walls(s.wall_map)
      for _, w in ipairs(list) do m:add_wall_data(w:clone()) end
      local target = list[1]
      local st, en = target:get_start(), target:get_end()
      local dx = en.x - st.x; if dx > 0 then dx = 1 elseif dx < 0 then dx = -1 end
      local dy = en.y - st.y; if dy > 0 then dy = 1 elseif dy < 0 then dy = -1 end
      -- collinear: ends at the start, coming from behind; perpendicular: ends at the start from the side
      m:add_wall_data(target:_new({ p1 = Point2(st.x - 3 * dx, st.y - 3 * dy), p2 = Point2(st.x, st.y) }))
      m:add_wall_data(target:_new({ p1 = Point2(st.x + 4 * dy, st.y - 4 * dx), p2 = Point2(st.x, st.y) }))
      local Vm = _pair()
      local probe = nil
      for _, w in ipairs(_walls(m)) do if w.p1 == st and w.p2 == en then probe = w end end
      assert(probe, 'target wall not found in the scratch map')
      local w2 = probe:clone()
      local sp = Vm.stock_pick(m, w2)
      local fp = Vm.first_predecessor(m, w2:get_start(), w2:get_end(), w2)
      out.pick_equal_n = rawequal(sp, fp) and 1 or 0
      out.pick = sp and (tostring(sp.p1) .. '>' .. tostring(sp.p2)) or 'nil'
      local candidates = 0
      for _, o in ipairs(m:get_connected(w2:get_start(), w2:get_end())) do if o:get_end() == st then candidates = candidates + 1 end end
      out.candidates = candidates
      _parity(m, Region3(), out, '')
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.mutate(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local s0 = _structure()
      local op = arg and arg.op or 'paint'
      local bids = {}
      bids[tostring(rl.bid)] = true
      local c0 = V().counters.cell_calls
      if op == 'paint' then
         _cmd('paint_command', rl.building, bids, { { min = { x = rl.x + rl.w - 1, y = rl.y + 1, z = rl.z + 1 }, max = { x = rl.x + rl.w + 2, y = rl.y + 3, z = rl.z + 3 }, tag = 7 } })
      elseif op == 'hole' then
         -- a hole cube derived from a real wall's shape (wall-local bounds + world origin, v365real_cell.lua)
         local target = _walls(s0.wall_map)[1]
         local wb = target:get_shape():get_bounds()
         local wo = target:get_world_origin()
         local hole = { min = { x = wb.min.x + wo.x, y = wb.min.y + wo.y + 1, z = wb.min.z + wo.z }, max = { x = wb.max.x + wo.x, y = math.min(wb.max.y, wb.min.y + 3) + wo.y, z = wb.max.z + wo.z } }
         if (wb.max.x - wb.min.x) >= (wb.max.z - wb.min.z) then
            hole.min.x = wb.min.x + wo.x + 1; hole.max.x = math.min(wb.max.x - 1, wb.min.x + 3) + wo.x
         else
            hole.min.z = wb.min.z + wo.z + 1; hole.max.z = math.min(wb.max.z - 1, wb.min.z + 3) + wo.z
         end
         _cmd('add_hole_command', rl.building, bids, hole)
      elseif op == 'rotate' then
         _cmd('rotate_command', rl.building, bids)
      else
         error('unknown op ' .. tostring(op))
      end
      out.op = op
      out.cell_calls_delta = V().counters.cell_calls - c0
      local s = _structure()
      _parity(s.wall_map, s.total_mask or Region3(), out, '')
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0, err = '' }
   local ok, err = pcall(function()
      if rl.building then
         local okd, errd = pcall(function() stonehearth.building:destroy_building(rl.building) end)
         out.destroyed_n = okd and 1 or 0
         if not okd then out.err = tostring(errd) end
         out.building_left_n = stonehearth.building:get_building(rl.building) and 1 or 0
      end
   end)
   if not ok then out.err = tostring(err) end
   V()._in_cell = false
   rl = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v516_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 19bb7b15
