--[[
   Server-side census for repeated reconsideration of an entity in the same
   pending batch. It distinguishes duplicates that were accessed through the
   fast path between additions from duplicates whose second O(C) cache clear
   is safely skippable. This file collects counters only; the original order
   (clear before the duplicate check, ai_service.lua:493-511) is unchanged.
   Classifications:
     new                  id is not in the current batch
     safe_duplicate       no fast-path access since the previous addition
     reaccessed_duplicate a fast-path access makes the clear necessary
   _call_reconsider_callbacks swaps the pending table at :128-156, so batch
   state is keyed by table identity rather than entity ID. The fast-path
   wrapper marks IDs before and after the original call to handle reentrancy.
   Live bodies read 2026-08-16: _add_reconsidered_entity@493,
   fast_call_filter_fn@570 (both in vanilla ai_service). The file-local
   FAST_CALL_CACHES table is unavailable through the sandbox, so C is omitted.
   Gate v061_census, default off.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v061'))

local V061 = {}

local _installed = false
local _c = {
   adds = 0, new = 0, safe_duplicate = 0, reaccessed_duplicate = 0,
   fast_calls = 0, batch_swaps_seen = 0, err = 0,
   skipped_clears = 0,
}
local _fix_on = false
V061._quiet = false
V061._delivered = false
V061._cell_active = false
V061.counters = _c

local function _census()
   local cls = require 'stonehearth.services.server.ai.ai_service'
   assert(type(cls) == 'table', 'AiService missing')
   assert(type(cls._add_reconsidered_entity) == 'function', '_add_reconsidered_entity missing')
   assert(type(cls.fast_call_filter_fn) == 'function', 'fast_call_filter_fn missing')
   assert(rawget(cls, '_sperf_v061') == nil, 'already installed')
   for name, want in pairs({ _add_reconsidered_entity = 493, fast_call_filter_fn = 570 }) do
      local di = debug.getinfo(cls[name], 'S')
      assert(di.short_src:find('ai_service', 1, true) and di.linedefined == want,
         name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   end
   cls._sperf_v061 = true

   -- Weak-keyed on the pending batch table: swap = fresh state, GC-safe.
   local batch_state = setmetatable({}, { __mode = 'k' })
   local last_batch = nil

   local function _state_for(batch)
      if type(batch) ~= 'table' then
         return nil
      end
      if batch ~= last_batch then
         if last_batch ~= nil then
            _c.batch_swaps_seen = _c.batch_swaps_seen + 1
         end
         last_batch = batch
      end
      local st = batch_state[batch]
      if not st then
         st = { fastcalled = {} }
         batch_state[batch] = st
      end
      return st
   end

   -- one stable classifier (V-1073): the same protected work as the former per-add closure, answering skip_safe
   local function _classify_add(self, entity)
      local skip_safe = false
      do
         local batch = self._reconsidered_entities
         local st = _state_for(batch)
         local id = entity and entity.get_id and entity:get_id() or nil
         if st and id then
            _c.adds = _c.adds + 1
            if batch[id] ~= nil then
               if st.fastcalled[id] then
                  _c.reaccessed_duplicate = _c.reaccessed_duplicate + 1
                  st.fastcalled[id] = nil
               else
                  _c.safe_duplicate = _c.safe_duplicate + 1
                  -- FIX MODE (v061_fix): a pending entry with NO fast-call
                  -- since its last clear provably has empty cache entries --
                  -- the original's O(C) clear loop is redundant, and the
                  -- queue entry/first reason are already in place (stock
                  -- keeps the first entry, :503-511). Only the duplicate
                  -- log line remains from the original body.
                  if _fix_on then
                     skip_safe = true
                     _c.skipped_clears = _c.skipped_clears + 1
                  end
               end
            else
               _c.new = _c.new + 1
            end
         end
      end
      return skip_safe
   end

   local old_add = cls._add_reconsidered_entity
   cls._add_reconsidered_entity = function(self, entity, ...)
      local ok, skip_safe = pcall(_classify_add, self, entity)
      if not ok then
         _c.err = _c.err + 1
         skip_safe = false   -- fail open: classification error = full stock
      end
      if skip_safe then
         log:info('ignoring duplicate reconsider of %s (skip-safe)', entity)
         return
      end
      return old_add(self, entity, ...)
   end

   local old_fast = cls.fast_call_filter_fn

   -- V-690 quiet form (gate v690_quiet; census off): the same pre/post marks without a closure or a return table per
   -- call (about 6 000 calls/s in a busy town). The id is read in its own pcall BEFORE the pre-mark, so a pre-mark
   -- that throws inside _state_for still leaves the id for the post-mark, as the closure form's upvalue did. The
   -- results pass through as varargs: exactly what the original returned (the table form's unpack dropped trailing
   -- nils; the stock body returns one value). A throwing original propagates before the post-mark, as before.
   local function _id_of(entity)
      return entity and entity.get_id and entity:get_id() or nil
   end
   local function _mark(self, id)
      local batch = self._reconsidered_entities
      local st = _state_for(batch)
      if st and id and batch[id] ~= nil then
         st.fastcalled[id] = true
      end
   end
   local function _post(self, id, ...)
      pcall(_mark, self, id)
      return ...
   end
   -- the live slot's post step: also the one bounded V-690 receipt, after the first real call that completed (the
   -- original returned). Wrappers built for the harness (V061.builders) use _post and never mark.
   local function _post_live(self, id, ...)
      pcall(_mark, self, id)
      if not V061._delivered and not V061._cell_active then
         V061._delivered = true
         log:always('V690 DELIVERED #1 fast-filter call served through the allocation-free quiet wrapper (no closure, no return table)')
      end
      return ...
   end
   -- Both forms are built around one captured original; the V-690 wrapper-net leg times them interleaved in the same
   -- VM through V061.builders (harness only), the live slot gets the one the gates choose.
   local function quiet_form(orig, live)
      local post = live and _post_live or _post
      return function(self, filter_fn, entity, ...)
         _c.fast_calls = _c.fast_calls + 1
         local okid, id = pcall(_id_of, entity)
         if okid then
            pcall(_mark, self, id)
         else
            id = nil
         end
         return post(self, id, orig(self, filter_fn, entity, ...))
      end
   end

   local function closure_form(orig)
      return function(self, filter_fn, entity, ...)
         -- Mark BEFORE and AFTER the original (the reentrancy contract): the
         -- pre-mark forces a reentrant reconsider from inside the filter body
         -- to count as reaccessed; the post-mark catches consider_entity
         -- repopulation. Conservative on cache hits by design.
         local id = nil
         pcall(function()
            _c.fast_calls = _c.fast_calls + 1
            id = entity and entity.get_id and entity:get_id() or nil
            local batch = self._reconsidered_entities
            local st = _state_for(batch)
            if st and id and batch[id] ~= nil then
               st.fastcalled[id] = true
            end
         end)
         local rets = { orig(self, filter_fn, entity, ...) }
         pcall(function()
            local batch = self._reconsidered_entities
            local st = _state_for(batch)
            if st and id and batch[id] ~= nil then
               st.fastcalled[id] = true
            end
         end)
         return unpack(rets)
      end
   end

   V061.builders = { quiet = quiet_form, closure = closure_form, original = old_fast }
   cls.fast_call_filter_fn = V061._quiet and quiet_form(old_fast, true) or closure_form(old_fast)
end

function V061.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Enable the V-061 fast path after census results showed safe_dup=1325/5min
   -- (18.9%), reaccessed=0 and err=0. The risky class was
   -- never observed). Fix mode reuses the census machinery: a pending
   -- entry with no fast-call since its last clear skips the redundant
   -- O(C) clear loop; everything else, and every classification error,
   -- fails open to the full original. Kill switch v061_fix (default ON).
   -- The census wrappers install whenever EITHER gate is on.
   _fix_on = radiant.util.get_config('v061_fix', true) == true
   local census_on = radiant.util.get_config('v061_census', false) == true
   if not _fix_on and not census_on then
      log:always('PATCH v061_census SKIPPED (gate off)')
      log:always('PATCH v061_fix SKIPPED (kill switch)')
      return
   end

   -- V-690 (default on since 2026-10-04 after actual-module parity + the in-game wrapper-net leg; kill switch v690_quiet=false): the allocation-free fast-filter
   -- wrapper; the census keeps the closure form so its classification stays exactly as reviewed.
   V061._quiet = (not census_on) and radiant.util.get_config('v690_quiet', true) ~= false
   local ok, err = pcall(_census)
   log:always('PATCH v061_%s %s%s',
      _fix_on and 'fix' or 'census',
      ok and (_fix_on and ('INSTALLED (safe-duplicate clear skip; census machinery active' .. (V061._quiet and '; v690 quiet fast-filter wrapper)' or ')'))
         or 'INSTALLED (pending-reconsider duplicate classifier, shadow only)') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v061 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V061CENSUS %s adds=%d new=%d safe_dup=%d reaccessed_dup=%d skipped_clears=%d fast_calls=%d swaps=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.adds, _c.new, _c.safe_duplicate, _c.reaccessed_duplicate,
            _c.skipped_clears, _c.fast_calls, _c.batch_swaps_seen, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V061
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fee4b07f
