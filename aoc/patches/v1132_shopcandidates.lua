--[[
   V-1132 A shop is stocked from the items that can match each inventory entry, not from the whole catalog once per
   entry (gate v1132_fix, default on; kill switch mods.aoc.v1132_fix=false; server; ACE only; needs V-355; MP: ACE).

   Cost. A merchant arrives almost every game day (PlayerMercantile:_spawn_merchant ->
   MerchantComponent:set_merchant_data -> ShopService:create_shop -> stock_shop). ACE's stock_shop
   (ace_shop.lua:94-278) walks every buyable catalog item for EVERY inventory entry of the shop (:124-141) and asks
   _get_item_quantity_to_add -> _item_matches_inventory_spec for each: 154 shop files average 6.1 entries (up to 22),
   so one arrival is about 30 000 checks of which a few dozen match, all in one game loop. The server profile of
   2026-11-14 shows the arrival as one long loop (shop stocking 88 % of it).

   Fix. A pinned replica of stock_shop in which only the candidate loop differs. Once per session the buyable table is
   read into an index: its keys in pairs() order, and for each key its canonical path and its catalog category. For an
   entry the candidates are the positions whose path one of the entry's `items` converts to, plus the positions whose
   category one of the entry's `items_matching` filters names. ACE's own _get_item_quantity_to_add (and through it the
   matcher, V-355's replica) is then called for those candidates only, in ascending position, i.e. in the order the
   shipped loop reaches them. An item outside the candidates cannot match (the matcher needs an equal path or a filter
   whose category test passes), and for a non-match the shipped body does nothing: no quantity, no RNG draw. So the
   same items get the same RNG draws in the same order and the shop is the one ACE would have stocked.
   An entry whose candidates cannot be bounded runs the shipped loop: a filter without a category (any sellable item
   may pass), an unexpected shape, an `items` conversion that throws.

   Guards, each time a shop is stocked: the buyable table is the indexed one with the same keys in the same order
   (one pass over the keys, no calls; otherwise the index is rebuilt), and the matcher, _get_item_quantity_to_add,
   the shop service's inventory_filter_fn and _item_in_category_filter are the functions pinned at install (span and
   body hash). Anything else: ACE's stock_shop through V-355 as before. The replica runs inside V-355's own
   stock_shop wrapper (its conversion memo, depth state and receipt are untouched): for the call the shop instance
   carries the replica in the slot the wrapper reads its body from.
   v1132_verify (default off; cells): every entry is also judged the shipped way, by the matcher over the whole
   table, and the two orders of matching positions must be equal; a difference is counted and that entry runs the
   shipped loop.
   Receipt: one bounded `V1132 DELIVERED #1` after the first real (non-cell) stocking that used candidates.
]]

local MPGate = require 'lib.mp_gate'

local V1132 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1132'))
local _installed, _active = false, false
local _c = { stocks = 0, fast_entries = 0, full_entries = 0, candidates = 0, catalog_checks_saved = 0, index_builds = 0,
             index_stale = 0, index_fail = 0, guard_fail = 0, verify_entries = 0, verify_bad = 0, mp = 0, cell_stocks = 0,
             delivered = 0 }
V1132.counters = _c
V1132._cell_active = false
V1132._verify = false

local PINS = {
   quantity = { 'ace_shop.lua', 25, 46, 'a612996b:954' },
   filter = { 'shop_service.lua', 96, 106, '30cb5b09:335' },
   category = { 'shop_service.lua', 108, 122, 'b959eda6:503' },
}
V1132.PINS = PINS

local NO_PATH = {}   -- index key of the items whose uri converts to nil
local _idx = nil     -- { table, order, n, by_path, by_category }
local _live = {}     -- the functions the candidate rule was proven against, recorded at install
local _dep = {}      -- ACE's own upvalues of stock_shop, resolved at install: rng, WeightedSet, mercantile constants
V1132._live = _live

-- ---- index ---------------------------------------------------------------------------------------------------------

