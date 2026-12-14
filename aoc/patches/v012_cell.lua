--[[
   V-012 exact-body cell: judges the B4/ACE score cache against owner
   (loot-bool) flips with ZERO world mutation.

   live_b4 = the installed composed _rate_item (B4 wrapper + loot fix)
   ace_body = the saved pristine ACE body (_sperf_old__rate_item)

   Plain directors carry only the tables/fields those exact bodies
   read; the item is a plain table whose owner is a closure scalar.
   All calls use is_first_time=false so ACE reads its (empty) quality/
   should caches: normal quality, no undeploy.

   Four primary cells (same->foreign, foreign->same) x (tracking
   off/on): populate via live_b4, repeat and REQUIRE unchanged
   body-count (the validated hit returns from B4 -- binding hit
   proof), flip the owner, require exact +/-0.5 delta equal to a fresh
   twin. Sentinels are seeded in ALL FIVE maps (rating, flags, meta,
   quality, should); at delegate entry the ONLY allowed difference is
   that rating[target] is missing -- every sentinel slot, the target's
   flags/meta slots and all five table identities must be exact.

   Two no-overeviction controls run foreign_A -> foreign_B (tracking
   off/on): the loot bool is unchanged, so the second call MUST be a
   direct hit -- no body call, no delegate, identical score, no table
   changes. This proves the fix keys on the bool, not the owner
   string.

   Four fault controls run the UNPATCHED ace_body directly with an
   owner flip and MUST stay stale -- the pre-fix defect reproduced,
   proving the oracle can alarm.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v012cell'))

local V012Cell = {}

local _installed = false

local FS = 990077          -- foreign sentinel id
local FS_SCORE = 0.77

local function _mk_tracker()
   local td = {
      contains = function() return false end,
      get = function() return nil end,
   }
   return { get_tracking_data = function() return td end }
end

local function _mk_item(id, owner0)
   local owner = owner0
   local item = {
      get_id = function() return id end,
      get_player_id = function() return owner end,
      get_component = function() return nil end,
      get_uri = function() return 'aoc:v012:mock_item' end,
   }
   local function set_owner(o) owner = o end
   return item, set_owner
end

local function _mk_director(counting)
   local dir = {
      _item_rating_cache = {},
      _item_rating_cache_enabled = true,
      _item_should_restock_cache = {},
      _item_quality_cache = {},
      _normal_item_quality = 1,
      _player_id = 'player_1',
      _restocked_item_tracker = _mk_tracker(),
   }
   if counting then
      dir._hook = { body_calls = 0, entry_probe = nil }
   end
   return dir
end

local function _run(c)
   local RD = require 'stonehearth.services.server.inventory.restock_director'
   local live_b4 = RD._rate_item
   local ace_body = RD._sperf_old__rate_item
   assert(type(live_b4) == 'function' and type(ace_body) == 'function',
      'live/ace bodies missing')
   local db = debug.getinfo(ace_body, 'S')
   assert(db.short_src:find('restock_director', 1, true) and db.linedefined == 990,
      'ace body moved: ' .. tostring(db.short_src) .. '@' .. tostring(db.linedefined))

   local function hook_director()
      local dir = _mk_director(true)
      dir._sperf_old__rate_item = function(self, it, inc, ift)
         self._hook.body_calls = self._hook.body_calls + 1
         if self._hook.entry_probe then
            self._hook.entry_probe(self)
         end
         return ace_body(self, it, inc, ift)
      end
      return dir
   end

   -- Seed a sentinel in each of the five maps and return a snapshot
   -- closure that verifies every sentinel + the target's non-rating
   -- slots + all five table identities.
   local function seed_and_snapshot(dir, id)
      local flags = rawget(dir, '_sperf_rating_flags')
      local meta = rawget(dir, '_sperf_rating_meta')
      rawset(dir._item_rating_cache, FS, FS_SCORE)
      flags[FS] = 'sentinel_flag'
      local meta_sent = { is_loot = true, uri = 'aoc:v012:sentinel', bucket = 9 }
      meta[FS] = meta_sent
      dir._item_quality_cache[FS] = 3
      dir._item_should_restock_cache[FS] = true

      local snap = {
         cache = dir._item_rating_cache,
         flags = flags, meta = meta,
         q = dir._item_quality_cache, s = dir._item_should_restock_cache,
         flags_target = flags[id],
         meta_target = meta[id],
         q_target = dir._item_quality_cache[id],
         s_target = dir._item_should_restock_cache[id],
      }
      -- Shared invariants: the five table identities plus every foreign
      -- sentinel slot (including the meta OBJECT identity).
      local function common(self)
         local fl = rawget(self, '_sperf_rating_flags')
         local me = rawget(self, '_sperf_rating_meta')
         return self._item_rating_cache == snap.cache
            and fl == snap.flags and me == snap.meta
            and self._item_quality_cache == snap.q
            and self._item_should_restock_cache == snap.s
            and rawget(self._item_rating_cache, FS) == FS_SCORE
            and fl[FS] == 'sentinel_flag'
            and me[FS] == meta_sent
            and self._item_quality_cache[FS] == 3
            and self._item_should_restock_cache[FS] == true
      end
      -- Pre-delegate probe: target rating MUST be gone; every other
      -- target slot and all sentinels unchanged.
      local function verify_pre(self)
         if rawget(self._item_rating_cache, id) ~= nil then
            return false
         end
         local fl = rawget(self, '_sperf_rating_flags')
         local me = rawget(self, '_sperf_rating_meta')
         return common(self)
            and fl[id] == snap.flags_target
            and me[id] == snap.meta_target
            and self._item_quality_cache[id] == snap.q_target
            and self._item_should_restock_cache[id] == snap.s_target
      end
      -- Unchanged oracle (no-overeviction): target rating still present
      -- and EVERY slot identical to the snapshot.
      local function verify_unchanged(self, expect_rating)
         return rawget(self._item_rating_cache, id) == expect_rating
            and common(self)
            and rawget(self, '_sperf_rating_flags')[id] == snap.flags_target
            and rawget(self, '_sperf_rating_meta')[id] == snap.meta_target
            and self._item_quality_cache[id] == snap.q_target
            and self._item_should_restock_cache[id] == snap.s_target
      end
      -- Post-delegate oracle: only the target's rating/flags/meta may
      -- carry the contracted fresh result; meta keyset is EXACT.
      local function verify_post(self, s1, want, expect_loot)
         if not common(self) then
            return false
         end
         if rawget(self._item_rating_cache, id) ~= s1 then
            return false
         end
         local fl = rawget(self, '_sperf_rating_flags')
         if fl[id] ~= want then
            return false
         end
         if self._item_quality_cache[id] ~= snap.q_target
            or self._item_should_restock_cache[id] ~= snap.s_target then
            return false
         end
         local mm = rawget(self, '_sperf_rating_meta')[id]
         if type(mm) ~= 'table' or mm.is_loot ~= expect_loot then
            return false
         end
         local nkeys = 0
         for _ in pairs(mm) do nkeys = nkeys + 1 end
         if want then
            return mm.uri == 'aoc:v012:mock_item' and mm.bucket == 0
               and nkeys == 3
         end
         return nkeys == 1
      end
      return verify_pre, verify_post, verify_unchanged
   end

   local function run_cell(from_owner, to_owner, want, label)
      local dir = hook_director()
      local item, set_owner = _mk_item(910000 + c.cells, from_owner)
      local id = item.get_id()

      -- 1) populate + real-hit proof.
      local s0 = live_b4(dir, item, want, false)
      local calls_after_pop = dir._hook.body_calls
      local s0b = live_b4(dir, item, want, false)
      local hit_ok = (dir._hook.body_calls == calls_after_pop) and s0b == s0
      if hit_ok then c.hits = c.hits + 1 end

      local verify_pre, verify_post, _ = seed_and_snapshot(dir, id)

      -- 2) owner flip: strengthened evict-only probe at delegate entry.
      local probe_ok = false
      dir._hook.entry_probe = function(self)
         probe_ok = verify_pre(self)
      end
      set_owner(to_owner)
      local s1 = live_b4(dir, item, want, false)
      dir._hook.entry_probe = nil

      -- Full post-delegate slot digest (exact meta keyset included).
      local post_ok = verify_post(dir, s1, want, to_owner ~= 'player_1')
      if post_ok then c.post = c.post + 1 end

      -- Fresh twin with the item already in its final owner state.
      local twin = _mk_director(false)
      twin._sperf_old__rate_item = ace_body
      local item2, _ = _mk_item(id, to_owner)
      local st = live_b4(twin, item2, want, false)

      local delta = s1 - s0
      local expect = (to_owner ~= 'player_1') and 0.5 or -0.5
      local delta_ok = math.abs(delta - expect) < 1e-9 and s1 == st
      if delta_ok then c.deltas = c.deltas + 1 end
      if probe_ok then c.evict_only = c.evict_only + 1 end
      c.cells = c.cells + 1
      log:always('V012CELL cell=%s s0=%.3f s1=%.3f twin=%.3f hit=%d delta=%d evict=%d post=%d',
         label, s0, s1, st, hit_ok and 1 or 0, delta_ok and 1 or 0,
         probe_ok and 1 or 0, post_ok and 1 or 0)
   end

   -- foreign_A -> foreign_B: the loot bool is unchanged, so the entry
   -- must survive as a direct hit with zero deltas anywhere.
   local function run_noover(want, label)
      local dir = hook_director()
      local item, set_owner = _mk_item(930000 + c.noover, 'enemy_1')
      local id = item.get_id()
      local s0 = live_b4(dir, item, want, false)
      local calls_after_pop = dir._hook.body_calls
      local _, _, verify_unchanged = seed_and_snapshot(dir, id)
      local probed = false
      dir._hook.entry_probe = function() probed = true end
      set_owner('enemy_2')
      local s1 = live_b4(dir, item, want, false)
      dir._hook.entry_probe = nil
      local hit_ok = dir._hook.body_calls == calls_after_pop
         and (not probed) and s1 == s0
      local unchanged = verify_unchanged(dir, s0)
      if hit_ok then c.noover_hits = c.noover_hits + 1 end
      if unchanged then c.noover_unchanged = c.noover_unchanged + 1 end
      c.noover = c.noover + 1
      log:always('V012CELL noover=%s s0=%.3f s1=%.3f hit=%d unchanged=%d',
         label, s0, s1, hit_ok and 1 or 0, unchanged and 1 or 0)
   end

   -- Fault controls: the UNPATCHED ace body must stay stale on flips.
   local function run_fault(from_owner, to_owner, want, label)
      local dir = _mk_director(false)
      local item, set_owner = _mk_item(920000 + c.faults, from_owner)
      local s0 = ace_body(dir, item, want, false)
      set_owner(to_owner)
      local s1 = ace_body(dir, item, want, false)
      local twin = _mk_director(false)
      local item2, _ = _mk_item(item.get_id(), to_owner)
      local st = ace_body(twin, item2, want, false)
      local stale = (s1 == s0) and (st ~= s0)
      if stale then c.fault_stale = c.fault_stale + 1 end
      c.faults = c.faults + 1
      log:always('V012CELL fault=%s s0=%.3f s1=%.3f twin=%.3f stale=%d',
         label, s0, s1, st, stale and 1 or 0)
   end

   run_cell('player_1', 'enemy_1', false, 'same2foreign_t0')
   run_cell('player_1', 'enemy_1', true, 'same2foreign_t1')
   run_cell('enemy_1', 'player_1', false, 'foreign2same_t0')
   run_cell('enemy_1', 'player_1', true, 'foreign2same_t1')
   run_noover(false, 'foreignAB_t0')
   run_noover(true, 'foreignAB_t1')
   run_fault('player_1', 'enemy_1', false, 'same2foreign_t0')
   run_fault('player_1', 'enemy_1', true, 'same2foreign_t1')
   run_fault('enemy_1', 'player_1', false, 'foreign2same_t0')
   run_fault('enemy_1', 'player_1', true, 'foreign2same_t1')
end

function V012Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v012_cell', false)
   if enabled ~= true then
      log:always('PATCH v012_cell SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v012_nonce', 'none'))
   log:always('PATCH v012_cell ARMED nonce=%s', nonce)

   radiant.set_realtime_timer('v012 cell start', 20000, function()
      local c = {
         cells = 0, hits = 0, deltas = 0, evict_only = 0, post = 0,
         noover = 0, noover_hits = 0, noover_unchanged = 0,
         faults = 0, fault_stale = 0,
      }
      local ok, err = pcall(_run, c)
      if not ok then
         log:always('V012CELL RESULT nonce=%s err=1 msg=%s', nonce, tostring(err))
         return
      end
      log:always('V012CELL RESULT nonce=%s cells=%d hits=%d deltas=%d evict_only=%d post=%d noover=%d noover_hits=%d noover_unchanged=%d faults=%d fault_stale=%d err=0',
         nonce, c.cells, c.hits, c.deltas, c.evict_only, c.post,
         c.noover, c.noover_hits, c.noover_unchanged,
         c.faults, c.fault_stale)
   end)
end

return V012Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e86a5eee
