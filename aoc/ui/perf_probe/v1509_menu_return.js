(window._aocUiEntries = window._aocUiEntries || []).push('v1509_menu_return');
// V-1509 (gate mods.aoc.v1509_fix, default on, kill switch mods.aoc.v1509_fix=false; client page only). On the way from
// a game to the main menu the loading page gets no progress report at all (0 reports in 35 s on a 105-citizen town,
// cells_fix_20261201_080741), so AOC's bar (V-1406, which shows only what the game reports) stayed empty. This hook
// marks every radiant:client:return_to_main_menu call in sessionStorage; the loading page (aoc/ui/loading/loading.html)
// reads and removes the mark and shows the way to the menu as such. The call itself is passed on unchanged. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1509_fix';
   var KEY = 'aoc_v1509_leaving';
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function install() {
      if (typeof radiant === 'undefined' || typeof radiant.call !== 'function') { jslog(TAG + ' SKIPPED (radiant.call missing)'); return; }
      if (radiant._aocV1509) { return; }
      radiant._aocV1509 = true;
      var inner = radiant.call;
      radiant.call = function (name) {
         if (name === 'radiant:client:return_to_main_menu') {
            try { window.sessionStorage.setItem(KEY, String(Date.now())); } catch (e) {}
         }
         return inner.apply(this, arguments);
      };
      jslog(TAG + ' INSTALLED (a return to the main menu is marked for the loading page; default on, kill switch mods.aoc.v1509_fix=false)');
   }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   var waits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++waits > 30) { return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1 || master === false) { jslog(TAG + ' SKIPPED (' + (ok1 ? 'patches_enabled=false' : 'master gate unanswered') + ')'); return; }
         query('mods.aoc.v1509_fix', function (ok2, val) {
            if (!ok2) { jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1509_fix=false)'); return; }
            install();
         });
      });
   }
   window._aocV1509 = { install: install, KEY: KEY };
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75c74481 */
