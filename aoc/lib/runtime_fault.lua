
local RF = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('runtime_fault'))

local _seen = {}
local _counts = {}

-- V301-EXEMPT: Failures are reported through the owning result channel.
-- Automatically classified cell, install, or teardown site.
RF.COVERED = {
   'b4.bucket_of', 'b4.loot_read', 'b4.resolve_uri',
   'v057.scrub',
   'v062.lazy_classify', 'v062.registry', 'v062.rehydrate', 'v062.transition',
   'v064.z50_sweep', 'v064.z52_readd', 'v064.z53_update', 'v064.z54_gate',
   'v064.z55_prune', 'v064_fix.classify',
   'v076.ensure', 'v076.ensure_all',
   'v106.prune', 'v125.focus_key',
   'v128.ai_destroy', 'v128.native_ack', 'v128.notify_done', 'v128.retire',
   'v128.sched_add', 'v128.sched_remove',
   'v137.classify', 'v138.snapshot', 'v140.h1_eligible', 'v150.u3_preflight',
   'v154.building_ctx', 'v156.preflight',
   'v167.slot_lookup', 'v167.slot_register', 'v167.slot_release',
   'v168.attach', 'v168.bootstrap', 'v168.ingest', 'v168.rebind', 'v168.swim_gate',
   'v172.destroy_cancel', 'v172.late_census', 'v172.stop_cancel',
   'v176.snapshot',
   'v186.compare', 'v187.solved_id', 'v205.classify', 'v220.datastore_read',
   'v258_fix.attest', 'v258_fix.candidate',
   'v320.z12_predicate', 'v330.z13_predicate',
   'v350.z22_probe', 'v350.z23_cleanup',
   'v410.v073_destroy', 'v410.z29_gate',
   'v530.z45_resume', 'v591.v60_state',
   'z44.displace', 'z44.menu_fade', 'z44.silence_release',
}

function RF.once(id, err)
   _counts[id] = (_counts[id] or 0) + 1
   if not _seen[id] then
      _seen[id] = true
      log:always('PATCH %s RUNTIME-FAIL (first caught error this VM; fallback unchanged): %s',
         tostring(id), tostring(err))
   end
end

function RF.count(id)
   return _counts[id] or 0
end

function RF._reset_for_test()
   _seen = {}
   _counts = {}
end

return RF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 365e4ee0
