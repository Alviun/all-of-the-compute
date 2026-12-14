(window._aocUiEntries = window._aocUiEntries || []).push('v461_page');
// V-461 page-generation ID (gate mods.aoc.v461_page, default OFF;
// G-659 p5: the bearing attribution for silent page death/reboot
// inside a living CEF process). sessionStorage survives in-process
// navigations, so a bumped counter names every page generation in the
// server log -- a second 'gen=N+1' line without a process change IS
// the class, timestamped. Observer-only: no reload, no self-heal.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var gen = -1;
   try {
      var raw = window.sessionStorage.getItem('aocV461PageGen');
      gen = (raw == null ? 0 : (parseInt(raw, 10) || 0)) + 1;
      window.sessionStorage.setItem('aocV461PageGen', String(gen));
   } catch (e) {
      gen = -1;   // storage unavailable: still log the boot, unnumbered
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 1000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v461_page')
            .done(function (o) {
               if (!o || o['mods.aoc.v461_page'] !== true) { return; }
               try {
                  radiant.call('radiant:browser_log',
                     '[aoc] V461PAGE gen=' + gen
                     + ' url=' + String(window.location.pathname).substring(0, 60));
               } catch (e2) {}
            })
            .fail(function () {});
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 471c39d6 */
