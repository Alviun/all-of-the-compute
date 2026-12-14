(window._aocUiEntries = window._aocUiEntries || []).push('v028_modemanager_oneshot');
// V-028: ACE's ModeManager keeps its logically one-shot selection trace
// alive after the done-flag fires (mode_manager.js:192-195,218-227); the
// trace keeps expanding deltas its consumer ignores. This wraps the LIVE
// manager instance's _onEntitySelected, delegates the original, and then
// attaches an identity/generation-guarded cleanup AFTER the original
// consumer so the trace is released right after its first valid
// callback. ZonesMode owns a different, genuinely continuous trace and
// is deliberately untouched.
//
// Do not touch the radiant bridge during page evaluation; everything runs after
// document.ready behind an App readiness poll.
(function () {
   'use strict';

   var INSTALL_LOG = '[aoc] PATCH v028_modemanager_oneshot';

   // House pattern: stonehearth.log only receives browser lines sent via
   // the radiant browser_log RPC; plain console.log is invisible there.
   // The RPC runs only inside handlers or timers, never during page evaluation.
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function attachCleanup(manager, trace, generation, getGeneration) {
      if (!trace || trace.__sperfV028) {
         return false;   // same instance never gets two cleanup callbacks
      }
      trace.__sperfV028 = true;
      var release = function () {
         // Only the trace that fired, and only while it is still the
         // manager's current selection generation and field identity.
         if (getGeneration() !== generation) { return; }
         if (manager.selectedEntityTrace !== trace) { return; }
         var destroyed = false;
         try {
            trace.destroy();
            destroyed = true;
         } catch (e) {
            jslog(INSTALL_LOG + ' cleanup destroy failed: ' + e);
         }
         if (destroyed) {
            manager.selectedEntityTrace = null;
         }
      };
      // fail FIRST: an immediate memory-callback may settle the deferred
      // during registration (jQuery 2.1.4 progress lists have memory).
      if (typeof trace.fail === 'function') {
         trace.fail(release);
      }
      if (typeof trace.progress === 'function') {
         trace.progress(function () {
            // The original consumer's progress handler was registered at
            // trace creation and therefore always runs before this one.
            release();
         });
      }
      return true;
   }

   // Reusable wrapping core so the deterministic cell can drive the
   // EXACT same code path on a fake manager.
   function wrapManager(manager) {
      if (manager.__sperfV028Wrapped) {
         return;
      }
      manager.__sperfV028Wrapped = true;

      var generation = 0;
      var getGeneration = function () { return generation; };
      var original = manager._onEntitySelected;

      manager._onEntitySelected = function (e) {
         generation = generation + 1;
         var myGeneration = generation;
         var result = original.apply(this, arguments);
         attachCleanup(manager, manager.selectedEntityTrace, myGeneration, getGeneration);
         return result;
      };

      // Retrofit a trace that already exists at install time; a memory-
      // delivered first snapshot then triggers cleanup immediately.
      generation = generation + 1;
      attachCleanup(manager, manager.selectedEntityTrace, generation, getGeneration);
   }

   function install() {
      var manager;
      try {
         manager = App.getGameModeManager && App.getGameModeManager();
      } catch (e) {
         manager = null;
      }
      if (!manager || typeof manager._onEntitySelected !== 'function') {
         return false;
      }
      wrapManager(manager);
      jslog(INSTALL_LOG + ' INSTALLED (one-shot selection trace release; ZonesMode untouched)');
      return true;
   }

   // ==== deterministic host matrix on a FAKE manager/trace pair ====
   function mkFakeTrace() {
      var t = {
         progressCbs: [], failCbs: [], destroyed: 0,
         fired: false, firedArgs: null
      };
      t.progress = function (cb) {
         // jQuery 2.1.4 progress lists have memory: an already delivered
         // snapshot calls the new handler immediately.
         t.progressCbs.push(cb);
         if (t.fired) { cb.apply(null, t.firedArgs || []); }
         return t;
      };
      t.fail = function (cb) { t.failCbs.push(cb); return t; };
      t.destroy = function () { t.destroyed++; };
      t.fire = function () {
         t.fired = true;
         t.firedArgs = arguments;
         for (var i = 0; i < t.progressCbs.length; i++) {
            t.progressCbs[i].apply(null, arguments);
         }
      };
      t.reject = function () {
         for (var i = 0; i < t.failCbs.length; i++) { t.failCbs[i](); }
      };
      return t;
   }

   function runCell(nonce) {
      var R = {
         consumer_once_before_cleanup: -1, immediate_memory: -1,
         delayed_progress: -1, delayed_fail: -1,
         old_a_cannot_kill_b: -1, deselect_null: -1,
         retrofit: -1, err: 0
      };
      try {
         function mkManager() {
            var m = { selectedEntityTrace: null, consumerRuns: [] };
            m._onEntitySelected = function (e) {
               // Fake ACE consumer: destroys previous, creates new trace,
               // registers ITS consumer progress first (like :218-227).
               if (m.selectedEntityTrace) {
                  m.selectedEntityTrace.destroy();
                  m.selectedEntityTrace = null;
               }
               if (!e || !e.selected_entity) { return; }
               var t = mkFakeTrace();
               t.progress(function () { m.consumerRuns.push(e.selected_entity); });
               m.selectedEntityTrace = t;
            };
            return m;
         }

         // Leg 1: delayed progress -- consumer exactly once BEFORE cleanup,
         // trace destroyed, field nulled.
         var m1 = mkManager();
         wrapManager(m1);
         m1._onEntitySelected({ selected_entity: 'A' });
         var tA = m1.selectedEntityTrace;
         tA.fire();
         R.consumer_once_before_cleanup =
            (m1.consumerRuns.length === 1 && m1.consumerRuns[0] === 'A'
             && tA.destroyed === 1) ? 1 : 0;
         R.delayed_progress = (m1.selectedEntityTrace === null) ? 1 : 0;

         // Leg 2: immediate memory -- trace already fired before our
         // cleanup registers (retrofit path exercises memory semantics).
         var m2 = mkManager();
         m2._onEntitySelected({ selected_entity: 'M' });
         m2.selectedEntityTrace.fire();
         wrapManager(m2);   // retrofit sees an already-delivered trace
         R.immediate_memory = (m2.selectedEntityTrace === null) ? 1 : 0;
         R.retrofit = R.immediate_memory;

         // Leg 3: delayed fail -- fail cleanup releases the trace.
         var m3 = mkManager();
         wrapManager(m3);
         m3._onEntitySelected({ selected_entity: 'F' });
         var tF = m3.selectedEntityTrace;
         tF.reject();
         R.delayed_fail = (tF.destroyed === 1 && m3.selectedEntityTrace === null) ? 1 : 0;

         // Leg 4: A -> B with LATE A callback -- old A must not destroy B.
         var m4 = mkManager();
         wrapManager(m4);
         m4._onEntitySelected({ selected_entity: 'A' });
         var t4A = m4.selectedEntityTrace;
         m4._onEntitySelected({ selected_entity: 'B' });
         var t4B = m4.selectedEntityTrace;
         t4A.fire();   // late delivery on the superseded trace
         var bIntact = (m4.selectedEntityTrace === t4B && t4B.destroyed === 0);
         t4B.fire();
         R.old_a_cannot_kill_b = (bIntact && m4.selectedEntityTrace === null
            && t4B.destroyed === 1) ? 1 : 0;

         // Leg 5: deselect clears without our cleanup interfering.
         var m5 = mkManager();
         wrapManager(m5);
         m5._onEntitySelected({ selected_entity: 'A' });
         m5._onEntitySelected({ selected_entity: null });
         R.deselect_null = (m5.selectedEntityTrace === null) ? 1 : 0;
      } catch (e) {
         R.err = 1;
         jslog(INSTALL_LOG + ' CELL error: ' + e);
      }
      jslog('[aoc] V028CELL RESULT nonce=' + nonce + ' schema=1'
         + ' consumer_once=' + R.consumer_once_before_cleanup
         + ' immediate_memory=' + R.immediate_memory
         + ' delayed_progress=' + R.delayed_progress
         + ' delayed_fail=' + R.delayed_fail
         + ' old_a_cannot_kill_b=' + R.old_a_cannot_kill_b
         + ' deselect_null=' + R.deselect_null
         + ' retrofit=' + R.retrofit
         + ' err=' + R.err);
   }

   $(document).ready(function () {
      jslog(INSTALL_LOG + ' loaded');
      // Config gate: explicit patches_enabled=false leaves the manager
      // untouched. A rejected request or 20-second timeout also means off;
      // a missing key retains the mod's default-on behavior.
      var decided = false;
      var gateTimer = setTimeout(function () {
         if (!decided) {
            decided = true;
            jslog(INSTALL_LOG + ' OFF (config timeout; manager untouched)');
         }
      }, 20000);
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (decided) { return; }
            decided = true;
            clearTimeout(gateTimer);
            if (!o || o['mods.aoc.patches_enabled'] === false) {
               jslog(INSTALL_LOG + ' OFF (patches_enabled=false; manager untouched)');
               return;
            }
            var tries = 0;
            var timer = setInterval(function () {
               tries = tries + 1;
               var done = false;
               try {
                  done = install();
               } catch (e) {
                  jslog(INSTALL_LOG + ' install error: ' + e);
                  done = true;   // never spin on a hard error
               }
               if (done || tries > 120) {
                  if (!done) {
                     jslog(INSTALL_LOG + ' SKIPPED (mode manager never appeared)');
                  }
                  clearInterval(timer);
               }
            }, 1000);
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v028_cell')
               .done(function (c) {
                  if (c && c['mods.aoc.v028_cell'] === true) {
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v028_nonce')
                        .done(function (nn) {
                           runCell((nn && nn['mods.aoc.v028_nonce']) || 'none');
                        });
                  }
               });
         })
         .fail(function () {
            if (decided) { return; }
            decided = true;
            clearTimeout(gateTimer);
            jslog(INSTALL_LOG + ' OFF (config reject; manager untouched)');
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f21080bb */
