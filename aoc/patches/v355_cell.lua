--[[
   V-355 bench route (aoc:drive_v355 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). 'bench' starts the preregistered order-balanced restock bench in patches.v355_shop_uri (one merchant per
   realtime callback; rows V355BENCH ROW/DONE); 'status' reports whether the fix is live and the counters.
]]

local CELL = {}

local function V()
   local m = require 'patches.v355_shop_uri'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function CELL.bench()
   local Vm = V()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   local out = { ok_n = 0, fix_live_n = rawget(Shop, '_sperf_v355') == true and 1 or 0 }
   local ok, n = pcall(Vm.run_bench)
   if ok and type(n) == 'number' then
      out.ok_n = 1
      out.merchants = n
   else
      out.err = tostring(n)
   end
   return out
end

function CELL.status()
   local Vm = V()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   return { ok_n = 1, fix_live_n = rawget(Shop, '_sperf_v355') == true and 1 or 0, memo_nil = Vm._memo_nil == true and 1 or 0,
            conv_native = Vm.counters.conv_native, conv_cached = Vm.counters.conv_cached }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v355_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 031cdea2
