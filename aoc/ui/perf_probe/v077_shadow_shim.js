(window._aocUiEntries = window._aocUiEntries || []).push('v077_shadow_shim');
// V-077/K-022 shadow phase (client): digest-compare the server's
// crafter_ui_summary store against the STOCK per-member root traces the
// Team Workshop already runs (show_team_workshop.js:1021-1045). Stock is
// authoritative; nothing is replaced. Per member and generation the three
// consumer fields are compared exactly (proficiency floats byte-exact per
// the finding's stop rule); transient skew between the two async paths is
// absorbed by a settle recheck before a mismatch counts as settled.
// Hidden views are spawned for every crafter job with members (the same
// createWorkshop(alias, false) micro cell as the V-066 oracles).
// Gate mods.aoc.v077_shadow, default off.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v077_shadow_shim';

   var C = {
      viewsSpawned: 0,
      storesTraced: 0,
      payloads: 0,
      compares: 0,
      matches: 0,
      transientDiffs: 0,
      settledMismatches: 0,
      memberMissingInView: 0,
      memberMissingInSummary: 0,
      nilStore: 0,
      rpcFail: 0,
      traceErr: 0
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function summary() {
      try { jslog(TAG + ' SUMMARY ' + JSON.stringify(C)); } catch (e) {}
   }

   function shallowEqual(a, b) {
      a = a || {};
      b = b || {};
      var k;
      for (k in a) { if (a.hasOwnProperty(k) && a[k] !== b[k]) { return false; } }
      for (k in b) { if (b.hasOwnProperty(k) && !(k in a)) { return false; } }
      return true;
   }

   function compareMember(view, id, s) {
      var m = view._memberLookup && view._memberLookup[id];
      if (!m) {
         return 'missing_in_view';
      }
      if (m.level !== (s.last_gained_lv !== undefined ? s.last_gained_lv : null)) {
         return 'level ' + m.level + '<>' + s.last_gained_lv;
      }
      if (!shallowEqual(m.disabledCategories, s.disabled_crafting_categories)) {
         return 'disabledCategories';
      }
      if (!shallowEqual(m.category_profiencies, s.category_profiencies)) {
         return 'category_profiencies';
      }
      return null;
   }

   function runCompare(view, alias, data, settled) {
      var members = (data && data.members) || {};
      var anyDiff = false;
      for (var id in members) {
         if (!members.hasOwnProperty(id)) { continue; }
         C.compares++;
         var diff = compareMember(view, id, members[id]);
         if (diff === null) {
            C.matches++;
         } else if (diff === 'missing_in_view') {
            anyDiff = true;
            if (settled) { C.memberMissingInView++; }
         } else {
            anyDiff = true;
            if (settled) {
               C.settledMismatches++;
               jslog(TAG + ' SETTLED MISMATCH ' + alias + ' member=' + id
                  + ' gen=' + data.gen + ' field=' + diff);
            } else {
               C.transientDiffs++;
            }
         }
      }
      // Members the stock pipeline has but the summary lacks.
      var lookup = view._memberLookup || {};
      for (var vid in lookup) {
         if (!lookup.hasOwnProperty(vid)) { continue; }
         if (!members[String(vid)]) {
            anyDiff = true;
            if (settled) { C.memberMissingInSummary++; }
         }
      }
      if (settled && !anyDiff) {
         jslog(TAG + ' SETTLED MATCH ' + alias + ' gen=' + (data && data.gen)
            + ' members=' + Object.keys(members).length);
      }
      return anyDiff;
   }

   function armView(view, alias) {
      if (view._sperfV077Armed) { return; }
      view._sperfV077Armed = true;
      radiant.call('aoc:sperf_get_crafter_summary', alias)
         .done(function (resp) {
            if (view.isDestroying || view.isDestroyed) { return; }
            if (!resp || !resp.store) {
               C.nilStore++;
               jslog(TAG + ' no summary store for ' + alias
                  + ' (server shadow may be disabled)');
               summary();
               return;
            }
            try {
               var t = new RadiantTrace();
               C.storesTraced++;
               var chain = t.traceUri(resp.store, { members: { '*': {} } })
                  .progress(function (data) {
                     if (view.isDestroying || view.isDestroyed) { return; }
                     if (!data || !data.members) { return; }
                     C.payloads++;
                     var diff = runCompare(view, alias, data, false);
                     if (diff) {
                        // Skew between the two async paths: recheck settled.
                        setTimeout(function () {
                           if (view.isDestroying || view.isDestroyed) { return; }
                           runCompare(view, alias, data, true);
                           summary();
                        }, 3000);
                     }
                  });
               if (chain && typeof chain.fail === 'function') {
                  chain.fail(function (err) {
                     C.traceErr++;
                     jslog(TAG + ' async trace failure (' + alias + '): ' + err);
                  });
               }
               view._sperfV077Trace = t;
               var oldWillDestroy = view.willDestroyElement;
               view.willDestroyElement = function () {
                  try {
                     if (view._sperfV077Trace) {
                        view._sperfV077Trace.destroy();
                        view._sperfV077Trace = null;
                     }
                  } catch (eD) {}
                  return oldWillDestroy.apply(this, arguments);
               };
            } catch (e) {
               C.traceErr++;
               jslog(TAG + ' trace error (' + alias + '): ' + e);
            }
         })
         .fail(function () {
            C.rpcFail++;
            summary();
         });
   }

   function spawn() {
      try {
         if (typeof App === 'undefined' || !App.workshopManager || !App.gameView) {
            setTimeout(spawn, 5000);
            return;
         }
         radiant.call('aoc:sperf_get_crafter_aliases')
            .done(function (resp) {
               var aliases = (resp && resp.aliases) || [];
               for (var i = 0; i < aliases.length; i++) {
                  (function (alias) {
                     try {
                        var existing = App.workshopManager.workshops[alias];
                        if (existing) {
                           C.viewsSpawned++;
                           armView(existing, alias);
                        } else {
                           C.viewsSpawned++;
                           App.workshopManager.getWorkshop(alias, function (w) {
                              armView(w, alias);
                           });
                        }
                     } catch (eA) {}
                  })(aliases[i]);
               }
               jslog(TAG + ' SPAWNED ' + aliases.length + ' crafter views (hidden)');
               summary();
               // The recipesInitialized callback can be missed when the
               // model arrives synchronously before createWorkshop binds
               // its handler -- poll and arm idempotently instead.
               var pollTries = 0;
               (function pollArm() {
                  pollTries++;
                  var pending = 0;
                  for (var i = 0; i < aliases.length; i++) {
                     var v = App.workshopManager.workshops[aliases[i]];
                     if (v && !v.isDestroying && !v.isDestroyed) {
                        if (!v._sperfV077Armed) { armView(v, aliases[i]); }
                     } else {
                        pending++;
                     }
                  }
                  if (pending > 0 && pollTries < 10) {
                     setTimeout(pollArm, 3000);
                  }
               })();
            })
            .fail(function () { C.rpcFail++; });
      } catch (e) {}
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) { return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v077_shadow')
                  .done(function (o2) {
                     if (o2['mods.aoc.v077_shadow'] !== true) { return; }
                     jslog(TAG + ' INSTALLED (summary digest shadow; stock authoritative)');
                     setTimeout(spawn, 25000);
                  });
            })
            .fail(function () { /* inert without config */ });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 29b8a044 */
