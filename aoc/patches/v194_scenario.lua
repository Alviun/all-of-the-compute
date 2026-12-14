
local V194 = {}

local _installed = false

function V194._stock_count(get, min_size)
   local calls = 0
   local function count_occupied(x, y)
      calls = calls + 1
      if x > min_size or y > min_size or get(x, y) ~= 'occupied' then
         return 0
      else
         return 1 + count_occupied(x + 1, y) + count_occupied(x, y + 1)
      end
   end
   local r = count_occupied(0, 0) > min_size
   return r, calls
end

function V194._memo_count(get, min_size)
   local calls = 0
   local memo = {}
   local cap = min_size + 1
   local function count_occupied(x, y)
      calls = calls + 1
      if x > min_size or y > min_size or get(x, y) ~= 'occupied' then
         return 0
      end
      local key = x * 64 + y
      local m = memo[key]
      if m ~= nil then
         return m
      end
      local v = 1 + count_occupied(x + 1, y) + count_occupied(x, y + 1)
      if v > cap then
         v = cap
      end
      memo[key] = v
      return v
   end
   local r = count_occupied(0, 0) > min_size
   return r, calls
end

local function _install()
   local SSS = radiant.mods.require('stonehearth.services.server.world_generation.surface_scenario_selector')
   assert(type(SSS) == 'table', 'SurfaceScenarioSelector saknas')
   assert(rawget(SSS, '_sperf_v194') == nil, 'already patched')
   local d = debug.getinfo(SSS._is_occupied_size_above, 'S')
   assert(d.short_src:find('surface_scenario_selector', 1, true)
      and d.linedefined == 149 and d.lastlinedefined == 159,
      '_is_occupied_size_above moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   SSS._sperf_v194 = true

   SSS._is_occupied_size_above = function(self, habitat_map, i, j, min_size)
      if type(habitat_map) ~= 'table' and type(habitat_map) ~= 'userdata' then
         return false
      end
      local memo = {}
      local cap = min_size + 1
      local function count_occupied(x, y)
         if x > min_size or y > min_size or habitat_map:get(i + x, j + y) ~= 'occupied' then
            return 0
         end
         local key = x * 64 + y
         local m = memo[key]
         if m ~= nil then
            return m
         end
         local v = 1 + count_occupied(x + 1, y) + count_occupied(x, y + 1)
         if v > cap then
            v = cap
         end
         memo[key] = v
         return v
      end
      return count_occupied(0, 0) > min_size
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local SSS = radiant.mods.require('stonehearth.services.server.world_generation.surface_scenario_selector')
   assert(rawget(SSS, '_sperf_v194') == true, 'v194_fix ej installerad')

   -- Synthetic habitat matrix backed by a deterministic test table and LCG.
   local seed = 90591
   local function lcg()
      seed = (seed * 1103515245 + 12345) % 2147483648
      return seed
   end
   local function mk_matrix(kind, n)
      local m = {}
      for x = 0, n do
         m[x] = {}
         for y = 0, n do
            local occ
            if kind == 'full' then occ = true
            elseif kind == 'empty' then occ = false
            elseif kind == 'edge' then occ = (x == 0 or y == 0)
            elseif kind == 'diag' then occ = (x == y)
            elseif kind == 'holey' then occ = ((x + y) % 2 == 0)
            else occ = (lcg() % 3 ~= 0) end
            m[x][y] = occ and 'occupied' or 'grass'
         end
      end
      return function(x, y)
         local row = m[x]
         return row and row[y] or 'grass'
      end
   end

   local kinds = { 'empty', 'full', 'edge', 'diag', 'holey', 'rand1', 'rand2', 'rand3' }
   local mism, total = 0, 0
   local stock_calls_sum, memo_calls_sum = 0, 0
   for _, kind in ipairs(kinds) do
      for _, ms in ipairs({ 3, 5 }) do
         local get = mk_matrix(kind, ms + 2)
         local rs, cs = V194._stock_count(get, ms)
         local rm, cm = V194._memo_count(get, ms)
         total = total + 1
         if rs ~= rm then
            mism = mism + 1
         end
         stock_calls_sum = stock_calls_sum + cs
         memo_calls_sum = memo_calls_sum + cm
      end
   end
   k.parity = (mism == 0 and total == 16) and 1 or 0
   k.fewer_calls = (memo_calls_sum < stock_calls_sum) and 1 or 0
   k.full5_stock_calls = 0
   k.full5_memo_calls = 0
   do
      local get = mk_matrix('full', 7)
      local _, cs = V194._stock_count(get, 5)
      local _, cm = V194._memo_count(get, 5)
      k.full5_stock_calls = cs
      k.full5_memo_calls = cm
   end

   local get = mk_matrix('rand4', 7)
   local fake_map = { get = function(_, X, Y) return get(X - 10, Y - 20) end }
   local fake_self = setmetatable({}, { __index = SSS })
   local live = SSS._is_occupied_size_above(fake_self, fake_map, 10, 20, 5)
   local facit = V194._stock_count(get, 5)
   k.live_replica = (live == facit) and 1 or 0

   local exact = {}
   for x = 0, 5 do exact[x] = {} for y = 0, 5 do exact[x][y] = 'grass' end end
   exact[0][0] = 'occupied'; exact[1][0] = 'occupied'; exact[2][0] = 'occupied'
   local eget = function(x, y) local r = exact[x] return r and r[y] or 'grass' end
   local rs = V194._stock_count(eget, 3)
   local rm = V194._memo_count(eget, 3)
   k.boundary = (rs == false and rm == false) and 1 or 0
end

function V194.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v194'))
   if radiant.util.get_config('v194_fix', true) ~= true then
      log:always('PATCH v194_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v194_fix %s%s',
      ok and 'INSTALLED (memoized occupied-size recursion)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v194_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v194_nonce', 'none'))
      radiant.set_realtime_timer('v194 cell start', 25000, function()
         local k = { parity = -1, fewer_calls = -1, full5_stock_calls = -1,
                     full5_memo_calls = -1, live_replica = -1, boundary = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V194CELL korfel: %s', tostring(errc))
         end
         log:always('V194CELL RESULT nonce=%s schema=1 parity=%d fewer_calls=%d full5_stock_calls=%d full5_memo_calls=%d live_replica=%d boundary=%d err=%d',
            nonce, k.parity, k.fewer_calls, k.full5_stock_calls,
            k.full5_memo_calls, k.live_replica, k.boundary, k.err)
      end)
   end
end

return V194
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3c67e5a
