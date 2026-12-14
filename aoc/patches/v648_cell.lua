--[[
   V-648 cell (route aoc:drive_v648 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). Legs: fix (v648_fix=true) and control (v648_fix=false); both need V-355's seam (v355_fix).
     probe   whether the V-648 alias wrapper owns V355._canon, the armed pairs, counters
     stock   every loaded ACE merchant whose shop entries name a broken alias gets one REAL shop through
             stonehearth.shop:create_shop (ACE stock_shop through V-355's live matcher); its stocked inventory is read
             and the shop destroyed. For each alias target the cell classifies:
               certain   a shop-specific buyable catalog item with sell_cost > 0 and materials, common rarity, named
                         by an entry with quantity.min >= 1 and no max_unique cut, and admitted by the live matcher:
                         ACE's own stock_shop then always stocks it
               orig      some entry of that shop already admits the target through ACE's original matcher (not ours)
             fix -> every certain target is in the stocked inventory; control -> no target outside `orig` is.
             Restocks run under V355._cell_active and V648._cell_active: no product receipt is consumed.
]]

local CELL = {}

local function V648() local m = require 'patches.v648_shopalias'; return m end
local function V355() local m = require 'patches.v355_shop_uri'; return m end

local function b(v) return v and 1 or 0 end

function CELL.probe()
   local m = V648()
   local v355 = V355()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   local armed = 0
   for _ in pairs(m._active) do armed = armed + 1 end
   return { wrapper_n = b(rawget(v355, '_v648_old_canon') ~= nil), v355_live_n = b(rawget(Shop, '_sperf_v355') == true),
            armed = armed, delivered = m.counters.delivered, cell_resolved = m.counters.cell_resolved }
end

-- the certain-stock conditions of ACE stock_shop (ace_shop.lua:124-205) for one target and its naming entry
local function certain(desc, spec, specific, live_match)
   if not live_match or not specific or type(desc) ~= 'table' then return false end
   if not (desc.sell_cost and desc.sell_cost > 0) then return false end
   if not desc.materials and desc.category ~= 'pets' then return false end
   if (desc.rarity or 'common') ~= 'common' then return false end
   local q = type(spec.quantity) == 'table' and spec.quantity or {}
   if not (type(q.min) == 'number' and q.min >= 1) then return false end
   if q.max_unique ~= nil then return false end
   return true
end

function CELL.stock()
   local out = { ok_n = 0, err = '', merchants = 0, targets = 0, certain = 0, certain_stocked = 0, orig = 0,
                 nonorig_stocked = 0, uncertain = 0, uncertain_stocked = 0, delivered_delta = 0, rows = '' }
   local m, v355 = V648(), V355()
   local d0 = m.counters.delivered
   local ok, err = pcall(function()
      local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
      assert(rawget(Shop, '_sperf_v355') == true and type(Shop._sperf_old_item_matches) == 'function', 'V-355 seam not installed')
      local all = rawget(_G, 'stonehearth_ace') and rawget(stonehearth_ace.mercantile, '_all_merchants')
      assert(type(all) == 'table', 'no merchant data')
      local specific = stonehearth.catalog:get_shop_specific_buyable_items()
      local keys = {}
      for key, data in pairs(all) do
         local inv = type(data) == 'table' and type(data.shop_info) == 'table' and data.shop_info.inventory
         local named = false
         for _, spec in pairs(type(inv) == 'table' and inv.entries or {}) do
            for _, item in ipairs(spec.items or {}) do
               if m.ALIASES[item] then named = true end
            end
         end
         if named then keys[#keys + 1] = key end
      end
      table.sort(keys)
      local rows = {}
      for _, key in ipairs(keys) do
         local data = all[key]
         local options = radiant.shallow_copy(data.shop_info.inventory)
         options.merchant_options = data.shoptions or {}
         m._cell_active = true
         v355._cell_active = true
         local cok, shop = pcall(function() return stonehearth.shop:create_shop('player_1', 'aoc v648 cell', options) end)
         m._cell_active = false
         v355._cell_active = false
         assert(cok and shop, 'create_shop ' .. key .. ': ' .. tostring(shop))
         out.merchants = out.merchants + 1
         local stocked = {}
         for _, e in pairs(shop._sv.shop_inventory or {}) do
            if type(e) == 'table' and e.uri then stocked[e.uri] = true end
         end
         -- every alias target named by this shop, judged against its naming entries
         local seen = {}
         for _, spec in pairs(options.entries or {}) do
            for _, item in ipairs(spec.items or {}) do
               local dst = m.ALIASES[item]
               if dst and not seen[dst] then
                  seen[dst] = true
                  out.targets = out.targets + 1
                  local desc = stonehearth.catalog:get_catalog_data(dst)
                  local orig, live_cert = false, false
                  for _, s2 in pairs(options.entries) do
                     shop._sperf_uri_cache = nil
                     if Shop._sperf_old_item_matches(shop, s2, dst, desc or {}, specific[dst] ~= nil) then orig = true end
                  end
                  for _, s2 in pairs(options.entries) do
                     local names = false
                     for _, it in ipairs(s2.items or {}) do if m.ALIASES[it] == dst then names = true end end
                     if names then
                        m._cell_active = true
                        local lm = Shop._item_matches_inventory_spec(shop, s2, dst, desc or {}, specific[dst] ~= nil)
                        m._cell_active = false
                        if certain(desc, s2, specific[dst], lm == true) then live_cert = true end
                     end
                  end
                  local cls
                  if orig then
                     cls = 'orig'
                     out.orig = out.orig + 1
                  elseif live_cert then
                     cls = 'certain'
                     out.certain = out.certain + 1
                     if stocked[dst] then out.certain_stocked = out.certain_stocked + 1 end
                  else
                     cls = 'uncertain'
                     out.uncertain = out.uncertain + 1
                     if stocked[dst] then out.uncertain_stocked = out.uncertain_stocked + 1 end
                  end
                  if not orig and stocked[dst] then out.nonorig_stocked = out.nonorig_stocked + 1 end
                  rows[#rows + 1] = string.format('%s:%s=%s/%s', key, dst, cls, stocked[dst] and 'stocked' or 'absent')
               end
            end
         end
         pcall(function() stonehearth.shop:destroy_shop(shop) end)
      end
      out.rows = table.concat(rows, ' ')
      out.ok_n = 1
   end)
   m._cell_active = false
   v355._cell_active = false
   if not ok then out.err = tostring(err) end
   out.delivered_delta = m.counters.delivered - d0
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'probe' then return CELL.probe() end
   if cmd == 'stock' then return CELL.stock() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8b31d8dd
