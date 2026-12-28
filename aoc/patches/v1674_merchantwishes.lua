--[[
   V-1674 A merchant's wish that names nothing (gate v1674_fix, default on; kill switch mods.aoc.v1674_fix=false; server,
   and the client's catalog; MPGate first; ACE only).

   ACE's merchants pay more for the things they look for, and the shop window lists those wishes with a picture
   (ace_shop.lua:243-273, shop_bulletin_dialog.js:262-320). A wish is an item's name or a kind of material, and the window
   leaves out a kind it has no name for. Eighteen wishes in the shipped data (data/mercantile/merchants) name nothing:
     - six give an item's name as if it were a kind (the sapling pot of the three lumber merchants, the water planter of the
       three fishers). Nothing is of that kind, so the wish is neither shown nor paid;
     - twelve look for "raw_food vegetable leafy", "savory" or "hearty" (general goods, two holiday merchants), where every
       other wish and ACE's own list of names has "food_container raw_food vegetable ...". They do pay two to three and a
       half times the price, but the player is never told.
   Each of them still takes one of the merchant's four to six wishes.

   Fix: when the merchants are read, those five spellings are written as the rest of ACE's data writes them. Every leafy,
   savory and hearty vegetable in ACE is a food container, so what they pay for stays the same.

   Addendum 2026-12-27: wishes nobody could meet. Four wishes (Iskender's caravan, a general goods merchant) name
   refined:unfired_pottery, which does not exist; the ware is refined:unfired_clay. And the wares in WARES are asked for by
   name and shown in the window, but marked "sellable": false, so they are never in the player's list of things to sell.
   ACE has a mark for this, "sellable_only_if_wanted" (hearthbud and its flakes carry it): the ware is offered to the
   merchant who asks for it and to nobody else. The five get it, in three places that each keep their own copy: the
   ware's data (ace_sellable_item_tracker.lua:18), the server's catalog and the client's, which the shop window reads
   (shop_bulletin_dialog.js:224). A ware that ACE makes sellable by itself is left alone.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1674'))
local PATH = 'stonehearth_ace.services.server.mercantile.mercantile_service'
local _installed = false
local _c = { mended = 0, faults = 0, delivered = 0, wares = 0 }
V.counters = _c

V.WISHES = {
   ['stonehearth_ace:planters:pot:sapling'] = { uri = 'stonehearth_ace:planters:pot:sapling' },
   ['stonehearth_ace:planters:water'] = { uri = 'stonehearth_ace:planters:water' },
   ['raw_food vegetable leafy'] = { material = 'food_container raw_food vegetable leafy' },
   ['raw_food vegetable savory'] = { material = 'food_container raw_food vegetable savory' },
   ['raw_food vegetable hearty'] = { material = 'food_container raw_food vegetable hearty' },
}

V.NAMES = { ['stonehearth_ace:refined:unfired_pottery'] = 'stonehearth_ace:refined:unfired_clay' }

-- asked for by name in ACE's merchant data, and not for sale to anybody
V.WARES = {
   'stonehearth_ace:refined:unfired_clay', 'stonehearth_ace:refined:molded_clay',
   'stonehearth_ace:refined:unfired_porcelain', 'stonehearth_ace:refined:molded_porcelain',
   'stonehearth_ace:resources:candledark:soulfire',
}

-- marks the wares that still need it in the data get_data answers with; returns how many
function V._mark(get_data)
   local n = 0
   for _, uri in ipairs(V.WARES) do
      local worth = get_data(uri)
      local info = worth and worth.shop_info
      if info and not info.sellable and not info.sellable_only_if_wanted then
         info.sellable_only_if_wanted = true
         n = n + 1
      end
   end
   return n
end

-- the same mark in a catalog, for the wares whose data carries it
function V._mark_catalog(catalog, get_data)
   local n = 0
   for _, uri in ipairs(V.WARES) do
      local entry, worth = catalog[uri], get_data(uri)
      local info = worth and worth.shop_info
      if entry and info and not info.sellable and not entry.sellable_only_if_wanted then
         entry.sellable_only_if_wanted = true
         n = n + 1
      end
   end
   return n
end

local function net_worth(uri) return radiant.entities.get_entity_data(uri, 'stonehearth:net_worth') end

-- merchants: the service's own deep copies, never the shared data files
function V._mend(merchants)
   local n = 0
   for _, merchant in pairs(merchants or {}) do
      local options = merchant.shoptions
      for _, wish in ipairs(options and options.wanted_items or {}) do
         local right = not wish.uri and wish.material and V.WISHES[wish.material]
         if right then
            wish.uri, wish.material = right.uri, right.material
            n = n + 1
         elseif wish.uri and V.NAMES[wish.uri] then
            wish.uri = V.NAMES[wish.uri]
            n = n + 1
         end
      end
   end
   _c.mended = _c.mended + n
   if n > 0 and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1674 DELIVERED #1 merchants\' wishes that named nothing: %d corrected', n)
   end
   return n
end

local function mend(service)
   if MPGate.latched() then return end
   local ok = pcall(function()
      V._mend(service._all_merchants)
      _c.wares = _c.wares + V._mark(net_worth)
      V._mark_catalog(stonehearth.catalog:get_catalog(), net_worth)
   end)
   if not ok then _c.faults = _c.faults + 1 end
end

function V._install(Service, live)
   local orig = Service._load_merchant_data
   assert(type(orig) == 'function' and rawget(Service, '_aoc_v1674') == nil, '_load_merchant_data missing or already patched')
   Service._aoc_v1674 = true
   Service._load_merchant_data = function(self, ...)
      orig(self, ...)
      mend(self)
   end
   if live and live._all_merchants then mend(live) end   -- a loaded town has read its merchants already
end

-- the window's own catalog, before the window first reads it
local function install_client()
   if radiant.util.get_config('v1674_fix', true) == false then
      log:always('PATCH v1674_client SKIPPED (kill switch mods.aoc.v1674_fix=false)')
      return
   end
   local ok, r = pcall(function()
      return V._mark_catalog(assert(stonehearth.catalog_client._sv.catalog, 'no catalog'), net_worth)
   end)
   log:always('PATCH v1674_client %s', ok and string.format('INSTALLED (%d wares are for sale to the merchant who asks for them)', r)
      or ('SKIPPED err=' .. tostring(r)))
end

function V.install(ctx)
   if _installed then return end
   _installed = true
   if ctx ~= 'server' then return install_client() end
   if radiant.util.get_config('v1674_fix', true) == false then
      log:always('PATCH v1674_fix SKIPPED (kill switch mods.aoc.v1674_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local ace = rawget(_G, 'stonehearth_ace')
      V._install(radiant.mods.require(PATH), ace and ace.mercantile)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1674', _c) end) end
   log:always('PATCH v1674_fix %s', ok and 'INSTALLED (merchants\' wishes that named nothing are corrected)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fb053c8e
