--[[
   V-393 (gate v393_fix, default OFF): Array2D:each_neighbor allocates
   a temporary table on EVERY visit -- it fills four or eight indices
   and only then calls the callback in order
   (array_2D.lua:255-281). Live worldgen consumers call it inside
   dense map loops (micro_map_generator.lua:229-284; landscaper.lua
   :220-253,306-326,818-833), so the table is hot garbage, not a dead
   helper.

   Fix per the binding dossier: call the callback DIRECTLY for left,
   right, up, down and then the diagonals in the exact stock order.
   Every position is still visited when its value is nil, and a truthy
   return stops at exactly the same position. No RNG, no worldgen
   logic, no MicroMapGenerator sort table is touched.

   Cell (gate v393_cell): exhaustive 4/8 fixture -- nil in each of the
   eight positions, stop after callback 1-8, boundary assert parity,
   and a stock-vs-fix visit-sequence digest over a random-free grid.
]]

local V393 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v393'))
local _installed = false
local _c = { calls = 0, visits = 0, err = 0 }
V393.counters = _c

-- Direct-call replica: identical order, identical stop semantics,
-- zero temporary tables.
local function _each_neighbor(self, x, y, include_diagonal, fn)
   assert(not self:is_boundary(x, y))
   local width = self.width
   local offset = self:get_offset(x, y)

   if fn(self[offset - 1]) then return end
   if fn(self[offset + 1]) then return end
   if fn(self[offset - width]) then return end
   if fn(self[offset + width]) then return end

   if include_diagonal then
      if fn(self[offset - 1 - width]) then return end
      if fn(self[offset + 1 - width]) then return end
      if fn(self[offset - 1 + width]) then return end
      if fn(self[offset + 1 + width]) then return end
   end
end

