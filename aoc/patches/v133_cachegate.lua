--[[
   V133CACHEGATE (gate v133_cachegate, DEFAULT OFF -- G-676 p3 sprint,
   frozen contract research/V133_PER_ORDER_CRAFTABLE_CACHE_SOURCE_
   CLOSURE_2026-08-28.md). Stock/ACE wipe the whole per-list
   `_craftable_orders` cache on EVERY inventory add/update/remove and
   wake every crafter (46k callbacks/12 lists in the census carrier).
   This gate narrows ONLY the cache invalidation to the orders whose
   recipe ingredients depend on the changed URI. Every stock listener,
   the exact synchronous `stonehearth:order_list_changed` wake (no
   pcall; radiant_policy_rethrow preserved), listener order and V-130's
   inventory-generation bump are unchanged. Unknown anything falls back
   to stock's full clear. Nothing touches _sv; all state is transient.

   Ownership: installs AFTER v130_wins (requires its wrapper sentinel
   and bump_inv_gen export) and refuses when v222_router owns the seam.
]]

local V133 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v133'))
local _installed = false

local _c = { events = 0, selective = 0, full_fallback = 0, cleared_ids = 0,
             kept_ids = 0, rebuilds = 0, facts_seeded = 0, facts_pruned = 0 }
V133.counters = _c
-- Resolved once at install; gates the per-event kept-scan diagnostic.
local _bench_diag = false

-- Per-list transient state (weak keys: a destroyed list drops its
-- entry with the object).
local _lists = setmetatable({}, { __mode = 'k' })
-- Per-inventory remove-facts: [inventory] = { items = {id -> uri},
--   gen = {id -> n}, refs = <active list count> }
local _facts = setmetatable({}, { __mode = 'k' })

local function _normalize_uri(uri)
   -- Identical normalization to the live has_ingredients body
   -- (ace_craft_order.lua:391-398).
   local ok, data = pcall(radiant.entities.get_component_data, uri, 'stonehearth:entity_forms')
   if ok and data and data.iconic_form then
      return data.iconic_form
   end
   return uri
end

-- Build uri -> {order_id=true} for one list. Returns nil on ANY
-- malformed order/recipe/ingredient/catalog failure (fail-open).
local function _build_index(list)
   local index = {}
   local arrays = { list._sv.orders, list._sv.secondary_orders }
   for _, arr in ipairs(arrays) do
      if type(arr) == 'table' then
         for _, order in ipairs(arr) do
            local okO, err = pcall(function()
               local order_id = order:get_id()
               local recipe = order:get_recipe()
               assert(type(recipe) == 'table' and type(recipe.ingredients) == 'table',
                  'recept/ingredienser saknas')
               for _, ing in ipairs(recipe.ingredients) do
                  if ing.uri then
                     -- URI-first branch, exactly like the live body.
                     local key = _normalize_uri(ing.uri)
                     index[key] = index[key] or {}
                     index[key][order_id] = true
                  elseif ing.material then
                     local mid = stonehearth.catalog:get_material_object(ing.material):get_id()
                     local uris = stonehearth.catalog:get_materials_to_matching_uris()[mid]
                     assert(uris ~= nil, 'materialkarta saknas: ' .. tostring(ing.material))
                     for uri in pairs(uris) do
                        index[uri] = index[uri] or {}
                        index[uri][order_id] = true
                     end
                  else
                     error('ingrediens utan uri/material')
                  end
               end
            end)
            if not okO then
               log:detail('V133 indexbygge fail-open: %s', tostring(err))
               return nil
            end
         end
      end
   end
   _c.rebuilds = _c.rebuilds + 1
   return index
end

local function _get_state(list)
   local st = _lists[list]
   if not st then
      st = { dirty = true, index = nil }
      _lists[list] = st
   end
   return st
end

