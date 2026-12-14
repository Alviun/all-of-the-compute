(window._aocUiEntries = window._aocUiEntries || []).push('join_race_probe');
// Trace the ACE join sequence when complete game views are never constructed.
// ACE calls addCompleteViews only after place_camp_if_needed_command resolves,
// and that call site has no failure handler. Observe the Deferred without
// consuming it, and poll for the later App.gameView method. ES5 only.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH z31_join_race_probe';
   var domReady = false;
   var pendingLogs = [];
   var C = {
      place_camp_requested: 0,
      place_camp_done: 0,
      place_camp_fail: 0,        // Stock does not observe this failure.
      place_camp_result_true: 0, // Camp placement postpones complete views.
      add_complete_entered: 0,
      startmenu_resolved: 0,
      selection_rpc: 0,
      first_selection_ms: 0
   };
   var lastLogged = '';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      if (!domReady) { pendingLogs.push(msg); return; }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Observe the exact call_obj path used by ACE root_view.js:182.
   function wrapRadiantCall() {
      if (typeof radiant === 'undefined' || typeof radiant.call_obj !== 'function' || radiant._sperf_z31) {
         return false;
      }
      var oldCall = radiant.call_obj;
      radiant._sperf_z31 = true;
      radiant.call_obj = function () {
         var ret = oldCall.apply(this, arguments);
         try {
            // Timestamp the first row-selection RPC for join-order checks.
            if (arguments[0] === 'stonehearth.selection' && arguments[1] === 'get_selected_command') {
               if (C.first_selection_ms === 0) {
                  C.first_selection_ms = Date.now();
                     jslog(TAG + ' first selection RPC at ' + C.first_selection_ms + ' ms');
               }
               C.selection_rpc++;
            }
            if (arguments[1] === 'place_camp_if_needed_command') {
               C.place_camp_requested++;
            jslog(TAG + ' place_camp requested');
               if (ret && typeof ret.done === 'function') {
                  ret.done(function (o) {
                        C.place_camp_done++;
                        var r = o && o.result;
                        if (r === true) { C.place_camp_result_true++; }
                        jslog(TAG + ' place_camp completed, result=' + r);
                     });
                  if (typeof ret.fail === 'function') {
                     ret.fail(function (e) {
                           C.place_camp_fail++;
                        jslog(TAG + ' place_camp failed: ' + JSON.stringify(e));
                        });
                  }
               }
            }
         } catch (e) {}
         return ret;
      };
      return true;
   }
   // Resolve the diagnostic gate before installing global hooks.
   var _armed = false;
   function armProbe() {
      if (_armed) { return; }
      _armed = true;
      // Install before root_view can issue the call.
      if (!wrapRadiantCall()) {
         var t0 = 0;
         (function retryWrap() {
            if (wrapRadiantCall()) { return; }
            t0++;
            if (t0 < 100) { setTimeout(retryWrap, 100); }
         })();
      }
      hookViews();
   }
   (function telemetryDecision() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(telemetryDecision, 100);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (o) {
            if (o['mods.aoc.telemetry_enabled'] === true) {
               armProbe();
               return;
            }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
               .done(function (o2) {
                  if (o2['mods.aoc.benchmark'] === true) {
                     armProbe();
                  }
               });
         });
   })();

   // Poll until addCompleteViews and the start-menu promise exist.
   var tries = 0;
   function hookViews() {
      var hookedACV = false;
      var hookedSM = false;
      try {
         if (typeof App !== 'undefined' && App.gameView && typeof App.gameView.addCompleteViews === 'function' && !App.gameView._sperf_z31) {
            var oldACV = App.gameView.addCompleteViews;
            App.gameView._sperf_z31 = true;
            App.gameView.addCompleteViews = function () {
               C.add_complete_entered++;
            jslog(TAG + ' addCompleteViews entered');
               return oldACV.apply(this, arguments);
            };
            hookedACV = true;
         }
         if (typeof App !== 'undefined' && typeof App.waitForStartMenuLoad === 'function' && !App._sperf_z31_sm) {
            App._sperf_z31_sm = true;
            var p = App.waitForStartMenuLoad();
            if (p && typeof p.then === 'function') {
               p.then(function () {
                  C.startmenu_resolved++;
                  jslog(TAG + ' start-menu promise resolved');
               });
            }
            hookedSM = true;
         }
      } catch (e) {}
      if (!(hookedACV || App && App.gameView && App.gameView._sperf_z31)) {
         tries++;
         if (tries < 300) { setTimeout(hookViews, 200); }   // About one minute.
      }
   }

   $(document).ready(function () {
      domReady = true;
      // Use the same telemetry-or-benchmark gate for hooks and reports.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (o) {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
         .done(function (ob) {
      if (o['mods.aoc.telemetry_enabled'] !== true
            && ob['mods.aoc.benchmark'] !== true) { return; }
      var logs = pendingLogs;
      pendingLogs = [];
      for (var i = 0; i < logs.length; i++) {
         try { radiant.call('radiant:browser_log', logs[i]); } catch (e) {}
      }
      var ticks = 0;
      setInterval(function () {
         ticks++;
         var line = 'Z31COUNTERS SUMMARY place_camp_req=' + C.place_camp_requested +
            ' done=' + C.place_camp_done +
            ' fail=' + C.place_camp_fail +
            ' result_true=' + C.place_camp_result_true +
            ' addCompleteViews=' + C.add_complete_entered +
            ' startmenu_resolved=' + C.startmenu_resolved +
            ' selection_rpc=' + C.selection_rpc +
            ' first_selection_ms=' + C.first_selection_ms;
         if (line !== lastLogged || ticks <= 3) {
            lastLogged = line;
            jslog(TAG + ' ' + line);
         }
      }, 60000);
      jslog(TAG + ' INSTALLED');
         });
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 40aeecad */