local function _get_class()
   local A2 = radiant.mods.require('stonehearth.services.server.world_generation.array_2D')
   assert(type(A2) == 'table', 'Array2D saknas')
   local fn = rawget(A2, '_sperf_v393_old') or A2.each_neighbor
   assert(type(fn) == 'function', 'each_neighbor saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('array_2D', 1, true)
      and d.linedefined == 255 and d.lastlinedefined == 282,
      'each_neighbor driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   return A2, fn
end

local function _install_fix()
   local A2, old = _get_class()
   assert(rawget(A2, '_sperf_v393') == nil, 'already patched')
   A2._sperf_v393 = true
   A2._sperf_v393_old = old
   -- G-629 point 4: the DELIVERED body is the pure direct-callback
   -- form -- no per-call counter increments and no callback wrapper.
   -- The call/visit census (used by the R55 six-world evidence) is a
   -- diagnostics-only variant behind v393_count, default OFF.
   if radiant.util.get_config('v393_count', false) == true then
      A2.each_neighbor = function(self, x, y, include_diagonal, fn)
         _c.calls = _c.calls + 1
         return _each_neighbor(self, x, y, include_diagonal, function(v)
            _c.visits = _c.visits + 1
            return fn(v)
         end)
      end
   else
      A2.each_neighbor = _each_neighbor
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local A2, stock = _get_class()

   -- Minimal Array2D-shaped grid; values encode their offset so the
   -- visit sequence is directly readable.
   local function mk(w, h, holes)
      local g = { width = w, height = h }
      for i = 1, w * h do
         -- Explicit branch: `cond and nil or x` always yields x in Lua.
         if not (holes and holes[i]) then
            g[i] = 'v' .. i
         end
      end
      g.get_offset = A2.get_offset
      g.is_boundary = A2.is_boundary
      return g
   end
   local function seq(grid, x, y, diag, stopAt, runner)
      local out = {}
      runner(grid, x, y, diag, function(v)
         out[#out + 1] = tostring(v)
         if stopAt and #out >= stopAt then return true end
      end)
      return table.concat(out, ',')
   end

   local ok, err = pcall(function()
      local g = mk(5, 5)
      -- arm1-2: full 4- and 8-neighbor sequences are byte-identical.
      check(seq(g, 3, 3, false, nil, stock) == seq(g, 3, 3, false, nil, _each_neighbor),
         'arm1: fyrgrannsekvens identisk')
      check(seq(g, 3, 3, true, nil, stock) == seq(g, 3, 3, true, nil, _each_neighbor),
         'arm2: attgrannsekvens identisk')

      -- arm3: nil in EVERY position is still visited, in order.
      local allNil = {}
      for i = 1, 25 do allNil[i] = true end
      local gn = mk(5, 5, allNil)
      local s1 = seq(gn, 3, 3, true, nil, stock)
      local s2 = seq(gn, 3, 3, true, nil, _each_neighbor)
      check(s1 == s2 and s1 == 'nil,nil,nil,nil,nil,nil,nil,nil',
         'arm3: nil i varje position besoks (' .. s1 .. ')')

      -- arm4: one nil per position, each compared separately.
      local perPos = true
      for pos = 1, 25 do
         local holes = {}
         holes[pos] = true
         local gp = mk(5, 5, holes)
         if seq(gp, 3, 3, true, nil, stock) ~= seq(gp, 3, 3, true, nil, _each_neighbor) then
            perPos = false
         end
      end
      check(perPos, 'arm4: enskilt nil i varje ruta ger identisk sekvens')

      -- arm5: stopping after callback 1..8 stops at the same place.
      local stopOk = true
      for k = 1, 8 do
         if seq(g, 3, 3, true, k, stock) ~= seq(g, 3, 3, true, k, _each_neighbor) then
            stopOk = false
         end
      end
      check(stopOk, 'arm5: stopp efter callback 1-8 identiskt')

      -- arm6: stop inside the 4-neighbor mode never reaches diagonals.
      local n = 0
      _each_neighbor(g, 3, 3, false, function() n = n + 1 end)
      check(n == 4, 'arm6: utan diagonaler exakt fyra callbacks (' .. n .. ')')

      -- arm7: boundary assert still fires (stock contract).
      local threw = false
      local okB = pcall(function() _each_neighbor(g, 1, 1, false, function() end) end)
      threw = not okB
      check(threw, 'arm7: boundary-asserten bevarad')

      -- arm8: whole-interior sweep digest, stock vs replica.
      local d1, d2 = {}, {}
      for y = 2, 4 do
         for x = 2, 4 do
            d1[#d1 + 1] = seq(g, x, y, true, nil, stock)
            d2[#d2 + 1] = seq(g, x, y, true, nil, _each_neighbor)
         end
      end
      check(table.concat(d1, '|') == table.concat(d2, '|'),
         'arm8: hela interiorsvepet digestidentiskt')

      -- arm9: no temporary table is created by the replica -- proven
      -- by a collector delta over a large sweep.
      collectgarbage('collect')
      local before = collectgarbage('count')
      for _ = 1, 200 do
         for y = 2, 4 do
            for x = 2, 4 do
               _each_neighbor(g, x, y, true, function() end)
            end
         end
      end
      local afterFix = collectgarbage('count') - before
      collectgarbage('collect')
      before = collectgarbage('count')
      for _ = 1, 200 do
         for y = 2, 4 do
            for x = 2, 4 do
               stock(g, x, y, true, function() end)
            end
         end
      end
      local afterStock = collectgarbage('count') - before
      check(afterFix < afterStock,
         string.format('arm9: replican allokerar mindre (fix=%.1f kB stock=%.1f kB)',
            afterFix, afterStock))
   end)
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V393CELL %s arms=9 (worldgen-seed/digestben kraver worldgenkorning, uttalat)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V393.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON per G-629 after the R60 product-body SPEC pair
   -- (-28.6% seam wall, 10 MB -> 0.1 KB allocation per default-world
   -- volume, identical visit digest); explicit false is the kill
   -- switch.
   if radiant.util.get_config('v393_fix', true) == true then
      local ok, err = pcall(_install_fix)
      log:always('PATCH v393_fix %s%s',
         ok and 'INSTALLED (direktanropade grannar, noll temptabeller)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok and radiant.util.get_config('v393_count', false) == true then
         pcall(function()
            require('lib.perf_counters').register('v393', _c)
         end)
      end
   end
   if radiant.util.get_config('v393_cell', false) == true then
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V393CELL FAIL err=%s', tostring(err))
      end
   end
end

return V393
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2659e47e
