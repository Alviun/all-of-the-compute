-- V-334 read-only census: ACE StorageComponent filter-cache growth.
--
-- Mechanism (path-traced 2026-08-20):
--   ace_storage_component.lua:328-339  _get_filter_cache creates one cache
--     entry per unique filter_fn key and bumps _num_storage_filter_caches.
--   ace_storage_component.lua:344-349  reset_storage_filter_caches clears
--     contents but KEEPS the keys.
--   ace_storage_component.lua:351-358  reconsider iterates ALL entries per
--     reconsidered item (live body is AOC's replica, quick_wins.lua:104-109).
--   restock_director.lua:782-788,806   a fresh best_filter_fn closure per
--     errand is handed to NearbyItemSearch, whose storage probe
--     (nearby_item_search.lua:52) calls eval_best_passing_item
--     (ace_storage_component.lua:401-402) on every candidate storage.
-- Keys are only dropped by drop_all (:530) and destroy (:182).
--
-- This module observes only: wrappers count creations (attributed to the
-- eval/contains call lanes), closure-identity reuse vs fanout, reconsider
-- volume, reset/drop_all/destroy behavior, and a periodic live census over
-- a weak storage registry. No behavior is changed anywhere (G-332: census
-- first, no prune/memo). Gate: v334_census (default off).

local V334 = {}

local _installed = false
local _ctx = nil   -- call-lane tag while inside eval/contains wrappers

local _c = {
   creates = 0, creates_eval = 0, creates_contains = 0, creates_other = 0,
   creates_ffk = 0, creates_anon = 0,
   distinct_fns = 0, fanout_creates = 0, cache_hits = 0,
   ffk_calls = 0, ffk_distinct = 0, key_conflict_hits = 0,
   items_copied = 0, fanout_age_s_x10 = 0, create_wall_us = 0,
   reconsiders = 0, reconsider_entries = 0, reconsider_clock_us = 0,
   resets = 0, reset_keys_before = 0, reset_key_drop = 0,
   dropalls = 0, dropall_residual = 0,
   destroys = 0, activations = 0,
   census_storages = 0, census_entries = 0, census_max = 0,
   census_invalid = 0, census_keys = 0,
   err = 0,
}
V334.counters = _c

-- Weak keys: closures and component instances must stay collectable.
local _fn_seen = setmetatable({}, { __mode = 'k' })
local _storages = setmetatable({}, { __mode = 'k' })

-- G-334 attribution: per-closure metadata. src is 'ffk:<ns>:<key>' when
-- the fn came through AiService:filter_from_key (memoized, so those
-- identities are bounded by key cardinality) or 'anon' for ad-hoc
-- closures (e.g. RestockDirector's per-errand best_filter_fn,
-- restock_director.lua:782-788). Weak keys keep dead closures
-- collectable; cumulative counters live in _c so totals survive GC.
local _fn_meta = setmetatable({}, { __mode = 'k' })
local _next_fn_id = 0

-- G-336: per-namespace aggregation (calls, distinct keys, creates,
-- collision candidates) plus key-collision detection: a memo hit whose
-- PASSED impl closure comes from a different callsite than the
-- registered one means two code paths share a key -- the first
-- registered closure silently serves both (tag-variant warning).
local _ns = {}
local _ns_n = 0
local NS_CAP = 64

-- High-resolution wall clock via the same probe as v590 (os.clock is
-- absent from the sandbox; _host:get_realtime_us is the working source).
local _clock = nil
-- V301-EXEMPT: clock failure is observable as clock=none in V334ATTR.
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   if type(picked) == 'table' and type(picked.now) == 'function' then
      _clock = picked.now
   elseif type(picked) == 'function' then
      _clock = picked
   end
end)

local function _impl_site(fn)
   local site = '?'
   -- V301-EXEMPT: failure is observable as the '?' site marker.
   pcall(function()
      local dbg = rawget(_G, 'debug')
      if type(dbg) == 'table' and type(dbg.getinfo) == 'function' then
         local info = dbg.getinfo(fn, 'S')
         if info and info.short_src then
            site = tostring(info.short_src) .. ':' .. tostring(info.linedefined)
         end
      end
   end)
   return site
end

