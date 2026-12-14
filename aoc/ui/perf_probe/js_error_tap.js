(window._aocUiEntries = window._aocUiEntries || []).push('js_error_tap');
// Harness diagnostics: uncaught UI (JavaScript) errors never reach stonehearth.log, so a boot that counts only
// Lua/native error blocks cannot see them (a player's workshop TypeError at show_team_workshop.js:287 went unseen
// for exactly that reason). Loaded first among AOC's UI scripts so load-time errors are caught. Errors are buffered
// until the config answers; with mods.aoc.js_error_tap=true (harness boots only) every error is written as one
// '[aoc] JSERR' row, otherwise the listener is removed and nothing is logged. Default OFF; normal play stays quiet.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var MAX = 50;
   var buffer = [];
   var enabled = null;   // null until the config answered
   var count = 0;

   function row(e) {
      count++;
      var msg = '[aoc] JSERR n=' + count + ' ' + e.msg + ' at ' + e.where + (e.stack ? ' stack=' + e.stack : '');
      try { radiant.call('radiant:browser_log', msg); } catch (x) {}
   }

   function onError(ev) {
      try {
         var err = ev && ev.error;
         var stack = err && err.stack ? String(err.stack).replace(/\s+/g, ' ').substring(0, 700) : '';
         var e = {
            msg: String((ev && ev.message) || (err && err.message) || 'unknown').substring(0, 300),
            where: String((ev && ev.filename) || '?') + ':' + ((ev && ev.lineno) || 0) + ':' + ((ev && ev.colno) || 0),
            stack: stack
         };
         if (enabled === true) { row(e); }
         else if (enabled === null && buffer.length < MAX) { buffer.push(e); }
      } catch (x) {}
   }

   window.addEventListener('error', onError);

   function decide(on) {
      enabled = on;
      if (on) {
         for (var i = 0; i < buffer.length; i++) { row(buffer[i]); }
         try { radiant.call('radiant:browser_log', '[aoc] js_error_tap armed (buffered=' + buffer.length + '; not a PATCH row, so the install census stays unchanged)'); } catch (x) {}
      } else {
         window.removeEventListener('error', onError);
      }
      buffer = [];
   }

   function ask() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(ask, 250); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.js_error_tap')
         .done(function (o) { decide(!!(o && o['mods.aoc.js_error_tap'] === true)); })
         .fail(function () { decide(false); });
   }
   ask();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aeb071ad */
