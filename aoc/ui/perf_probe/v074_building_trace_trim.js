(window._aocUiEntries = window._aocUiEntries || []).push('v074_building_trace_trim');
// ACE BuildingDesigner3 remotes the complete build2 building state for the
// process lifetime, but the only first-party consumer
// is the workshop tooltip reading unit_info custom_name/display_name
// (building_designer_3.js:5-12,33-43; show_team_workshop.js:1649-1659).
// Trim the projection to stonehearth:unit_info only. The class projection is
// narrowed for future instances, and the live instance's trace is destroyed
// and re-armed with the narrow projection. The previous lookup is measured
// against the first narrow payload in the same session. The feature can be
// disabled with mods.aoc.v074_fix=false.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v074_building_trace_trim';
   var tries = 0;
   var MAX_TRIES = 60;

   var C = {
      classPatched: 0,
      retrofits: 0,
      retrofitErr: 0,
      narrowPayloads: 0,
      buildings: 0,
      oldLookupChars: 0,
      narrowLookupChars: 0
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function jsonSize(v) {
      try { return JSON.stringify(v).length; } catch (e) { return -1; }
   }

   var NARROW = {
      buildings: {
         '*': {
            'stonehearth:unit_info': {}
         }
      }
   };

   function rearm(view) {
      // Replicates the ACE init block (building_designer_3.js:33-43) with the
      // narrow projection; same progress contract, same lookup field.
      try {
         if (view._server_building_trace && view._server_building_trace.destroy) {
            view._server_building_trace.destroy();
            view._server_building_trace = null;
         }
      } catch (e) {
         C.retrofitErr++;
         jslog(TAG + ' trace destroy error: ' + e);
         return;
      }
      C.oldLookupChars = jsonSize(view._building_lookup);
      radiant.call('stonehearth:get_service', 'building')
         .done(function (e) {
            if (view.isDestroying || view.isDestroyed) { return; }
            try {
               view._server_building_trace = new StonehearthDataTrace(e.result, NARROW)
                  .progress(function (data) {
                     view._building_lookup = data.buildings;
                     C.narrowPayloads++;
                     if (C.narrowPayloads === 1) {
                        var n = 0;
                        for (var k in data.buildings) {
                           if (data.buildings.hasOwnProperty(k)) { n++; }
                        }
                        C.buildings = n;
                        C.narrowLookupChars = jsonSize(data.buildings);
                        jslog(TAG + ' EVIDENCE buildings=' + n
                           + ' oldLookupChars=' + C.oldLookupChars
                           + ' narrowLookupChars=' + C.narrowLookupChars
                           + ' (build2 state removed from the process-long trace)');
                     }
                  });
               C.retrofits++;
            } catch (e2) {
               C.retrofitErr++;
               jslog(TAG + ' rearm error: ' + e2);
            }
         })
         .fail(function () {
            C.retrofitErr++;
            // The old trace is already gone, so an RPC
            // failure must not leave the lookup empty for the view's
            // lifetime -- retry up to 3 times with backoff.
            view._sperfRearmTries = (view._sperfRearmTries || 0) + 1;
            if (view._sperfRearmTries <= 3) {
               jslog(TAG + ' get_service failed during rearm; retry '
                  + view._sperfRearmTries + '/3 in ' + (2000 * view._sperfRearmTries) + ' ms');
               setTimeout(function () {
                  if (!view.isDestroying && !view.isDestroyed
                        && !view._server_building_trace) {
                     rearm(view);
                  }
               }, 2000 * view._sperfRearmTries);
            } else {
               jslog(TAG + ' rearm stopped after 3 attempts (tooltip lookup '
                  + 'remains empty until the next view)');
            }
         });
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthBuildingDesignerTools3;
      if (!View || !View.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (view class never appeared)'); }
         return;
      }

      // Future instances get the narrow projection from init.
      View.reopen({ buildingComponents: NARROW });
      C.classPatched = 1;

      // The live instance (BuildMode creates it right after game load,
      // mode_manager.js:57-64) already armed the wide trace -- re-arm it.
      var swept = 0;
      try {
         var views = Ember.View.views || {};
         for (var vid in views) {
            if (!views.hasOwnProperty(vid)) { continue; }
            var v = views[vid];
            if (v instanceof App.StonehearthBuildingDesignerTools3
                  && !v.isDestroying && !v.isDestroyed
                  && v._server_building_trace) {
               rearm(v);
               swept++;
            }
         }
      } catch (e) {
         C.retrofitErr++;
      }
      jslog(TAG + ' INSTALLED (unit_info-only projection; retrofit=' + swept + ')');
      // The instance may arm its trace AFTER apply (the init RPC resolves
      // late): the callback reads self.buildingComponents at arm time, so it
      // picks up the reopened narrow projection invisibly to the retrofit
      // counters. The summary sweep measures the ACTUAL lookup size -- a
      // wide (build2-bearing) lookup is orders of magnitude larger.
      setTimeout(function () {
         if (!window._sperfTelemetryOn) { return; }
         try {
            var views = Ember.View.views || {};
            for (var vid in views) {
               if (!views.hasOwnProperty(vid)) { continue; }
               var v = views[vid];
               if (v instanceof App.StonehearthBuildingDesignerTools3
                     && !v.isDestroying && !v.isDestroyed) {
                  var n = 0;
                  var lk = v._building_lookup || {};
                  for (var k in lk) { if (lk.hasOwnProperty(k)) { n++; } }
                  jslog(TAG + ' LIVEVIEW trace=' + (v._server_building_trace ? 1 : 0)
                     + ' buildings=' + n + ' lookupChars=' + jsonSize(lk)
                     + ' (smal ~hundratal tecken/byggnad; bred = build2-trad, ~10-100x)');
               }
            }
         } catch (eS) {}
         jslog(TAG + ' SUMMARY ' + JSON.stringify(C));
      }, 60000);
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
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v074_fix')
                  .done(function (o2) {
                     if (o2['mods.aoc.v074_fix'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     apply();
                  });
            })
            .fail(function () { /* Stay stock without configuration. */ });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2d4d219 */
