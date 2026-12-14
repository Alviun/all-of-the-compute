--[[
   Cross-version correctness fixes installed after ACE monkey patches.
   Each target is guarded independently and fails loudly when its shape drifts.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bugfix'))
local RF = require 'lib.runtime_fault'

local Bugfixes = {}

local _installed = false

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
   return ok
end

-- radiant.entities.exists() is the shared entity-liveness check. Destroyed
-- references may no longer expose is_valid (entities.lua:489).
-- Superset semantics: also returns false when is_valid is unreachable.
local function _fix_exists()
   assert(type(radiant.entities.exists) == 'function', 'radiant.entities.exists missing')
   radiant.entities.exists = function(entity)
      return entity ~= nil
         and type(entity.is_valid) == 'function'
         and entity:is_valid()
   end
end

-- Enable ACE's intended rating cache while separating entries computed with
-- different include_tracking_rating values. ACE retains its existing point
-- invalidation and 60-second generation reset.
-- Cache the URI and tracking-count bucket with each rating. ACE invalidates
-- quality and restock changes, but not crossings of the 10/20 count thresholds
-- (:1047-1050). Recheck the two tracker counts on hits and evict on bucket drift.
-- Owner changes remain outside the key.
local _b4 = { bucket_checks = 0, bucket_evicts = 0,
   -- Loot-bool validation on cache hits.
   loot_hits = 0, loot_evicts = 0, loot_legacy_evicts = 0, loot_failopen = 0,
   -- V-1305: loot reads through the fixed function below
   lean_loot = 0 }

-- V-1305 (gate v1305_fix, default on): the owner read of a rating as a fixed function with explicit arguments instead
-- of a closure per rating; the same read and the same fail-open path
local LEAN = false
local function _is_loot(item, director)
   return item:get_player_id() ~= rawget(director, '_player_id')
end

local function _fix_restock_cache()
   local RestockDirector = require 'stonehearth.services.server.inventory.restock_director'
   local constants = require 'stonehearth.constants'
   local MAX_NOVEL = constants.inventory.MAX_COUNT_FOR_NOVEL_ITEMS
   local MIN_PLENTIFUL = constants.inventory.MIN_COUNT_FOR_PLENTIFUL_ITEMS
   assert(type(MAX_NOVEL) == 'number' and type(MIN_PLENTIFUL) == 'number',
      'bucket thresholds missing')
   assert(type(RestockDirector.__init) == 'function', 'RestockDirector.__init missing')
   assert(type(RestockDirector._rate_item) == 'function', 'RestockDirector._rate_item missing')
   assert(rawget(RestockDirector, '_sperf_old__rate_item') == nil, 'already patched')

   local old_init = RestockDirector.__init
   RestockDirector.__init = function(self, ...)
      old_init(self, ...)
      -- the guard reads via rawget(self, ...) so it must be an INSTANCE field
      self._item_rating_cache_enabled = true
   end

   -- Mirror ACE _rate_item URI resolution (:1034-1044).
   local function resolve_uri(item)
      if item:get_component('stonehearth:entity_forms') then
         return item:get_uri()
      end
      local iconic = item:get_component('stonehearth:iconic_form')
      if iconic then
         return iconic:get_root_entity():get_uri()
      end
      return item:get_uri()
   end

   -- Mirror the ACE count bucket at :1045-1051; -1 means no tracker.
   local function bucket_of(self, uri)
      local tracker = rawget(self, '_restocked_item_tracker')
      if not tracker then
         return -1
      end
      local td = tracker:get_tracking_data()
      local count = td:contains(uri) and rawget(td:get(uri), 'count') or 0
      if count <= MAX_NOVEL then
         return 0
      elseif count < MIN_PLENTIFUL then
         return 1
      end
      return 2
   end

   RestockDirector._sperf_old__rate_item = RestockDirector._rate_item
   RestockDirector._rate_item = function(self, item, include_tracking_rating, is_first_time)
      local cache = rawget(self, '_item_rating_cache')
      if cache == nil then
         return self:_sperf_old__rate_item(item, include_tracking_rating, is_first_time)
      end
      -- ACE replaces the cache table on reset; discard bookkeeping from that generation.
      if rawget(self, '_sperf_rating_cache_ref') ~= cache then
         rawset(self, '_sperf_rating_cache_ref', cache)
         rawset(self, '_sperf_rating_flags', {})
         rawset(self, '_sperf_rating_meta', {})
      end
      local flags = rawget(self, '_sperf_rating_flags')
      local meta = rawget(self, '_sperf_rating_meta')
      local id = item:get_id()
      local want = include_tracking_rating and true or false
      if flags[id] ~= want and rawget(cache, id) ~= nil then
         rawset(cache, id, nil)   -- This entry used the other argument value.
      end
      -- Evict when the live count crosses the cached bucket threshold.
      -- Errors and legacy entries fail open to the existing cache behavior.
      local m = want and rawget(cache, id) ~= nil and meta[id] or nil
      if m and m.uri ~= nil then
         _b4.bucket_checks = _b4.bucket_checks + 1
         local ok, bucket = pcall(bucket_of, self, m.uri)
         if ok and bucket ~= m.bucket then
            _b4.bucket_evicts = _b4.bucket_evicts + 1
            rawset(cache, id, nil)
         elseif not ok then
            RF.once('b4.bucket_of', bucket)
         end
      end
      -- Owner changes sit outside ACE's cache key and invalidations, so
      -- a loot-bool flip left a stale score. Validate the loot bool on
      -- every surviving entry with ACE's exact read
      -- (ace restock_director.lua:1023). A validated hit returns
      -- DIRECTLY from here with ACE's own hit semantics (:984-987).
      -- Legacy entries without loot meta are evicted once and
      -- rehydrated; an owner read error fails open to the plain cache
      -- path. The key is the BOOL, not the owner string: foreign-to-
      -- foreign transfers keep their entry.
      local entry = rawget(cache, id)
      if entry ~= nil then
         local mm = meta[id]
         if mm == nil or mm.is_loot == nil then
            _b4.loot_legacy_evicts = _b4.loot_legacy_evicts + 1
            rawset(cache, id, nil)
         else
            local okL, is_loot
            if LEAN then
               _b4.lean_loot = _b4.lean_loot + 1
               okL, is_loot = pcall(_is_loot, item, self)
            else
               okL, is_loot = pcall(function()
                  return item:get_player_id() ~= rawget(self, '_player_id')
               end)
            end
            if not okL then
               _b4.loot_failopen = _b4.loot_failopen + 1
               RF.once('b4.loot_read', is_loot)
            elseif is_loot ~= mm.is_loot then
               _b4.loot_evicts = _b4.loot_evicts + 1
               rawset(cache, id, nil)
            elseif rawget(self, '_item_rating_cache_enabled') then
               _b4.loot_hits = _b4.loot_hits + 1
               return entry
            end
         end
      end
      local fresh = rawget(cache, id) == nil
      local score = self:_sperf_old__rate_item(item, include_tracking_rating, is_first_time)
      flags[id] = want
      if fresh then
         local okL, is_loot
         if LEAN then
            _b4.lean_loot = _b4.lean_loot + 1
            okL, is_loot = pcall(_is_loot, item, self)
         else
            okL, is_loot = pcall(function()
               return item:get_player_id() ~= rawget(self, '_player_id')
            end)
         end
         -- is_loot=false MUST survive as false: an and/or idiom here
         -- turned it into nil and made every same-owner entry a
         -- permanent legacy evict (proven in archive
         -- v012cell_20260817_153659.log, hits=2/4).
         local newm = {}
         if okL then
            newm.is_loot = is_loot
         else
            _b4.loot_failopen = _b4.loot_failopen + 1
            RF.once('b4.loot_read', is_loot)
         end
         if want then
            local ok, uri = pcall(resolve_uri, item)
            if ok and uri then
               local ok2, bucket = pcall(bucket_of, self, uri)
               if ok2 then
                  newm.uri = uri
                  newm.bucket = bucket
               else
                  RF.once('b4.bucket_of', bucket)
               end
            elseif not ok then
               RF.once('b4.resolve_uri', uri)
            end
         end
         meta[id] = newm
      end
      return score
   end

   -- Publish verification counters through the engine stream:
   -- lua:aoc:b4_bucket_checks / b4_bucket_evicts
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   pcall(function()
      local PC = require 'lib.perf_counters'
      if type(PC.register_fn) == 'function' then
         PC.register_fn('b4', function()
            return { bucket_checks = _b4.bucket_checks, bucket_evicts = _b4.bucket_evicts,
               loot_hits = _b4.loot_hits, loot_evicts = _b4.loot_evicts,
               loot_legacy_evicts = _b4.loot_legacy_evicts, loot_failopen = _b4.loot_failopen }
         end)
      end
   end)
end

-- ACE clean_up_order assumes curr_workshop still exposes is_valid
-- (ace_crafter_component.lua:133).
-- Clear such references before the original runs.
local function _fix_crafter_guard()
   local CrafterComponent = require 'stonehearth.components.crafter.crafter_component'
   assert(type(CrafterComponent.clean_up_order) == 'function', 'clean_up_order missing')
   local old_clean = CrafterComponent.clean_up_order
   CrafterComponent.clean_up_order = function(self, ...)
      local ws = self._sv.curr_workshop
      if ws ~= nil and type(ws.is_valid) ~= 'function' then
         self._sv.curr_workshop = nil
      end
      return old_clean(self, ...)
   end
end

-- The water signal service reads an unqualified config key while the settings
-- UI writes the namespaced key. Reapply the persisted value after ACE loads.
local function _fix_water_signal_frequency()
   local ace = rawget(_G, 'stonehearth_ace')
   assert(ace and ace.water_signal, 'water signal service missing')
   local service = ace.water_signal
   assert(type(service.set_update_frequency) == 'function', 'set_update_frequency missing')
   local before = rawget(service, '_update_frequency')
   local value = radiant.util.get_global_config('mods.stonehearth_ace.water_signal_update_frequency', 10)
   if type(value) ~= 'number' then
      value = 10   -- Invalid config types use the fallback rather than skipping.
   end
   service:set_update_frequency(value)
   log:always('PATCH b1_water_signal_frequency detail: before=%s config=%s after=%s',
      tostring(before), tostring(value), tostring(rawget(service, '_update_frequency')))
end

-- ACE deep-copies the full lake region into _prev_region on every water
-- change, but its only consumer is disabled. Preserve the method without the
-- unused copy.
local function _fix_dead_region_copy()
   local WaterComponent = require 'stonehearth.components.water.water_component'
   assert(type(WaterComponent._reset_changed_on_tick) == 'function', '_reset_changed_on_tick missing')
   assert(type(WaterComponent._was_changed_on_tick) == 'function', '_was_changed_on_tick missing')
   WaterComponent._reset_changed_on_tick = function(self)
      self._prev_height = self._sv.height
      self._prev_region = nil   -- was: Region3(self._sv.region:get()) -- never read
      self._prev_location = self._location
      self._region_changed = nil
   end
end

-- ACE appends filter mismatch records with strong entity references to a
-- global table that has no reader or cleanup. Clear it periodically without
-- copying the search method, and report the accumulated rate.
-- Retain the wipe timer handle so hot reload or teardown can destroy it.
local _b2_timer = nil

local function _fix_failed_filter_leak()
   local ace = rawget(_G, 'stonehearth_ace')
   assert(ace, 'ACE missing')
   assert(_b2_timer == nil, 'b2 leak wipe already armed')
   _b2_timer = radiant.set_realtime_interval('aoc b2 leak wipe', 60000, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(function()
         local fff = rawget(ace, 'failed_filter_fn')
         if fff then
            local n_fns = #fff.filter_fns
            local n_events = 0
            for _, fe in pairs(fff.events) do
               n_events = n_events + #(fe.events or {})
            end
            if n_fns > 0 or n_events > 0 then
               log:always('LEAKPROBE b2 wiped: filter_fns=%d events=%d', n_fns, n_events)
            end
            ace.failed_filter_fn = { filter_fns = {}, events = {} }
         end
      end)
      if not ok then
         log:warning('b2 leak wipe error: %s', tostring(err))
      end
   end)
end

function Bugfixes.install(ctx)
   if _installed then
      return
   end
   _installed = true

   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   log:always('bugfix bundle installing (%s, ace=%s)', tostring(ctx), tostring(ace))

   _fix('b6_exists_guard', _fix_exists)

   if ctx == 'server' then
      if ace then
         -- Vanilla lacks ACE's per-item invalidation, so enable this cache only in ACE.
         if _fix('b4_restock_rating_cache', _fix_restock_cache) then
            LEAN = radiant.util.get_config('v1305_fix', true) ~= false
            log:always('PATCH v1305_rating %s', LEAN and 'INSTALLED (the rating cache reads an item\'s owner through a fixed function, no closure per rating)'
               or 'SKIPPED (kill switch mods.aoc.v1305_fix=false)')
         end
         _fix('b5_crafter_dead_ref_guard', _fix_crafter_guard)
         _fix('b1_water_signal_frequency', _fix_water_signal_frequency)
         _fix('b3_dead_region_copy', _fix_dead_region_copy)
         _fix('b2_failed_filter_leak_wipe', _fix_failed_filter_leak)
      end
   end
end

-- V-1305 cell: the rating cache counters (read only)
function Bugfixes.b4_counters() return _b4 end
function Bugfixes.v1305() return LEAN end

return Bugfixes
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3942f5b6
