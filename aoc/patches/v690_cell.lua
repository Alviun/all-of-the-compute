--[[
   V-690 wrapper-net leg (route aoc:drive_v690 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Both V-061 fast-filter wrapper forms are built around the same captured stock fast_call_filter_fn
   (patches.v061_census builders) and called on the live AI service with real player_1 citizens and one filter
   function, in interleaved blocks A B B A A B B A of 2000 calls each (A = closure form, B = quiet form). Each block is
   timed with the microsecond clock and its allocation read with the collector stopped for that block only; both
   forms' results are compared call by call. This times the complete wrapper including the real original.
]]

local CELL = {}
local ORDER = 'ABBAABBA'
local PER_BLOCK = 2000

local function _filter(entity)
   return entity ~= nil
end

function CELL.bench()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local V = require 'patches.v061_census'
      local b = V.builders
      assert(type(b) == 'table' and b.original and b.quiet and b.closure, 'v061 builders missing (v061 not installed)')
      local ai = stonehearth.ai
      local ents = {}
      for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
         if c and c:is_valid() then ents[#ents + 1] = c end
      end
      assert(#ents > 0, 'no citizens')
      local wa, wb = b.closure(b.original), b.quiet(b.original)
      local us = function() return _host:get_realtime_us() end
      local sum = { A = { us = 0, kb = 0 }, B = { us = 0, kb = 0 } }
      local mismatches, calls = 0, 0
      -- parity first: the same entity through both forms gives the same answer
      for _, e in ipairs(ents) do
         local ra = { wa(ai, _filter, e) }
         local rb = { wb(ai, _filter, e) }
         if #ra ~= #rb or ra[1] ~= rb[1] then mismatches = mismatches + 1 end
      end
      local rows = {}
      for k = 1, #ORDER do
         local arm = ORDER:sub(k, k)
         local w = arm == 'A' and wa or wb
         local n = #ents
         collectgarbage('stop')
         local kb0 = collectgarbage('count')
         local t0 = us()
         for i = 1, PER_BLOCK do
            w(ai, _filter, ents[(i % n) + 1])
         end
         local dt = us() - t0
         local dkb = collectgarbage('count') - kb0
         collectgarbage('restart')
         sum[arm].us = sum[arm].us + dt
         sum[arm].kb = sum[arm].kb + dkb
         calls = calls + PER_BLOCK
         rows[#rows + 1] = string.format('%s:%d/%.0f', arm, dt, dkb)
      end
      out.blocks = table.concat(rows, ' ')
      out.a_us, out.b_us = sum.A.us, sum.B.us
      out.a_kb, out.b_kb = math.floor(sum.A.kb * 10 + 0.5) / 10, math.floor(sum.B.kb * 10 + 0.5) / 10
      out.calls_per_arm = calls / 2
      out.entities = #ents
      out.parity_mismatches = mismatches
      out.quiet_live_n = V._quiet and 1 or 0
      out.ok_n = 1
   end)
   if not ok then
      pcall(collectgarbage, 'restart')
      out.err = tostring(err)
   end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v690_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8a0417ee
