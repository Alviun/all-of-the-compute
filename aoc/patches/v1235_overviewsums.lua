--[[
   V-1235 The overview map's window scores from prefix sums (gate v1235_fix, default on; kill switch
   mods.aoc.v1235_fix=false; server; MP runs the previous slots via lib.mp_gate).

   derive_overview_map (stock overview_map.lua:40-83, and Extra Map Options' replacement, which calls the same helpers
   in the same order) asks _get_wildlife_density, _get_vegetation_density and _get_mineral_density for every overview
   cell. Each walks a (2r+1)^2 window of the full elevation or feature map (overview_map.lua:156-228) and looks up the
   terrain type or tree name of every cell in it. Measured (CR-486): 265-283 ms of a 0.93 s map reroll, with V-260's
   z3 already folding the wildlife and mineral walks into one.

   Fix: the derive's first cell (feature coordinates 2,2) starts a session. Each map the helpers are given is
   classified once per cell (the pinned biome get_terrain_type; the pinned landscaper is_tree_name once per distinct
   feature value) into integer prefix sums, and every later window of the same map object is a few additions. The
   scores are exactly stock's:
     * vegetation: stock adds 1.25 per tree; every partial sum is a multiple of 0.25 far below 2^53, so stock's sum is
       exactly 1.25 * trees and _density_to_score receives the identical density;
     * wildlife and minerals: the per-cell values (plains/foothills/mountains 1, 1.1, 0.1 and 0.1, 0.4, 1) are tenths,
       so the window's exact density is N/(10n) for an integer N. Unless 2N(q-1) + 10n is a multiple of 20n, the
       exact score lies at least 1/(20n) from a rounding boundary, far beyond stock's float error, and
       _density_to_score(N/(10n)) rounds as stock does; on a boundary the window is summed in stock's own order with
       stock's additions instead.
   The session ends after the last cell's mineral call or at the next session; it holds its maps weakly. An empty
   window, a value or terrain type outside stock's, a helper that is not the pinned body, a call outside a session or
   MP runs the previous slot (stock's, or V-260's fused wildlife/mineral pass).
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1235'))

local CLASS = 'stonehearth.services.server.world_generation.overview_map'
local SRC = 'stonehearth/services/server/world_generation/'
V.PINS = {
   wildlife = { SRC .. 'overview_map.lua', 156, 183, '443494b7:1198' },
   vegetation = { SRC .. 'overview_map.lua', 185, 204, 'c3897754:951' },
   mineral = { SRC .. 'overview_map.lua', 206, 228, '0814c7e4:1130' },
   score = { SRC .. 'overview_map.lua', 231, 236, '00299f0e:366' },
   is_tree_name = { SRC .. 'landscaper.lua', 468, 473, '8884954c:244' },
   get_terrain_type = { SRC .. 'biome.lua', 91, 101, '1868dbb1:350' },
   bound_block = { SRC .. 'array_2d.lua', 64, 77, '22c045d7:673' },
   get = { SRC .. 'array_2d.lua', 8, 11, '4b11bf35:169' },
   get_offset = { SRC .. 'array_2d.lua', 18, 21, '3739e53c:165' },
   visit_block = { SRC .. 'array_2d.lua', 238, 252, 'aa3de886:705' },
}

local PLAINS, FOOTHILLS, MOUNTAINS = 1, 2, 3
local TYPE = { plains = PLAINS, foothills = FOOTHILLS, mountains = MOUNTAINS }
-- per-cell values in tenths (wildlife :170-176, minerals :212-216)
local WILD10 = { 10, 11, 1 }
local MIN10 = { 1, 4, 10 }
local MIN_VALUE = { 0.1, 0.4, 1 }

local _installed, _wrapped = false, false
local _c = { sessions = 0, fast = 0, boundary = 0, fallback = 0, mp = 0, invalid = 0, delivered = 0,
             parity_cells = 0, parity_diff = 0, parity_fixed_us = 0, parity_stock_us = 0 }
V.counters = _c
V._cell_active = false
V._parity = false
V._now = function() return require('lib.clock_us').now_us() end   -- parity timing only
V._prev = {}
local _s = nil   -- the current session
local _first_diff = ''

local function pinned(fn, pin) return (TIG._matches(fn, pin)) == true end

-- integer prefix sums of the elevation map's terrain types, plus the type grid for boundary windows
local function build_elev(self, map)
   local biome = self._biome
   if not (biome and pinned(biome.get_terrain_type, V.PINS.get_terrain_type) and pinned(map.get, V.PINS.get)
           and pinned(map.get_offset, V.PINS.get_offset) and pinned(map.bound_block, V.PINS.bound_block)) then
      return nil
   end
   local W, H = map.width, map.height
   if type(W) ~= 'number' or type(H) ~= 'number' or W < 1 or H < 1 then return nil end
   local stride = W + 1
   local P, F, M, T = {}, {}, {}, {}
   for x = 1, stride do P[x], F[x], M[x] = 0, 0, 0 end
   for y = 1, H do
      local base, up = y * stride + 1, (y - 1) * stride + 1
      P[base], F[base], M[base] = 0, 0, 0
      local rp, rf, rm = 0, 0, 0
      for x = 1, W do
         local v = map:get(x, y)
         if type(v) ~= 'number' then return nil end
         local t = TYPE[biome:get_terrain_type(v)]
         if not t then return nil end
         T[(y - 1) * W + x] = t
         if t == PLAINS then rp = rp + 1 elseif t == FOOTHILLS then rf = rf + 1 else rm = rm + 1 end
         P[base + x] = P[up + x] + rp
         F[base + x] = F[up + x] + rf
         M[base + x] = M[up + x] + rm
      end
   end
   return { W = W, H = H, stride = stride, P = P, F = F, M = M, T = T }
end

-- integer prefix sums of the feature map's tree cells
local function build_feat(self, map)
   local landscaper = self._landscaper
   if not (landscaper and pinned(landscaper.is_tree_name, V.PINS.is_tree_name) and pinned(map.visit_block, V.PINS.visit_block)
           and pinned(map.get_offset, V.PINS.get_offset) and pinned(map.bound_block, V.PINS.bound_block)) then
      return nil
   end
   local W, H = map.width, map.height
   if type(W) ~= 'number' or type(H) ~= 'number' or W < 1 or H < 1 then return nil end
   local stride = W + 1
   local R, memo, nil_tree = {}, {}, nil
   for x = 1, stride do R[x] = 0 end
   for y = 1, H do
      local base, up = y * stride + 1, (y - 1) * stride + 1
      R[base] = 0
      local run = 0
      for x = 1, W do
         local v = map[(y - 1) * W + x]   -- the raw read visit_block makes
         local tree
         if v == nil then
            if nil_tree == nil then nil_tree = landscaper:is_tree_name(nil) and true or false end
            tree = nil_tree
         else
            tree = memo[v]
            if tree == nil then tree = landscaper:is_tree_name(v) and true or false; memo[v] = tree end
         end
         if tree then run = run + 1 end
         R[base + x] = R[up + x] + run
      end
   end
   return { W = W, H = H, stride = stride, R = R }
end

local function rect(S, stride, x1, y1, w, h)
   local x0, y0, x2, y2 = x1 - 1, y1 - 1, x1 + w - 1, y1 + h - 1
   return S[y2 * stride + x2 + 1] - S[y0 * stride + x2 + 1] - S[y2 * stride + x0 + 1] + S[y0 * stride + x0 + 1]
end

local function session_for(self)
   local s = _s
   if s == nil or s.owner_ref.o ~= self then return nil end
   return s
end

local function elev_cache(self, s, map)
   if s.e == nil then
      if s.e_failed then return nil end
      local ok, e = pcall(build_elev, self, map)
      if not ok or e == nil then s.e_failed = true; _c.invalid = _c.invalid + 1; return nil end
      s.e, s.maps.elev = e, map
   end
   if s.maps.elev ~= map then return nil end
   return s.e
end

local function feat_cache(self, s, map)
   if s.f == nil then
      if s.f_failed then return nil end
      local ok, f = pcall(build_feat, self, map)
      if not ok or f == nil then s.f_failed = true; _c.invalid = _c.invalid + 1; return nil end
      s.f, s.maps.feat = f, map
   end
   if s.maps.feat ~= map then return nil end
   return s.f
end

-- stock's own sum for a window on a rounding boundary (row-major, stock's additions)
local function stock_sum(e, kind, x1, y1, w, h)
   local T, W = e.T, e.W
   local sum = 0
   for b = y1, y1 + h - 1 do
      for a = x1, x1 + w - 1 do
         local t = T[(b - 1) * W + a]
         if kind == 'wildlife' then
            if t ~= PLAINS then sum = sum + 0.1 end
            if t ~= MOUNTAINS then sum = sum + 1 end
         else
            sum = sum + MIN_VALUE[t]
         end
      end
   end
   return sum
