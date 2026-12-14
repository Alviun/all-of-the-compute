(window._aocUiEntries = window._aocUiEntries || []).push('ui_entry_sweep');
// V-331 sweep gate: every auto-loaded UI JS entrypoint prepends one
// eval-safe registry push (pure window access -- no bridge at eval, M13).
// This file, listed LAST in the manifest ui.js block, fetches the live
// manifest after document.ready and diffs the registry against it, so a
// file added to the manifest without a beacon (or a beacon that failed
// to eval) shows up as missing and the drift is loud, never silent.
// ES5 for Chromium 55.
(function () {
   'use strict';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function runSweep() {
      $.getJSON('/aoc/manifest.json')
         .done(function (m) {
            var expected = [];
            try {
               var list = (m && m.ui && m.ui.js) || [];
               for (var i = 0; i < list.length; i++) {
                  var mm = String(list[i]).match(/([A-Za-z0-9_\-]+)\.js\)?$/);
                  if (mm) { expected.push(mm[1]); }
               }
            } catch (ePar) {
               jslog('[aoc] UIENTRYSWEEP FAIL reason=manifest_parse');
               return;
            }
            if (expected.length === 0) {
               jslog('[aoc] UIENTRYSWEEP FAIL reason=manifest_empty');
               return;
            }
            var reg = window._aocUiEntries || [];
            var present = {};
            for (var j = 0; j < reg.length; j++) { present[reg[j]] = true; }
            var missing = [];
            for (var k = 0; k < expected.length; k++) {
               if (!present[expected[k]]) { missing.push(expected[k]); }
            }
            var extra = [];
            for (var name in present) {
               if (present.hasOwnProperty(name) && expected.indexOf(name) < 0) {
                  extra.push(name);
               }
            }
            var ok = missing.length === 0 && extra.length === 0;
            jslog('[aoc] UIENTRYSWEEP ' + (ok ? 'PASS' : 'FAIL')
               + ' expected=' + expected.length
               + ' present=' + reg.length
               + ' missing=[' + missing.join(',') + ']'
               + ' extra=[' + extra.join(',') + ']');
         })
         .fail(function () {
            jslog('[aoc] UIENTRYSWEEP FAIL reason=manifest_fetch');
         });
   }

   $(document).ready(function () {
      // Registry pushes happen at eval, before ready; the delay only gives
      // the bridge time to settle before the report call.
      setTimeout(runSweep, 5000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e7247b15 */