local function _ns_slot(namespace)
   local key = tostring(namespace)
   local slot = _ns[key]
   if slot == nil then
      if _ns_n >= NS_CAP then
         key = '~overflow'
         slot = _ns[key]
      end
      if slot == nil then
         slot = { calls = 0, keys = 0, creates = 0, conflicts = 0,
                  items = 0, wall_us = 0, t_first = nil, t_last = 0 }
         _ns[key] = slot
         _ns_n = _ns_n + 1
      end
   end
   return slot
end

local function _count_keys(t)
   local n = 0
   if type(t) == 'table' then
      for _ in pairs(t) do
         n = n + 1
      end
   end
   return n
end

local function _note_create(self, filter_fn)
   local now = radiant.get_realtime()
   _c.creates = _c.creates + 1
   if _ctx == 'eval' then
      _c.creates_eval = _c.creates_eval + 1
   elseif _ctx == 'contains' then
      _c.creates_contains = _c.creates_contains + 1
   else
      _c.creates_other = _c.creates_other + 1
   end

   local meta = _fn_meta[filter_fn]
   if meta == nil then
      _next_fn_id = _next_fn_id + 1
      -- Callsite digest: short_src:linedefined is a stable constant per
      -- closure-creation site, so every anon family maps to an exact
      -- source line (read-only; evaluated once per distinct closure).
      local site = _impl_site(filter_fn)
      local src = (site ~= '?') and ('anon:' .. site) or 'anon'
      meta = { id = _next_fn_id, src = src, lane = _ctx or 'other',
               t_first = now, t_last = now, creates = 0, items = 0 }
      _fn_meta[filter_fn] = meta
   end
   if meta.ns ~= nil then
      local okn = pcall(function()
         local slot = _ns_slot(meta.ns)
         slot.creates = slot.creates + 1
         if slot.t_first == nil then
            slot.t_first = now
         end
         slot.t_last = now
      end)
      if not okn then
         _c.err = _c.err + 1
      end
   end
   if meta.src:sub(1, 4) == 'ffk:' then
      _c.creates_ffk = _c.creates_ffk + 1
   else
      _c.creates_anon = _c.creates_anon + 1
   end
   meta.creates = meta.creates + 1
   meta.t_last = now

   -- Bytes proxy: every new cache entry shallow-copies the storage's
   -- item map (ace_storage_component.lua:331-335).
   local n_items = 0
   local sv = self._sv
   if type(sv) == 'table' and type(sv.items) == 'table' then
      for _ in pairs(sv.items) do
         n_items = n_items + 1
      end
   end
   _c.items_copied = _c.items_copied + n_items
   meta.items = meta.items + n_items
   if meta.ns ~= nil then
      pcall(function()
         _ns_slot(meta.ns).items = _ns_slot(meta.ns).items + n_items
      end)
   end

   if _fn_seen[filter_fn] then
      -- Same closure identity creating an entry in ANOTHER storage:
      -- the fanout signal. Reuse-age tells one-shot closures (age ~0)
      -- from long-lived keyed filters (age grows).
      _c.fanout_creates = _c.fanout_creates + 1
      _c.fanout_age_s_x10 = _c.fanout_age_s_x10
         + math.floor((now - meta.t_first) * 10 + 0.5)
   else
      _fn_seen[filter_fn] = true
      _c.distinct_fns = _c.distinct_fns + 1
   end
   _storages[self] = true
end

