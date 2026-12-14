--[[
   V-528 cell (route aoc:drive_v528, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only).

   run: one synchronous RPC on the live XZRegionSelector class (the ACE override) and the PatternXZ mixin copy. The
   cell builds selectors with the classes' own constructors and never calls go(), so no input capture, node or tool
   registration exists. Inputs are real native Point3 values around the landing area; the terrain validity step
   (_compute_endpoint) is answered by a cell-owned instance stand-in that returns its endpoint, so the transforms,
   _find_valid_region's offset arithmetic and the real _limit_dimensions run on native objects.
     composition   live slots, the stock pin, the logger category derived from the chunk source and its level
     K   known values: returns equal (fix: also equal to the captured original on a twin); product counters book
         the skipped Point3 conversions as cell traffic
     U   a proposed transform returning cell tables with a counted __tostring: converted at that site in both legs
     T   a proposed transform returning a throwing __tostring: the same error, the next transform never called
     N   nil endpoints: nil, nil
     P   PatternXZ: its slot (fix: the replica) on a constructed pattern selector, same results
     C   category: _run_p0_selected_state with a resolver returning nil logs the module logger's
         'unable to resolve endpoints' error; the driver reads that row's category column
     W   local wall: interleaved blocks of live vs captured original (fix) or live only (control), microseconds
         per call recorded, never judged as a speed claim
   Provenance: V528._cell_active is up around every live call; the receipt is never consumed.
   Replies carry numbers and strings only, never the key `n`.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v528_cell'))
local Point3 = _radiant.csg.Point3
local CLASS = 'stonehearth.services.client.selection.xz_region_selector'
local PATTERN = 'stonehearth_ace.services.client.selection.pattern_xz_region_selector'
local BLOCK = 250
local BLOCKS = 8

local function V()
   local m = require 'patches.v528_xzformat'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _p3s(p)
   if p == nil then return 'nil' end
   if type(p) ~= 'userdata' then return tostring(p) end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

local function _selector(C)
   local s = C('v528 cell')
   s._compute_endpoint = function(self, v0, v1) return v1 end
   return s
end

local function _call(fn, s, q0, q1, n)
   local ok, a, b = pcall(fn, s, q0, q1, n)
   if not ok then return 'err:' .. tostring(a) end
   return _p3s(a) .. '|' .. _p3s(b)
end

local function _counters(out, suffix)
   local c = V().counters
   for _, k in ipairs({ 'fast', 'skipped', 'formatted_sites', 'delegated_on', 'cell_fast', 'cell_skipped', 'delivered' }) do
      out['c_' .. k .. suffix] = c[k]
   end
end

function CELL.run()
   local out = { ok_n = 0, err = '' }
   local M = V()
   local ok, err = pcall(function()
      local XZ = radiant.mods.require(CLASS)
      assert(type(XZ) == 'table', 'XZRegionSelector class missing')
      local installed = rawget(XZ, '_aoc_v528') == true and M.orig ~= nil
      out.wrapped_n = installed and 1 or 0
      out.replica_n = rawequal(rawget(XZ, '_resolve_endpoints'), M.resolve_endpoints) and 1 or 0
      local stock = installed and M.orig or rawget(XZ, '_resolve_endpoints')
      out.stock_pin_n = (M.body_hash(stock) == M.PINS.resolve_endpoints[4]) and 1 or 0
      local modname = M.module_name(debug.getinfo(stock, 'S').source)
      out.category = (modname or 'c') .. '.xz_region_selector'
      out.level = radiant.log.get_log_level(out.category)
      _counters(out, '0')
      local live = rawget(XZ, '_resolve_endpoints')
      local o = Point3(0, 10, 0)
      pcall(function()
         local t = stonehearth.town and stonehearth.town:get_town(_radiant.client.get_player_id())
         local l = t and t:get_landing_location()
         if l then o = l end
      end)
      local q0, q1, nrm = Point3(o.x, o.y, o.z), Point3(o.x + 5, o.y, o.z + 3), Point3(0, 1, 0)

      -- K
      M._cell_active = true
      out.k_live = _call(live, _selector(XZ), q0, q1, nrm)
      M._cell_active = false
      out.k_expect = _p3s(q0) .. '|' .. _p3s(q1)
      if installed then out.k_orig = _call(stock, _selector(XZ), q0, q1, nrm) end
      _counters(out, 'k')

      -- U
      local seen = 0
      local U = { __tostring = function(t) seen = seen + 1; return 'U' .. t.id end }
      local function with_unknown(s)
         s._get_proposed_points_fn = function(a, b) return setmetatable({ id = 1 }, U), setmetatable({ id = 2 }, U) end
         s._find_valid_region = function(self, a, b) return q0, q1 end
         return s
      end
      M._cell_active = true
      out.u_live = _call(live, with_unknown(_selector(XZ)), q0, q1, nrm)
      M._cell_active = false
      out.u_seen = seen
      seen = 0
      if installed then
         out.u_orig = _call(stock, with_unknown(_selector(XZ)), q0, q1, nrm)
         out.u_orig_seen = seen
      end

      -- T
      local BOOM = setmetatable({}, { __tostring = function() error('AOC_V528_CELL boom', 0) end })
      local after = 0
      local function with_boom(s)
         s._get_proposed_points_fn = function(a, b) return a, BOOM end
         s._find_valid_region = function(self, a, b) after = after + 1; return a, b end
         return s
      end
      M._cell_active = true
      out.t_live = _call(live, with_boom(_selector(XZ)), q0, q1, nrm)
      M._cell_active = false
      out.t_after = after
      if installed then
         out.t_orig = _call(stock, with_boom(_selector(XZ)), q0, q1, nrm)
         out.t_orig_after = after
      end

      -- N
      M._cell_active = true
      out.n_live = _call(live, _selector(XZ), nil, nil, nil)
      M._cell_active = false

      -- P
      local PXZ = nil
      pcall(function() PXZ = radiant.mods.require(PATTERN) end)
      out.pattern_n = type(PXZ) == 'table' and 1 or 0
      if PXZ then
         local pslot = rawget(PXZ, '_resolve_endpoints')
         out.p_replica_n = rawequal(pslot, M.resolve_endpoints) and 1 or 0
         out.p_stock_n = rawequal(pslot, stock) and 1 or 0
         local okP, ps = pcall(_selector, PXZ)
         if okP then
            M._cell_active = true
            out.p_live = _call(pslot, ps, q0, q1, nrm)
            M._cell_active = false
         else
            out.p_live = 'ctor:' .. tostring(ps)
         end
      end

      -- C: the module logger's error row (the driver reads its category column)
      local cs = _selector(XZ)
      cs._create_intersection_node = false
      cs._p0 = q0
      cs._stabbed_normal = nrm
      cs._get_resolved_points_fn = function() return nil, nil end
      local ev = { up = function() return false end, down = function() return false end, button = function() return false end }
      M._cell_active = true
      local okC, st = pcall(cs._run_p0_selected_state, cs, ev, q1, nrm)
      M._cell_active = false
      out.c_state = okC and tostring(st) or ('err:' .. tostring(st))

      -- W: interleaved blocks
      local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
      out.clock_n = clock and 1 or 0
      if clock then
         local s1, s2 = _selector(XZ), _selector(XZ)
         local tl, to = 0, 0
         for b = 1, BLOCKS do
            M._cell_active = true
            local t0 = clock()
            for _ = 1, BLOCK do live(s1, q0, q1, nrm) end
            tl = tl + (clock() - t0)
            M._cell_active = false
            if installed then
               local t1 = clock()
               for _ = 1, BLOCK do stock(s2, q0, q1, nrm) end
               to = to + (clock() - t1)
            end
         end
         out.w_live_us = math.floor(tl * 1e6 / (BLOCK * BLOCKS) * 100 + 0.5) / 100
         if installed then out.w_orig_us = math.floor(to * 1e6 / (BLOCK * BLOCKS) * 100 + 0.5) / 100 end
      end
      _counters(out, '1')
      out.calls_w = BLOCK * BLOCKS
      out.ok_n = 1
   end)
   M._cell_active = false
   if not ok then out.err = tostring(err) end
   log:always('V528CELL run ok=%d wrapped=%d category=%s level=%s k=[%s] w_live=%s w_orig=%s err=%s', out.ok_n, out.wrapped_n or -1,
      tostring(out.category), tostring(out.level), tostring(out.k_live), tostring(out.w_live_us), tostring(out.w_orig_us), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v528_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file adf33f81