function V1132._build_index(self, all_specific)
   local V355 = require 'patches.v355_shop_uri'
   local order, by_path, by_category, n = {}, {}, {}, 0
   for uri in pairs(all_specific) do
      n = n + 1
      order[n] = uri
      local description = stonehearth.catalog:get_catalog_data(uri)
      assert(type(description) == 'table' and type(description.sell_cost) == 'number', 'no catalog data or cost')
      -- Only what the shipped loop hands to the matcher (:129, sell_cost > 0) is converted and listed. The native
      -- converter probes the filesystem the first time it sees a uri (V-801 warms exactly this set ahead of the first
      -- merchant); converting the rest as well made the session's first arrival 140 ms instead of 50-70 (2026-11-14).
      if description.sell_cost > 0 then
         local path = V355._canon(self, uri)
         local key
         if path == nil then key = NO_PATH else assert(type(path) == 'string', 'path type'); key = path end
         local l = by_path[key]
         if not l then l = {}; by_path[key] = l end
         l[#l + 1] = n
         local category = description.category or 'none'   -- shop_service.lua:113
         local lc = by_category[category]
         if not lc then lc = {}; by_category[category] = lc end
         lc[#lc + 1] = n
      end
   end
   return { table = all_specific, order = order, n = n, by_path = by_path, by_category = by_category }
end

-- the index of this buyable table, built or rebuilt when the table or the order of its keys is not the indexed one
function V1132._index_for(self, all_specific)
   local idx = _idx
   if idx and rawequal(idx.table, all_specific) then
      local i, order, same = 0, idx.order, true
      for uri in pairs(all_specific) do
         i = i + 1
         if order[i] ~= uri then same = false; break end
      end
      if same and i == idx.n then return idx end
      _c.index_stale = _c.index_stale + 1
   end
   _idx = nil
   local ok, built = pcall(V1132._build_index, self, all_specific)
   if ok and type(built) == 'table' then
      _idx = built
      _c.index_builds = _c.index_builds + 1
      return built
   end
   _c.index_fail = _c.index_fail + 1
   return nil
end

-- ascending positions that can match the entry, or nil when they cannot be bounded (the shipped loop then runs)
function V1132._candidates(self, idx, inventory_spec)
   local V355 = require 'patches.v355_shop_uri'
   if type(inventory_spec) ~= 'table' then return nil end
   local mark, list, n = {}, {}, 0
   local function add(l)
      if l then
         for k = 1, #l do
            local p = l[k]
            if not mark[p] then mark[p] = true; n = n + 1; list[n] = p end
         end
      end
   end
   local items = inventory_spec.items
   if items then
      if type(items) ~= 'table' then return nil end
      for _, sellable_uri in ipairs(items) do
         local ok, path = pcall(V355._canon, self, sellable_uri)
         if not ok then return nil end
         if path == nil then add(idx.by_path[NO_PATH])
         elseif type(path) == 'string' then add(idx.by_path[path])
         else return nil end
      end
   end
   local filters = inventory_spec.items_matching
   if filters then
      if type(filters) ~= 'table' then return nil end
      for _, filter in pairs(filters) do
         if type(filter) ~= 'table' then return nil end
         local categories = filter.category
         if not categories then return nil end          -- shop_service.lua:109: no category passes every item
         if type(categories) ~= 'table' then return nil end
         for _, category in pairs(categories) do
            add(idx.by_category[category])
         end
      end
   end
   table.sort(list)
   return list
end

-- v1132_verify: the positions the shipped loop would have passed to the quantity draw, in its order, against the
-- candidates that pass the same test. The matcher is pure; no RNG is drawn here.
function V1132._verify_entry(self, idx, inventory_spec, cand, all_sellable_items)
   _c.verify_entries = _c.verify_entries + 1
   local order = idx.order
   local function passes(p)
      local uri = order[p]
      local description = stonehearth.catalog:get_catalog_data(uri)
      return description.sell_cost > 0 and self:_item_matches_inventory_spec(inventory_spec, uri, description, all_sellable_items[uri]) == true
   end
   local truth, got = {}, {}
   for p = 1, idx.n do if passes(p) then truth[#truth + 1] = p end end
   for k = 1, #cand do if passes(cand[k]) then got[#got + 1] = cand[k] end end
   if #truth ~= #got then return false end
   for k = 1, #truth do if truth[k] ~= got[k] then return false end end
   return true
end

-- ---- REPLICA of ACE AceShop:stock_shop (ace_shop.lua:94-278, body 6aba12a9:7235, pinned by V-355) --------------------
-- Verbatim except the candidate loop of :127-141 (marked V-1132) and the upvalues, which are ACE's own objects.
function V1132._replica(self)
   local rng, WeightedSet, mercantile_constants = _dep.rng, _dep.WeightedSet, _dep.mercantile_constants
   -- we've changed bought items to spawn directly to the player so we don't need the escrow; go ahead and destroy it
   if radiant.entities.exists(self._sv.escrow_entity) then
      radiant.entities.destroy_entity(self._sv.escrow_entity)
   end
   self._sv.escrow_entity = nil

   -- get a table of all the items which can appear in a shop
   local rarity_weights = mercantile_constants.RARITY_WEIGHTS
   local rarity_weights_override = {}
   local all_sellable_items = stonehearth.catalog:get_shop_buyable_items()
   local all_specific_sellable_items = stonehearth.catalog:get_shop_specific_buyable_items()

   self._sv.shop_inventory = {}
   self._sv.wanted_items = {}

   local shop_sold_items = {}
   local persistence_items = {}

   local options = self._sv.options
   local merchant_options = options.merchant_options
   if merchant_options then
      if merchant_options.rarity_weights then
         rarity_weights_override = merchant_options.rarity_weights
      end
   end

   -- V-1132: the index of the buyable table (nil: every entry runs the shipped loop)
   local idx = V1132._index_for(self, all_specific_sellable_items)
   local used, entries, checked = 0, 0, 0

   -- go through separately for each shop inventory entry and find items to add
   -- this way we can also limit the number of unique items for a particular entry
   -- and another entry could separately add some of the same items without getting cut off
   for _, inventory_spec in pairs(options.entries) do
      local entry_items = {}

      -- V-1132 BEGIN: the candidates of this entry instead of every buyable item
      entries = entries + 1
      local cand = idx and V1132._candidates(self, idx, inventory_spec) or nil
      if cand and V1132._verify and not V1132._verify_entry(self, idx, inventory_spec, cand, all_sellable_items) then
         _c.verify_bad = _c.verify_bad + 1
         cand = nil
      end
      if cand then
         _c.fast_entries = _c.fast_entries + 1
         _c.candidates = _c.candidates + #cand
         _c.catalog_checks_saved = _c.catalog_checks_saved + (idx.n - #cand)
         used = used + 1
         checked = checked + #cand
         local order = idx.order
         for k = 1, #cand do
            local uri = order[cand[k]]
            local entity_description = stonehearth.catalog:get_catalog_data(uri)
            if entity_description.sell_cost > 0 then
               local quantity = self:_get_item_quantity_to_add(uri, entity_description, inventory_spec, all_sellable_items[uri])
               if quantity then
                  table.insert(entry_items, {
                     uri = uri,
                     entry = inventory_spec,
                     quantity = quantity,
                     description = entity_description,
                     rarity = entity_description.rarity or 'common'
                  })
               end
            end
         end
      else
         _c.full_entries = _c.full_entries + 1
         for uri, _ in pairs(all_specific_sellable_items) do
            local entity_description = stonehearth.catalog:get_catalog_data(uri)
            if entity_description.sell_cost > 0 then
               local quantity = self:_get_item_quantity_to_add(uri, entity_description, inventory_spec, all_sellable_items[uri])
               if quantity then
                  table.insert(entry_items, {
                     uri = uri,
                     entry = inventory_spec,
                     quantity = quantity,
                     description = entity_description,
                     rarity = entity_description.rarity or 'common'
                  })
               end
            end
         end
      end
      -- V-1132 END

      -- check if there's a max_unique setting for this entry's quantity
      local max_unique = inventory_spec.quantity.max_unique
      if max_unique and max_unique < #entry_items then
         -- randomly limit the number of different items to this amount
         local set = WeightedSet(rng)
         for _, item in ipairs(entry_items) do
            set:add(item, rarity_weights_override[item.rarity] or rarity_weights[item.rarity])
         end

         local limited_items = {}
         while #limited_items < max_unique do
            local item = set:choose_random()
            set:remove(item)
            table.insert(limited_items, item)
         end
         entry_items = limited_items
      end

      -- finally add the resulting items to the shop
      for _, item in ipairs(entry_items) do
         self:_add_entity_to_shop_sold_items(shop_sold_items, item)
      end
   end

   for rarity, entities in pairs(shop_sold_items) do
      local rarity_weight = math.ceil(rarity_weights_override[rarity] or rarity_weights[rarity])
      for uri, shop_item_data in pairs(entities) do
         -- for each item, have a chance to include it based on its rarity
         local chance = rng:get_int(1, rarity_weights_override.common or rarity_weights.common)
         if chance <= rarity_weight then
            local shop_item_description = shop_item_data.entity_description
            local quantity = shop_item_data.shop_data.quantity
            local cost_multiplier = 1
            if shop_item_data.shop_data.entry.price_multiplier then
               cost_multiplier = shop_item_data.shop_data.entry.price_multiplier
            elseif options.overall_price_multiplier then
               cost_multiplier = options.overall_price_multiplier
            end

            local cost = shop_item_description.sell_cost * cost_multiplier

            -- Add it to the shop inventory
            local fine_chance = shop_item_data.shop_data.entry.fine_item_chance or stonehearth.constants.shop.DEFAULT_FINE_ITEM_CHANCE
            local fine_quantity = 0
            if fine_chance > 0 then
               if fine_chance == 1 then
                  fine_quantity = quantity
               else
                  for i = 1, quantity do
                     if fine_chance > rng:get_real(0, 1) then
                        fine_quantity = fine_quantity + 1
                     end
                  end
               end
            end
            if fine_quantity > 0 then
               self:_add_item_to_inventory(uri, shop_item_description, cost, 2, fine_quantity)
            end
            if fine_quantity < quantity then
               self:_add_item_to_inventory(uri, shop_item_description, cost, 1, quantity - fine_quantity)
            end
         end
      end
   end

   -- reorganized so that wanted items are added last
   -- and can exclude any that are now found in the shop's inventory
   if merchant_options then
      if merchant_options.persistence_data then
         -- if a persistence job was defined, try to find an appropriate match
         -- add some of the recent crafts from that crafter to the shop, and set the town name, crafter name, and description
         self._sv.description = 'i18n(stonehearth_ace:ui.game.bulletin.shop.persistence.crafter_description)'
         self._sv.description_i18n_data = {
            crafter_name = merchant_options.persistence_data.name,
            town_name = merchant_options.persistence_data.town.town_name,
         }

         -- randomly select one of their best crafts
         local best_crafts = merchant_options.persistence_data.best_crafts
         if #best_crafts > 0 then
            local craft_entry = self:_get_sellable_item(all_specific_sellable_items, best_crafts)
            if craft_entry then
               -- the idea is that the crafter made a bunch of lower quality versions of this item
               -- while trying to make this high quality one; so they're selling the single high quality one
               -- along with all the lower quality ones they made along the way
               local entity_description = stonehearth.catalog:get_catalog_data(craft_entry.uri)
               if entity_description.sell_cost > 0 then
                  local cost = entity_description.sell_cost * mercantile_constants.PERSISTENCE_ITEM_PRICE_FACTOR
                  local quality_counts = mercantile_constants.PERSISTENCE_ITEM_QUALITY_COUNTS

                  self:_add_item_to_inventory(craft_entry.uri, entity_description, cost, craft_entry.quality, 1)

                  for quality = 1, math.min(craft_entry.quality - 1, #quality_counts) do
                     self:_add_item_to_inventory(craft_entry.uri, entity_description, cost, quality, quality_counts[quality])
                  end
               end
            end
         end
      end

      if merchant_options.wanted_items then
         local wanted_items = {}
         local maybe_wanted_items = {}
         for _, item in ipairs(merchant_options.wanted_items) do
            -- copy the entries because we'll want to modify the quantity
            -- check if this item isn't already in the shop's inventory
            if (item.uri and all_specific_sellable_items[item.uri] and not self:_is_selling_item(item.uri)) or
                  (item.material and not self:_is_selling_material(item.material)) then
               if not item.chance then
                  table.insert(wanted_items, item)
               elseif rng:get_real(0, 1) < item.chance then
                  table.insert(maybe_wanted_items, item)
               end
            end
         end

         while #maybe_wanted_items > 0 and (not merchant_options.max_wanted_items or #wanted_items < merchant_options.max_wanted_items) do
            table.insert(wanted_items, table.remove(maybe_wanted_items, rng:get_int(1, #maybe_wanted_items)))
         end

         local def_price_factor = mercantile_constants.DEFAULT_WANTED_ITEM_PRICE_FACTOR
         for _, item in ipairs(wanted_items) do
            table.insert(self._sv.wanted_items,
               {
                  material = item.material,
                  uri = item.uri,
                  price_factor = item.price_factor or def_price_factor,
                  max_quantity = item.max_quantity,
                  quantity = 0,
               })
         end
      end
   end

   self.__saved_variables:mark_changed()

   -- V-1132: receipt, after the shop is complete
   if used > 0 then
      if V1132._cell_active then
         _c.cell_stocks = _c.cell_stocks + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         pcall(function()
            log:always('V1132 DELIVERED #1 a shop was stocked from the items that can match its entries (%d of %d entries; %d items checked instead of %d)',
               used, entries, checked, used * (idx and idx.n or 0))
         end)
      end
   end
end
-- REPLICA END

-- ---- seam ------------------------------------------------------------------------------------------------------------

local function _guards(self, Shop)
   return self._item_matches_inventory_spec == _live.matcher
      and self._get_item_quantity_to_add == _live.quantity
      and rawequal(rawget(Shop, '_sperf_old_stock_shop'), _live.ace_stock)
      and stonehearth.shop.inventory_filter_fn == _live.filter
      and stonehearth.shop._item_in_category_filter == _live.category
end

function V1132._wrap(Shop, v355_stock)
   return function(self, ...)
      if not _active then
         return v355_stock(self, ...)
      end
      if MPGate.latched_for('v1132_fix') then
         _c.mp = _c.mp + 1
         return v355_stock(self, ...)
      end
      -- a nested stocking, or a slot some other owner filled, keeps ACE's body
      if (self._sperf_stock_depth or 0) > 0 or rawget(self, '_sperf_old_stock_shop') ~= nil then
         return v355_stock(self, ...)
      end
      if not _guards(self, Shop) then
         _c.guard_fail = _c.guard_fail + 1
         return v355_stock(self, ...)
      end
      _c.stocks = _c.stocks + 1
      -- V-355's wrapper reads its body from this slot through the instance: for this call it is the replica
      rawset(self, '_sperf_old_stock_shop', V1132._replica)
      local res = { pcall(v355_stock, self, ...) }
      rawset(self, '_sperf_old_stock_shop', nil)
      if not res[1] then
         error(res[2], 0)
      end
      return unpack(res, 2, table.maxn(res))
   end
end

local function _pin(fn, name)
   local V355 = require 'patches.v355_shop_uri'
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.short_src):gsub('\\', '/')
   local base = (src:match('([^/]+)%.lua$') or src) .. '.lua'
   assert(base == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V355.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _from(fn, file)
   local src = tostring(debug.getinfo(fn, 'S').source):gsub('\\', '/')
   return src:sub(-#file) == file
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local V355 = require 'patches.v355_shop_uri'
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   assert(type(Shop) == 'table' and rawget(Shop, '_sperf_v355') == true, 'V-355 seam not installed (v355_fix)')
   assert(rawget(Shop, '_aoc_v1132') == nil, 'already patched')
   local v355_stock, matcher, ace_stock = rawget(Shop, 'stock_shop'), rawget(Shop, '_item_matches_inventory_spec'), rawget(Shop, '_sperf_old_stock_shop')
   assert(type(v355_stock) == 'function' and _from(v355_stock, 'patches/v355_shop_uri.lua'), 'stock_shop is not V-355\'s wrapper')
   assert(type(matcher) == 'function' and _from(matcher, 'patches/v355_shop_uri.lua'), 'the matcher is not V-355\'s replica')
   V355._pin(ace_stock, 'stock_shop')   -- the body the replica was written from
   _pin(Shop._get_item_quantity_to_add, 'quantity')
   local service = stonehearth.shop
   assert(type(service) == 'table', 'shop service missing')
   _pin(service.inventory_filter_fn, 'filter')
   _pin(service._item_in_category_filter, 'category')
   local K = radiant.mods.require('stonehearth.constants')
   assert(type(K) == 'table' and type(K.mercantile) == 'table' and type(K.mercantile.RARITY_WEIGHTS) == 'table', 'mercantile constants missing')
   local WS = radiant.mods.require('stonehearth.lib.algorithms.weighted_set')
   assert(WS ~= nil, 'WeightedSet missing')
   _dep.rng, _dep.WeightedSet, _dep.mercantile_constants = _radiant.math.get_default_rng(), WS, K.mercantile
   _live.matcher, _live.quantity, _live.ace_stock = matcher, Shop._get_item_quantity_to_add, ace_stock
   _live.filter, _live.category = service.inventory_filter_fn, service._item_in_category_filter
   rawset(Shop, '_aoc_v1132', true)
   rawset(Shop, 'stock_shop', V1132._wrap(Shop, v355_stock))
end

function V1132.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1132_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1132_fix', true) == false then
      log:always('PATCH v1132_fix SKIPPED (kill switch mods.aoc.v1132_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1132_fix SKIPPED (ACE not present)')
      return
   end
   V1132._verify = radiant.util.get_config('v1132_verify', false) == true
   local ok, err = pcall(_install)
   if ok then
      _active = true
      pcall(function() require('lib.perf_counters').register('v1132', _c) end)
   end
   log:always('PATCH v1132_fix %s', ok and ('INSTALLED (a shop is stocked from the items that can match each entry instead of the whole catalog per entry; verify ' .. tostring(V1132._verify) .. '; MP keeps ACE)')
      or ('SKIPPED err=' .. tostring(err)))
end

V1132._set_active = function(on) _active = on == true end
V1132._reset_index = function() _idx = nil end

return V1132
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7f86635b
