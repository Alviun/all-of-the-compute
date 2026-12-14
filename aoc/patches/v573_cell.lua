--[[
   V-573 harness fixture (route aoc:drive_v573 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). REAL ladders through stonehearth.build:request_ladder_to on two clear terrain columns near the
   landing location; every scenario runs on a twin pair inside one synchronous RPC (no worker can touch them): twin A
   grows through the live LadderBuilder:grow_ladder (the fix in the fix leg, stock in the control leg), twin B through
   the captured original (V573.orig, or the live stock body when the fix is not installed). Each builder's own logger
   is swapped for a recorder for the scenario, so every formatted log row (completion reads, inserted rung, final
   bounds, build-mode traces) is compared between the twins, together with the region bitmap after every call. An
   independent copy of the stock rung scan (ladder_builder.lua:388-398) predicts the inserted rungs and the final
   region of every modelled call, and the contract predicate predicts how many callbacks the fix must take fast.
   Teardown per scenario: logger restored, hook trace destroyed, region cleared, every handle destroyed (the stock
   release path destroys the builder, its ladder and proxy and clears the town request).
     run               H1/2/16/64 x up/down x speed 1/2/3 fills, two ends, a hole, a raised and a lowered height
                       between calls, a prefilled two-ended region, a middle part touching neither end (grown up,
                       grown down), a desired-height change inside a call (sync trace), then a record-only timing
                       block (interleaved, loggers untouched; descriptive, not a performance claim). 32 scenarios,
                       31 modelled: 503 fast-eligible and 74 scan callbacks on the live twins.
     persist_setup     four ladders left interrupted (two contiguous [0,5) of 16, two two-ended with a hole), paused
     persist_cleanup   the save leg's teardown (the save already holds the ladders), speed restored
     persist_resume    after a paused load: the restored regions are checked and both pairs resumed, compared, torn down
     cleanup           destroys anything a failed call left behind
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v573_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local fx = { live = {}, speed0 = nil }
local LEVELS = { 'spam', 'debug', 'detail', 'info', 'warning', 'error', 'always' }
local STOCK_FILE = 'services/server/build/ladder_builder.lua'

local function _module()
   local m = require 'patches.v573_ladderscan'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _lb()
   local C = radiant.mods.require('stonehearth.services.server.build.ladder_builder')
   assert(type(C) == 'table', 'LadderBuilder missing')
   return C
end

local function _lm()
   local lm = stonehearth.build and stonehearth.build._sv and stonehearth.build._sv.ladder_manager
   assert(lm, 'ladder manager missing')
   return lm
end

local function _is_stock(fn)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   return src:sub(-#STOCK_FILE) == STOCK_FILE and d.linedefined == 368 and d.lastlinedefined == 407
end

local function _us()
   local h = rawget(_G, '_host')
   if h and h.get_realtime_us then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return 0
end

local function _p(pt) return pt and string.format('%d,%d,%d', pt.x, pt.y, pt.z) or 'nil' end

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

-- a terrain column whose air above holds no entity for h blocks, no existing ladder builder at its base, and whose
-- request_ladder_to from base + h - 1 resolves to exactly this base
local function _column_ok(base, h)
   local cube = Cube3(Point3(base.x, base.y, base.z), Point3(base.x + 1, base.y + h, base.z + 1))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e:get_id() ~= radiant._root_entity_id then return false end
   end
   if _lm():debug_get_ladder_builder(base:key_value()) ~= nil then return false end
   local build_util = radiant.mods.require('stonehearth.lib.build_util')
   local gb = build_util.get_ladder_base(base + Point3(0, h - 1, 0), {})
   return gb ~= nil and gb.x == base.x and gb.y == base.y and gb.z == base.z
end

local function _find_columns(count, h)
   local o = _origin()
   local out, seen = {}, {}
   local dirs = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }
   for r = 10, 61, 3 do
      for _, d in ipairs(dirs) do
         local x, z = o.x + d[1] * r, o.z + d[2] * r
         local key = x .. ',' .. z
         if not seen[key] then
            seen[key] = true
            local base
            pcall(function() base = radiant.terrain.get_point_on_terrain(Point3(x, o.y, z)) end)
            local ok = false
            if base then pcall(function() ok = _column_ok(base, h) end) end
            if ok then
               out[#out + 1] = base
               if #out == count then return out end
            end
         end
      end
   end
   return nil
end

-- ---------------------------------------------------------------- fixture ladders
local function _make(base, h)
   local to = base + Point3(0, h - 1, 0)
   local handle = stonehearth.build:request_ladder_to('player_1', to, Point3(0, 0, 1), {})
   local b = handle and handle:get_builder()
   local L = { handles = { handle }, b = b, base = base, snaps = {}, us = 0, calls = 0, exp_fast = 0, exp_scan = 0, model_bad = 0 }
   fx.live[#fx.live + 1] = L
   assert(b and b.get_ladder, 'no ladder builder at ' .. _p(base))
   L.ladder = b:get_ladder()
   L.id = L.ladder:get_id()
   L.lc = L.ladder:get_component('stonehearth:ladder')
   L.vpr = L.ladder:get_component('vertical_pathing_region')
   assert(L.lc:get_desired_height() == h, 'desired height ' .. tostring(L.lc:get_desired_height()) .. ' ~= ' .. h .. ' at ' .. _p(base))
   assert(L.vpr:get_region():get():get_area() == 0, 'new ladder region not empty at ' .. _p(base))
   return L
end

local function _adopt(b, base)
   local L = { handles = {}, b = b, base = base, snaps = {}, us = 0, calls = 0, exp_fast = 0, exp_scan = 0, model_bad = 0 }
   fx.live[#fx.live + 1] = L
   for _, h in ipairs(b._sv.ladder_handles or {}) do L.handles[#L.handles + 1] = h end
   L.ladder = b:get_ladder()
   L.id = L.ladder:get_id()
   L.lc = L.ladder:get_component('stonehearth:ladder')
   L.vpr = L.ladder:get_component('vertical_pathing_region')
   return L
end

-- point arguments (add_point's `to`, release_handle's climb_to: world coordinates) are rendered relative to the
-- twin's base so twins on different columns compare equal; everything else is tostring'd as the logger would
local function _arg(v, base)
   if type(v) == 'number' or type(v) == 'string' then return v end
   if base and (type(v) == 'userdata' or type(v) == 'table') then
      local ok, x, y, z = pcall(function() return v.x, v.y, v.z end)
      if ok and type(x) == 'number' and type(y) == 'number' and type(z) == 'number' then
         return string.format('rel(%d,%d,%d)', x - base.x, y - base.y, z - base.z)
      end
   end
   return tostring(v)
end

local function _fmt(base, f, ...)
   local n = select('#', ...)
   local a = { ... }
   for i = 1, n do a[i] = _arg(a[i], base) end
   local ok, s = pcall(string.format, tostring(f), unpack(a, 1, n))
   return ok and s or (tostring(f) .. ' <fmt>')
end

local function _capture(L)
   local rows = {}
   local rec = {}
   local base = L.base
   for _, lvl in ipairs(LEVELS) do
      rec[lvl] = function(_, f, ...) rows[#rows + 1] = lvl .. ':' .. _fmt(base, f, ...) end
   end
   rec.write = function(_, lvl, f, ...) rows[#rows + 1] = tostring(lvl) .. ':' .. _fmt(base, f, ...) end
   rec.set_prefix = function(self) return self end
   rec.set_entity = function(self) return self end
   rec.is_enabled = function() return true end
   L.log0 = L.b._log
   L.b._log = rec
   L.rows = rows
end

local function _set_of(L, cap)
   local r = L.vpr:get_region():get()
   local set, cnt = {}, 0
   for y = 0, cap - 1 do
      if r:contains(Point3(0, y, 0)) then set[y] = true; cnt = cnt + 1 end
   end
   return set, cnt, r:get_area()
end

local function _mask_str(set, cap, area)
   local s = {}
   for y = 0, cap - 1 do s[#s + 1] = set[y] and '1' or '0' end
   return table.concat(s) .. ':' .. tostring(area)
end

local function _mask(L, cap)
   local set, _, area = _set_of(L, cap)
   return _mask_str(set, cap, area)
end

-- independent copy of stock ladder_builder.lua:388-398
local function _scan(set, top, dir)
   local y
   if dir == 'up' then
      y = 0
      while y < top and set[y] do y = y + 1 end
   else
      y = top - 1
      while y > 0 and set[y] do y = y - 1 end
   end
   return y
end

-- the contract predicate, independent of the module
local function _eligible(set, cnt, top, dir)
   if cnt == 0 or type(top) ~= 'number' or top < 1 or top ~= math.floor(top) then return false end
   local lo, hi
   for y in pairs(set) do lo = math.min(lo or y, y); hi = math.max(hi or y, y) end
   if hi - lo + 1 ~= cnt then return false end
   if dir == 'up' then return lo == 0 and hi + 1 < top end
   return hi + 1 == top and lo > 0
end

-- expected rungs of one grow call under the stock semantics, from the region, height and mode before the call
local function _predict(L, dir, speed, cap)
   local set, cnt, area = _set_of(L, cap)
   local top = L.lc:get_desired_height()
   local mode = L.b:get_build_mode()
   local rungs, fast, scan = {}, 0, 0
   if area ~= cnt then return nil end   -- cells outside the modelled column: not modelled
   local sp = math.max(speed or 1, 1)
   local k = 0
   while k < sp and mode == 'build' and cnt ~= top do
      if _eligible(set, cnt, top, dir) then fast = fast + 1 else scan = scan + 1 end
      local y = _scan(set, top, dir)
      rungs[#rungs + 1] = tostring(y)
      if not set[y] then set[y] = true; cnt = cnt + 1 end
      k = k + 1
   end
   return rungs, fast, scan, _mask_str(set, cap, cnt)
end

local function _grow_one(L, fn, dir, speed, cap, model)
   local r0 = #L.rows
   local pr, pf, ps, pm
   if model then pr, pf, ps, pm = _predict(L, dir, speed, cap) end
   local t0 = _us()
   local ok, err = pcall(fn, L.b, dir, speed)
   L.us = L.us + (_us() - t0)
   L.calls = L.calls + 1
   if not ok then L.err = tostring(err); return false end
   local got = {}
   for i = r0 + 1, #L.rows do
      local y = L.rows[i]:match('^spam:adding point (%-?%d+) to ladder while growing')
      if y then got[#got + 1] = y end
   end
   local m = _mask(L, cap)
   L.snaps[#L.snaps + 1] = m
   if model then
      if not pr or table.concat(got, ',') ~= table.concat(pr, ',') or m ~= pm then
         L.model_bad = L.model_bad + 1
      else
         L.exp_fast, L.exp_scan = L.exp_fast + pf, L.exp_scan + ps
      end
   end
   return true
end

local function _teardown(L, out)
   local ok = true
   if L.trace then ok = pcall(function() L.trace:destroy() end) and ok; L.trace = nil end
   if L.log0 then L.b._log = L.log0; L.log0 = nil end
   if L.ladder and L.ladder:is_valid() then
      ok = pcall(function() L.vpr:get_region():modify(function(c) c:clear() end) end) and ok
   end
   for i = #L.handles, 1, -1 do
      local h = L.handles[i]
      L.handles[i] = nil
      ok = pcall(function() h:destroy() end) and ok
   end
   local destroyed = not (L.ladder and L.ladder:is_valid())
   local unmapped, backmap_clear = false, false
   pcall(function() unmapped = _lm():debug_get_ladder_builder(L.base:key_value()) == nil end)
   pcall(function()
      local bm = stonehearth.town:get_town('player_1')._build_task_request_backmap
      backmap_clear = bm == nil or L.id == nil or bm[L.id] == nil
   end)
   for i = #fx.live, 1, -1 do if fx.live[i] == L then table.remove(fx.live, i) end end
   if out then
      out.created = (out.created or 0) + 1
      out.destroyed = (out.destroyed or 0) + (destroyed and 1 or 0)
      out.unmapped = (out.unmapped or 0) + (unmapped and 1 or 0)
      out.backmap_clear = (out.backmap_clear or 0) + (backmap_clear and 1 or 0)
      out.teardown_ok = (out.teardown_ok or 0) + ((ok and destroyed and unmapped and backmap_clear) and 1 or 0)
   end
   return ok and destroyed and unmapped and backmap_clear
end

local function _region_op(L, fn)
   L.vpr:get_region():modify(fn)
end

-- one program on a twin pair: A through the live body, B through the reference body; ops:
--   { 'grow', dir, speed } | { 'fill', dir, speed } | { 'alt', dir1, sp1, dir2, sp2 } |
--   { 'pre', {y...} } | { 'sub', y } | { 'handle', height } | { 'release', index } | { 'hook', raise }
local function _program(A, B, REF, prog, cap, model)
   local live = function(b, dir, speed) return b:grow_ladder(dir, speed) end
   local mismatch = nil
   local function step(dir, speed)
      local okA = _grow_one(A, live, dir, speed, cap, model)
      local okB = _grow_one(B, REF, dir, speed, cap, model)
      if okA ~= okB then mismatch = mismatch or 'ok differs' end
      return okA and okB
   end
   local function finished()
      local fa, fb = A.b:is_ladder_finished('build'), B.b:is_ladder_finished('build')
      if fa ~= fb then mismatch = mismatch or 'finished differs' end
      return fa or fb
   end
   for _, op in ipairs(prog) do
      local kind = op[1]
      if kind == 'grow' then
         if not step(op[2], op[3]) then break end
      elseif kind == 'fill' then
         local guard = 0
         while not finished() and guard < 300 do
            if not step(op[2], op[3]) then break end
            guard = guard + 1
         end
      elseif kind == 'alt' then
         local guard, k = 0, 0
         while not finished() and guard < 300 do
            k = k + 1
            local dir, sp = op[2], op[3]
            if k % 2 == 0 then dir, sp = op[4], op[5] end
            if not step(dir, sp) then break end
            guard = guard + 1
         end
      elseif kind == 'pre' then
         for _, L in ipairs({ A, B }) do
            _region_op(L, function(c) for _, y in ipairs(op[2]) do c:add_point(Point3(0, y, 0)) end end)
         end
      elseif kind == 'sub' then
         for _, L in ipairs({ A, B }) do _region_op(L, function(c) c:subtract_point(Point3(0, op[2], 0)) end) end
      elseif kind == 'handle' then
         for _, L in ipairs({ A, B }) do
            local h = stonehearth.build:request_ladder_to('player_1', L.base + Point3(0, op[2] - 1, 0), Point3(0, 0, 1), {})
            L.handles[#L.handles + 1] = h
            assert(rawequal(h:get_builder(), L.b), 'second request did not reach the same builder at ' .. _p(L.base))
         end
      elseif kind == 'release' then
         for _, L in ipairs({ A, B }) do
            local h = table.remove(L.handles, op[2])
            h:destroy()
         end
      elseif kind == 'hook' then
         for _, L in ipairs({ A, B }) do
            local fired = 0
            L.trace = L.vpr:get_region():trace('v573 cell hook', _radiant.dm.TraceCategories.SYNC_TRACE)
               :on_changed(function()
                  fired = fired + 1
                  if fired == 1 then L.lc:set_desired_height(L.lc:get_desired_height() + op[2]) end
               end)
            L.fired = function() return fired end
         end
      end
   end
   local same = mismatch == nil and A.err == B.err and table.concat(A.rows, '\n') == table.concat(B.rows, '\n')
      and table.concat(A.snaps, ' ') == table.concat(B.snaps, ' ') and #A.snaps == #B.snaps
      and A.lc:get_desired_height() == B.lc:get_desired_height() and A.b:get_build_mode() == B.b:get_build_mode()
      and _mask(A, cap) == _mask(B, cap)
   return same, mismatch
end

local function _scenario(sc, cols, REF, out)
   local A, B
   local CN = _module().counters
   local ok, err = pcall(function()
      A = _make(cols[1], sc.h)
      B = _make(cols[2], sc.h)
      _capture(A)
      _capture(B)
      local cf0, cs0 = CN.cell_fast, CN.cell_scan
      local same, why = _program(A, B, REF, sc.prog, sc.cap or (sc.h + 2), sc.model ~= false)
      local model_ok = sc.model == false or (A.model_bad == 0 and B.model_bad == 0)
      out.scenarios = out.scenarios + 1
      out.eq_ok = out.eq_ok + (same and 1 or 0)
      if sc.model ~= false then
         out.model_n = out.model_n + 1
         out.model_ok = out.model_ok + (model_ok and 1 or 0)
         out.exp_fast = out.exp_fast + A.exp_fast
         out.exp_scan = out.exp_scan + A.exp_scan
         out.cell_fast_m = out.cell_fast_m + (CN.cell_fast - cf0)
         out.cell_scan_m = out.cell_scan_m + (CN.cell_scan - cs0)
      else
         out.cell_fast_h = (out.cell_fast_h or 0) + (CN.cell_fast - cf0)
         out.cell_scan_h = (out.cell_scan_h or 0) + (CN.cell_scan - cs0)
      end
      if A.fired then
         out.hook_fired_a, out.hook_fired_b = A.fired(), B.fired()
      end
      out.us_live, out.us_ref = out.us_live + A.us, out.us_ref + B.us
      if not (same and model_ok) then out.bad[#out.bad + 1] = sc.name .. (why and ('(' .. why .. ')') or '') end
      log:always('V573CELL sc=%s eq=%d model=%d calls=%d exp_fast=%d exp_scan=%d final=%s', sc.name, same and 1 or 0,
         model_ok and 1 or 0, A.calls, A.exp_fast, A.exp_scan, A.snaps[#A.snaps] or 'none')
   end)
   if not ok then
      out.bad[#out.bad + 1] = sc.name .. '(err)'
      out.err = out.err or tostring(err)
   end
   if A then _teardown(A, out) end
   if B then _teardown(B, out) end
end

local function _scenarios()
   local S = {}
   for _, H in ipairs({ 1, 2, 16, 64 }) do
      for _, dir in ipairs({ 'up', 'down' }) do
         for speed = 1, 3 do
            S[#S + 1] = { name = string.format('h%d_%s_s%d', H, dir, speed), h = H, prog = { { 'fill', dir, speed } } }
         end
      end
   end
   -- two ends: bottom and top parts grown first (holes in between), then alternating until complete
   S[#S + 1] = { name = 'two_ends_h16', h = 16, prog = { { 'grow', 'up', 2 }, { 'grow', 'up', 2 }, { 'grow', 'down', 3 }, { 'alt', 'up', 2, 'down', 2 } } }
   -- a hole in a contiguous column between calls: the scan refills it, then the fast path resumes
   S[#S + 1] = { name = 'hole_h12', h = 12, prog = { { 'grow', 'up', 2 }, { 'grow', 'up', 2 }, { 'grow', 'up', 2 }, { 'grow', 'up', 2 }, { 'sub', 3 }, { 'grow', 'up', 1 }, { 'fill', 'up', 3 } } }
   -- the height raised by a second request between calls (the column no longer touches the new top)
   S[#S + 1] = { name = 'raise_h8_to14', h = 8, cap = 16, prog = { { 'grow', 'up', 2 }, { 'grow', 'up', 2 }, { 'handle', 14 }, { 'fill', 'down', 3 } } }
   -- the height lowered between calls under a top-grown part (maxY above the new top)
   S[#S + 1] = { name = 'lower_h12_to8', h = 8, cap = 14, prog = { { 'handle', 12 }, { 'grow', 'down', 2 }, { 'grow', 'down', 2 }, { 'release', 2 }, { 'fill', 'down', 2 } } }
   -- a prefilled interrupted two-ended region, resumed upward then downward
   S[#S + 1] = { name = 'prefill_two_ends_h16', h = 16, prog = { { 'pre', { 0, 2, 3, 13, 14, 15 } }, { 'grow', 'up', 3 }, { 'alt', 'down', 3, 'up', 1 } } }
   -- a contiguous middle part touching neither end (both ends torn down): the scan until the column reaches the
   -- end it grows from, then the fast path
   S[#S + 1] = { name = 'mid_up_h12', h = 12, prog = { { 'pre', { 4, 5, 6 } }, { 'fill', 'up', 2 } } }
   S[#S + 1] = { name = 'mid_down_h12', h = 12, prog = { { 'pre', { 4, 5, 6 } }, { 'fill', 'down', 2 } } }
   -- desired height raised inside the first callback of a call (sync trace): twin equality only
   S[#S + 1] = { name = 'hook_raise_h10', h = 10, cap = 16, model = false, prog = { { 'hook', 3 }, { 'grow', 'up', 3 }, { 'fill', 'up', 2 } } }
   return S
end

-- record-only: interleaved fills with the original loggers (spam off), live vs reference; descriptive numbers for the
-- later paired measurement, never a performance claim
local function _timing(cols, REF, out, reps)
   local live = function(b, dir, speed) return b:grow_ladder(dir, speed) end
   for _, H in ipairs({ 64, 2 }) do
      local tl, tr = 0, 0
      for rep = 1, reps do
         local A, B
         local ok = pcall(function()
            A = _make(cols[1], H)
            B = _make(cols[2], H)
            local order = (rep % 2 == 1) and { { A, live, 'l' }, { B, REF, 'r' } } or { { B, REF, 'r' }, { A, live, 'l' } }
            for _, o in ipairs(order) do
               local t0 = _us()
               local guard = 0
               while not o[1].b:is_ladder_finished('build') and guard < 200 do o[2](o[1].b, 'up', 2); guard = guard + 1 end
               local dt = _us() - t0
               if o[3] == 'l' then tl = tl + dt else tr = tr + dt end
            end
         end)
         if not ok then out.timing_err = (out.timing_err or 0) + 1 end
         if A then _teardown(A, out) end
         if B then _teardown(B, out) end
      end
      out['t_h' .. H .. '_live_us'] = tl
      out['t_h' .. H .. '_ref_us'] = tr
   end
end

local function _header(out)
   local V = _module()
   local C = _lb()
   out.fix_live_n = rawget(C, '_aoc_v573') == true and 1 or 0
   out.stock_live_n = _is_stock(rawget(C, 'grow_ladder')) and 1 or 0
   local REF = V.orig or rawget(C, 'grow_ladder')
   out.ref_stock_n = _is_stock(REF) and 1 or 0
   return V, REF
end

local function _new_out()
   return { ok_n = 0, scenarios = 0, eq_ok = 0, model_n = 0, model_ok = 0, exp_fast = 0, exp_scan = 0, us_live = 0, us_ref = 0,
            cell_fast_m = 0, cell_scan_m = 0, created = 0, destroyed = 0, unmapped = 0, backmap_clear = 0, teardown_ok = 0, bad = {} }
end

local function _finish(out, V, c0, ok, err)
   local CN = V.counters
   out.cell_fast = (out.cell_fast or (CN.cell_fast - c0.cell_fast))
   out.cell_scan = (out.cell_scan or (CN.cell_scan - c0.cell_scan))
   out.product_fast = CN.fast - c0.fast
   out.product_scan = CN.scan - c0.scan
   out.delivered = CN.delivered
   out.leftover = #fx.live
   out.bad = table.concat(out.bad, ','):sub(1, 400)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   if out.err then out.err = tostring(out.err):sub(1, 400) end
end

local function _snap(V)
   local CN = V.counters
   return { cell_fast = CN.cell_fast, cell_scan = CN.cell_scan, fast = CN.fast, scan = CN.scan }
end

function CELL.run(arg)
   local out = _new_out()
   local V, REF = _header(out)
   local c0 = _snap(V)
   V._cell_active = true
   local ok, err = pcall(function()
      local cols = _find_columns(2, 66)
      assert(cols, 'no two clear 66-high ladder columns near the origin')
      out.col_a, out.col_b = _p(cols[1]), _p(cols[2])
      for _, sc in ipairs(_scenarios()) do _scenario(sc, cols, REF, out) end
      -- the scenario phase alone carries the counter oracle; the timing block runs after it
      out.cell_fast = V.counters.cell_fast - c0.cell_fast
      out.cell_scan = V.counters.cell_scan - c0.cell_scan
      _timing(cols, REF, out, tonumber(type(arg) == 'table' and arg.reps or nil) or 4)
   end)
   V._cell_active = false
   CELL.cleanup_into(out)
   _finish(out, V, c0, ok, err)
   log:always('V573CELL run ok=%d scenarios=%d eq=%d model=%d/%d exp_fast=%d cell_fast_m=%d exp_scan=%d cell_scan_m=%d teardown=%d/%d bad=%s err=%s',
      out.ok_n, out.scenarios, out.eq_ok, out.model_ok, out.model_n, out.exp_fast, out.cell_fast_m, out.exp_scan, out.cell_scan_m,
      out.teardown_ok, out.created, out.bad, tostring(out.err))
   return out
end

-- ---------------------------------------------------------------- interrupted save / resume
local PERSIST = {
   { name = 'contig_a', pre = { 0, 1, 2, 3, 4 } }, { name = 'contig_b', pre = { 0, 1, 2, 3, 4 } },
   { name = 'ends_a', pre = { 0, 2, 3, 13, 14, 15 } }, { name = 'ends_b', pre = { 0, 2, 3, 13, 14, 15 } },
}
local PERSIST_H, PERSIST_CAP = 16, 18

local function _set_speed(speed)
   if fx.speed0 == nil then pcall(function() fx.speed0 = stonehearth.game_speed:get_game_speed() end) end
   return pcall(function() stonehearth.game_speed:set_game_speed(speed, false) end)
end

function CELL.persist_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local cols = _find_columns(4, PERSIST_H + 2)
      assert(cols, 'no four clear ladder columns near the origin')
      out.bases, out.masks, out.ids = {}, {}, {}
      for i, p in ipairs(PERSIST) do
         local L = _make(cols[i], PERSIST_H)
         _region_op(L, function(c) for _, y in ipairs(p.pre) do c:add_point(Point3(0, y, 0)) end end)
         out.bases[i] = { cols[i].x, cols[i].y, cols[i].z }
         out.masks[i] = _mask(L, PERSIST_CAP)
         out.ids[i] = L.id
         assert(L.b:get_build_mode() == 'build', 'fixture ladder not in build mode')
      end
      out.paused_n = _set_speed(0) and 1 or 0
   end)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V573CELL persist_setup ok=%d err=%s', out.ok_n, tostring(out.err))
   return out
end

function CELL.persist_cleanup()
   local out = _new_out()
   CELL.cleanup_into(out)
   if fx.speed0 ~= nil then
      local s0 = fx.speed0
      out.resumed_n = pcall(function() stonehearth.game_speed:set_game_speed(s0, false) end) and 1 or 0
      fx.speed0 = nil
   end
   out.bad = nil
   out.leftover = #fx.live
   out.ok_n = 1
   log:always('V573CELL persist_cleanup teardown=%d/%d leftover=%d', out.teardown_ok, out.created, out.leftover)
   return out
end

function CELL.persist_resume(arg)
   local out = _new_out()
   local V, REF = _header(out)
   local c0 = _snap(V)
   out.restored_ok = 0
   V._cell_active = true
   local ok, err = pcall(function()
      assert(type(arg) == 'table' and type(arg.bases) == 'table' and type(arg.masks) == 'table', 'persist_resume needs bases and masks')
      local Ls = {}
      for i = 1, #PERSIST do
         local bt = arg.bases[i]
         local base = Point3(bt[1], bt[2], bt[3])
         local b = _lm():debug_get_ladder_builder(base:key_value())
         assert(b, 'no restored ladder builder at ' .. _p(base))
         local L = _adopt(b, base)
         Ls[i] = L
         local m = _mask(L, PERSIST_CAP)
         if m == arg.masks[i] and L.lc:get_desired_height() == PERSIST_H and L.b:get_build_mode() == 'build' then
            out.restored_ok = out.restored_ok + 1
         else
            out.bad[#out.bad + 1] = PERSIST[i].name .. '(restored ' .. m .. ' mode ' .. tostring(L.b:get_build_mode()) .. ')'
         end
         _capture(L)
      end
      local progs = {
         { Ls[1], Ls[2], { { 'fill', 'up', 2 } }, 'contig_up' },
         { Ls[3], Ls[4], { { 'alt', 'down', 3, 'up', 2 } }, 'ends_alt' },
      }
      for _, pg in ipairs(progs) do
         local cf0, cs0 = V.counters.cell_fast, V.counters.cell_scan
         local same, why = _program(pg[1], pg[2], REF, pg[3], PERSIST_CAP, true)
         out.cell_fast_m = out.cell_fast_m + (V.counters.cell_fast - cf0)
         out.cell_scan_m = out.cell_scan_m + (V.counters.cell_scan - cs0)
         local model_ok = pg[1].model_bad == 0 and pg[2].model_bad == 0
         out.scenarios = out.scenarios + 1
         out.eq_ok = out.eq_ok + (same and 1 or 0)
         out.model_n = out.model_n + 1
         out.model_ok = out.model_ok + (model_ok and 1 or 0)
         out.exp_fast = out.exp_fast + pg[1].exp_fast
         out.exp_scan = out.exp_scan + pg[1].exp_scan
         if not (same and model_ok) then out.bad[#out.bad + 1] = pg[4] .. (why and ('(' .. why .. ')') or '') end
         log:always('V573CELL resume sc=%s eq=%d model=%d calls=%d exp_fast=%d final=%s', pg[4], same and 1 or 0, model_ok and 1 or 0,
            pg[1].calls, pg[1].exp_fast, pg[1].snaps[#pg[1].snaps] or 'none')
      end
   end)
   V._cell_active = false
   CELL.cleanup_into(out)
   _finish(out, V, c0, ok, err)
   log:always('V573CELL persist_resume ok=%d restored=%d eq=%d model=%d exp_fast=%d cell_fast_m=%d exp_scan=%d cell_scan_m=%d teardown=%d/%d bad=%s err=%s',
      out.ok_n, out.restored_ok, out.eq_ok, out.model_ok, out.exp_fast, out.cell_fast_m, out.exp_scan, out.cell_scan_m, out.teardown_ok,
      out.created, out.bad, tostring(out.err))
   return out
end

-- ---------------------------------------------------------------- cleanup
function CELL.cleanup_into(out)
   for i = #fx.live, 1, -1 do
      local L = fx.live[i]
      pcall(_teardown, L, out)
      if fx.live[i] == L then table.remove(fx.live, i) end
   end
   return out
end

function CELL.cleanup()
   local out = CELL.cleanup_into(_new_out())
   out.bad = nil
   out.leftover = #fx.live
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive' and cmd ~= 'cleanup_into', 'v573_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8db3a11c