local function _facts_for(list)
   local okI, inv = pcall(function()
      return stonehearth.inventory:get_inventory(list._sv._player_id)
   end)
   if not okI or not inv then return nil end
   local f = _facts[inv]
   if not f then
      f = { items = {}, gen = {}, n = 0 }
      local okS = pcall(function()
         for id, item in pairs(inv:get_all_items()) do
            if item and item.get_uri then
               f.items[id] = item:get_uri()
               f.gen[id] = 0
            end
         end
      end)
      if not okS then return nil end
      _facts[inv] = f
      _c.facts_seeded = _c.facts_seeded + 1
   end
   return f, inv
end

-- The gate body: returns the set of URIs the event touches, or nil for
-- full-clear fallback. Also maintains the remove-facts table.
local function _event_uris(list, e)
   if type(e) ~= 'table' then return nil end
   local f, inv = _facts_for(list)
   if e.item ~= nil then
      -- add/update: entity payload (inventory.lua:566,607).
      local okU, uri = pcall(function() return e.item:get_uri() end)
      if not okU or type(uri) ~= 'string' then return nil end
      if f then
         local okId, id = pcall(function() return e.item:get_id() end)
         if okId and id then
            f.items[id] = uri
            f.gen[id] = (f.gen[id] or 0) + 1
         end
      end
      return { [uri] = true, [_normalize_uri(uri)] = true }
   elseif e.item_id ~= nil then
      -- remove: id-only payload (inventory.lua:647). The fact must
      -- survive the whole synchronous dispatch; prune next loop turn
      -- bound to the captured generation.
      if not f then return nil end
      local uri = f.items[e.item_id]
      if type(uri) ~= 'string' then return nil end
      local myGen = (f.gen[e.item_id] or 0)
      local id = e.item_id
      radiant.on_game_loop_once('v133 fact prune', function()
         local ff = inv and _facts[inv]
         -- Generation binding: a remove->re-add before this turn bumped
         -- gen, so the newer fact survives; ID reuse likewise.
         if ff and ff.gen[id] == myGen then
            ff.items[id] = nil
            ff.gen[id] = nil
            _c.facts_pruned = _c.facts_pruned + 1
         end
      end)
      return { [uri] = true, [_normalize_uri(uri)] = true }
   end
   return nil
end

-- Selective invalidation. Returns true when handled selectively.
local function _invalidate(list, e)
   local st = _get_state(list)
   if st.dirty then
      st.index = _build_index(list)
      st.dirty = false
   end
   if st.index == nil then return false end
   local uris = _event_uris(list, e)
   if uris == nil then return false end
   local cleared = 0
   for uri in pairs(uris) do
      local ids = st.index[uri]
      if ids then
         for order_id in pairs(ids) do
            if list._craftable_orders[order_id] ~= nil then
               list._craftable_orders[order_id] = nil
               cleared = cleared + 1
            end
         end
      end
   end
   _c.cleared_ids = _c.cleared_ids + cleared
   -- G-681 p2: the kept-scan is DIAGNOSTIC (it walks every retained
   -- entry per event) -- benchmark sessions only, never product cost.
   if _bench_diag then
      local kept = 0
      for _ in pairs(list._craftable_orders) do kept = kept + 1 end
      _c.kept_ids = _c.kept_ids + kept
   end
   return true
end

-- Exposed for the cell.
V133._build_index = _build_index
V133._invalidate = _invalidate
V133._normalize_uri = _normalize_uri
V133._lists = _lists
V133._facts = _facts