end

-- the score of an elevation window, or nil for the previous slot
local function elev_score(self, kind, i, j, map)
   local s = session_for(self)
   if not s then return nil end
   local e = elev_cache(self, s, map)
   if not e then return nil end
   local radius = self._radius
   local q = self._num_quanta
   if type(radius) ~= 'number' or type(q) ~= 'number' or q ~= math.floor(q) or q < 1 then return nil end
   local length = 2 * radius + 1
   local x1, y1, w, h = map:bound_block(i - radius, j - radius, length, length)
   local n = w * h
   if n <= 0 then return nil end
   local stride = e.stride
   local p, f, m = rect(e.P, stride, x1, y1, w, h), rect(e.F, stride, x1, y1, w, h), rect(e.M, stride, x1, y1, w, h)
   local wt = kind == 'wildlife' and WILD10 or MIN10
   local N = wt[PLAINS] * p + wt[FOOTHILLS] * f + wt[MOUNTAINS] * m
   if (2 * N * (q - 1) + 10 * n) % (20 * n) == 0 then
      _c.boundary = _c.boundary + 1
      return self:_density_to_score(stock_sum(e, kind, x1, y1, w, h) / (w * h))
   end
   _c.fast = _c.fast + 1
   return self:_density_to_score(N / (10 * n))
