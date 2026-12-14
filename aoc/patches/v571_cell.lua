--[[
   V-571 trace cell (route aoc:drive_v571 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Plain server datastores that nothing else traces, each changed four times a second, so a client trace
   of one of them receives a steady stream of updates for as long as the native trace stays installed.
     create {count}   that many datastores; returns them (remoted as their uris)
     cleanup          the ticker stops and every datastore is destroyed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v571_cell'))
local fx = { stores = {}, running = false, ticks = 0 }

local function tick()
   if not fx.running then return end
   fx.ticks = fx.ticks + 1
   for _, s in ipairs(fx.stores) do
      s.count = s.count + 1
      -- never the key 'n': the engine serialises such a table as an array and the client's trace asserts on it
      s.ds:set_data({ count = s.count })
   end
   radiant.set_realtime_timer('v571 cell tick', 250, tick)
end

function CELL.create(arg)
   local n = tonumber(arg and arg.count) or 4
   local out = { ok_n = 1, stores = {} }
   for i = 1, n do
      local ds = radiant.create_datastore({ count = 0 })
      fx.stores[#fx.stores + 1] = { ds = ds, count = 0 }
      out.stores[i] = ds
   end
   if not fx.running then
      fx.running = true
      radiant.set_realtime_timer('v571 cell tick', 250, tick)
   end
   log:always('V571CELL create n=%d', n)
   return out
end

function CELL.cleanup()
   fx.running = false
   local n = 0
   for _, s in ipairs(fx.stores) do
      if pcall(function() s.ds:destroy() end) then n = n + 1 end
   end
   fx.stores = {}
   log:always('V571CELL cleanup destroyed=%d ticks=%d', n, fx.ticks)
   return { ok_n = 1, destroyed_n = n, ticks = fx.ticks }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v571_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 07e23186
