--[[
   V-393 SPEC pair cell (gate v393_speccell, default OFF; G-628 point
   2 -- the finding's last pre-registered gate).

   Isolated in-process stock/fix wall+allocation pair over a
   default-world-equivalent workload: the R55 batch bound a default
   worldgen to ~60-65k each_neighbor calls / ~240-260k visits, so each
   block here drives the REAL stock body (span-guarded 255-282) and
   the INSTALLED product method (G-629 point 4: source-attested to the
   pure direct-callback body in v393_neighbors.lua; requires v393_fix
   in the boot) over identical genuine-shaped grids until ~64k calls,
   in A/B/A/B order (stock,fix,stock,fix).

   Measurement per block: qualified raw clock (sub_profiler pick_clock,
   name reported), GC stopped across the block so the heap delta is an
   exact allocation ledger, forced full collect between blocks, and a
   callback visit-order digest that must be IDENTICAL between every
   stock and fix block. Digest work is O(1) per visit (running djb2),
   identical in both paths, so the pairing stays fair.
]]

local V393SpecCell = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v393spec'))
local _installed = false

local SubProfiler = require 'lib.sub_profiler'

local GRID_W, GRID_H = 34, 26
local TARGET_CALLS = 64000

local function _fsrc(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or '')
   if s:sub(1, 1) == '@' then s = s:sub(2) end
   return s:gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _run()
   -- G-629 point 4: the B body is the INSTALLED product method, not a
   -- local replica. Requires v393_fix installed in this boot; both
   -- bodies are source-attested before any measurement.
   local A2 = radiant.mods.require('stonehearth.services.server.world_generation.array_2D')
   assert(type(A2) == 'table', 'Array2D saknas')
   assert(rawget(A2, '_sperf_v393') == true, 'v393_fix ej installerad i denna boot')
   local stock = rawget(A2, '_sperf_v393_old')
   assert(type(stock) == 'function', '_sperf_v393_old saknas')
   local src, from, to = _fsrc(stock)
   assert(src:sub(-#'services/server/world_generation/array_2d.lua') == 'services/server/world_generation/array_2d.lua'
      and from == 255 and to == 282,
      'stock each_neighbor foreign: ' .. src .. ':' .. tostring(from) .. '-' .. tostring(to))
   local product = A2.each_neighbor
   assert(type(product) == 'function', 'produktmetoden saknas')
   local psrc, pfrom, pto = _fsrc(product)
   assert(psrc:sub(-#'aoc/patches/v393_neighbors.lua') == 'aoc/patches/v393_neighbors.lua'
      and pfrom == 30 and pto == 46,
      'installerad each_neighbor ar inte den rena produktkroppen: '
         .. psrc .. ':' .. tostring(pfrom) .. '-' .. tostring(pto))

   local clock, clock_name = SubProfiler.pick_clock()
   assert(clock, 'no raw clock')

   -- Genuine-shaped grid: real class methods, offset-encoded values.
   local grid = { width = GRID_W, height = GRID_H }
   for i = 1, GRID_W * GRID_H do grid[i] = i end
   grid.get_offset = A2.get_offset
   grid.is_boundary = A2.is_boundary

   -- One sweep = every interior cell, alternating 4/8 neighbourhoods
   -- like the mixed live consumers; calls counted exactly.
   local function run_block(runner)
      local digest = 5381
      local visits = 0
      local cb = function(v)
         digest = (digest * 33 + (v or 0)) % 4294967296
         visits = visits + 1
      end
      local calls = 0
      while calls < TARGET_CALLS do
         for y = 2, GRID_H - 1 do
            for x = 2, GRID_W - 1 do
               runner(grid, x, y, (x + y) % 2 == 0, cb)
               calls = calls + 1
            end
            if calls >= TARGET_CALLS then break end
         end
      end
      return calls, visits, digest
   end

   local rows = {}
   local all_ok = true
   local ref_digest = nil
   local blocks = {
      { label = 'A1', runner = stock },
      { label = 'B1', runner = product },
      { label = 'A2', runner = stock },
      { label = 'B2', runner = product },
   }
   for _, b in ipairs(blocks) do
      collectgarbage('collect')
      collectgarbage('stop')
      local m0 = collectgarbage('count')
      local t0 = clock()
      local calls, visits, digest = run_block(b.runner)
      local t1 = clock()
      local m1 = collectgarbage('count')
      collectgarbage('restart')
      collectgarbage('collect')
      if ref_digest == nil then ref_digest = digest end
      local okd = (digest == ref_digest)
      if not okd then all_ok = false end
      rows[#rows + 1] = string.format(
         'V393SPEC block=%s calls=%d visits=%d wall_us=%.0f us_per_call=%.4f alloc_kb=%.1f digest=%x digest_ok=%d',
         b.label, calls, visits, (t1 - t0) * 1000000,
         (t1 - t0) * 1000000 / calls, m1 - m0, digest, okd and 1 or 0)
   end
   for _, row in ipairs(rows) do log:always('%s', row) end
   log:always('V393SPEC %s clock=%s grid=%dx%d target_calls=%d uncovered=ingen',
      all_ok and 'PASS' or 'FAIL', tostring(clock_name), GRID_W, GRID_H, TARGET_CALLS)
end

function V393SpecCell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v393_speccell', false) ~= true then
      return
   end
   log:always('PATCH v393_speccell INSTALLED (SPEC pair stock/fix on a 150 s timer)')
   radiant.set_realtime_timer('aoc v393spec report', 150000, function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V393SPEC korfel: %s', tostring(err))
      end
   end)
end

return V393SpecCell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 77a41784
