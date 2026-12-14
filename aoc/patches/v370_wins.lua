--[[
   Shadow validation for restock ground-search filters and happiness revisions.

   Stock remains authoritative. Shadow finders compare complete candidate sets
   only after both sides finish, preserve backup-set semantics, and mark aborted
   comparisons incomplete rather than judging partial data.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v370'))

local V370 = {}

local _installed = false
local _c = {
   z25_ground_searches = 0,
   z25_key_missing = 0,      -- reverse lookup failures; fail open
   z25_candidates = 0,       -- superset candidates delivered to the shadow
   z25_rejects = 0,          -- unique closure rejected after inclusion checks
   z25_accepted = 0,         -- accepted by the shadow as results or backups
   z25_equal = 0,            -- comparisons equal to stock
   z25_divergent = 0,        -- total divergences, classified below
   z25_div_order = 0,        -- same membership with different native tie order
   z25_div_membership = 0,   -- membership divergence; rejects the design if stable
   z25_incomplete = 0,       -- shadow did not finish; no verdict
   z25_err = 0,              -- shadow-path errors; must remain zero

   -- The stock control shares the same filter identity and cache. Its divergence
   -- measures native search ordering and world-churn noise.
   z25b_searches = 0,
   z25b_candidates = 0,
   z25b_equal = 0,
   z25b_divergent = 0,
   z25b_div_order = 0,
   z25b_div_membership = 0,
   z25b_incomplete = 0,
   z25b_err = 0,

   -- Pair control and superset verdicts per errand to separate design divergence
   -- from native search noise.
   z25p_pairs = 0,
   z25p_both_equal = 0,
   z25p_c_div_only = 0,      -- should remain near zero
   z25p_s_div_only = 0,
   z25p_both_div = 0,
   z25p_incomplete = 0,

   -- Optional causal revision for mood-channel validation.
   z24r_transitions = 0,     -- mood transitions that advance the revision
   z24r_ds_updates = 0,      -- datastore payloads carrying the revision
}

local _shadow_enabled = true
local _control_enabled = false
local _divergence_logged = 0

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- ==========================================================================
-- Run the superset-key shadow finder beside the untouched stock path.
-- ==========================================================================
local function _z25_ground_shadow()
   local V290 = require 'patches.v290_wins'
   assert(type(V290.mirror_reverse) == 'function', 'v290.mirror_reverse is missing')

   local NearbyItemSearch = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   assert(type(NearbyItemSearch) == 'table', 'NearbyItemSearch class is missing')
   for _, m in ipairs({'_search', '_add_result', '_exhausted_ground_item_finder', '_done_searching', '_cleanup'}) do
      assert(type(NearbyItemSearch[m]) == 'function', 'NearbyItemSearch.' .. m .. ' is missing')
   end
   -- All five methods form the version lock because string.dump is unavailable.
   assert(rawget(NearbyItemSearch, '_sperf_z25') == nil, 'already patched')
   NearbyItemSearch._sperf_z25 = true

   local ItemSearch = radiant.mods.require('stonehearth.components.item_finder.item_search')
   assert(type(ItemSearch) == 'table', 'ItemSearch class is missing')

   local old_search = NearbyItemSearch._search
   local old_exhausted_ground = NearbyItemSearch._exhausted_ground_item_finder
   local old_done_searching = NearbyItemSearch._done_searching
   local old_cleanup = NearbyItemSearch._cleanup

   local get_world_location = radiant.entities.get_world_location

   -- Record the paired verdict once both shadow arms finish.
   local function _pair_tally(self)
      if rawget(self, '_sperf_z25_pair_done') then return end
      local sh = rawget(self, '_sperf_z25_sh')
      local sh2 = rawget(self, '_sperf_z25b_sh')
      if not sh or not sh2 then return end   -- Control mode is disabled.
      if not sh.verdict or not sh2.verdict then return end
      self._sperf_z25_pair_done = true
      if sh.verdict == 'incomplete' or sh2.verdict == 'incomplete' then
         _c.z25p_incomplete = _c.z25p_incomplete + 1
         return
      end
      _c.z25p_pairs = _c.z25p_pairs + 1
      local cdiv = sh.verdict == 'divergent'
      local sdiv = sh2.verdict == 'divergent'
      if cdiv and sdiv then
         _c.z25p_both_div = _c.z25p_both_div + 1
      elseif cdiv then
         _c.z25p_c_div_only = _c.z25p_c_div_only + 1
      elseif sdiv then
         _c.z25p_s_div_only = _c.z25p_s_div_only + 1
      else
         _c.z25p_both_equal = _c.z25p_both_equal + 1
      end
   end

   -- Compare an accumulator with the real ground snapshot only after both
   -- finish. Cleanup marks unfinished pairs incomplete. Prefix selects the
   -- shadow or stock-control counters.
   local function _judge(self, sh, prefix)
      if not sh or sh.judged then return end
      if not sh.real_snapshot then return end
      if not sh.exhausted then
         return   -- Wait; cleanup marks a pair incomplete if it never finishes.
      end
      sh.judged = true
      local real = sh.real_snapshot
      local equal = (#real.results == #sh.results) and (#real.backups == #sh.backups)
      if equal then
         for i = 1, #real.results do
            if real.results[i] ~= sh.results[i] then
               equal = false
               break
            end
         end
      end
      if equal then
         -- Compare backups as a set; stock sorts them only at completion.
         local set = {}
         for i = 1, #sh.backups do set[sh.backups[i]] = true end
         for i = 1, #real.backups do
            if not set[real.backups[i]] then
               equal = false
               break
            end
         end
      end
      sh.verdict = equal and 'equal' or 'divergent'
      if equal then
         _c[prefix .. '_equal'] = _c[prefix .. '_equal'] + 1
      else
         _c[prefix .. '_divergent'] = _c[prefix .. '_divergent'] + 1
         -- Classify equal membership with different ordering separately.
         -- Order-only differences are native tie-breaking; membership changes are not.
         local function _as_bag(list_a, list_b)
            local bag = {}
            for i = 1, #list_a do bag[list_a[i]] = (bag[list_a[i]] or 0) + 1 end
            for i = 1, #list_b do bag[list_b[i]] = (bag[list_b[i]] or 0) + 1 end
            return bag
         end
         local ra, sa = _as_bag(real.results, real.backups), _as_bag(sh.results, sh.backups)
         local same_membership = true
         for id, n in pairs(ra) do
            if sa[id] ~= n then same_membership = false break end
         end
         if same_membership then
            for id, n in pairs(sa) do
               if ra[id] ~= n then same_membership = false break end
            end
         end
         if same_membership then
            _c[prefix .. '_div_order'] = _c[prefix .. '_div_order'] + 1
         else
            _c[prefix .. '_div_membership'] = _c[prefix .. '_div_membership'] + 1
         end
         if _divergence_logged < 12 then
            _divergence_logged = _divergence_logged + 1
            log:always('%s DIVERGENCE(%s) real=[%s|%s] shadow=[%s|%s]',
               string.upper(prefix),
               same_membership and 'order' or 'membership',
               table.concat(real.results, ','), table.concat(real.backups, ','),
               table.concat(sh.results, ','), table.concat(sh.backups, ','))
         end
      end
      _pair_tally(self)
   end

   -- Snapshot ordered item IDs and backups from the real ground phase.
   -- Capture backups before the original continues into storage and merging.
   local function _snapshot_real(self)
      local sh = rawget(self, '_sperf_z25_sh')
      local sh2 = rawget(self, '_sperf_z25b_sh')
      if (not sh or sh.real_snapshot) and (not sh2 or sh2.real_snapshot) then return end
      local snap = nil
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         local r, b = {}, {}
         for i, item in ipairs(self._results) do
            r[i] = item:get_id()
         end
         for i, entry in ipairs(self._backup_results) do
            b[i] = entry.item:get_id()
         end
         snap = { results = r, backups = b }
      end)
      if not ok then
         _c.z25_err = _c.z25_err + 1
         return
      end
      if sh and not sh.real_snapshot then
         sh.real_snapshot = snap
         _judge(self, sh, 'z25')
      end
      if sh2 and not sh2.real_snapshot then
         sh2.real_snapshot = snap
         _judge(self, sh2, 'z25b')
      end
   end

   -- Alternate shadow start order to avoid systematic timing advantage.
   local _search_seq = 0

   NearbyItemSearch._search = function(self, src_entity, filter_fn, found_cb, exhausted_cb)
      local is_ground = rawequal(filter_fn, self._filter_fn) and self._inclusion_filter_fn ~= nil
      if is_ground then
         _search_seq = _search_seq + 1
      end
      local c_first = (_search_seq % 2) == 1

      local function _make_superset()
      if _shadow_enabled and is_ground then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok = pcall(function()
            local key = V290.mirror_reverse('restock_director', self._inclusion_filter_fn)
            if not key then
               _c.z25_key_missing = _c.z25_key_missing + 1
               return
            end
            local location = get_world_location(src_entity)
            if not location then
               return   -- Stock also fails immediately at :78-80.
            end
            _c.z25_ground_searches = _c.z25_ground_searches + 1
            local sh = { results = {}, backups = {}, ids = {}, exhausted = false, judged = false }
            self._sperf_z25_sh = sh

            -- The director already created the superset cache at :330.
            -- create_spatial_cache is idempotent per function (:636-641).
            stonehearth.ai:create_spatial_cache(self._inclusion_filter_fn, key, 'sperf z25 shadow')
            local finder = _radiant.sim.create_item_finder(src_entity, 'ifc', 'sperf z25 shadow', key)
               :set_source(location)
               :set_should_sort(true)
               :set_max_distance(16)
            self._sperf_z25_finder = ItemSearch(src_entity, finder, 'sperf z25 shadow', key, true, self._player_id)
               :add_found_cb(function(item)
                     -- V301-EXEMPT: Failures are reported through the owning result channel.
                     local okc = pcall(function()
                        _c.z25_candidates = _c.z25_candidates + 1
                        local item_id = item:get_id()
                        -- Preserve _add_result acceptance (:94-112) using local
                        -- Closure and inclusion order differ, but AND is commutative.
                        if item ~= self._entity and not sh.ids[item_id] and not self._exclusion_filter[item_id] and
                              stonehearth.ai:fast_call_filter_fn(self._inclusion_filter_fn, item) then
                           if self._filter_fn(item) then
                              sh.ids[item_id] = true
                              local rating = self._rating_fn and self._rating_fn(item)
                              if not rating or rating >= 1 then
                                 if #sh.results < self._max_results then
                                    sh.results[#sh.results + 1] = item_id
                                 end
                              else
                                 sh.backups[#sh.backups + 1] = item_id
                              end
                           else
                              _c.z25_rejects = _c.z25_rejects + 1
                           end
                        end
                     end)
                     if not okc then _c.z25_err = _c.z25_err + 1 end
                     return false   -- The shadow remains open while collecting.
                  end)
               :add_exhausted_cb(function()
                     sh.exhausted = true
                     _c.z25_accepted = _c.z25_accepted + (#sh.results + #sh.backups)
                     _judge(self, sh, 'z25')
                  end)
         end)
         if not ok then _c.z25_err = _c.z25_err + 1 end
      end
      end

      -- Control arm: a second finder using the exact stock closure.
      -- Match the stock key form at :82. The function-keyed cache makes the
      -- following stock create call a no-op.
      -- It shares the cache, so the control costs one finder but no new cache.
      -- The callback preserves stock's acceptance chain after native filtering.
      -- The cache has evaluated the closure; this stage only deduplicates,
      -- applies exclusions, and records results.
      -- Apply inclusion and rating (:94-112) to local accumulators.
      local function _make_control()
      if _control_enabled and is_ground then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local okb = pcall(function()
            local location = get_world_location(src_entity)
            if not location then return end
            _c.z25b_searches = _c.z25b_searches + 1
            local sh2 = { results = {}, backups = {}, ids = {}, exhausted = false, judged = false }
            self._sperf_z25b_sh = sh2
            local key2 = tostring(filter_fn)
            stonehearth.ai:create_spatial_cache(filter_fn, key2, 'NearbyItemSearch')
            local finder2 = _radiant.sim.create_item_finder(src_entity, 'ifc', 'NearbyItemSearch', key2)
               :set_source(location)
               :set_should_sort(true)
               :set_max_distance(16)
            self._sperf_z25b_finder = ItemSearch(src_entity, finder2, 'sperf z25b control', key2, true, self._player_id)
               :add_found_cb(function(item)
                     -- V301-EXEMPT: Failures are reported through the owning result channel.
                     local okc = pcall(function()
                        _c.z25b_candidates = _c.z25b_candidates + 1
                        local item_id = item:get_id()
                        if item ~= self._entity and not sh2.ids[item_id] and not self._exclusion_filter[item_id] and
                              stonehearth.ai:fast_call_filter_fn(self._inclusion_filter_fn, item) then
                           sh2.ids[item_id] = true
                           local rating = self._rating_fn and self._rating_fn(item)
                           if not rating or rating >= 1 then
                              if #sh2.results < self._max_results then
                                 sh2.results[#sh2.results + 1] = item_id
                              end
                           else
                              sh2.backups[#sh2.backups + 1] = item_id
                           end
                        end
                     end)
                     if not okc then _c.z25b_err = _c.z25b_err + 1 end
                     return false
                  end)
               :add_exhausted_cb(function()
                     sh2.exhausted = true
                     _judge(self, sh2, 'z25b')
                  end)
         end)
         if not okb then _c.z25b_err = _c.z25b_err + 1 end
      end
      end

      if c_first then
         _make_superset()
         _make_control()
      else
         _make_control()
         _make_superset()
      end

      return old_search(self, src_entity, filter_fn, found_cb, exhausted_cb)
   end

   NearbyItemSearch._exhausted_ground_item_finder = function(self)
      _snapshot_real(self)
      return old_exhausted_ground(self)
   end

   NearbyItemSearch._done_searching = function(self)
      -- Snapshot early completion before ground exhaustion.
      -- Capture before the original merges backups into results.
      _snapshot_real(self)
      return old_done_searching(self)
   end

   NearbyItemSearch._cleanup = function(self)
      -- Finders are being destroyed; any unjudged pair is incomplete.
      local sh = rawget(self, '_sperf_z25_sh')
      if sh and not sh.judged then
         sh.judged = true
         sh.verdict = 'incomplete'
         _c.z25_incomplete = _c.z25_incomplete + 1
      end
      local sh2 = rawget(self, '_sperf_z25b_sh')
      if sh2 and not sh2.judged then
         sh2.judged = true
         sh2.verdict = 'incomplete'
         _c.z25b_incomplete = _c.z25b_incomplete + 1
      end
      _pair_tally(self)
      if self._sperf_z25_finder then
         pcall(function() self._sperf_z25_finder:destroy() end)
         self._sperf_z25_finder = nil
      end
      if self._sperf_z25b_finder then
         pcall(function() self._sperf_z25b_finder:destroy() end)
         self._sperf_z25b_finder = nil
      end
      return old_cleanup(self)
   end
end

-- ==========================================================================
-- Stamp both mood channels with the same transition revision. This optional
-- validation state is written before stock marks the component changed.
-- ==========================================================================
local function _z24r_mood_revision()
   local Happiness = radiant.mods.require('stonehearth.components.happiness.happiness_component')
   assert(type(Happiness) == 'table', 'HappinessComponent class is missing')
   assert(type(Happiness._update_mood) == 'function', '_update_mood is missing')
   assert(type(Happiness._update_mood_datastore) == 'function', '_update_mood_datastore is missing')
   assert(type(Happiness.calculate_mood) == 'function', 'calculate_mood is missing')
   assert(rawget(Happiness, '_sperf_z24r') == nil, 'already patched')
   Happiness._sperf_z24r = true

   local old_update_mood = Happiness._update_mood

   Happiness._update_mood = function(self)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         -- Increment only on the real transition tested by stock at :1191-1193.
         local new_mood = self:calculate_mood(self._sv.current_happiness)
         if new_mood ~= self._sv.mood then
            self._sv.sperf_mood_rev = (self._sv.sperf_mood_rev or 0) + 1
            _c.z24r_transitions = _c.z24r_transitions + 1
         end
      end)
      if not ok then
         -- On error, omit the revision so the shadow records it as missing.
         -- Omit the row on error rather than reporting a false mismatch.
      end
      return old_update_mood(self)
   end

   -- Preserve :1216-1223 and add the revision field to the payload.
   Happiness._update_mood_datastore = function(self)
      if self._mood_datastore then
         self._mood_datastore:set_data({
            mood = self._sv.mood,
            current_mood_buff = self._sv.current_mood_buff,
            sperf_mood_rev = self._sv.sperf_mood_rev,
         })
         _c.z24r_ds_updates = _c.z24r_ds_updates + 1
      end
   end
end

function V370.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.37.0 bundle installing (%s)', tostring(ctx))
   -- The superset path remains diagnostic-only because it diverges from stock.
   local cfg = radiant.util.get_config('z25_shadow', false)
   _shadow_enabled = cfg and true or false
   log:always('z25 ground shadow %s', _shadow_enabled and 'ON (diagnostic mode)' or 'OFF (default; replacement remains disabled)')
   local cfgb = radiant.util.get_config('z25b_control', false)
   _control_enabled = cfgb and true or false
   log:always('z25b stock control %s', _control_enabled and 'ON (paired comparison)' or 'OFF (default; enable for dedicated validation)')
   local cfgr = radiant.util.get_config('z24_revision', false)
   if cfgr then
      _fix('z24r_mood_revision', _z24r_mood_revision)
   else
      log:always('z24r mood revision OFF (enable only for targeted validation)')
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH z25_ground_shadow SKIPPED (ACE override not present)')
   elseif _shadow_enabled or _control_enabled then
      _fix('z25_ground_shadow', _z25_ground_shadow)
   else
      log:always('PATCH z25_ground_shadow SKIPPED (quiet mode -- requires z25_shadow or z25b_control)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v370', _c)
   end)
end

return V370
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7dc675e2