local function _install()
   assert(radiant.util.get_config('v222_router', false) ~= true,
      'v222_router aktiv -- V-133-gaten far inte samexistera')
   local CraftOrderList = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   assert(type(CraftOrderList) == 'table', 'CraftOrderList saknas')
   -- V-130 must own the seam beneath us (its wrapper is the current
   -- composed body and exports the generation bump).
   assert(rawget(CraftOrderList, '_sperf_old__on_inventory_changed') ~= nil,
      'v130-wrappern saknas (installordning)')
   assert(rawget(CraftOrderList, '_sperf_v133') == nil, 'already wrapped')
   local V130 = require 'patches.v130_wins'
   assert(type(V130.bump_inv_gen) == 'function', 'bump_inv_gen saknas')
   local old_cb = CraftOrderList._on_inventory_changed
   assert(type(old_cb) == 'function', '_on_inventory_changed saknas')
   local old_order_changed = CraftOrderList._on_order_list_changed
   assert(type(old_order_changed) == 'function', '_on_order_list_changed saknas')
   CraftOrderList._sperf_v133 = true
   CraftOrderList._sperf_v133_old_cb = old_cb

   -- Outermost owner of the composed callback. The radiant listener
   -- passes (instance, payload); stock/V-130 dropped the payload, the
   -- gate needs it. Behavior contract (frozen doc, Event behavior):
   -- bump exactly where the composed callback bumped, clear cache
   -- (selectively when proven, stock-exact otherwise), then the exact
   -- synchronous wake -- once, unprotected (radiant_policy_rethrow).
   CraftOrderList._on_inventory_changed = function(self, e)
      _c.events = _c.events + 1
      V130.bump_inv_gen()
      local okSel, selective = pcall(_invalidate, self, e)
      if okSel and selective then
         _c.selective = _c.selective + 1
      else
         _c.full_fallback = _c.full_fallback + 1
         self._craftable_orders = {}
      end
      radiant.events.trigger(self, 'stonehearth:order_list_changed')
   end

   -- Order-list mutations dirty the index through the exact existing
   -- path (insert/remove/reorder/enable/verify all come through here).
   CraftOrderList._on_order_list_changed = function(self, ...)
      local st = _lists[self]
      if st then st.dirty = true end
      return old_order_changed(self, ...)
   end
end

local function _row(tag)
   log:always('V133 %s events=%d selective=%d full_fallback=%d cleared=%d kept=%d rebuilds=%d seeded=%d pruned=%d',
      tag, _c.events, _c.selective, _c.full_fallback, _c.cleared_ids,
      _c.kept_ids, _c.rebuilds, _c.facts_seeded, _c.facts_pruned)
end

-- ---------------------------------------------------------------
-- READ-ONLY LIVE SHADOW (gate v133_shadow; exclusive vs takeover).
-- Stock clearing stays EXACTLY as-is (the previous composed callback
-- runs untouched); the shadow maintains what the candidate WOULD have
-- retained and, at every real has_ingredients evaluation, compares the
-- fresh stock result against the retained shadow value. Any mismatch
-- is a FALSE RETAIN (contract STOPP). No behavior changes anywhere.
-- ---------------------------------------------------------------
local _s = { events = 0, shadow_selective = 0, shadow_fallback = 0,
             real_calls = 0, retained_hits = 0, false_retains = 0,
             predicted_saved = 0 }
V133.shadow_counters = _s
local _shadow_cache = setmetatable({}, { __mode = 'k' })   -- list -> {id->bool}

