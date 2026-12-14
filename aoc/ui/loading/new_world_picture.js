(window._aocUiEntries = window._aocUiEntries || []).push('new_world_picture');
// V-1409 The seventh loading picture can also be chosen while a new world is generated (Alviun 2026-11-27; gate
// mods.aoc.v1409_fix, default on; master mods.aoc.patches_enabled; with or without ACE).
// The game ships bg0.jpg..bg6.jpg and both of its loading screens draw one of the first six. AOC's own loading.html (a
// loaded save) counts seven since 0.98.5, and this module does the same for stock's StonehearthLoadingScreenView (a new
// world, ui/shell/loading_screen/loading_screen.js:34-36). The view's didInsertElement runs unchanged and draws its
// picture; then, only when #randomScreen shows one of the game's own six, one of the seven is drawn in its place in the
// same call, so nothing else is painted in between. A screen another mod has changed is left alone.
// V-989 (new_world_music.js) pins the stock didInsertElement before it reopens it, so this module never reopens first:
// while V-989's gates are open it waits for V-989's mark on the class and gives up without it. One bounded
// `V1409 DELIVERED #1` row. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1409_fix';
   var COUNT = 7;
   var STOCK_PICTURE = /\/stonehearth\/ui\/shell\/loading_screen\/images\/bg[0-5]\.jpg/;
   var MAX_TRIES = 40, RETRY_MS = 2000;
   var tries = 0;
   var C = { screens: 0, redrawn: 0, left_alone: 0, faults: 0, delivered: 0, last: -1 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function redraw(view) {
      C.screens++;
      var el = view.$('#randomScreen');
      var cur = (el && el.css) ? String(el.css('background-image') || '') : '';
      if (!STOCK_PICTURE.test(cur)) { C.left_alone++; return; }
      var n = Math.floor(Math.random() * COUNT);
      el.css('background-image', 'url(/stonehearth/ui/shell/loading_screen/images/bg' + n + '.jpg)');
      C.redrawn++;
      C.last = n;
      if (!C.delivered) {
         C.delivered = 1;
         jslog('[aoc] V1409 DELIVERED #1 the new-world loading screen drew picture ' + (n + 1) + ' of the game\'s seven');
      }
   }
   function install(afterMusic) {
      var LS = (typeof App !== 'undefined') && App.StonehearthLoadingScreenView;
      var ready = !!(LS && LS.reopen && LS.proto) && (!afterMusic || LS._aocV989 === true);
      if (!ready) {
         if (++tries < MAX_TRIES) { setTimeout(function () { install(afterMusic); }, RETRY_MS); }
         else if (LS) { jslog(TAG + ' SKIPPED (the loading theme never took the new-world screen, so the screen is left as it is)'); }
         else { jslog(TAG + ' SKIPPED (the loading screen class never appeared)'); }
         return;
      }
      if (LS._aocV1409) { return; }
      LS._aocV1409 = true;
      LS.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            try { redraw(this); } catch (e) { C.faults++; }
            return r;
         }
      });
      window._aocV1409 = { counters: C };
      jslog(TAG + ' INSTALLED (the new-world loading screen draws one of the game\'s seven pictures)');
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
            var c = (o && typeof o === 'object' && o['mods.aoc']) || null;
            if (!c || c.patches_enabled === false) { jslog(TAG + ' SKIPPED (master off or unreadable)'); return; }
            if (c.v1409_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1409_fix=false)'); return; }
            // V-989's own gates: while they are open it reopens the view after its pin check, and this module follows it
            install(c.ui_loading_music !== false && c.v989_fix !== false);
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4876425e */
