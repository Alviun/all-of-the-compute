
local V239 = {}

local _installed = false
local _c = { forms_skipped = 0, v245_early = 0 }
V239.counters = _c

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _get_entity_forms()
   local ef = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   assert(type(ef) == 'table' and type(ef.get_uris) == 'function'
      and type(ef.get_forms) == 'function', 'entity_forms_lib-form okänd')
   return ef
end

local function _install_v239()
   local RT = radiant.mods.require('stonehearth.services.server.inventory.restocked_item_tracker')
   assert(type(RT) == 'table', 'RestockedItemTracker saknas')
   _guard(RT.add_entity_to_tracking_data, 'restocked_item_tracker', 21, 43,
      'add_entity_to_tracking_data')
   V239._stock_add = RT.add_entity_to_tracking_data
   local entity_forms = _get_entity_forms()

   RT.add_entity_to_tracking_data = function(self, entity, tracking_data)
      if not tracking_data then
         -- Create tracking data for the first object of this type.
         local entity_uri, _ = entity_forms.get_uris(entity)
         _c.forms_skipped = _c.forms_skipped + 1

         tracking_data = {
            uri = entity_uri,
            count = 0,
            items = {},
         }
      end

      local id = entity:get_id()
      if not tracking_data.items[id] then
         tracking_data.count = tracking_data.count + 1
         tracking_data.items[id] = entity
      end
      return tracking_data
   end
end

local function _install_v245()
   assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE absent')
   local ST = radiant.mods.require('stonehearth.services.server.shop.sellable_item_tracker')
   assert(type(ST) == 'table', 'SellableItemTracker saknas')
   _guard(ST.create_key_for_entity, 'ace_sellable_item_tracker', 9, 34,
      'create_key_for_entity')
   V239._stock_key = ST.create_key_for_entity
   local entity_forms = _get_entity_forms()

   ST.create_key_for_entity = function(self, entity, storage)
      assert(entity:is_valid(), 'entity is not valid.')

      if not storage then
         _c.v245_early = _c.v245_early + 1
         return nil
      end

      local entity_uri, _ = entity_forms.get_uris(entity)

      local sellable

      -- Determine whether the item is sellable.
      local net_worth = radiant.entities.get_entity_data(entity_uri, 'stonehearth:net_worth')
      if net_worth and net_worth.shop_info and (net_worth.shop_info.sellable or net_worth.shop_info.sellable_only_if_wanted) then
         sellable = true
      end

      -- Use the URI as the key for sellable items in public or escrow storage.
      if sellable and storage and not storage:get_component('stonehearth_ace:consumer') then
         local storage_component = storage:get_component('stonehearth:storage')
         if storage_component and storage_component:allow_item_removal() and
               (storage_component:is_public() or storage_component:get_type() == 'escrow') then
            return entity_uri
         end
      end

      -- Other items do not receive a tracking key.
      return nil
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v239 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V239COUNTERS %s forms_skipped=%d v245_early=%d',
         finished and 'FINAL' or 'SUMMARY', _c.forms_skipped, _c.v245_early)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_entity(id, uri)
   return { get_id = function() return id end,
            get_uri = function() return uri end,
            is_valid = function() return true end,
            get_component = function() return nil end }
end