local function _install(log)
   local SC = require 'stonehearth.components.storage.storage_component'
   -- Fail-loud form asserts: the patch disables itself if ACE changed shape.
   assert(type(SC._get_filter_cache) == 'function', '_get_filter_cache missing')
   assert(type(SC.eval_best_passing_item) == 'function', 'eval_best_passing_item missing')
   assert(type(SC.storage_contains_filter_fn) == 'function', 'storage_contains_filter_fn missing')
   assert(type(SC.reconsider_entity_in_filter_caches) == 'function', 'reconsider missing')
   assert(type(SC.reset_storage_filter_caches) == 'function', 'reset missing')
   assert(type(SC.drop_all) == 'function', 'drop_all missing')
   assert(type(SC.activate) == 'function', 'activate missing')

   local old_get = SC._get_filter_cache
   SC._get_filter_cache = function(self, filter_fn)
      local cache_tbl = self._storage_filter_cache
      if type(cache_tbl) == 'table' and cache_tbl[filter_fn] ~= nil then
         _c.cache_hits = _c.cache_hits + 1
         return old_get(self, filter_fn)
      end
      local okc = pcall(_note_create, self, filter_fn)
      if not okc then
         _c.err = _c.err + 1
      end
      -- G-337: separate CREATION wall (entry setup + item-map shallow
      -- copy in the stock body), attributed per namespace when known.
      if _clock then
         local t0 = _clock()
         local cache = old_get(self, filter_fn)
         local us = math.floor((_clock() - t0) * 1000000 + 0.5)
         _c.create_wall_us = _c.create_wall_us + us
         local okw = pcall(function()
            local meta = _fn_meta[filter_fn]
            if meta ~= nil and meta.ns ~= nil then
               _ns_slot(meta.ns).wall_us = _ns_slot(meta.ns).wall_us + us
            end
         end)
         if not okw then
            _c.err = _c.err + 1
         end
         return cache
      end
      return old_get(self, filter_fn)
   end
   V334._stock_get_filter_cache = old_get

   local old_eval = SC.eval_best_passing_item
   SC.eval_best_passing_item = function(self, filter_fn, is_max_rating_fn)
      local prev = _ctx
      _ctx = 'eval'
      -- V301-EXEMPT: rethrows below -- the error reaches the stock path.
      local ok, res = pcall(old_eval, self, filter_fn, is_max_rating_fn)
      _ctx = prev
      if not ok then
         error(res, 0)
      end
      return res
   end

   local old_contains = SC.storage_contains_filter_fn
   SC.storage_contains_filter_fn = function(self, filter_fn)
      local prev = _ctx
      _ctx = 'contains'
      -- V301-EXEMPT: rethrows below -- the error reaches the stock path.
      local ok, res = pcall(old_contains, self, filter_fn)
      _ctx = prev
      if not ok then
         error(res, 0)
      end
      return res
   end

   local old_rec = SC.reconsider_entity_in_filter_caches
   SC.reconsider_entity_in_filter_caches = function(self, item_id, item)
      _c.reconsiders = _c.reconsiders + 1
      local n = self._num_storage_filter_caches
      if type(n) == 'number' then
         _c.reconsider_entries = _c.reconsider_entries + n
      end
      if _clock then
         local t0 = _clock()
         local r = old_rec(self, item_id, item)
         _c.reconsider_clock_us = _c.reconsider_clock_us
            + math.floor((_clock() - t0) * 1000000 + 0.5)
         return r
      end
      return old_rec(self, item_id, item)
   end

   local old_reset = SC.reset_storage_filter_caches
   SC.reset_storage_filter_caches = function(self)
      _c.resets = _c.resets + 1
      local before = _count_keys(self._storage_filter_cache)
      _c.reset_keys_before = _c.reset_keys_before + before
      local r = old_reset(self)
      -- Detector that CAN alarm (rule beside FINDINGS section 54): reset is
      -- documented to keep keys; a drop here means the mechanism changed.
      if _count_keys(self._storage_filter_cache) ~= before then
         _c.reset_key_drop = _c.reset_key_drop + 1
      end
      return r
   end

   local old_drop = SC.drop_all
   SC.drop_all = function(self, fallback_location, priority_location)
      _c.dropalls = _c.dropalls + 1
      local r = old_drop(self, fallback_location, priority_location)
      -- drop_all replaces the cache table and zeroes the count (:530-531);
      -- a nonzero residual afterwards means the mechanism changed.
      local n = self._num_storage_filter_caches
      if type(n) == 'number' and n ~= 0 then
         _c.dropall_residual = _c.dropall_residual + 1
      end
      return r
   end

   local old_activate = SC.activate
   SC.activate = function(self)
      _c.activations = _c.activations + 1
      _storages[self] = true
      return old_activate(self)
   end

   -- Attribution source: AiService:filter_from_key memoizes per
   -- (namespace, key) (ai_service.lua:548-565, vanilla body -- ACE does
   -- not patch it). Tag the returned fn so keyed (bounded) identities
   -- separate from ad-hoc closures in the census.
   -- C-274 correction: wrapping the CLASS table missed every live call
   -- (ffk_calls=0 while place_item/eating callsites demonstrably call
   -- stonehearth.ai:filter_from_key) -- the service instance does not
   -- dispatch through the class table for this method. The wrapper is
   -- therefore installed on the INSTANCE (deferred until stonehearth.ai
   -- exists); the instance field wins every lookup order.
   local AiService = require 'stonehearth.services.server.ai.ai_service'
   assert(type(AiService.filter_from_key) == 'function', 'filter_from_key missing')
   V334._stock_filter_from_key = AiService.filter_from_key
   -- The wrapper is built per install site around the CURRENT live
   -- method: v290's z4 mirror wraps the INSTANCE (v290_wins.lua:62-82),
   -- so delegating to the class original here would silently bypass the
   -- mirror (interaction bug caught 2026-08-20 -- census runs starved
   -- the mirror of new registrations).
   local mk_ffk_wrapper = function(delegate)
      return function(self, namespace, filter_key, filter_impl_fn)
      local fn = delegate(self, namespace, filter_key, filter_impl_fn)
      local okt = pcall(function()
         _c.ffk_calls = _c.ffk_calls + 1
         local slot = _ns_slot(namespace)
         slot.calls = slot.calls + 1
         if type(fn) == 'function' then
            local meta = _fn_meta[fn]
            if meta == nil then
               _next_fn_id = _next_fn_id + 1
               local now = radiant.get_realtime()
               meta = { id = _next_fn_id, src = 'anon', lane = 'ffk',
                        t_first = now, t_last = now, creates = 0, items = 0 }
               _fn_meta[fn] = meta
            end
            if meta.src:sub(1, 4) ~= 'ffk:' then
               local key = tostring(namespace) .. ':' .. tostring(filter_key)
               if #key > 80 then
                  key = key:sub(1, 80)
               end
               meta.src = 'ffk:' .. key
               meta.ns = tostring(namespace)
               meta.reg_site = _impl_site(filter_impl_fn)
               _c.ffk_distinct = _c.ffk_distinct + 1
               slot.keys = slot.keys + 1
            elseif type(filter_impl_fn) == 'function' then
               -- Memo hit: a passed impl from ANOTHER callsite than the
               -- registered one means two code paths share this key and
               -- the first registered closure silently serves both
               -- (G-336 tag-variant warning).
               local site = _impl_site(filter_impl_fn)
               if meta.reg_site ~= nil and site ~= '?' and site ~= meta.reg_site then
                  _c.key_conflict_hits = _c.key_conflict_hits + 1
                  slot.conflicts = slot.conflicts + 1
                  meta.conflicts = (meta.conflicts or 0) + 1
               end
            end
         end
      end)
      if not okt then
         _c.err = _c.err + 1
      end
      return fn
      end
   end

   -- Instance install (the live service does not dispatch this method
   -- through the class table), deferred until stonehearth.ai exists;
   -- the wrapper delegates to the CURRENT instance method so earlier
   -- instance wraps (v290's mirror) stay in the chain.
   V334._install_ffk_instance = function()
      local sh = rawget(_G, 'stonehearth')
      local svc = sh and rawget(sh, 'ai')
      if type(svc) ~= 'table' then
         return false
      end
      if rawget(svc, '_sperf_v334_ffk') then
         return true
      end
      local prev = svc.filter_from_key
      if type(prev) ~= 'function' then
         return false
      end
      rawset(svc, '_sperf_v334_ffk', true)
      rawset(svc, 'filter_from_key', mk_ffk_wrapper(prev))
      return true
   end
   pcall(V334._install_ffk_instance)

   -- M9: unclasslib renames destroy to __user_destroy.
   local destroy_name = (type(SC.__user_destroy) == 'function')
      and '__user_destroy' or 'destroy'
   assert(type(SC[destroy_name]) == 'function', 'destroy form missing')
   local old_destroy = SC[destroy_name]
   SC[destroy_name] = function(self)
      _c.destroys = _c.destroys + 1
      _storages[self] = nil
      return old_destroy(self)
   end
end

-- Periodic live census over the weak registry (read-only, pcall-guarded).
local function _sweep()
   local storages, entries, max_n, invalid, keys = 0, 0, 0, 0, 0
   for comp in pairs(_storages) do
      local ok = pcall(function()
         local e = comp._entity
         if e == nil or not e:is_valid() then
            invalid = invalid + 1
            return
         end
         local n = comp._num_storage_filter_caches
         if type(n) ~= 'number' then
            n = 0
         end
         storages = storages + 1
         entries = entries + n
         if n > max_n then
            max_n = n
         end
         -- Actual key count: with v334_weak_fix the creation counter no longer
         -- equals the live keys (dead closures release their entries at GC).
         local t = rawget(comp, '_storage_filter_cache')
         if type(t) == 'table' then
            for _ in pairs(t) do keys = keys + 1 end
         end
      end)
      if not ok then
         _c.err = _c.err + 1
      end
   end
   _c.census_storages = storages
   _c.census_entries = entries
   _c.census_keys = keys
   _c.census_max = max_n
   _c.census_invalid = invalid
end

-- Positive control (FINDINGS section 54: an instrument must provably alarm).
-- Runs against a minimal fake self through the stock delegate AND through
-- the wrapped class method, then zeroes every counter so the census starts
-- clean. Legs:
--   1. two distinct closures through stock => count goes +2
--   2. reused first closure through stock  => count stays (+0)
--   3. new closure through WRAPPED method  => creates +1, distinct +1
--   4. reused closure through WRAPPED      => creates +0 (a +1 here would
--      inflate the census -- this is the alarm direction)
--   5. same closure on a SECOND fake self  => fanout_creates +1
--   6. filter_from_key tags exactly once; memoization returns the SAME
--      fn and must NOT double-tag (alarm direction); its creates count
--      as keyed and the item-map copy is sized exactly
local function _run_control(log)
   local fails = {}
   local function check(cond, label)
      if not cond then
         fails[#fails + 1] = label
      end
   end
   local function mk_fake()
      return {
         _storage_filter_cache = {},
         _num_storage_filter_caches = 0,
         _sv = { items = {} },
      }
   end
   local stock = V334._stock_get_filter_cache
   check(type(stock) == 'function', 'stock_delegate')

   local fake = mk_fake()
   local fn_a = function() return true end
   local fn_b = function() return false end
   stock(fake, fn_a)
   stock(fake, fn_b)
   check(fake._num_storage_filter_caches == 2, 'stock_plus2')
   stock(fake, fn_a)
   check(fake._num_storage_filter_caches == 2, 'stock_reuse_plus0')

   local SC = require 'stonehearth.components.storage.storage_component'
   local fake2 = mk_fake()
   local fn_c = function() return 1 end
   local c0, d0, f0 = _c.creates, _c.distinct_fns, _c.fanout_creates
   local an0 = _c.creates_anon
   SC._get_filter_cache(fake2, fn_c)
   check(_c.creates == c0 + 1, 'wrapped_create_counted')
   check(_c.distinct_fns == d0 + 1, 'wrapped_distinct_counted')
   check(_c.creates_anon == an0 + 1, 'anon_lane_attributed')
   SC._get_filter_cache(fake2, fn_c)
   check(_c.creates == c0 + 1, 'wrapped_reuse_not_counted')
   local fake3 = mk_fake()
   SC._get_filter_cache(fake3, fn_c)
   check(_c.creates == c0 + 2, 'fanout_create_counted')
   check(_c.fanout_creates == f0 + 1, 'fanout_attributed')

   -- Attribution legs (G-334): a filter_from_key identity is tagged
   -- ffk exactly once (memoization must return the SAME fn -- a second
   -- tag would inflate the keyed census: alarm direction), and its
   -- creates count as keyed, with the item-map copy sized correctly.
   -- The wrapper lives on the INSTANCE (v290-chain preserved); the
   -- control must therefore go through stonehearth.ai. Control keys use
   -- the aoc:v334 namespace; the inert registry/mirror entries are
   -- namespaced and never looked up by game code.
   local svc = rawget(rawget(_G, 'stonehearth') or {}, 'ai')
   check(type(svc) == 'table' and rawget(svc, '_sperf_v334_ffk') == true, 'instanswrap_installerad')
   local fn_d_impl = function() return true end
   local k0 = _c.ffk_distinct
   local fn_d = svc.filter_from_key(svc, 'aoc:v334:control', 'k1', fn_d_impl)
   check(_c.ffk_distinct == k0 + 1, 'ffk_tagged_once')
   local fn_d2 = svc.filter_from_key(svc, 'aoc:v334:control', 'k1', function() end)
   check(fn_d2 == fn_d, 'ffk_memoization_intact')
   check(_c.ffk_distinct == k0 + 1, 'ffk_not_double_tagged')
   local fake4 = mk_fake()
   fake4._sv.items = { a = true, b = true }
   local kf0, it0 = _c.creates_ffk, _c.items_copied
   SC._get_filter_cache(fake4, fn_d)
   check(_c.creates_ffk == kf0 + 1, 'ffk_lane_attributed')
   check(_c.items_copied == it0 + 2, 'items_copied_sized')

   -- Key-collision legs (G-336): the same key registered from one
   -- callsite and then requested with an impl from a DIFFERENT callsite
   -- must be flagged as a conflict candidate; the same callsite must not.
   local kc0 = _c.key_conflict_hits
   local impl_a = function() return 'a' end
   local impl_b =
      function() return 'b' end
   local fn_e = svc.filter_from_key(svc, 'aoc:v334:control2', 'kc', impl_a)
   svc.filter_from_key(svc, 'aoc:v334:control2', 'kc', impl_b)
   check(_c.key_conflict_hits == kc0 + 1, 'key_conflict_detected')
   svc.filter_from_key(svc, 'aoc:v334:control2', 'kc', impl_a)
   check(_c.key_conflict_hits == kc0 + 1, 'same_site_not_flagged')

   -- Remove control residue and zero every counter. (The inert
   -- 'aoc:v334:control' registry entry in ALL_FILTERS cannot be removed
   -- from outside; nothing ever looks that namespace up.)
   _fn_seen[fn_a] = nil
   _fn_seen[fn_b] = nil
   _fn_seen[fn_c] = nil
   _fn_seen[fn_d] = nil
   _fn_meta[fn_c] = nil
   _fn_meta[fn_d] = nil
   _fn_meta[fn_e] = nil
   _storages[fake2] = nil
   _storages[fake3] = nil
   _storages[fake4] = nil
   _ns['aoc:v334:control'] = nil
   _ns['aoc:v334:control2'] = nil
   for k in pairs(_c) do
      _c[k] = 0
   end

   log:always('V334CONTROL %s legs=17%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

local function _start_telemetry(log)
   -- 5 s tick, SUMMARY every 12th tick, FINAL within 5 s of benchmark_done
   -- (standard pattern per v150_wins; a 60 s tick loses FINAL under
   -- save_pair's 5 s post-RESULT kill).
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v334 census', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      if type(V334._install_ffk_instance) == 'function' then
         local oki, done_inst = pcall(V334._install_ffk_instance)
         if oki and done_inst then
            V334._install_ffk_instance = nil
         end
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      pcall(_sweep)
      local tag = finished and 'FINAL' or 'SUMMARY'
      log:always('V334CENSUS %s creates=%d eval=%d contains=%d other=%d distinct=%d fanout=%d hits=%d rec=%d rec_entries=%d rec_us=%d resets=%d reset_keys=%d reset_drop=%d dropalls=%d drop_resid=%d destroys=%d activations=%d live_storages=%d live_entries=%d live_keys=%d live_max=%d invalid=%d err=%d',
         tag,
         _c.creates, _c.creates_eval, _c.creates_contains, _c.creates_other,
         _c.distinct_fns, _c.fanout_creates, _c.cache_hits,
         _c.reconsiders, _c.reconsider_entries, _c.reconsider_clock_us,
         _c.resets, _c.reset_keys_before, _c.reset_key_drop,
         _c.dropalls, _c.dropall_residual,
         _c.destroys, _c.activations,
         _c.census_storages, _c.census_entries, _c.census_keys, _c.census_max,
         _c.census_invalid, _c.err)
      -- G-334 attribution line: keyed (bounded) vs anonymous closures,
      -- entries copied (bytes proxy) and average reuse-age at fanout.
      local avg_age_x10 = 0
      if _c.fanout_creates > 0 then
         avg_age_x10 = math.floor(_c.fanout_age_s_x10 / _c.fanout_creates + 0.5)
      end
      log:always('V334ATTR %s ffk_calls=%d ffk_distinct=%d key_conflicts=%d creates_ffk=%d creates_anon=%d items_copied=%d create_wall_us=%d fanout_avg_age_ds=%d clock=%s',
         tag, _c.ffk_calls, _c.ffk_distinct, _c.key_conflict_hits,
         _c.creates_ffk, _c.creates_anon,
         _c.items_copied, _c.create_wall_us, avg_age_x10,
         _clock and 'hi' or 'none')
      -- G-336/G-337 per-namespace aggregation: calls/keys/creates/
      -- conflicts plus items copied, creation wall, live closures and
      -- first-to-last-use span.
      pcall(function()
         local live = {}
         for _, m in pairs(_fn_meta) do
            if m.ns ~= nil then
               live[m.ns] = (live[m.ns] or 0) + 1
            end
         end
         local parts = {}
         for name, s in pairs(_ns) do
            local span = 0
            if s.t_first ~= nil then
               span = math.floor(s.t_last - s.t_first + 0.5)
            end
            parts[#parts + 1] = string.format('%s calls=%d keys=%d creates=%d conflicts=%d items=%d wall_us=%d live=%d span_s=%d',
               name, s.calls, s.keys, s.creates, s.conflicts,
               s.items, s.wall_us, live[name] or 0, span)
         end
         log:always('V334NS %s [%s]', tag, table.concat(parts, ' | '))
      end)
      -- Top creators among still-live closures (weak map = live only).
      pcall(function()
         local top = {}
         for fn, m in pairs(_fn_meta) do
            if m.creates > 0 then
               top[#top + 1] = m
            end
         end
         table.sort(top, function(a, b) return a.creates > b.creates end)
         local parts = {}
         for i = 1, math.min(5, #top) do
            local m = top[i]
            parts[#parts + 1] = string.format('#%d %s lane=%s creates=%d items=%d age_s=%d',
               m.id, m.src, tostring(m.lane), m.creates, m.items,
               math.floor(m.t_last - m.t_first + 0.5))
         end
         log:always('V334TOP %s [%s]', tag, table.concat(parts, ' | '))
      end)
      if finished then
         -- V-334 HEAP ARM (G-363: only the retained-heap byte probe
         -- remains; the CPU fix was rejected). Post-RESULT and disposable:
         -- measure the caches' ACTUAL retained footprint by full-GC
         -- delta around DROPPING every live storage's filter caches in
         -- drop_all's own form (ace_storage_component.lua:530-531: a fresh
         -- table and a zeroed count). The earlier reset-API form measured
         -- 19 bytes/entry in Ottoman (batch61) because reset re-copies
         -- the item map into every entry (:347) and frees only `passed`.
         -- Gate v334_heap.
         if radiant.util.get_config('v334_heap', false) == true then
            pcall(function()
               collectgarbage('collect'); collectgarbage('collect')
               local kb0 = collectgarbage('count')
               local entries_before = _c.census_entries
               local dropped_storages = 0
               for comp in pairs(_storages) do
                  local okd = pcall(function()
                     if comp._entity and comp._entity:is_valid() then
                        comp._storage_filter_cache = {}
                        comp._num_storage_filter_caches = 0
                        dropped_storages = dropped_storages + 1
                     end
                  end)
                  if not okd then _c.err = _c.err + 1 end
               end
               collectgarbage('collect'); collectgarbage('collect')
               local kb1 = collectgarbage('count')
               local retained_kb = kb0 - kb1
               local bpe = 0
               if entries_before > 0 then
                  bpe = math.floor((retained_kb * 1024) / entries_before + 0.5)
               end
               log:always('V334HEAP retained_kb=%d entries=%d keys=%d bytes_per_entry=%d dropped_storages=%d kb_before=%d kb_after=%d',
                  math.floor(retained_kb + 0.5), entries_before, _c.census_keys, bpe,
                  dropped_storages, math.floor(kb0 + 0.5), math.floor(kb1 + 0.5))
            end)
         end
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function V334.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v334'))

   if radiant.util.get_config('v334_census', false) ~= true then
      log:always('PATCH v334_census SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_install, log)
   log:always('PATCH v334_census %s%s',
      ok and 'INSTALLED (read-only storage filter-cache census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local okc, res = pcall(_run_control, log)
   if not okc then
      log:always('V334CONTROL FAIL err=%s', tostring(res))
   end

   _start_telemetry(log)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v334', _c)
   end)
end

return V334
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17962aff
