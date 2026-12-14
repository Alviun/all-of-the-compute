(window._aocUiEntries = window._aocUiEntries || []).push('v298_probe');
(function () {
   'use strict';

   /*
      V-298 bounded collect-profile probe (gate mods.aoc.v298_probe,
      default OFF; G-560's only allowed leg). From a page-owned ready
      callback, EXACTLY ONE radiant.call('radiant:collect_cpu_profile',
      1000) with a unique nonce, resolved/rejected booked loudly. No
      interval timer, no second invocation, no toggle/hotkey route.
      The file manifests before/after and the >=10 s liveness window
      are the RUNNER's side of the contract (run_v298.ps1).
   */

   var TAG = '[aoc] v298_probe';
   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   var fired = false;

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.v298_probe !== true) { return; }
               var nonce = String(cfg.v298_nonce || 'none');
               var waited = 0;
               (function wait() {
                  var ready = false;
                  try { ready = !!App.gameView; } catch (e) {}
                  if (!ready) {
                     waited += 1000;
                     if (waited <= 120000) { setTimeout(wait, 1000); }
                     else { log('V298PROBE FAIL varlden dok aldrig upp'); }
                     return;
                  }
                  if (fired) { return; }
                  fired = true;
                  log('V298PROBE CALL nonce=' + nonce + ' duration=1000');
                  try {
                     radiant.call('radiant:collect_cpu_profile', 1000)
                        .done(function (r) {
                           log('V298PROBE RESOLVED nonce=' + nonce
                              + ' svar=' + JSON.stringify(r || {}).substring(0, 200));
                        })
                        .fail(function (e) {
                           log('V298PROBE REJECTED nonce=' + nonce
                              + ' fel=' + JSON.stringify(e || {}).substring(0, 200));
                        });
                  } catch (e) {
                     log('V298PROBE THREW nonce=' + nonce + ' ' + e);
                  }
               })();
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b6486d2d */