local function _td_digest(td)
   if td == nil then
      return 'nil'
   end
   local ids = {}
   for id in pairs(td.items) do ids[#ids + 1] = id end
   table.sort(ids)
   return string.format('uri=%s count=%d items=%s',
      tostring(td.uri), td.count, table.concat(ids, ','))
end

local function _run_cell(k)
   local entity_forms = _get_entity_forms()
   local saved_uris, saved_forms = entity_forms.get_uris, entity_forms.get_forms
   local saved_ged = radiant.entities.get_entity_data
   local n = { uris = 0, forms = 0, ged = 0 }
   local canned_net_worth = nil
   local ok, err = pcall(function()
      entity_forms.get_uris = function(e)
         n.uris = n.uris + 1
         return e:get_uri(), nil
      end
      entity_forms.get_forms = function(e)
         n.forms = n.forms + 1
         return nil, nil
      end
      radiant.entities.get_entity_data = function(uri, key)
         n.ged = n.ged + 1
         return canned_net_worth
      end

      -- ==== V-239 ==========================================================
      if V239._stock_add then
         local RT = radiant.mods.require('stonehearth.services.server.inventory.restocked_item_tracker')
         local stock = V239._stock_add
         local eA, eB = _mk_entity(11, 'aoc:test:item'), _mk_entity(12, 'aoc:test:item')

         -- LEG 1: preserve first-key, add, and deduplication behavior.
         local tdS = stock(RT, eA, nil)
         tdS = stock(RT, eB, tdS)
         tdS = stock(RT, eB, tdS)
         local tdP = RT:add_entity_to_tracking_data(eA, nil)
         tdP = RT:add_entity_to_tracking_data(eB, tdP)
         tdP = RT:add_entity_to_tracking_data(eB, tdP)
         k.add_parity = (_td_digest(tdS) == _td_digest(tdP)) and 1 or 0

         n.forms = 0
         RT:add_entity_to_tracking_data(eA, nil)
         local fix_first = n.forms
         n.forms = 0
         stock(RT, eA, nil)
         local stock_first = n.forms
         n.forms = 0
         RT:add_entity_to_tracking_data(eB, tdP)
         stock(RT, eB, tdS)
         k.forms_count = (fix_first == 0 and stock_first == 1 and n.forms == 0) and 1 or 0
      end

      -- ==== V-245 ==========================================================
      if V239._stock_key then
         local ST = radiant.mods.require('stonehearth.services.server.shop.sellable_item_tracker')
         local stock = V239._stock_key
         local e = _mk_entity(21, 'aoc:test:sellable')
         canned_net_worth = { shop_info = { sellable = true } }

         n.uris = 0
         n.ged = 0
         local r_fix = ST:create_key_for_entity(e, nil)
         local fix_uris, fix_ged = n.uris, n.ged
         n.uris = 0
         n.ged = 0
         local r_stock = stock(ST, e, nil)
         k.early_nil = (r_fix == nil and r_stock == nil
            and fix_uris == 0 and fix_ged == 0
            and n.uris == 1 and n.ged == 1) and 1 or 0

         local function mk_storage(has_consumer, allow_removal, is_public, stype)
            return {
               get_component = function(_, name)
                  if name == 'stonehearth_ace:consumer' then
                     return has_consumer and {} or nil
                  end
                  if name == 'stonehearth:storage' then
                     return {
                        allow_item_removal = function() return allow_removal end,
                        is_public = function() return is_public end,
                        get_type = function() return stype end,
                     }
                  end
               end,
            }
         end
         local cases = {
            { st = mk_storage(false, true, true, 'public'),  nw = { shop_info = { sellable = true } } },
            { st = mk_storage(false, true, false, 'escrow'), nw = { shop_info = { sellable_only_if_wanted = true } } },
            { st = mk_storage(true, true, true, 'public'),   nw = { shop_info = { sellable = true } } },
            { st = mk_storage(false, false, true, 'public'), nw = { shop_info = { sellable = true } } },
            { st = mk_storage(false, true, false, 'private'),nw = { shop_info = { sellable = true } } },
            { st = mk_storage(false, true, true, 'public'),  nw = nil },
         }
         local parity_ok = true
         for _, case in ipairs(cases) do
            canned_net_worth = case.nw
            local a = stock(ST, e, case.st)
            local b = ST:create_key_for_entity(e, case.st)
            if a ~= b then
               parity_ok = false
            end
         end
         k.storage_parity = parity_ok and 1 or 0
      end
   end)
   entity_forms.get_uris = saved_uris
   entity_forms.get_forms = saved_forms
   radiant.entities.get_entity_data = saved_ged
   if not ok then
      error(err, 0)
   end
end

function V239.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v239'))

   if radiant.util.get_config('v239_fix', true) == true then
      local ok, err = pcall(_install_v239)
      log:always('PATCH v239_fix %s%s',
         ok and 'INSTALLED (dead root-form lookup removed)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v239_fix SKIPPED (kill switch)')
   end

   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v245_fix SKIPPED (ACE absent)')
   elseif radiant.util.get_config('v245_fix', true) == true then
      local ok, err = pcall(_install_v245)
      log:always('PATCH v245_fix %s%s',
         ok and 'INSTALLED (nil-storage early return)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v245_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v239_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v239_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v239_nonce', 'none'))
      radiant.set_realtime_timer('v239 cell start', 25000, function()
         local k = { add_parity = -1, forms_count = -1, early_nil = -1,
                     storage_parity = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V239CELL korfel: %s', tostring(errc))
         end
         log:always('V239CELL RESULT nonce=%s schema=1 add_parity=%d forms_count=%d early_nil=%d storage_parity=%d err=%d',
            nonce, k.add_parity, k.forms_count, k.early_nil, k.storage_parity, k.err)
      end)
   end
end

return V239
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d78da018