local function _shadow_install()
   local CraftOrderList = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   assert(type(CraftOrderList) == 'table', 'CraftOrderList saknas')
   assert(rawget(CraftOrderList, '_sperf_v133') == nil,
      'takeover-gaten aktiv -- skugga och takeover ar exklusiva')
   assert(rawget(CraftOrderList, '_sperf_v133s') == nil, 'already wrapped')
   assert(rawget(CraftOrderList, '_sperf_old__on_inventory_changed') ~= nil,
      'v130-wrappern saknas (installordning)')
   local old_cb = CraftOrderList._on_inventory_changed
   local old_order_changed = CraftOrderList._on_order_list_changed
   assert(type(old_cb) == 'function' and type(old_order_changed) == 'function',
      'kroppar saknas')
   local CraftOrder = radiant.mods.require('stonehearth.components.workshop.craft_order')
   local A = CraftOrder
   local old_has = A.has_ingredients
   assert(type(old_has) == 'function', 'has_ingredients saknas')
   CraftOrderList._sperf_v133s = true

   CraftOrderList._on_inventory_changed = function(self, e)
      _s.events = _s.events + 1
      -- Shadow bookkeeping first (read-only wrt the real list).
      local okS = pcall(function()
         local st = _get_state(self)
         if st.dirty then
            st.index = _build_index(self)
            st.dirty = false
         end
         local sc = _shadow_cache[self]
         if sc == nil then
            sc = {}
            _shadow_cache[self] = sc
         end
         -- Absorb what stock has cached since the last event: the
         -- candidate would hold exactly these entries too. Only ids
         -- that pass through the REAL cache ever enter the shadow
         -- (auto-craft orders bypass the cache and stay out).
         for id, v in pairs(self._craftable_orders) do
            sc[id] = v
         end
         local uris = st.index and _event_uris(self, e) or nil
         if st.index == nil or uris == nil then
            _s.shadow_fallback = _s.shadow_fallback + 1
            _shadow_cache[self] = {}
         else
            _s.shadow_selective = _s.shadow_selective + 1
            for uri in pairs(uris) do
               local ids = st.index[uri]
               if ids then
                  for order_id in pairs(ids) do sc[order_id] = nil end
               end
            end
         end
      end)
      if not okS then
         _s.shadow_fallback = _s.shadow_fallback + 1
         _shadow_cache[self] = {}
      end
      -- Then the EXACT current composed behavior, untouched.
      return old_cb(self, e)
   end

   CraftOrderList._on_order_list_changed = function(self, ...)
      local st = _lists[self]
      if st then st.dirty = true end
      _shadow_cache[self] = {}
      return old_order_changed(self, ...)
   end

   -- Compare at every real evaluation; refresh the shadow with the
   -- fresh truth afterwards (the candidate would also have cached it).
   A.has_ingredients = function(self, ...)
      local fresh = old_has(self, ...)
      pcall(function()
         -- The order does not reliably expose its list: scan the
         -- (few, weak-keyed) shadow caches for this order id instead.
         local id = self:get_id()
         _s.real_calls = _s.real_calls + 1
         for lst, sc in pairs(_shadow_cache) do
            local retained = sc[id]
            -- Compare/refresh ONLY entries the shadow actually holds
            -- (never seed here -- seeding happens where stock caches).
            if retained ~= nil then
               _s.retained_hits = _s.retained_hits + 1
               _s.predicted_saved = _s.predicted_saved + 1
               if retained ~= fresh then
                  _s.false_retains = _s.false_retains + 1
                  if _s.false_retains <= 5 then
                     log:always('V133SHADOW FALSE-RETAIN order=%d retained=%s fresh=%s',
                        id, tostring(retained), tostring(fresh))
                  end
               end
               sc[id] = fresh
            end
         end
      end)
      return fresh
   end
end

local function _shadow_row(tag)
   log:always('V133SHADOW %s events=%d sel=%d fallback=%d real_calls=%d retained=%d false_retains=%d saved=%d rebuilds=%d',
      tag, _s.events, _s.shadow_selective, _s.shadow_fallback,
      _s.real_calls, _s.retained_hits, _s.false_retains,
      _s.predicted_saved, _c.rebuilds)
end

function V133.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local shadow = radiant.util.get_config('v133_shadow', false) == true
   local takeover = radiant.util.get_config('v133_cachegate', false) == true
   if shadow then
      local okS, errS = pcall(_shadow_install)
      log:always('PATCH v133_shadow %s',
         okS and 'INSTALLED (read-only skugga; stockbeteendet orort)'
            or ('SKIPPED err=' .. tostring(errS)))
      if okS then
         _shadow_row('SUMMARY')
         if radiant.util.get_config('benchmark', false) == true then
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
               pcall(function() _shadow_row('FINAL') end)
            end)
         end
      end
      return   -- exclusive: never both modes
   end
   if not takeover then
      return
   end
   _bench_diag = radiant.util.get_config('benchmark', false) == true
   local ok, err = pcall(_install)
   log:always('PATCH v133_cachegate %s',
      ok and 'INSTALLED (per-order cacheinvalidering; alla lyssnare/wakes bevarade)'
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V133
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8acb021d
