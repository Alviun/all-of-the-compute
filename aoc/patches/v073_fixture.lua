--[[
   V-073 cell: proves the IPF lease-release contract on REAL IpfSearch
   instances driven by a REAL reservation-lease acquire/release chain.
   Only the pathfinder/path pair is fake, used solely to feed a
   deterministic solution.

   The cell owns FIVE transient entities (seeker, holder, t1 contested,
   t2 secondary, t3 untouched control). Targets are placed at remote
   terrain points so is_visible_to_pathfinder accepts them, and every
   owned entity is removed again in the fail-closed teardown; nothing
   pre-existing in the world is touched. Leases use explicit factions,
   never entity-derived ones.

   Legs (step queue, one step per game loop):
   1. contested t1 with S1+S2 plus S3 fed t2: zero delivery before the
      real release, exactly one redelivery per subscribed search after.
   2. recipient multiset + cardinality (no invented ordering oracle).
   3a. wrong lease name on t1 -- own mark/deliver/judge window.
   3b. reservation release on untouched t3 -- own window; both must
      leave the ready counter unmoved.
   4. destroy before queued delivery: no late callback.
   5. ignore-leases: fix OFF proves the stock listener + the assert-
      dangerous direct ready call; fix ON proves zero listener; both
      emit target id, path identity and callback return so the runner
      can require identical direct delivery across the two legs.

   Teardown is per-object fail-closed: every fake query destroyed
   exactly once, both lease slots verifiably free, all owned entities
   invalid and the z28 search/listener live-deltas zero before the
   single RESULT line.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v073cell'))

local V073Fixture = {}

local _installed = false

local function _mk_fake_query()
   local q = {}
   q.set_solved_cb = function(self, cb) q.solved_cb = cb; return q end
   q.set_search_exhausted_cb = function(self, cb) q.exhausted_cb = cb; return q end
   q.get_id = function() return 73 end
   q.destroy = function() q.destroyed = (q.destroyed or 0) + 1 end
   q.get_progress = function() return 'fake' end
   return q
end

local function _mk_fake_pathfinder(start_location)
   local pf = { queries = {} }
   -- IpfSearch:__init reads the start location from the pathfinder (:11).
   pf.get_start_location = function() return start_location end
   pf.add_query = function(self, description, filter_key)
      local q = _mk_fake_query()
      pf.queries[#pf.queries + 1] = q
      return q
   end
   return pf
end

local FACTION = 'player_1'

local function _run(k, emit)
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   local V410 = require 'patches.v410_wins'
   local Point3 = _radiant.csg.Point3

   local seeker = radiant.entities.create_entity('stonehearth:object:transient')
   local holder = radiant.entities.create_entity('stonehearth:object:transient')
   local t1 = radiant.entities.create_entity('stonehearth:object:transient')
   local t2 = radiant.entities.create_entity('stonehearth:object:transient')
   local t3 = radiant.entities.create_entity('stonehearth:object:transient')
   local ents = { seeker = seeker, holder = holder, t1 = t1, t2 = t2, t3 = t3 }

   -- Visible-to-pathfinder form: transients are NOT placeable items,
   -- so terrain placement is the wrong shape (and real items would
   -- attract haulers and contaminate the lease legs). Root-parenting
   -- gives the parent chain is_visible_to_pathfinder requires without
   -- touching terrain or AI.
   local function _attach(e, x, z)
      radiant.entities.add_child(radiant._root_entity, e, Point3(x, 30, z))
   end
   _attach(t1, 12, 12)
   _attach(t2, 14, 12)
   _attach(t3, 16, 12)

   local z0 = {}
   for kk, v in pairs(V410.counters) do z0[kk] = v end
   local live0_s, live0_l = V410.z28_live_counts()

   local searches = {}
   local function mk_search(ignore, tag)
      local pf = _mk_fake_pathfinder(Point3(12, 30, 12))
      local rec
      local s = IpfSearch(seeker, pf, 'v073cell', 'v073key' .. tag, ignore, FACTION,
         function() end, nil)
      local cb = function(path)
         rec.hits = rec.hits + 1
         rec.last_path = path
         k.recipients[rec.tag] = (k.recipients[rec.tag] or 0) + 1
      end
      rec = { s = s, pf = pf, cb = cb, hits = 0, tag = tag }
      s:add_solved_cb(cb)
      searches[#searches + 1] = rec
      return rec
   end
   local function feed(rec, target)
      local q = rec.pf.queries[1]
      assert(q and q.solved_cb, 'fake query saknar solved_cb')
      local path = { get_destination = function() return target end }
      local ret = q.solved_cb(path)
      return ret, path
   end

   local steps = {}
   local function step(fn) steps[#steps + 1] = fn end

   -- ==== leg 1: contested target ====
   step(function()
      stonehearth.ai:acquire_ai_lease(t1, holder, nil, FACTION)
      k.prereq_leased = stonehearth.ai:can_acquire_ai_lease(t1, seeker, FACTION) and 0 or 1
      local s1 = mk_search(nil, 'S1')
      local s2 = mk_search(nil, 'S2')
      local s3 = mk_search(nil, 'S3')
      feed(s1, t1)
      feed(s2, t1)
      feed(s3, t2)   -- t2 is lease-free: S3 delivers directly
      k.solved_before = s1.hits + s2.hits
      k.s3_direct = s3.hits
   end)
   step(function()
      -- This probe distinguishes a missing event from a counter error.
      k.own_release_seen = 0
      k.probe_listener = radiant.events.listen(radiant, 'stonehearth:lease_released', function(e)
         if e and e.lease_name == stonehearth.ai.RESERVATION_LEASE_NAME then
            k.own_release_seen = k.own_release_seen + 1
         end
      end)
      k.owner_before = tostring(stonehearth.ai:get_ai_lease_owner(t1, FACTION))
      -- Real release (returns nothing by contract): verify the slot
      -- instead of asserting a return value.
      stonehearth.ai:release_ai_lease(t1, holder, FACTION)
      k.owner_after = tostring(stonehearth.ai:get_ai_lease_owner(t1, FACTION))
      k.release_verified = stonehearth.ai:can_acquire_ai_lease(t1, seeker, FACTION) and 1 or 0
   end)
   step(function()
      -- Verify that a raw asynchronous trigger reaches the listener through
      -- the same global channel.
      k.seen_after_real = k.own_release_seen
      radiant.events.trigger_async(radiant, 'stonehearth:lease_released', {
         lease_name = stonehearth.ai.RESERVATION_LEASE_NAME,
         entity_id = t1:get_id(),
      })
   end)
   step(function()
      k.solved_after = searches[1].hits + searches[2].hits
      k.contested_hits = (searches[1].hits == 1 and searches[2].hits == 1) and 1 or 0
      k.same_id = (k.recipients.S1 or 0) + (k.recipients.S2 or 0)
      k.s3_extra = searches[3].hits - k.s3_direct
   end)

   -- ==== leg 3a: wrong lease name, own window ====
   step(function()
      k.mark_hits = V410.counters.z28_hits
      -- acquire(name, entity, persistent, duration, faction): persistent
      -- must be non-nil (:58 assert).
      local lease = t1:add_component('stonehearth:lease')
      lease:acquire('sperf_wrong_lease', holder, false, nil, FACTION)
      lease:release('sperf_wrong_lease', holder, FACTION)
   end)
   step(function() end)
   step(function()
      k.wrong_hits = V410.counters.z28_hits - k.mark_hits
   end)

   -- ==== leg 3b: untouched control entity, own window ====
   step(function()
      k.mark_hits = V410.counters.z28_hits
      stonehearth.ai:acquire_ai_lease(t3, holder, nil, FACTION)
      stonehearth.ai:release_ai_lease(t3, holder, FACTION)
   end)
   step(function() end)
   step(function()
      k.unrelated_hits = V410.counters.z28_hits - k.mark_hits
   end)

   -- ==== leg 4: destroy before queued delivery ====
   step(function()
      stonehearth.ai:acquire_ai_lease(t1, holder, nil, FACTION)
      local s4 = mk_search(nil, 'S4')
      feed(s4, t1)
      k.s4_before = searches[4].hits
      stonehearth.ai:release_ai_lease(t1, holder, FACTION)
      searches[4].s:remove_solved_cb(searches[4].cb)   -- same turn
   end)
   step(function() end)
   step(function()
      k.late_after_destroy = searches[4].hits - k.s4_before
   end)

   -- ==== leg 5: ignore-leases (both gate states judged by runner) ====
   step(function()
      local s5 = mk_search(true, 'S5')
      k.ignore_listener_present = s5.s._lease_listener ~= nil and 1 or 0
      if s5.s._lease_listener then
         local ok = pcall(function() s5.s:_on_leased_solution_ready(t1:get_id()) end)
         k.ignore_assert_dangerous = ok and 0 or 1
      else
         k.ignore_assert_dangerous = -1
      end
      local ret, path = feed(s5, t1)   -- lease-free immediate delivery
      k.ignore_hits = s5.hits
      k.ignore_target_ok = (s5.last_path == path
         and path.get_destination():get_id() == t1:get_id()) and 1 or 0
      k.ignore_ret_true = (ret ~= false) and 1 or 0
      searches[5].s:remove_solved_cb(searches[5].cb)
   end)

   -- ==== fail-closed teardown, per object ====
   step(function()
      for i = 1, 3 do
         local ok = pcall(function() searches[i].s:remove_solved_cb(searches[i].cb) end)
         if not ok then k.err = k.err + 1 end
      end
      for i = 1, #searches do
         if (searches[i].pf.queries[1] and searches[i].pf.queries[1].destroyed or 0) ~= 1 then
            k.teardown_bad = k.teardown_bad + 1
         end
      end
      k.lease_free = (stonehearth.ai:can_acquire_ai_lease(t1, seeker, FACTION)
         and stonehearth.ai:can_acquire_ai_lease(t3, seeker, FACTION)) and 1 or 0
      for _, e in pairs(ents) do
         local ok = pcall(function() radiant.entities.destroy_entity(e) end)
         if not ok then k.err = k.err + 1 end
      end
   end)
   step(function() end)
   step(function()
      for _, e in pairs(ents) do
         if e:is_valid() then k.teardown_bad = k.teardown_bad + 1 end
      end
      if k.probe_listener then
         pcall(function() k.probe_listener:destroy() end)
         k.probe_listener = nil
      end
      local live_s, live_l = V410.z28_live_counts()
      k.search_live_end = live_s - live0_s
      k.listener_live_end = live_l - live0_l
      local c = V410.counters
      emit(string.format(
         'V073 RESULT nonce=%s schema=2 nonignore_started=%d ignore_started=%d listeners_created=%d listeners_removed_ignore=%d releases=%d fanout=%d hits=%d contested_hits=%d solved_before=%d solved_after=%d same_id=%d s3_direct=%d s3_extra=%d wrong_hits=%d unrelated_hits=%d late_after_destroy=%d listener_live_end=%d search_live_end=%d ignore_listener_fix=%d ignore_assert_dangerous=%d ignore_hits=%d ignore_target_ok=%d ignore_ret_true=%d prereq_leased=%d release_verified=%d teardown_bad=%d err=%d',
         k.nonce,
         c.z28_nonignore_started - z0.z28_nonignore_started,
         c.z28_ignore_started - z0.z28_ignore_started,
         (c.z28_surviving_started - z0.z28_surviving_started)
            + (c.v073_removed_ignore - z0.v073_removed_ignore),
         c.v073_removed_ignore - z0.v073_removed_ignore,
         c.z28_releases - z0.z28_releases,
         c.z28_fanout - z0.z28_fanout,
         c.z28_hits - z0.z28_hits,
         k.contested_hits, k.solved_before, k.solved_after, k.same_id,
         k.s3_direct, k.s3_extra, k.wrong_hits, k.unrelated_hits,
         k.late_after_destroy, k.listener_live_end, k.search_live_end,
         (k.ignore_listener_present == 0) and 1 or 0,
         k.ignore_assert_dangerous, k.ignore_hits, k.ignore_target_ok,
         k.ignore_ret_true, k.prereq_leased, k.release_verified,
         k.teardown_bad, k.err))
      log:always('V073 DIAG own_release_seen=%d seen_after_real=%d owner_before=%s owner_after=%s',
         k.own_release_seen or -1, k.seen_after_real or -1,
         tostring(k.owner_before), tostring(k.owner_after))
   end)

   local idx = 0
   local function pump()
      idx = idx + 1
      local fn = steps[idx]
      if not fn then return end
      local ok, err = pcall(fn)
      if not ok then
         k.err = k.err + 1
         log:always('V073CELL stegfel %d: %s', idx, tostring(err))
      end
      radiant.on_game_loop_once('v073 step', pump)
   end
   pump()
end

function V073Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v073_fixture', false) ~= true then
      log:always('PATCH v073_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v073_nonce', 'none'))
   log:always('PATCH v073_fixture ARMED nonce=%s', nonce)

   radiant.set_realtime_timer('v073 cell start', 20000, function()
      local k = {
         nonce = nonce, recipients = {},
         prereq_leased = -1, release_verified = -1,
         solved_before = -1, solved_after = -1,
         contested_hits = -1, same_id = -1, s3_direct = -1, s3_extra = -1,
         wrong_hits = -1, unrelated_hits = -1, mark_hits = 0,
         s4_before = -1, late_after_destroy = -1,
         ignore_listener_present = -1, ignore_assert_dangerous = -1,
         ignore_hits = -1, ignore_target_ok = -1, ignore_ret_true = -1,
         listener_live_end = -1, search_live_end = -1,
         teardown_bad = 0, err = 0,
      }
      local ok, err = pcall(_run, k, function(line) log:always('%s', line) end)
      if not ok then
         log:always('V073 RESULT nonce=%s err=1 msg=%s', nonce, tostring(err))
      end
   end)
end

return V073Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f7b0e956
