--[[
   V-801 host cell (route aoc:drive_v801 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, the world is never saved).
     state    the warm-up counters of patches/v801_shop_warm.lua
     restock  one REAL ACE merchant through the stock shop service: create_shop stocks it once, timed; the first
              restock of the session is the one the fix targets (cold converter in the control leg)
     digest   every candidate uri converted again, hashed with its result (parity of the conversions across legs)
   V355._cell_active keeps the cell's restock from taking V-355's receipt.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v801_cell'))

local function W()
   local m = require 'patches.v801_shop_warm'
   return m
end

local function first_merchant()
   local all = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile and rawget(stonehearth_ace.mercantile, '_all_merchants')
   assert(type(all) == 'table', 'no ACE merchant data')
   local keys = {}
   for k, d in pairs(all) do
      if type(d) == 'table' and type(d.shop_info) == 'table' and type(d.shop_info.inventory) == 'table' then
         keys[#keys + 1] = k
      end
   end
   table.sort(keys)
   assert(#keys > 0, 'no merchant with a shop inventory')
   return keys[1], all[keys[1]]
end

function CELL.drive(cmd, arg)
   local out = { ok_n = 0, cmd = tostring(cmd) }
   local ok, err = pcall(function()
      if cmd == 'state' then
         local c = W().counters
         out.done, out.candidates, out.warmed, out.failed, out.steps = c.done, c.candidates, c.warmed, c.failed, c.steps
         out.busy_ms = math.floor(c.busy_us / 1000 + 0.5)
         out.max_step_us = math.floor(c.max_step_us + 0.5)
      elseif cmd == 'restock' then
         local key, data = first_merchant()
         local options = radiant.shallow_copy(data.shop_info.inventory)
         options.merchant_options = data.shoptions or {}
         -- closure form: env.lua resolves a require from its calling frame, which pcall(require, ...) is not
         local ok355, V355 = pcall(function()
            local m = require('patches.v355_shop_uri')
            return m
         end)
         local counters = ok355 and type(V355) == 'table' and V355.counters or nil
         local n0 = counters and counters.conv_native or 0
         if counters then V355._cell_active = true end
         local t0 = _host:get_realtime_us()
         local okc, shop = pcall(function() return stonehearth.shop:create_shop('player_1', 'aoc v801 cell', options) end)
         local us = _host:get_realtime_us() - t0
         if counters then V355._cell_active = false end
         assert(okc and shop, 'create_shop: ' .. tostring(shop))
         local n = 0
         for _ in pairs(shop._sv.shop_inventory or {}) do n = n + 1 end
         pcall(function() stonehearth.shop:destroy_shop(shop) end)
         out.key = tostring(key)
         out.restock_ms = math.floor(us / 1000 + 0.5)
         out.native = counters and (counters.conv_native - n0) or -1
         out.items = n
      elseif cmd == 'digest' then
         local list = W().candidates()
         local h = 5381
         for _, uri in ipairs(list) do
            local okp, p = pcall(radiant.resources.convert_to_canonical_path, uri)
            local s = uri .. '=' .. (okp and tostring(p) or '<err>') .. ';'
            for k = 1, #s do
               h = (h * 33 + s:byte(k)) % 4294967296
            end
         end
         out.count = #list   -- never a key named n: remoted data with n reads as an array
         out.digest = string.format('%08x', h)
      else
         error('unknown cmd ' .. tostring(cmd))
      end
      out.ok_n = 1
   end)
   if not ok then
      out.err = tostring(err)
      log:always('V801CELL %s FAILED err=%s', tostring(cmd), out.err)
   end
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b708841
