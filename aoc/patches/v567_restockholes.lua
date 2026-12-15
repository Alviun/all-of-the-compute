--[[
   V-567 (P7; default on since its fix/control cells (C720), kill switch mods.aoc.v567_fix=false; SP-only via lib.mp_gate): ACE
   RestockDirector._generate_next_errand (restock_director.lua:753-867) trims the nearby search's extras in place
   (:824-832, extra_items[i] = nil). The reservation (:834) counts the remaining keys with radiant.size, but coverage
   (:848-850) and every later consumer (_track_should_restock_status :226, finish_errand :297, _on_errand_failed :937,
   _rate_errand :984, the executing action's candidates) walk the list with ipairs or #: an early hole hides every valid
   extra behind it while the reservation still includes them.

   Fix: a literal, pinned replica of :753-867 whose only algorithm change replaces the in-place trim with a dense local
   survivor list in the original order, built AFTER the initial lease destroy (:820) and the storage component check
   (:821-822) with the original predicate (valid and not covered). The search's own result table is not mutated; the
   callback's local extra_items takes the new list, so errand, reservation, coverage, rating, pickup and cancel all see
   the same survivors. Selection, initial lease, rating, errand id, callbacks and event order are the original's.

   V-417/V-334: the replica mints best_filter_fn in this file, which V-417's creation-site identity
   (restock_director.lua:792-798) cannot see. Every minted closure is recorded in a private weak-key set, and _resolver
   below is bound once into V-417's local target classifier (V417Fix._bind_resolver pins its span); V-334 keeps asking
   V417Fix._is_target. Finder, FRC, storage caches and fault debt stay with V-417/NIS/V-334.

   MP: MPGate.latched() first -> the captured original. A callback the replica already created chooses the stock trim
   or the dense list once, before its first side effect, over the same captured lease and objects; nothing is replayed.

   Receipt: one bounded `V567 DELIVERED #1` the first time a real (non-cell) errand was created whose valid extras the
   original's holes would have hidden from its sequential consumers.
]]

-- best_filter_fn closures minted by the replica (weak keys: bookkeeping only, never an owner)
local MINTED = setmetatable({}, { __mode = 'k' })

-- Bound into V-417's local target classifier, which pins this exact span.
local function _resolver(fn)
   return MINTED[fn] == true
end

local MPGate = require 'lib.mp_gate'

--[[
   V-779 (inherited ACE defect, inside this replica; kill switch mods.aoc.v779_fix=false, default on): :814 covers the
   target with the not yet advanced errand id before the search. When the callback publishes no errand (storage
   component gone :821, reserve_space nil :834, source or storage out of the world :858) nothing uncovers it, and
   _on_item_added (:425) never queues a covered item again: the item is never restocked until the director reboots.
   Fix: after a non-publishing branch, release exactly this attempt's entry (same coverage table, still this attempt's
   id, no errand under that id) and mark the target failed as the ACE out-of-world branch already does, so the failed
   requeue (:587-614) retries it later. Successor coverage, the lease, error order and callback order are unchanged; MP
   keeps the stock behavior. Receipt: one bounded `V779 DELIVERED #1` at the first real release.
]]

local V567 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v567'))
local _installed = false
local _c = { generated = 0, searches = 0, dense = 0, stock_trim = 0, revealed = 0, cell_revealed = 0, delegated_mp = 0, delivered = 0,
             orphan_released = 0, orphan_kept = 0, cell_orphan_released = 0, v779_delivered = 0,
             sync_done = 0, unstuck = 0, cell_unstuck = 0, unstuck_delivered = 0, published = 0, extras = 0 }
V567.counters = _c
V567._cell_active = false
V567._v779 = false   -- set at install from mods.aoc.v779_fix
V567._v783s = false  -- set at install from mods.aoc.v783_search_fix (default on since 0.95)
V567._ace23b = false -- set at install: ACE 0.9.6.23b's _generate_next_errand (the shared filter and a priority callback)
V567.orig = nil
V567._on_minted = nil   -- V-832: (closure, director, storage priority, storage filter function)
V567._resolver = _resolver
V567._minted = MINTED

