(window._aocUiEntries = window._aocUiEntries || []).push('view_trace_cleanup');
// Release trace handles that asynchronous callbacks assign after view teardown.
// Destroy current handles before stock cleanup, then guard their fields against
// late assignments. The Town journal path receives a harmless trace stub.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH y5_view_trace_cleanup';
   var tries = 0;
   var MAX_TRIES = 30;
   var C = { poison_kills: 0, destroys: 0, poisons: 0 };

   // Town assigns the journal trace, reads traceUri() through that field, stores the result in traceJournals and calls
   // .progress on it (V-750). After teardown both fields answer the same harmless chain stub, and traceUri returns the
   // stub itself, so a late journal answer runs into no-ops instead of null. Every other poisoned field stays null.
   var STUB_FIELDS = { radiantTraceJournals: true, traceJournals: true };
   function makeSafeStub() {
      var s = {
         _aocSafeStub: true,
         traceUri: function () { return s; },
         progress: function () { return s; },
         done: function () { return s; },
         fail: function () { return s; },
         destroy: function () {}
      };
      return s;
   }

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function killValue(v) {
      if (v && typeof v.destroy === 'function') {
         try { v.destroy(); } catch (e) {}
         return true;
      }
      return false;
   }

   function poisonField(self, viewName, f) {
      try {
         var stubbed = STUB_FIELDS[f] === true;
         Object.defineProperty(self, f, {
            configurable: true,
            get: function () {
               if (stubbed) { return makeSafeStub(); }
               return null;
            },
            set: function (v) {
               if (v && v._aocSafeStub === true) { return; }   // our own stub coming back through traceUri: not a late trace
               if (killValue(v)) {
                  C.poison_kills++;
                  jslog(TAG + ' LATE TRACE DESTROYED: ' + viewName + '.' + f + ' after teardown (total ' + C.poison_kills + ')');
               }
            }
         });
         // Count successful accessors so sealed-instance failures are visible.
         C.poisons++;
      } catch (e) {}
   }

   // Destroy known handles before stock teardown, then guard their fields after
   // stock has finished deleting or clearing its own properties.
   function wrapDestroy(viewName, fields) {
      var View = App[viewName];
      if (!View || !View.reopen) {
         return false;
      }
      // Idempotence: the retry and zero-hit branches must never
      // double-wrap the same view class.
      if (View._aocY5Wrapped) {
         return true;
      }
      View._aocY5Wrapped = true;
      var patch = {};
      patch.destroy = function () {
         var self = this;
         C.destroys++;
         for (var i = 0; i < fields.length; i++) {
            var f = fields[i];
            if (self[f]) {
               killValue(self[f]);
               self[f] = null;
            }
         }
         this._super();
         for (var j = 0; j < fields.length; j++) {
            poisonField(self, viewName, fields[j]);
         }
      };
      View.reopen(patch);
      return true;
   }

   var TARGETS = [
      ['StonehearthTownView',                    ['_townTrace', 'radiantTraceJournals', 'traceJournals']],
      ['StonehearthFarmView',                    ['_playerInventoryTrace', 'seasons_trace']],
      ['StonehearthStockpileView',               ['_townTrace']],
      ['StonehearthPlayerMarketStallView',       ['_gold_trace']],
      ['StonehearthShopBulletinDialog',          ['_gold_trace']],
      ['StonehearthReembarkationBulletinDialog', ['_sellableItemsTrace', '_ownedItemsTrace']],
      ['StonehearthMultiplayerRowView',          ['_townTrace']]
   ];

   function apply() {
      if (typeof App === 'undefined') {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (App never appeared)'); }
         return;
      }

      var done = [];
      var missing = [];
      for (var i = 0; i < TARGETS.length; i++) {
         if (wrapDestroy(TARGETS[i][0], TARGETS[i][1])) {
            done.push(TARGETS[i][0].replace('Stonehearth', ''));
         } else {
            missing.push(TARGETS[i][0]);
         }
      }

      if (done.length === 0) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else {
            // V-034 zero branch, found during the post-C-325 review: when App exists
            // but NO target class ever loaded within the finite poll,
            // fall into the SAME unbounded 10 s watch instead of
            // giving up -- a stalled manifest bootstrap must not leave
            // all seven async views unpoisoned.
            jslog(TAG + ' zero-hit: overgar till obegransad 10 s-bevakning');
            var zeroTimer = setInterval(function () {
               var got = [];
               for (var z = 0; z < TARGETS.length; z++) {
                  if (wrapDestroy(TARGETS[z][0], TARGETS[z][1])) {
                     got.push(TARGETS[z][0].replace('Stonehearth', ''));
                  }
               }
               if (got.length > 0) {
                  clearInterval(zeroTimer);
                  jslog(TAG + ' LATE INSTALL (zero-gren): ' + got.join(', '));
                  // Re-enter apply for the remainder + reporter wiring.
                  tries = 0;
                  apply();
               }
            }, 10000);
         }
         return;
      }
      if (missing.length > 0) {
         // V-034/V-009/V-027: a finite retry left late-loading view
         // classes permanently unpatched (a single 8 s retry before).
         // Watch the remaining classes on a cheap 10 s interval until
         // every target is wrapped -- async views can appear whenever
         // their template first loads.
         var lateTimer = setInterval(function retryMissing() {
            var still = [];
            var got = [];
            for (var k = 0; k < missing.length; k++) {
               if (wrapDestroy(missing[k], (function (name) {
                     for (var m = 0; m < TARGETS.length; m++) {
                        if (TARGETS[m][0] === name) { return TARGETS[m][1]; }
                     }
                     return [];
                  })(missing[k]))) {
                  got.push(missing[k].replace('Stonehearth', ''));
               } else {
                  still.push(missing[k]);
               }
            }
            if (got.length > 0) { jslog(TAG + ' LATE INSTALL: ' + got.join(', ')); }
            missing = still;
            if (missing.length === 0) {
               clearInterval(lateTimer);
               jslog(TAG + ' Y5 ALL WRAPPED (' + TARGETS.length + '/' + TARGETS.length + ')');
            }
         }, 10000);
      } else {
         jslog(TAG + ' Y5 ALL WRAPPED (' + TARGETS.length + '/' + TARGETS.length + ')');
      }
      jslog(TAG + ' INSTALLED v2 late-assignment guards (' + done.join(', ') + ')' + (missing.length ? ' -- pending: ' + missing.join(',') : ''));

      // Report summaries only during telemetry or benchmark sessions.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (ot) {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
               .done(function (ob) {
                  if (ot['mods.aoc.telemetry_enabled'] !== true
                        && ob['mods.aoc.benchmark'] !== true) { return; }
                  // V-087 window contract: every 60 s tick logs, even
                  // when nothing changed -- the official window gate
                  // requires a row inside every measurement window,
                  // and the old dedupe starved quiet windows.
                  setInterval(function () {
                     jslog(TAG + ' Y5COUNTERS SUMMARY destroys=' + C.destroys + ' poisons=' + C.poisons + ' poison_kills=' + C.poison_kills);
                  }, 60000);
               });
         });
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               apply();
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 95b85160 */
