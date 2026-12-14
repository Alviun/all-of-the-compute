--[[
   Server fixes for errand-cache timing and ACE activity churn, the V-332 universal-storage transfer
   ownership and the V-526 saved source journal that shares its admission.

   Durations use the engine's millisecond clock. ACE-owned patches are
   version-locked and retain original task/event ordering.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v080'))

local V080 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- Replicas of universal_storage.lua:431-459 with the missing return and the
-- `desination` typo corrected. Those two corrections made the batched reset
-- reachable for the first time, and it must skip a storage whose component has
-- not activated yet: ACE creates _storage_filter_cache in activate()
-- (ace_storage_component.lua:69) while stonehearth:inventory:initialized fires
-- during load before every destination has activated (user report 2026-09-05:
-- `pairs(nil)` at :345 from this replica). A component without a cache table
-- has nothing to reset -- its caches are built from _sv.items on first use
-- (:334). A destination destroyed meanwhile is skipped the same way.
local _s9b_c = { resets = 0, skipped_unactivated = 0, skipped_invalid = 0, transfers_all = 0, transfers_one = 0, items_moved = 0, deferred = 0,
                 exhausted = 0, served = 0, released = 0, items_gone = 0, items_uncertain = 0, err = 0, reset_err = 0, reset_recovered = 0,
                 reentrant_passes = 0, reentrant_left = 0 }
V080._s9b_counters = _s9b_c
-- Harness diagnostics only (mods.aoc.v332_trace, default off): one row per replica
-- call so a load leg can see the queued transfer it is judging.
local _s9b_trace = false

local function _reset_caches(storage)
   local okv, valid = pcall(function() return storage.is_valid == nil or storage:is_valid() end)
   if not okv or not valid then
      _s9b_c.skipped_invalid = _s9b_c.skipped_invalid + 1
      return false
   end
   local sc = storage:get_component('stonehearth:storage')
   if not sc then
      _s9b_c.skipped_invalid = _s9b_c.skipped_invalid + 1
      return false
   end
   if sc._storage_filter_cache == nil then
      _s9b_c.skipped_unactivated = _s9b_c.skipped_unactivated + 1
      -- One bounded receipt per VM: this is the load-time case that raised before (V-332 reopened, G-809).
      if _s9b_c.skipped_unactivated == 1 then
         log:always('V332 DELIVERED #1 batched filter-cache reset skipped for a storage not yet activated (ACE :345 would have raised pairs(nil))')
      end
      return false
   end
   sc:reset_storage_filter_caches()
   _s9b_c.resets = _s9b_c.resets + 1
   return true
end

-- A destination whose storage component has not activated yet has neither an
-- inventory (stock activate :103) nor a filter cache (ACE activate :69). ACE's
-- add_item filters unconditionally (:621 -> stock :572 asserts "No inventory
-- found") and its reset does pairs(nil) (:345): batch95 v95c reproduced BOTH
-- in a real load under ACE's own bodies (a node registered at restore, the
-- transfer at stonehearth:inventory:initialized). Such a transfer is deferred,
-- one game loop at a time, until the destination has activated; nothing is
-- added to an unactivated storage.
--
-- Ownership (G-853/G-855): the retry budget only stops the per-loop rounds. A
-- transfer still waiting when the budget is spent stays in the controller's
-- SAVED pending table (`self._sv._aoc_v332_pending`, one entry per destination
-- id, entity references) and is resumed by the next transfer call on the
-- service: both ACE entry points (register_storage :168 and the inventory
-- listener :93) enter the replica bodies, so activation followed by any later
-- registration still moves the items. ACE's restore (:40-49) has already taken
-- the items out of their origin storage, so a debt that outlives a save comes
-- back with the controller and is resumed after the load with a fresh budget.
-- The entry stays the owner while its items are in flight: an item is confirmed
-- (removed from the entry) only when this code's own add_item call returned
-- normally; an item whose call threw is marked uncertain in the saved entry
-- and stays there as explicit debt (never added again, never confirmed).
-- Runtime state (tries, scheduled, busy) is not saved. Only a destination
-- destroyed while pending releases its entry: nothing can receive the items,
-- which stay where they are.
local MAX_DEFERRALS = 60

-- Harness only (patches/v332_cell.lua, mods.aoc.v332_force_defer): report every
-- valid destination as not yet activated so a load leg can form the long-lived
-- debt and save it. Never set in play.
V080._s9b_force_defer = false

local function _destination_state(storage)
   local okv, valid = pcall(function() return storage ~= nil and (storage.is_valid == nil or storage:is_valid()) end)
   if not okv or not valid then return 'invalid' end
   local sc = storage:get_component('stonehearth:storage')
   if not sc then return 'invalid' end
   if V080._s9b_force_defer then return 'unactivated' end
   if sc._inventory == nil or sc._storage_filter_cache == nil then return 'unactivated' end
   return 'ready'
end

local function _note_deferral(what)
   _s9b_c.deferred = _s9b_c.deferred + 1
   if _s9b_c.deferred == 1 then
      log:always('V332 DEFERRED #1 early transfer to a storage not yet activated deferred (ACE add_item :621/:572 and reset :345 would have raised)')
   end
   if _s9b_trace then log:always('V332TRACE defer %s', tostring(what)) end
end

-- Saved pending entries: { storage = entity, items = { [k] = entity }, n = last key, skip_reset,
-- uncertain = { [k] = true }, reset_debt }. `reset_debt` marks a destination whose items are
-- all confirmed while the filter-cache reset after them threw (V-526 cut, G-900).
local function _pending(self)
   local sv = self._sv
   assert(type(sv) == 'table', 'V332 pending transfers need the controller _sv')
   local p = sv._aoc_v332_pending
   if p == nil then
      p = {}
      sv._aoc_v332_pending = p
   end
   return p
end

-- Runtime-only state per destination id (fresh after a load).
local function _rt(self, id)
   local t = rawget(self, '_aoc_v332_rt')
   if t == nil then
      t = {}
      self._aoc_v332_rt = t
   end
   local r = t[id]
   if r == nil then
      r = { tries = 0, scheduled = false, busy = false }
      t[id] = r
   end
   return r
end

local function _mark(self)
   local svs = self.__saved_variables
   if svs ~= nil and svs.mark_changed ~= nil then svs:mark_changed() end
end

local function _count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function _item_key(item)
   local okk, key = pcall(function() return item:get_id() end)
   if not okk or key == nil then return item end
   return key
end

local function _drop_entry(self, id)
   _pending(self)[id] = nil
   local t = rawget(self, '_aoc_v332_rt')
   if t ~= nil then t[id] = nil end
   _mark(self)
end

-- Append `queued` (ACE hands over a map, not an array) to the destination's
-- pending entry: one entry per destination, no item twice.
local function _pend(self, queued, storage, skip_reset)
   local pending = _pending(self)
   local id = storage:get_id()
   local entry = pending[id]
   if entry == nil then
      entry = { storage = storage, items = {}, n = 0, skip_reset = skip_reset and true or false }
      pending[id] = entry
   elseif not skip_reset then
      entry.skip_reset = false
   end
   local added = 0
   for _, item in pairs(queued) do
      local key = _item_key(item)
      local held = false
      for _, other in pairs(entry.items) do
         if other == item or _item_key(other) == key then held = true; break end
      end
      if not held then
         entry.n = (entry.n or 0) + 1
         entry.items[entry.n] = item
         added = added + 1
      end
   end
   _mark(self)
   return entry, added
end

local function _note_released(entry)
   _s9b_c.released = _s9b_c.released + 1
   if _s9b_c.released == 1 then
      log:always('V332 pending transfer released: destination %s was destroyed before it activated; %d items stay where they are', tostring(entry.storage), _count(entry.items))
   end
end

-- The filter-cache reset after a confirmed add is a separate, fallible step
-- (V-526 cut, G-900): the add receipt is already saved when it runs, so a
-- throw here can never lead to a second add_item. The failure is kept as
-- saved reset debt on the entry (one bounded row per VM) and retried by the
-- next serve of that destination; success clears it.
local function _reset_after_add(self, entry, storage)
   local okr, rerr = pcall(_reset_caches, storage)
   if okr then
      if entry.reset_debt then
         entry.reset_debt = nil
         _s9b_c.reset_recovered = _s9b_c.reset_recovered + 1
         _mark(self)
      end
      return true
   end
   entry.reset_debt = true
   _mark(self)
   _s9b_c.reset_err = _s9b_c.reset_err + 1
   if _s9b_c.reset_err == 1 then
      log:always('V332 filter cache reset of %s failed after a confirmed add err=%s; kept as reset debt, no second add', tostring(storage), tostring(rerr))
   end
   return false
end

-- Move one pending entry into its ready destination. The entry stays the
-- owner until every item is CONFIRMED, and the only receipt is this code's
-- own add_item call returning normally (G-856/G-857): ACE add_item writes
-- `_sv.items` (:619-620), the inventory container (:593/:1021) and its
-- trackers, score, events and mark_changed in separate steps, so neither
-- contains_item nor container_for proves a completed add. An item is marked
-- in flight in the saved entry before the call; a normal return clears the
-- mark and confirms it. A throw leaves the mark: that item is UNCERTAIN --
-- kept as explicit debt over resume and save, never added again (a second
-- add_item returns true at :593-595 without finishing anything), never
-- confirmed -- while the items after it are plain debt and are retried.
-- The receipt is saved (item cleared from the entry, mark_changed) before the
-- fallible cache reset runs, so a reset throw is reset debt on the entry and
-- never a second add_item (V-526 cut, G-900). A batched entry (skip_reset)
-- resets once after its confirmed items instead of after each one, as ACE
-- does. Never re-entered for the same entry (rt.busy); a queue call for the
-- same source nested INSIDE add_item (G-921) binds new slots into this entry
-- while it is being served: each pass takes the slots not seen yet, bounded by
-- MAX_SERVE_PASSES, and whatever is still unseen keeps the entry and its owner
-- for the next serve. The entry is dropped only when it is still ours and
-- really empty.
local MAX_SERVE_PASSES = 3
local _schedule_retry   -- assigned below; leftover nested slots are served on the next loop

local function _serve_pending(self, id, entry)
   local rt = _rt(self, id)
   if rt.busy then return nil end
   rt.busy = true
   local storage = entry.storage
   local storage_comp = storage:get_component('stonehearth:storage')
   local seen = {}
   local function unseen_keys()
      local keys = {}
      for k in pairs(entry.items) do
         if not seen[k] then keys[#keys + 1] = k end
      end
      table.sort(keys, function(a, b)
         if type(a) == type(b) and type(a) == 'number' then return a < b end
         return tostring(a) < tostring(b)
      end)
      return keys
   end
   entry.uncertain = entry.uncertain or {}
   local uncertain_n, moved_n, passes = 0, 0, 0
   local ok, err = pcall(function()
      local keys = unseen_keys()
      while #keys > 0 and passes < MAX_SERVE_PASSES do
         passes = passes + 1
         for _, k in ipairs(keys) do
            seen[k] = true
            local item = entry.items[k]
            local okv, valid = pcall(function() return item ~= nil and (item.is_valid == nil or item:is_valid()) end)
            if not (okv and valid) then
               _s9b_c.items_gone = _s9b_c.items_gone + 1
               entry.items[k] = nil
               entry.uncertain[k] = nil
               if entry.sources ~= nil then V080._v526_gone(self, entry, k, item) end   -- the source record lets the dead slot go
            elseif entry.uncertain[k] then
               uncertain_n = uncertain_n + 1   -- an earlier call threw on this item: explicit debt, no second add
               _s9b_c.items_uncertain = _s9b_c.items_uncertain + 1
               if _s9b_c.items_uncertain == 1 then
                  log:always('V332 uncertain add kept as debt: an earlier add_item of %s into %s threw; not confirmed, not added again', tostring(item), tostring(storage))
               end
            else
               entry.uncertain[k] = true      -- in flight; persisted before the call
               _mark(self)
               storage_comp:add_item(item, true)
               -- Normal return is the receipt: confirmed and cleared in the saved entry
               -- before anything fallible runs, so nothing can add this item again.
               entry.uncertain[k] = nil
               entry.items[k] = nil
               if entry.sources ~= nil then V080._v526_confirm(self, entry, k, item) end   -- the source record shares the receipt
               _s9b_c.items_moved = _s9b_c.items_moved + 1
               moved_n = moved_n + 1
               _mark(self)
               if not entry.skip_reset then _reset_after_add(self, entry, storage) end
            end
         end
         keys = unseen_keys()   -- slots bound by a nested queue call during this pass
      end
   end)
   rt.busy = false
   _s9b_c.served = _s9b_c.served + 1
   if passes > 1 then _s9b_c.reentrant_passes = _s9b_c.reentrant_passes + (passes - 1) end
   if not ok then
      _s9b_c.err = _s9b_c.err + 1
      if entry.sources ~= nil then V080._v526_uncertain(self, entry) end
      _mark(self)
      log:always('V332 pending transfer into %s failed err=%s; %d items kept as debt', tostring(storage), tostring(err), _count(entry.items))
      return nil
   end
   if entry.skip_reset and (moved_n > 0 or entry.reset_debt) then
      _reset_after_add(self, entry, storage)
   elseif moved_n == 0 and entry.reset_debt then
      _reset_after_add(self, entry, storage)   -- retry of an earlier reset debt alone
   end
   if uncertain_n > 0 then
      _mark(self)
      return nil
   end
   if entry.reset_debt then
      -- Every item is confirmed; only the cache reset is outstanding. The entry
      -- stays as saved reset debt and the next serve retries the reset alone.
      return storage
   end
   -- Drop only what is still ours and really empty: slots bound after the last
   -- pass keep the entry (and their owner) and are served on the next loop.
   if _pending(self)[id] ~= entry then return storage end
   if next(entry.items) ~= nil then
      _s9b_c.reentrant_left = _s9b_c.reentrant_left + 1
      _mark(self)
      _schedule_retry(self, id)
      return storage
   end
   _drop_entry(self, id)
   return storage
end

-- Serve every pending entry whose destination is ready now, give an
-- unactivated one a per-loop retry while its budget lasts (a restored debt
-- starts with a fresh budget) and release the ones whose destination was
-- destroyed meanwhile.
local function _resume_pending(self)
   local sv = rawget(self, '_sv')
   local pending = sv ~= nil and sv._aoc_v332_pending or nil
   if pending == nil or next(pending) == nil then return end
   local ids = {}
   for id in pairs(pending) do ids[#ids + 1] = id end
   for _, id in ipairs(ids) do
      local entry = pending[id]
      if entry ~= nil then
         local state = _destination_state(entry.storage)
         if state == 'ready' then
            local n = _count(entry.items)
            local dest = _serve_pending(self, id, entry)   -- owns the batched reset and its debt
            if _s9b_trace then log:always('V332TRACE resume storage=%s items=%d served=%s', tostring(entry.storage), n, tostring(dest ~= nil)) end
         elseif state == 'unactivated' then
            if _rt(self, id).tries < MAX_DEFERRALS then _schedule_retry(self, id) end
         else
            _s9b_c.skipped_invalid = _s9b_c.skipped_invalid + 1
            _note_released(entry)
            if entry.sources ~= nil then V080._v526_release(self, entry) end
            _drop_entry(self, id)
         end
      end
   end
end

-- One per-loop retry per pending destination, MAX_DEFERRALS rounds at most.
_schedule_retry = function(self, id)
   local entry = _pending(self)[id]
   local rt = _rt(self, id)
   if entry == nil or rt.scheduled then return end
   rt.scheduled = true
   radiant.on_game_loop_once('v332 deferred transfer', function()
      local e = _pending(self)[id]
      if e == nil then return end   -- served or released meanwhile
      local r = _rt(self, id)
      r.scheduled = false
      r.tries = r.tries + 1
      local state = _destination_state(e.storage)
      if state == 'ready' then
         _serve_pending(self, id, e)   -- owns the batched reset and its debt
      elseif state == 'unactivated' then
         if r.tries < MAX_DEFERRALS then
            _schedule_retry(self, id)
         else
            _s9b_c.exhausted = _s9b_c.exhausted + 1
            log:always('V332 deferral budget spent after %d rounds; %d items for %s stay pending until the next transfer', r.tries, _count(e.items), tostring(e.storage))
         end
      else
         _s9b_c.skipped_invalid = _s9b_c.skipped_invalid + 1
         _note_released(e)
         if e.sources ~= nil then V080._v526_release(self, e) end
         _drop_entry(self, id)
      end
   end)
end

function V080._transfer_all_queued_items(self)
   _s9b_c.transfers_all = _s9b_c.transfers_all + 1
   _resume_pending(self)
   local destinations = {}
   local queued_n, deferred_n = 0, 0
   local keep_items, keep_dests = {}, {}
   for id, items in pairs(self._queued_items) do
      queued_n = queued_n + 1
      local dest = self._queued_destination_storage[id]
      if _destination_state(dest) == 'unactivated' then
         deferred_n = deferred_n + 1
         keep_items[id], keep_dests[id] = items, dest
      else
         local destination = self:_transfer_queued_items(items, dest, true)
         if destination then
            destinations[destination:get_id()] = destination
         end
      end
   end
   if _s9b_trace then
      local dests = 0
      for _ in pairs(destinations) do dests = dests + 1 end
      log:always('V332TRACE all queued_entries=%d destinations=%d deferred=%d', queued_n, dests, deferred_n)
   end
   for id, destination in pairs(destinations) do
      -- The original misspells `destination`, producing a nil strict global.
      local did = _reset_caches(destination)
      if _s9b_trace then
         local okv, valid = pcall(function() return destination:is_valid() end)
         local sc = okv and valid and destination:get_component('stonehearth:storage')
         log:always('V332TRACE reset destination=%s valid=%s cache=%s reset=%s', tostring(id), tostring(okv and valid),
            tostring(sc and sc._storage_filter_cache ~= nil), tostring(did))
      end
   end
   self._queued_destination_storage = keep_dests
   self._queued_items = keep_items
   if deferred_n > 0 then
      self._aoc_v332_deferrals = (self._aoc_v332_deferrals or 0) + 1
      _note_deferral('batched entries=' .. deferred_n .. ' round=' .. self._aoc_v332_deferrals)
      if self._aoc_v332_deferrals <= MAX_DEFERRALS then
         radiant.on_game_loop_once('v332 deferred queued transfer', function()
            local ok, err = pcall(function() V080._transfer_all_queued_items(self) end)
            if not ok then
               _s9b_c.err = (_s9b_c.err or 0) + 1
               log:always('V332 deferred transfer failed err=%s', tostring(err))
            end
         end)
      else
         -- Budget spent: the rounds stop, every entry stays owned (G-853); no
         -- new per-loop budget in this session, the next transfer call resumes.
         for id, items in pairs(keep_items) do
            _pend(self, items, keep_dests[id], true)
            _rt(self, keep_dests[id]:get_id()).tries = MAX_DEFERRALS
         end
         self._queued_items, self._queued_destination_storage = {}, {}
         self._aoc_v332_deferrals = nil
         _s9b_c.exhausted = _s9b_c.exhausted + 1
         log:always('V332 deferral budget spent after %d rounds; %d queued entries stay pending until the next transfer', MAX_DEFERRALS, deferred_n)
      end
   else
      self._aoc_v332_deferrals = nil
   end
end

function V080._transfer_queued_items(self, queued, storage, skip_reset)
   _s9b_c.transfers_one = _s9b_c.transfers_one + 1
   if _s9b_trace then
      local n = 0
      for _ in pairs(queued or {}) do n = n + 1 end
      local okv, valid = pcall(function() return storage and storage:is_valid() end)
      log:always('V332TRACE one items=%d storage=%s valid=%s skip_reset=%s', n, tostring(storage), tostring(okv and valid), tostring(skip_reset))
   end
   -- A registration after activation is the resume point for a transfer whose
   -- retry budget ran out (register_storage :168 passes nil once :169 has run).
   _resume_pending(self)
   if queued and storage then
      local state = _destination_state(storage)
      if state == 'unactivated' then
         -- The immediate path (register_storage :168) has no queue entry to keep:
         -- the items go to the owned pending entry and are retried per loop.
         local _, n = _pend(self, queued, storage, skip_reset)
         _note_deferral('immediate storage=' .. tostring(storage) .. ' items=' .. n)
         _schedule_retry(self, storage:get_id())
         return storage
      elseif state == 'invalid' then
         -- Stock indexes a nil component here (:448/:452); a destroyed
         -- destination receives nothing and the items stay where they are.
         _s9b_c.skipped_invalid = _s9b_c.skipped_invalid + 1
         return nil
      end
      local storage_comp = storage:get_component('stonehearth:storage')
      for _, item in pairs(queued) do
         storage_comp:add_item(item, true)
         _s9b_c.items_moved = _s9b_c.items_moved + 1
         if not skip_reset then
            _reset_caches(storage)
         end
      end
      return storage   -- original returned nothing -> batched reset never ran
   end
end

-- =========================================================================
-- V-526 (gate v526_fix, default ON since 2026-09-11 after batch162's five product legs: construction GO G-918,
-- default-ON GO G-924, R526 FIX G-925 on the batch165 delivery; kill switch mods.aoc.v526_fix=false). ACE's universal storage
-- keeps the items of an unregistered access node only in the runtime view
-- `_queued_items` (:152-156). AceStorageComponent:restore (:43-47) hands the
-- saved items to that view and then EMPTIES the original storage; when the
-- inventory becomes ready before the node registers, _transfer_all_queued_items
-- (:431-444, the V-332 replica above) finds no destination for the source and
-- the view is rebuilt without it: the items are owned by nobody.
-- Owner: a SAVED source journal in the controller (`_sv._aoc_v526_sources`, one
-- record per source entity id: source, player, generation, unconfirmed items,
-- confirmed/uncertain keys, destination/category/group once bound, a reason
-- when the destination died), written inside queue_items_for_transfer_on_
-- registration BEFORE it returns -- destination nil included -- so the record
-- exists before :44-47 clear the source and before any save. register_storage
-- (:161-174 replica) binds destination/category/group to that record right
-- after the shipped _add_storage succeeded and hands the unconfirmed items to
-- the V-332 pending entry of that destination: ready, waiting and batched
-- transfers share one admission (_pend/_serve_pending). Confirmation is the
-- V-332 receipt (this code's own add_item returning normally): it clears the
-- item from the pending entry and from the source record; a throw leaves it
-- UNCERTAIN in both, never added again, never replayed. A record whose
-- destination is destroyed keeps its items with a reason and rebinds on the
-- next registration of the same source; an empty record without debt is
-- dropped. Reentrant queue calls for the same source raise its generation and
-- add only items not confirmed or uncertain under it; for a source already
-- bound to a live destination the new slots go to that pending entry only
-- (never to the view), and a call nested inside the entry's own add_item gets
-- its own bounded serve pass (G-921). A slot whose item is gone at serve time
-- leaves the record. Runtime queue stays a view for unbound sources. MP
-- delegates both entry points to the shipped bodies (MPGate first).
-- One bounded `V526 DELIVERED #1` receipt the first time a journaled source
-- whose runtime view was already gone at registration moves its items.
-- =========================================================================
local _v526_c = { journaled = 0, rejournaled = 0, journal_items = 0, skipped_confirmed = 0, bound = 0, bound_items = 0,
                  served_ready = 0, confirmed = 0, uncertain = 0, gone = 0, released = 0, dropped = 0, recovered = 0, cell_recovered = 0,
                  delivered = 0, delegated_mp = 0 }
V080._v526_counters = _v526_c
V080._v526_cell_active = false

local function _v526_journal(self)
   local sv = self._sv
   assert(type(sv) == 'table', 'V526 source journal needs the controller _sv')
   local j = sv._aoc_v526_sources
   if j == nil then
      j = {}
      sv._aoc_v526_sources = j
   end
   return j
end

local function _v526_count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function _v526_drop_if_settled(self, journal, source_id, rec)
   if next(rec.items) == nil and next(rec.uncertain) == nil then
      journal[source_id] = nil
      _v526_c.dropped = _v526_c.dropped + 1
      return true
   end
   return false
end

-- The saved source record, written before queue_items_for_transfer_on_registration returns.
-- Returns the record and the number of newly journaled items (nil for an unusable source).
function V080._v526_queue(self, entity, items)
   local okid, source_id = pcall(function() return entity:get_id() end)
   if not okid or source_id == nil then
      return nil, 0
   end
   local journal = _v526_journal(self)
   local rec = journal[source_id]
   if rec == nil then
      rec = { source = entity, player = self._sv.player_id, generation = 0, items = {}, n = 0, confirmed = {}, uncertain = {},
              destination = nil, category = nil, group_id = nil, reason = nil }
      journal[source_id] = rec
      _v526_c.journaled = _v526_c.journaled + 1
   else
      _v526_c.rejournaled = _v526_c.rejournaled + 1
   end
   rec.generation = rec.generation + 1
   local added = 0
   for _, item in pairs(items or {}) do
      local key = _item_key(item)
      if rec.confirmed[key] ~= nil or rec.uncertain[key] ~= nil then
         _v526_c.skipped_confirmed = _v526_c.skipped_confirmed + 1   -- settled under an earlier generation
      else
         local held = false
         for _, other in pairs(rec.items) do
            if other == item or _item_key(other) == key then held = true; break end
         end
         if not held then
            rec.n = rec.n + 1
            rec.items[rec.n] = item
            added = added + 1
         end
      end
   end
   _v526_c.journal_items = _v526_c.journal_items + added
   _mark(self)
   -- A source already bound to a live destination: the new items join the same pending entry
   -- (a queue call nested inside that entry's own add_item lands here too, G-921) and the
   -- runtime view is NOT written for them -- the entry is their owner, and a later registration
   -- of the same source must never move them a second time through the view.
   local bound = false
   if added > 0 and rec.destination ~= nil and _destination_state(rec.destination) ~= 'invalid' then
      V080._v526_bind(self, rec, source_id, nil, nil, nil)
      bound = true
   end
   return rec, added, bound
end

-- Binds the record to its destination (when given) and hands every unconfirmed, not-uncertain
-- item to the destination's V-332 pending entry with a source token per slot.
function V080._v526_bind(self, rec, source_id, storage, category, group_id)
   if storage ~= nil then
      rec.destination, rec.category, rec.group_id, rec.reason = storage, category, group_id, nil
   end
   local dest = rec.destination
   if dest == nil then
      return nil, 0
   end
   local fresh = {}
   for _, item in pairs(rec.items) do
      if rec.uncertain[_item_key(item)] == nil then fresh[#fresh + 1] = item end
   end
   local entry, added = _pend(self, fresh, dest, true)
   entry.sources = entry.sources or {}
   for k, item in pairs(entry.items) do
      if entry.sources[k] == nil then
         for _, mine in pairs(rec.items) do
            if mine == item then entry.sources[k] = source_id; break end
         end
      end
   end
   _v526_c.bound_items = _v526_c.bound_items + added
   _mark(self)
   return entry, added
end

-- The V-332 receipt for one slot: confirmed in the pending entry (already cleared by the caller)
-- and in the source record; a settled record is dropped.
function V080._v526_confirm(self, entry, k, item)
   local source_id = entry.sources and entry.sources[k]
   if source_id == nil then return end
   entry.sources[k] = nil
   local journal = _v526_journal(self)
   local rec = journal[source_id]
   if rec == nil then return end
   local key = _item_key(item)
   rec.confirmed[key] = true
   for i, mine in pairs(rec.items) do
      if mine == item or _item_key(mine) == key then rec.items[i] = nil end
   end
   _v526_c.confirmed = _v526_c.confirmed + 1
   _v526_drop_if_settled(self, journal, source_id, rec)
   _mark(self)
end

-- A slot whose item vanished before the serve (destroyed meanwhile) leaves its source record
-- too: it is neither confirmed nor uncertain, and a record kept alive by a dead item would never
-- settle.
function V080._v526_gone(self, entry, k, item)
   local source_id = entry.sources and entry.sources[k]
   if source_id == nil then return end
   entry.sources[k] = nil
   local journal = _v526_journal(self)
   local rec = journal[source_id]
   if rec == nil then return end
   if item ~= nil then
      local key = _item_key(item)
      for i, mine in pairs(rec.items) do
         if mine == item or _item_key(mine) == key then rec.items[i] = nil end
      end
   end
   _v526_c.gone = _v526_c.gone + 1
   _v526_drop_if_settled(self, journal, source_id, rec)
   _mark(self)
end

-- After a failed serve: every slot the pending entry marks uncertain is uncertain in its source
-- record too (explicit debt, never re-admitted, never replayed).
function V080._v526_uncertain(self, entry)
   if entry.sources == nil then return end
   local journal = _v526_journal(self)
   for k, flagged in pairs(entry.uncertain or {}) do
      local source_id = flagged and entry.sources[k]
      local rec = source_id and journal[source_id]
      local item = entry.items[k]
      if rec ~= nil and item ~= nil then
         local key = _item_key(item)
         if rec.uncertain[key] == nil then
            rec.uncertain[key] = true
            _v526_c.uncertain = _v526_c.uncertain + 1
         end
      end
   end
   _mark(self)
end

-- The pending entry's destination died: its sources keep their unconfirmed items with a reason
-- and lose the binding, so the next registration of the same source binds again.
function V080._v526_release(self, entry)
   if entry.sources == nil then return end
   local journal = _v526_journal(self)
   local seen = {}
   for k, source_id in pairs(entry.sources) do
      local rec = journal[source_id]
      if rec ~= nil and not seen[source_id] then
         seen[source_id] = true
         rec.destination, rec.category, rec.group_id = nil, nil, nil
         rec.reason = 'destination destroyed before the transfer confirmed'
         _v526_c.released = _v526_c.released + 1
      end
   end
   _mark(self)
end

-- Replica of register_storage (:161-174): the shipped _add_storage first; a journaled source is
-- bound and admitted through the V-332 pending entry (served now when the inventory is ready,
-- resumed by the inventory listener or a later registration otherwise); an unjournaled source
-- keeps the shipped lines :165-172.
function V080._v526_register(self, entity, category, group_id)
   local storage = self:_add_storage(entity, category, group_id)
   local id = entity:get_id()
   local rec = _v526_journal(self)[id]
   if rec == nil then
      if self._can_transfer_items then
         self:_transfer_queued_items(self._queued_items[id], storage)
         self._queued_items[id] = nil
      else
         self._queued_destination_storage[id] = storage
      end
      return storage
   end
   -- The shipped loss: the runtime view already dropped this source (inventory became ready
   -- before the node registered) while the journal still owns its items.
   local view_gone = self._queued_items[id] == nil and next(rec.items) ~= nil
   local _, handed = V080._v526_bind(self, rec, id, storage, category, group_id)
   _v526_c.bound = _v526_c.bound + 1
   self._queued_items[id] = nil                  -- the view is not an owner for this source
   self._queued_destination_storage[id] = nil
   if view_gone and handed > 0 then
      if V080._v526_cell_active then
         _v526_c.cell_recovered = _v526_c.cell_recovered + 1
      else
         _v526_c.recovered = _v526_c.recovered + 1
         if _v526_c.delivered == 0 then
            _v526_c.delivered = 1
            log:always('V526 DELIVERED #1 %d item(s) queued from %s before the inventory was ready are bound to %s from the saved source journal (the shipped view had already dropped them)', handed, tostring(entity), tostring(storage))
         end
      end
   end
   if self._can_transfer_items then
      _v526_c.served_ready = _v526_c.served_ready + 1
      _resume_pending(self)   -- ready destinations serve now; an unactivated one takes the V-332 per-loop retry
   end
   return storage
end

-- Harness/offline view of one source record (counts only, never entity references).
function V080._v526_status(self, source_id)
   local sv = rawget(self, '_sv')
   local journal = sv and sv._aoc_v526_sources
   local rec = journal and journal[source_id]
   if rec == nil then return nil end
   return { generation = rec.generation, items = _v526_count(rec.items), confirmed = _v526_count(rec.confirmed),
            uncertain = _v526_count(rec.uncertain), bound = rec.destination ~= nil, reason = rec.reason }
end

local function _v526_source_journal()
   _assert_ace_version()
   assert(radiant.util.get_config('v526_fix', true) ~= false, 'kill switch mods.aoc.v526_fix=false')
   local UniversalStorage = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
   assert(rawget(UniversalStorage, '_aoc_v332') == true, 'V-332 replicas not installed (shared admission)')
   assert(rawget(UniversalStorage, '_aoc_v526') == nil, 'already patched')
   local old_queue = UniversalStorage.queue_items_for_transfer_on_registration
   local old_register = UniversalStorage.register_storage
   local add_storage = UniversalStorage._add_storage
   local function pin(fn, name, lo, hi)
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('universal_storage', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   pin(old_queue, 'queue_items_for_transfer_on_registration', 152, 156)
   pin(old_register, 'register_storage', 161, 174)
   pin(add_storage, '_add_storage', 263, 332)
   local MPG = require 'lib.mp_gate'
   UniversalStorage._aoc_v526 = true
   UniversalStorage._aoc_v526_old = { queue = old_queue, register = old_register }
   UniversalStorage.queue_items_for_transfer_on_registration = function(self, entity, items)
      if MPG.latched() then
         _v526_c.delegated_mp = _v526_c.delegated_mp + 1
         return old_queue(self, entity, items)
      end
      local _, _, bound = V080._v526_queue(self, entity, items)   -- the saved owner exists before the shipped view
      if bound then return end                   -- slots handed to a live pending entry are owned there, not by the view
      return old_queue(self, entity, items)      -- the runtime view stays as shipped
   end
   UniversalStorage.register_storage = function(self, entity, category, group_id)
      if MPG.latched() then
         _v526_c.delegated_mp = _v526_c.delegated_mp + 1
         return old_register(self, entity, category, group_id)
      end
      return V080._v526_register(self, entity, category, group_id)
   end
end

-- V-332 (reopened G-809): own kill switch, pinned ACE bodies, MP -> stock first.
local function _s9b_universal_storage_transfer()
   _assert_ace_version()
   assert(radiant.util.get_config('v332_fix', true) ~= false, 'kill switch mods.aoc.v332_fix=false')
   local UniversalStorage = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
   local old_all = UniversalStorage._transfer_all_queued_items
   local old_one = UniversalStorage._transfer_queued_items
   assert(type(old_all) == 'function', '_transfer_all_queued_items missing')
   assert(type(old_one) == 'function', '_transfer_queued_items missing')
   assert(rawget(UniversalStorage, '_aoc_v332') == nil, 'already patched')
   local d1 = debug.getinfo(old_all, 'S')
   assert(d1.short_src:find('universal_storage', 1, true) and d1.linedefined == 432 and d1.lastlinedefined == 445,
      '_transfer_all_queued_items is not the ACE body: ' .. tostring(d1.short_src) .. ':' .. tostring(d1.linedefined) .. '-' .. tostring(d1.lastlinedefined))
   local d2 = debug.getinfo(old_one, 'S')
   assert(d2.short_src:find('universal_storage', 1, true) and d2.linedefined == 447 and d2.lastlinedefined == 460,
      '_transfer_queued_items is not the ACE body: ' .. tostring(d2.short_src) .. ':' .. tostring(d2.linedefined) .. '-' .. tostring(d2.lastlinedefined))
   local MPG = require 'lib.mp_gate'
   _s9b_trace = radiant.util.get_config('v332_trace', false) == true
   UniversalStorage._aoc_v332 = true
   UniversalStorage._aoc_v332_old = { all = old_all, one = old_one }
   UniversalStorage._transfer_all_queued_items = function(self)
      if MPG.latched() then return old_all(self) end   -- SP-only, stock first
      return V080._transfer_all_queued_items(self)
   end
   UniversalStorage._transfer_queued_items = function(self, queued, storage, skip_reset)
      if MPG.latched() then return old_one(self, queued, storage, skip_reset) end
      return V080._transfer_queued_items(self, queued, storage, skip_reset)
   end
end

-- Disabled reference implementation. Reducing the elf sight radius changes a
-- deliberate faction trait and must never be enabled as a transparent fix.
local function _a19_elf_sensor_radius()
   _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local json = radiant.resources.load_json('/stonehearth_ace/mixins/base_elf/base_elf.json')
   assert(type(json) == 'table', 'base_elf mixin missing')
   local sensor_list = json.components and json.components.sensor_list
   local sight = sensor_list and sensor_list.sensors and sensor_list.sensors.sight
   assert(type(sight) == 'table', 'base_elf sight sensor missing')
   -- Apply only to the locked value so later ACE tuning is left untouched.
   assert(sight.radius == 128, 'unexpected base_elf sight radius: ' .. tostring(sight.radius))
   sight.radius = 64
end

function V080.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('v0.8.0 bundle installing (%s)', tostring(ctx))
   if rawget(_G, 'stonehearth_ace') then
      _fix('s9b_universal_storage_transfer', _s9b_universal_storage_transfer)
      _fix('v526_fix', _v526_source_journal)
      -- The elf radius experiment remains disabled.
   end
end

return V080
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3becd8b3