local RD_FILE = 'services/server/inventory/restock_director.lua'
local NIS_FILE = 'services/server/inventory/nearby_item_search.lua'
local PINS = {
   generate_next_errand = { RD_FILE, 753, 867, '5b025a1a:5341' }, generate_next_errand_23b = { RD_FILE, 770, 887, '87fa4443:5421' },
   add_result = { NIS_FILE, 94, 112, '2a1821a8:944' }, add_result_23b = { NIS_FILE, 101, 120, 'e991f7d5:1040' },
   done_searching = { NIS_FILE, 114, 132, '5a9d2490:821' }, done_searching_23b = { NIS_FILE, 122, 140, '2a39e318:821' },
}
V567.PINS = PINS

-- The ACE file's load-time upvalues, bound at install from the same sources.
local NearbyItemSearch, get_world_location, get_item_quality, MAX_EXTRA_ITEMS, rd_log = nil, nil, nil, nil, nil

function V567.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V567.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _revealed(self, errand_id, hidden, total, in_cell)
   if in_cell or V567._cell_active then
      _c.cell_revealed = _c.cell_revealed + 1
      return
   end
   _c.revealed = _c.revealed + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V567 DELIVERED #1 restock errand %s covers %d extra items, %d of which the original trim would have hidden behind a hole', tostring(errand_id), total, hidden)
   end
end

-- V-779: a non-publishing attempt releases its own target entry only.
local function _release_orphan(self, covered, target_item, target_item_id, errand_id, why, in_cell)
   if self._covered_items ~= covered or covered[target_item_id] ~= errand_id or self._errands[errand_id] ~= nil then
      _c.orphan_kept = _c.orphan_kept + 1
      return
   end
   covered[target_item_id] = nil
   if target_item:is_valid() then
      self._failed_items[target_item_id] = target_item
   end
   if in_cell or V567._cell_active then
      _c.cell_orphan_released = _c.cell_orphan_released + 1
      return
   end
   _c.orphan_released = _c.orphan_released + 1
   if _c.v779_delivered == 0 then
      _c.v779_delivered = 1
      log:always('V779 DELIVERED #1 restock target %s released after %s (no errand published); it was covered by unpublished errand id %s',
         tostring(target_item_id), why, tostring(errand_id))
   end
end