end

local function veg_score(self, i, j, map)
   local s = session_for(self)
   if not s then return nil end
   local f = feat_cache(self, s, map)
   if not f then return nil end
   local radius = self._radius
   if type(radius) ~= 'number' then return nil end
   local length = 2 * radius + 1
   local x1, y1, w, h = map:bound_block(i - radius, j - radius, length, length)
   if w * h <= 0 then return nil end
   _c.fast = _c.fast + 1
   return self:_density_to_score((1.25 * rect(f.R, f.stride, x1, y1, w, h)) / (w * h))
end

-- parity (v1235_parity, diagnostics): the previous slot answers the same window right after the fast path; both are timed
local function parity(kind, i, j, got, prev, self, map, t0)
   local t1 = V._now()
   local want = prev(self, i, j, map)
   _c.parity_fixed_us = _c.parity_fixed_us + (t1 - t0)
   _c.parity_stock_us = _c.parity_stock_us + (V._now() - t1)
   _c.parity_cells = _c.parity_cells + 1
   if got ~= want then
      _c.parity_diff = _c.parity_diff + 1
      if _first_diff == '' then _first_diff = string.format('%s(%d,%d) fixed=%s stock=%s', kind, i, j, tostring(got), tostring(want)) end
   end
end

local function finish(s)
   if _s ~= s then return end
   _s = nil
   if V._parity then
      pcall(function() log:always('V1235PARITY cells=%d diff=%d fast=%d boundary=%d fallback=%d fixed_ms=%.1f stock_ms=%.1f first=[%s]', _c.parity_cells,
         _c.parity_diff, _c.fast, _c.boundary, _c.fallback, _c.parity_fixed_us / 1000, _c.parity_stock_us / 1000, _first_diff) end)
   end
   if _c.delivered == 0 and _c.fast > 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1235 DELIVERED #1 a map\'s overview scores came from prefix sums (%d windows, %d on a rounding boundary summed as stock)', _c.fast + _c.boundary, _c.boundary) end)
   end
end

local function start(self, map)
   _c.sessions = _c.sessions + 1
   _s = { owner_ref = setmetatable({ o = self }, { __mode = 'v' }), maps = setmetatable({}, { __mode = 'v' }),
          last_a = (type(map.width) == 'number') and map.width - 2 or -1, last_b = (type(map.height) == 'number') and map.height - 2 or -1 }
