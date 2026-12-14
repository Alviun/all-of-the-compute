(window._aocUiEntries = window._aocUiEntries || []).push('v1133_menucap');
// V-1133: tells the client (aoc:menucap_title) while the title screen itself is on the page, so that the client can hold
// the frame rate there (aoc/patches/v1133_menucap.lua owns the limit, its switch and the rate). A word is sent when
// the title screen appears, every 2 s while it stays, and once when it is gone or covered (a load, a new game, the
// loading screen over a hidden title, or the game itself): the client drops the limit at that word, or by itself
// 3 s after the last one. Nothing is sent once the game screen is up. ES5 for Chromium 55.
(function () {
   'use strict';
   var POLL_MS = 250;
   var REPEAT_MS = 2000;
   var S = window._aocV1133 = { words: 0, on: false, last: 0, done: false, limited: -1 };

   // A failed word ends the words for good (the V-331 pattern): it fails only while the client's Lua is being replaced
   // by a load, when the router cannot even compile the handler, and every further word would fail the same way (a
   // player's load wrote seven such failures, 2026-12-01). The client drops the limit by itself 3 s after the last word.
   // One word in flight at a time: words sent while the client restarts wait in a queue and all fail together when it
   // answers (three in one menu reload, cells_fix_20261201_161459), so a word is not sent while the last one is open.
   function stop() { S.pending = false; S.limited = -1; S.failed = (S.failed || 0) + 1; S.done = true; }
   function word(on) {
      if (S.pending) { return false; }
      S.words++;
      S.last = Date.now();
      S.pending = true;
      try {
         radiant.call('aoc:menucap_title', on ? 1 : 0)
            .done(function (r) { S.pending = false; S.limited = (r && typeof r.limited === 'number') ? r.limited : -1; })
            .fail(stop);
      } catch (e) { stop(); }
      return true;
   }

   // The title screen counts only while it is drawn and no loading screen is up: a quick start and a load hide the
   // title view and put the loading screen over it (title.js:476-479), and the title view stays in the page until
   // the world is ready.
   function titleShown() {
      try {
         var ts = document.getElementById('titlescreen');
         if (!ts || document.getElementById('loadingScreen')) { return false; }
         return ts.getClientRects().length > 0;
      } catch (e) { return false; }
   }
   S.titleShown = titleShown;

   function tick() {
      if (S.done) { return; }
      var game = false;
      try {
         game = typeof App !== 'undefined' && typeof App.getCurrentScreenName === 'function' && App.getCurrentScreenName() === 'game';
      } catch (e) { game = false; }
      var on = !game && titleShown();
      if (on !== S.on) {
         if (word(on)) { S.on = on; }   // a change that waits for an open word goes out on a later tick
      } else if (on && Date.now() - S.last >= REPEAT_MS) {
         word(true);
      }
      if (game) { S.done = true; return; }
      setTimeout(tick, POLL_MS);
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         tick();
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aaf24506 */