-- ACE restock_director.lua:753-867. Changes: best_filter_fn is recorded in MINTED, and on the fix path the in-place trim
-- (:824-832) becomes a dense survivor list; the MP path inside the callback keeps the original trim. V-779 releases a
-- non-publishing attempt's own target coverage.
function V567._fixed(self)
   if not next(self._storages_by_filter) then
      return  -- We have nowhere to restock things to.
   end
   if self._active_nearby_item_search then
      return  -- We'll recurse later once we're done.
   end
   -- Check size.
   local num_errands = 0
   local max_errands = self:_get_max_errands()
   for _ in pairs(self._errands) do
      num_errands = num_errands + 1
      if num_errands >= max_errands then
         return
      end
   end

   -- Select a valid item.
   local target_item, best_storage, filter_fn = self:_get_next_restockable_item()
   if not target_item then
      -- After a delay, requeue failed items.
      if next(self._failed_items) then
         self:_request_process_failed_items()
      end
      return
   end

   -- Find nearby items that we can opportunistically include.
   local search_src_entity
   if get_world_location(target_item) then
      search_src_entity = target_item
   else
      search_src_entity = self._inventory:container_for(target_item)
   end

   local best_storage_component = best_storage:get('stonehearth:storage')
   local storage_priority = best_storage_component:get_input_bin_priority()
   local best_filter_fn = function(item)
      if self:_is_higher_priority_for_item(item, search_src_entity, storage_priority) then
         return filter_fn(item)
      else
         return false
      end
   end
   MINTED[best_filter_fn] = true   -- V-417/V-334 classify it through the bound resolver
   -- V-832 hook (nil unless patches/v832_sharedground installed it): the parts of the closure its ground search uses
   if V567._on_minted then pcall(V567._on_minted, best_filter_fn, self, storage_priority, filter_fn) end

   local prioritize_high_quality = best_storage_component:get_prioritize_restocking_high_quality()
   local rating_fn = function(item)
      local item_quality = get_item_quality(item)
      if prioritize_high_quality then
         return item_quality - 1
      elseif item_quality == stonehearth.constants.item_quality.NORMAL then
         return 1
      else
         return 0
      end
   end

   local in_cell = V567._cell_active
   local errand_id = self._current_errand_id
   local target_item_id = target_item:get_id()
   local covered = self._covered_items   -- V-779: the table this attempt's entry lives in
   self._covered_items[target_item_id] = errand_id  -- Need to do this before the search so we don't choose this as an extra item.
   local storage_space_lease = best_storage:get_component('stonehearth:storage'):reserve_space(nil, 'restock errand')  -- Get an initial lease for one item.
   _c.searches = _c.searches + 1
   -- V-783 (v783_search_fix): NearbyItemSearch finishes INSIDE its constructor when the search source has no world
   -- location (nearby_item_search.lua:77-80 calls the exhausted callback at once, so _done_searching runs before the
   -- constructor returns). The callback below then clears _active_nearby_item_search first and the assignment of the
   -- returned object sets it again for good: generation stops (:141-143) until a watchdog reboot. With the fix the
   -- returned object is assigned only while its callback has not run yet.
   local completed = false
   local search = NearbyItemSearch(self._player_id, search_src_entity, best_filter_fn, self._is_restockable_predicate, self._covered_items, MAX_EXTRA_ITEMS, function(extra_items)
         completed = true
         local use_stock = MPGate.latched()   -- chosen once, before the first side effect
         local hidden = 0
         local unpublished = nil   -- V-779: why no errand was published
         local item_location = get_world_location(search_src_entity)
         if item_location and get_world_location(best_storage) then  -- The target item may have gotten moved/destroyed while we were searching.
            -- Replace the initial lease with one that also includes the extra items, if possible.
            storage_space_lease:destroy()
            local best_storage_component = best_storage:get_component('stonehearth:storage')
            if best_storage_component then  -- storage might be destroyed while searching for nearby items
               if use_stock then
                  _c.stock_trim = _c.stock_trim + 1
                  -- trim down the extra items to only those that are still valid and not already covered by another errand
                  for i, extra_item in ipairs(extra_items) do
                     if extra_item and extra_item:is_valid() then
                        if self._covered_items[extra_item:get_id()] then
                           extra_items[i] = nil
                        end
                     else
                        extra_items[i] = nil
                     end
                  end
               else
                  -- the same predicate, judged after the lease destroy above; survivors keep their order and the
                  -- search's own result table is left untouched
                  _c.dense = _c.dense + 1
                  local survivors, leading, hole = {}, 0, false
                  for _, extra_item in ipairs(extra_items) do
                     if extra_item and extra_item:is_valid() and not self._covered_items[extra_item:get_id()] then
                        survivors[#survivors + 1] = extra_item
                        if not hole then
                           leading = leading + 1
                        end
                     else
                        hole = true
                     end
                  end
                  hidden = #survivors - leading
                  extra_items = survivors
               end

               storage_space_lease = best_storage_component:reserve_space(nil, 'restock errand', 1 + radiant.size(extra_items))
               if storage_space_lease then
                  -- Create the errand.
                  self._errands[errand_id] = {
                     id = errand_id,
                     filter_fn = filter_fn,
                     filter_key = self._storage_filters[best_storage:get_id()],
                     main_item = target_item,
                     item_location = item_location,
                     extra_items = extra_items,
                     storage = best_storage,
                     storage_space_lease = storage_space_lease,
                  }

                  for _, extra_item in ipairs(extra_items) do
                     self._covered_items[extra_item:get_id()] = errand_id
                  end

                  self._errands[errand_id].score = self:_rate_errand(self._errands[errand_id])
                  self._current_errand_id = (self._current_errand_id + 1) % 999999  -- avoid the (unlikely) float mantissa limit.

                  radiant.events.trigger_async(self, 'stonehearth:restock:errand_available', errand_id)
                  _c.published = _c.published + 1
                  _c.extras = _c.extras + #extra_items
                  if hidden > 0 then
                     _revealed(self, errand_id, hidden, #extra_items, in_cell)
                  end
               else
                  unpublished = 'reserve_space nil'
               end
            else
               unpublished = 'storage component gone'
            end
         else
            storage_space_lease:destroy()
            rd_log:debug('Item/storage %s or destination storage %s not in world, marking %s as failed', search_src_entity, best_storage, target_item)
            self._failed_items[target_item_id] = target_item
            unpublished = 'source or storage out of the world'
         end

         if unpublished and V567._v779 and not use_stock then
            _release_orphan(self, covered, target_item, target_item_id, errand_id, unpublished, in_cell)
         end

         self._active_nearby_item_search = nil
         self:_mark_ready_to_generate_new_errands()
      end, rating_fn)
   if completed then
      _c.sync_done = _c.sync_done + 1
      if V567._v783s then
         -- the search already finished and cleared the slot: leave it clear
         if in_cell then
            _c.cell_unstuck = _c.cell_unstuck + 1
         else
            _c.unstuck = _c.unstuck + 1
            if _c.unstuck_delivered == 0 then
               _c.unstuck_delivered = 1
               pcall(function()
                  rd_log:always('V783 DELIVERED #1 a restock director search that finished inside its constructor no longer blocks %s errand generation (stock kept it blocked until a watchdog reboot)',
                     tostring(self._player_id))
               end)
            end
         end
         return
      end
   end
   self._active_nearby_item_search = search
end

-- ACE 0.9.6.23b restock_director.lua:770-887. ACE hands the search the shared filter and a separate priority callback
-- (no closure per errand, so nothing is minted for V-417/V-832), releases an unpublished attempt's target itself
-- (:877-879) and clears a search that finished inside its constructor (:883-886). Changes: the dense survivor list;
-- V-779 keeps its ownership check and failed-item retry in place of :877-879; V-783 leaves the coverage the callback
-- settled alone after a search that finished inside the constructor (:884 clears it even when an errand was published).
-- With either switch off, or MP inside the callback, ACE's own lines run.
function V567._fixed_23b(self)
   if not next(self._storages_by_filter) then
      return  -- We have nowhere to restock things to.
   end
   if self._active_nearby_item_search then
      return  -- We'll recurse later once we're done.
   end
   -- Check size.
   local num_errands = 0
   local max_errands = self:_get_max_errands()
   for _ in pairs(self._errands) do
      num_errands = num_errands + 1
      if num_errands >= max_errands then
         return
      end
   end

   -- Select a valid item.
   local target_item, best_storage, filter_fn = self:_get_next_restockable_item()
   if not target_item then
      -- After a delay, requeue failed items.
      if next(self._failed_items) then
         self:_request_process_failed_items()
      end
      return
   end

   -- Find nearby items that we can opportunistically include.
   local search_src_entity
   if get_world_location(target_item) then
      search_src_entity = target_item
   else
      search_src_entity = self._inventory:container_for(target_item)
   end

   local best_storage_component = best_storage:get('stonehearth:storage')
   local storage_priority = best_storage_component:get_input_bin_priority()
   local is_higher_priority_fn = function(item)
      return self:_is_higher_priority_for_item(item, search_src_entity, storage_priority)
   end

   local prioritize_high_quality = best_storage_component:get_prioritize_restocking_high_quality()
   local rating_fn = function(item)
      local item_quality = get_item_quality(item)
      if prioritize_high_quality then
         return item_quality - 1
      elseif item_quality == stonehearth.constants.item_quality.NORMAL then
         return 1
      else
         return 0
      end
   end

   local in_cell = V567._cell_active
   local errand_id = self._current_errand_id
   local target_item_id = target_item:get_id()
   local covered = self._covered_items   -- V-779: the table this attempt's entry lives in
   self._covered_items[target_item_id] = errand_id  -- Need to do this before the search so we don't choose this as an extra item.
   local storage_space_lease = best_storage:get_component('stonehearth:storage'):reserve_space(nil, 'restock errand')  -- Get an initial lease for one item.
   _c.searches = _c.searches + 1
   local completed = false
   local search = NearbyItemSearch(self._player_id, search_src_entity, filter_fn, self._is_restockable_predicate, self._covered_items, MAX_EXTRA_ITEMS, function(extra_items)
         completed = true
         local use_stock = MPGate.latched()   -- chosen once, before the first side effect
         local hidden = 0
         local unpublished = nil   -- V-779: why no errand was published
         local item_location = get_world_location(search_src_entity)
         if item_location and get_world_location(best_storage) then  -- The target item may have gotten moved/destroyed while we were searching.
            -- Replace the initial lease with one that also includes the extra items, if possible.
            storage_space_lease:destroy()
            local best_storage_component = best_storage:get_component('stonehearth:storage')
            if best_storage_component then  -- storage might be destroyed while searching for nearby items
               if use_stock then
                  _c.stock_trim = _c.stock_trim + 1
                  -- trim down the extra items to only those that are still valid and not already covered by another errand
                  for i, extra_item in ipairs(extra_items) do
                     if extra_item and extra_item:is_valid() then
                        if self._covered_items[extra_item:get_id()] then
                           extra_items[i] = nil
                        end
                     else
                        extra_items[i] = nil
                     end
                  end
               else
                  _c.dense = _c.dense + 1
                  local survivors, leading, hole = {}, 0, false
                  for _, extra_item in ipairs(extra_items) do
                     if extra_item and extra_item:is_valid() and not self._covered_items[extra_item:get_id()] then
                        survivors[#survivors + 1] = extra_item
                        if not hole then
                           leading = leading + 1
                        end
                     else
                        hole = true
                     end
                  end
                  hidden = #survivors - leading
                  extra_items = survivors
               end

               storage_space_lease = best_storage_component:reserve_space(nil, 'restock errand', 1 + radiant.size(extra_items))
               if storage_space_lease then
                  -- Create the errand.
                  self._errands[errand_id] = {
                     id = errand_id,
                     filter_fn = filter_fn,
                     filter_key = self._storage_filters[best_storage:get_id()],
                     main_item = target_item,
                     item_location = item_location,
                     extra_items = extra_items,
                     storage = best_storage,
                     storage_space_lease = storage_space_lease,
                  }

                  for _, extra_item in ipairs(extra_items) do
                     self._covered_items[extra_item:get_id()] = errand_id
                  end

                  self._errands[errand_id].score = self:_rate_errand(self._errands[errand_id])
                  self._current_errand_id = (self._current_errand_id + 1) % 999999  -- avoid the (unlikely) float mantissa limit.

                  radiant.events.trigger_async(self, 'stonehearth:restock:errand_available', errand_id)
                  _c.published = _c.published + 1
                  _c.extras = _c.extras + #extra_items
                  if hidden > 0 then
                     _revealed(self, errand_id, hidden, #extra_items, in_cell)
                  end
               else
                  unpublished = 'reserve_space nil'
               end
            else
               unpublished = 'storage component gone'
            end
         else
            storage_space_lease:destroy()
            rd_log:debug('Item/storage %s or destination storage %s not in world, marking %s as failed', search_src_entity, best_storage, target_item)
            self._failed_items[target_item_id] = target_item
            unpublished = 'source or storage out of the world'
         end

         if use_stock or not V567._v779 then
            if not self._errands[errand_id] then   -- ACE :877-879
               self._covered_items[target_item_id] = nil
            end
         elseif unpublished then
            _release_orphan(self, covered, target_item, target_item_id, errand_id, unpublished, in_cell)
         end
         self._active_nearby_item_search = nil
         self:_mark_ready_to_generate_new_errands()
      end, rating_fn, is_higher_priority_fn)
   if completed then
      _c.sync_done = _c.sync_done + 1
      if V567._v783s and not MPGate.latched() then
         -- the callback settled this attempt's coverage; the slot is already clear
         if in_cell then _c.cell_unstuck = _c.cell_unstuck + 1 else _c.unstuck = _c.unstuck + 1 end
         return
      end
   end
   self._active_nearby_item_search = search
   if not self._active_nearby_item_search._done_cb then   -- ACE :883-886
      self._covered_items[target_item_id] = nil
      self._active_nearby_item_search = nil
   end
end

function V567._wrap(RD)
   local old = rawget(RD, '_generate_next_errand')
   V567.orig = old
   RD._aoc_v567 = true
   RD._generate_next_errand = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self)
      end
      _c.generated = _c.generated + 1
      return (V567._ace23b and V567._fixed_23b or V567._fixed)(self)
   end
end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local NIS = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   assert(type(RD) == 'table' and type(NIS) == 'table', 'RestockDirector or NearbyItemSearch missing')
   assert(rawget(RD, '_aoc_v567') == nil, 'already patched')
   -- ACE 0.9.6.23b's body runs _fixed_23b over its own search pins; any other body must be the 0.9.6.22b-0.9.6.23 one
   V567._ace23b = V567.body_hash(rawget(RD, '_generate_next_errand')) == PINS.generate_next_errand_23b[4]
   local sfx = V567._ace23b and '_23b' or ''
   _pin(rawget(RD, '_generate_next_errand'), 'generate_next_errand' .. sfx)
   _pin(NIS._add_result, 'add_result' .. sfx)
   _pin(NIS._done_searching, 'done_searching' .. sfx)
   local rdc = stonehearth.constants and stonehearth.constants.inventory and stonehearth.constants.inventory.restock_director
   local max_extra = rdc and rdc.MAX_EXTRA_ITEMS
   assert(type(max_extra) == 'number', 'MAX_EXTRA_ITEMS missing')
   assert(type(radiant.entities.get_world_location) == 'function' and type(radiant.entities.get_item_quality) == 'function', 'entity helpers missing')
   local V417 = require('patches.v417_fix')
   assert(type(V417) == 'table' and type(V417._bind_resolver) == 'function', 'V-417 resolver seam missing')
   NearbyItemSearch, get_world_location, get_item_quality, MAX_EXTRA_ITEMS = NIS, radiant.entities.get_world_location, radiant.entities.get_item_quality, max_extra
   rd_log = require('lib.quiet_log').wrap(radiant.log.create_logger('restock_director'))
   -- Everything is checked: the binding is V-417's single atomic write, then the producer.
   V417._bind_resolver(_resolver)
   V567._wrap(RD)
end

function V567.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v567_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v567_fix', true) == false then
      log:always('PATCH v567_fix SKIPPED (kill switch mods.aoc.v567_fix=false)')
      log:always('PATCH v783_search_fix SKIPPED (R567 off: kill switch mods.aoc.v567_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v567_fix SKIPPED (ACE not present)')
      log:always('PATCH v783_search_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v567_fix %s', ok and 'INSTALLED (restock extras trimmed into a dense survivor list after the lease destroy; minted filters bound into V-417; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      V567._v779 = radiant.util.get_config('v779_fix', true) ~= false
      log:always('PATCH v779_fix %s', V567._v779 and 'INSTALLED (inside v567: an unpublished restock attempt releases its own target coverage and marks it failed; MP keeps stock)'
         or 'SKIPPED (kill switch mods.aoc.v779_fix=false)')
      -- default on since 0.95 (Alviun 2026-10-29); false keeps the stock re-publish
      V567._v783s = radiant.util.get_config('v783_search_fix', true) ~= false
      log:always('PATCH v783_search_fix %s', V567._v783s and 'INSTALLED (inside v567: a nearby item search that finished inside its constructor no longer leaves the director blocked; MP keeps stock)'
         or 'SKIPPED (kill switch mods.aoc.v783_search_fix=false)')
      pcall(function() require('lib.perf_counters').register('v567', _c) end)
   else
      log:always('PATCH v783_search_fix SKIPPED (R567 not installed: the stock body runs)')
   end
end

return V567
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0bc9b8fa