end

function V._wrap_wildlife(prev)
   return function(self, i, j, elevation_map)
      if MPGate.latched() then _c.mp = _c.mp + 1; return prev(self, i, j, elevation_map) end
      local t0 = V._parity and V._now() or 0
      if i == 2 and j == 2 then pcall(start, self, elevation_map) end
      local ok, r = pcall(elev_score, self, 'wildlife', i, j, elevation_map)
      if not ok or r == nil then _c.fallback = _c.fallback + 1; return prev(self, i, j, elevation_map) end
      if V._parity then parity('wildlife', i, j, r, prev, self, elevation_map, t0) end
      return r
   end
end

function V._wrap_vegetation(prev)
   return function(self, i, j, feature_map)
      if MPGate.latched() then _c.mp = _c.mp + 1; return prev(self, i, j, feature_map) end
      local t0 = V._parity and V._now() or 0
      local ok, r = pcall(veg_score, self, i, j, feature_map)
      if not ok or r == nil then _c.fallback = _c.fallback + 1; return prev(self, i, j, feature_map) end
      if V._parity then parity('vegetation', i, j, r, prev, self, feature_map, t0) end
      return r
   end
end

function V._wrap_mineral(prev)
   return function(self, i, j, elevation_map)
      if MPGate.latched() then _c.mp = _c.mp + 1; return prev(self, i, j, elevation_map) end
      local s = _s
      local t0 = V._parity and V._now() or 0
      local ok, r = pcall(elev_score, self, 'mineral', i, j, elevation_map)
      if not ok or r == nil then
         _c.fallback = _c.fallback + 1
         r = prev(self, i, j, elevation_map)
      elseif V._parity then
         parity('mineral', i, j, r, prev, self, elevation_map, t0)
      end
      if s and i == s.last_a and j == s.last_b then pcall(finish, s) end
      return r
   end
end

-- the live wildlife and mineral slots: stock's pinned bodies, or V-260's z3 fused pass over them
local function previous_ok(OM, name, pin)
   local fn = rawget(OM, name)
   if type(fn) ~= 'function' then return false, name .. ' missing' end
   if pinned(fn, pin) then return true end
   if rawget(OM, '_sperf_z3') == true and (name == '_get_wildlife_density' or name == '_get_mineral_density') then return true end
   return false, name .. ' is neither the pinned stock body nor V-260 z3'
end

function V._install(OM)
   assert(type(OM) == 'table', 'OverviewMap missing')
   assert(rawget(OM, '_aoc_v1235') == nil, 'already patched')
   assert(pinned(rawget(OM, '_density_to_score'), V.PINS.score), '_density_to_score is not the pinned stock body')
   assert(pinned(rawget(OM, '_get_vegetation_density'), V.PINS.vegetation), '_get_vegetation_density is not the pinned stock body')
   local ok1, why1 = previous_ok(OM, '_get_wildlife_density', V.PINS.wildlife)
   assert(ok1, why1)
   local ok2, why2 = previous_ok(OM, '_get_mineral_density', V.PINS.mineral)
   assert(ok2, why2)
   V._prev = { wildlife = rawget(OM, '_get_wildlife_density'), vegetation = rawget(OM, '_get_vegetation_density'),
               mineral = rawget(OM, '_get_mineral_density') }
   OM._aoc_v1235 = true
   OM._get_wildlife_density = V._wrap_wildlife(V._prev.wildlife)
   OM._get_vegetation_density = V._wrap_vegetation(V._prev.vegetation)
   OM._get_mineral_density = V._wrap_mineral(V._prev.mineral)
end

function V._reset()
   _s = nil
   _first_diff = ''
   for k in pairs(_c) do _c[k] = 0 end
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1235_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1235_fix', true) == false then
      log:always('PATCH v1235_fix SKIPPED (kill switch mods.aoc.v1235_fix=false)')
      return
   end
   V._parity = radiant.util.get_config('v1235_parity', false) == true
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1235_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1235', _c) end)
   log:always('PATCH v1235_fix INSTALLED (overview map window scores from integer prefix sums, exact; MP runs the previous slots%s)',
      V._parity and '; parity on' or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 308852c1
