
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v128cell'))

local V128Fixture = {}

local _installed = false

local function _run(k)
   local V128 = require 'patches.v128_slots'
   V128._test_reset()

   local ai1 = { name = 'fake_ai_1' }
   local ai2 = { name = 'fake_ai_2' }
   local DOES = 'sperf:v128:cell'

   local function mk_feeder()
      return { _workers_pending_unfeed = {} }
   end
   local function mk_stock(name)
      return { name = name, does = DOES, args = {}, priority = 1,
               instantiate_action = function() end }
   end
   local mkc = function(ctor) return function() return { from = ctor } end end
   local function key_for(ctor)
      return 'custom action for ' .. DOES .. ': ' .. tostring(ctor)
   end

   local f1 = mk_feeder()
   local A = V128._acquire(DOES, mk_stock('t1'), f1, mkc)
   V128._on_sched(A, ai1, 'add')
   V128._on_native_ack(key_for(A), A, ai1)
   V128._on_notify_done(key_for(A), ai1, 'add')
   V128._on_sched(A, ai1, 'remove')
   V128._on_native_ack(key_for(A), nil, ai1)
   V128._on_feeder_retired(A)
   local blocked = not select(1, V128._releasable(A))
   V128._on_notify_done(key_for(A), ai1, 'remove')
   k.normal = (blocked and V128.counters.released == 1) and 1 or 0

   local f2 = mk_feeder()
   local B = V128._acquire(DOES, mk_stock('t2'), f2, mkc)
   k.reuse_identity = (B == A and V128.counters.reused == 1) and 1 or 0

   V128._on_sched(B, ai1, 'add')
   V128._on_sched(B, ai1, 'remove')
   V128._on_feeder_retired(B)
   local b1 = not select(1, V128._releasable(B))
   V128._on_native_ack(key_for(B), B, ai1)
   V128._on_native_ack(key_for(B), nil, ai1)
   local b2 = not select(1, V128._releasable(B))
   V128._on_notify_done(key_for(B), ai1, 'add')
   local b3 = not select(1, V128._releasable(B))   -- Retain until removal is observed.
   V128._on_notify_done(key_for(B), ai1, 'remove')
   k.remove_before_ack = (b1 and b2 and b3 and V128.counters.released == 2) and 1 or 0

   local f3 = mk_feeder()
   local C = V128._acquire(DOES, mk_stock('t3'), f3, mkc)
   V128._on_sched(C, ai1, 'add'); V128._on_native_ack(key_for(C), C, ai1); V128._on_notify_done(key_for(C), ai1, 'add')
   V128._on_sched(C, ai1, 'remove'); V128._on_native_ack(key_for(C), nil, ai1)
   V128._on_sched(C, ai1, 'add'); V128._on_native_ack(key_for(C), C, ai1)
   V128._on_notify_done(key_for(C), ai1, 'remove')
   V128._on_notify_done(key_for(C), ai1, 'add')   -- Re-added; member becomes true.
   V128._on_feeder_retired(C)
   local c1 = select(2, V128._releasable(C)) == 'member'
   V128._on_sched(C, ai1, 'remove'); V128._on_native_ack(key_for(C), nil, ai1)
   V128._on_notify_done(key_for(C), ai1, 'remove')
   k.readd_same_turn = (c1 and V128.counters.released == 3) and 1 or 0

   -- LEG 5: for a never-fed entry, retirement alone is sufficient.
   local f4 = mk_feeder()
   local D = V128._acquire(DOES, mk_stock('t4'), f4, mkc)
   V128._on_feeder_retired(D)
   k.never_fed = (V128.counters.released == 4) and 1 or 0

   -- LEG 6: two concurrent tasks use distinct slots with a high-water mark of 2.
   -- The third pass reuses the released slot.
   local fA, fB = mk_feeder(), mk_feeder()
   local S1 = V128._acquire(DOES, mk_stock('c1'), fA, mkc)
   local S2 = V128._acquire(DOES, mk_stock('c2'), fB, mkc)
   local distinct = (S1 ~= S2)
   local pool = V128._pool_for(DOES)
   local high2 = pool.high >= 2
   V128._on_feeder_retired(S1)
   V128._on_feeder_retired(S2)
   local S3 = V128._acquire(DOES, mk_stock('c3'), mk_feeder(), mkc)
   k.concurrent = (distinct and high2 and (S3 == S1 or S3 == S2)) and 1 or 0
   V128._on_feeder_retired(S3)

   -- LEG 7: a pending unfeed blocks reuse.
   local f5 = mk_feeder()
   local E = V128._acquire(DOES, mk_stock('t5'), f5, mkc)
   f5._workers_pending_unfeed[42] = { id = 42 }
   V128._on_feeder_retired(E)
   local e1 = select(2, V128._releasable(E)) == 'pending-unfeed'
   f5._workers_pending_unfeed[42] = nil
   V128._try_release(E)
   k.pending_unfeed = (e1 and V128._state(E).active == false) and 1 or 0

   local f6 = mk_feeder()
   local F = V128._acquire(DOES, mk_stock('t6'), f6, mkc)
   V128._on_sched(F, ai2, 'add')
   V128._on_feeder_retired(F)
   local g1 = select(2, V128._releasable(F)) == 'unacked'
   V128._on_ai_destroy(ai2)
   k.ai_destroy = (g1 and V128._state(F).active == false) and 1 or 0

   local relBefore = V128.counters.released
   V128._on_notify_done(key_for(F), ai2, 'remove')
   V128._on_notify_done(key_for(F), ai2, 'remove')
   k.stray_notify = (V128.counters.released == relBefore) and 1 or 0

   local liveOk = (pool.live == 0)
   local anyActive = false
   for _, does_pool in pairs(V128._test_pools()) do
      if does_pool.live ~= 0 then liveOk = false end
   end
   k.ledger_zero = liveOk and 1 or 0

   V128._test_reset()
end

function V128Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v128_fixture', false) ~= true then
      log:always('PATCH v128_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v128_nonce', 'none'))
   local k = {
      normal = -1, reuse_identity = -1, remove_before_ack = -1,
      readd_same_turn = -1, never_fed = -1, concurrent = -1,
      pending_unfeed = -1, ai_destroy = -1, stray_notify = -1,
      ledger_zero = -1, err = 0,
   }
   local ok, err = pcall(_run, k)
   if not ok then
      k.err = k.err + 1
      log:always('V128CELL korfel: %s', tostring(err))
   end
   log:always('V128CELL RESULT nonce=%s schema=1 normal=%d reuse_identity=%d remove_before_ack=%d readd_same_turn=%d never_fed=%d concurrent=%d pending_unfeed=%d ai_destroy=%d stray_notify=%d ledger_zero=%d err=%d',
      nonce, k.normal, k.reuse_identity, k.remove_before_ack, k.readd_same_turn,
      k.never_fed, k.concurrent, k.pending_unfeed, k.ai_destroy,
      k.stray_notify, k.ledger_zero, k.err)
end

return V128Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ebcb609
