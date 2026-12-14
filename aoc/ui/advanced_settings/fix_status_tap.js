(window._aocUiEntries = window._aocUiEntries || []).push('fix_status_tap');
// Fix status for Advanced Settings (kill switch mods.aoc.fix_status=false). AOC's UI fixes write their install row as
// '[aoc] PATCH <key> INSTALLED|SKIPPED ...' to the console; this tap, loaded first among AOC's UI scripts, keeps the
// latest row per key in window.AOCFixStatusJs so the settings page can show whether a UI fix is active. The console.log
// wrapper passes every call through unchanged and only reads a string that starts with that prefix. When the switch
// (or patches_enabled) is off, the wrapper is removed again if it is still the installed one. ES5 for Chromium 55.
// V-1267: it also keeps the key of every receipt row a UI fix writes ('[aoc] ... <key> DELIVERED #n ...', once, the
// first time the fix does its work; a few rows start with the key itself, 'V396 DELIVERED #1 ...') in state.receipts,
// for the voluntary diagnostics. No other string is read.
(function () {
   'use strict';
   var AOC = '[aoc] ';
   var PREFIX = '[aoc] PATCH ';
   var ROW_RX = new RegExp('^\\[aoc\\] PATCH (\\S+) (INSTALLED|SKIPPED)\\s*([\\s\\S]*)$');
   var RECEIPT_RX = new RegExp('(?:^|[^A-Za-z0-9_])([A-Za-z0-9_]{1,24}) DELIVERED #\\d');
   // a few UI fixes write their receipt without the '[aoc] ' prefix ('V396 DELIVERED #1 ...')
   var BARE_RX = new RegExp('^V\\d+[A-Za-z]? DELIVERED #\\d');
   var MAX_KEYS = 1000;
   var MAX_REASON = 200;
   var MAX_RECEIPTS = 300;
   var state = { on: true, rows: {}, n: 0, receipts: {}, rn: 0 };
   window.AOCFixStatusJs = state;

   var orig = (typeof console !== 'undefined') ? console.log : null;
   if (typeof orig !== 'function') { state.on = false; return; }

   state.record = function (msg) {
      var m = ROW_RX.exec(msg);
      if (!m) { return false; }
      if (!state.rows.hasOwnProperty(m[1])) {
         if (state.n >= MAX_KEYS) { return false; }
         state.n++;
      }
      state.rows[m[1]] = { s: m[2] === 'INSTALLED' ? 'I' : 'S', r: String(m[3] || '').substring(0, MAX_REASON) };
      return true;
   };

   state.receipt = function (msg) {
      var m = RECEIPT_RX.exec(msg);
      if (!m || state.receipts.hasOwnProperty(m[1]) || state.rn >= MAX_RECEIPTS) { return false; }
      state.receipts[m[1]] = 1;
      state.rn++;
      return true;
   };

   function tap() {
      try {
         var a = arguments[0];
         if (state.on && typeof a === 'string') {
            if (a.lastIndexOf(AOC, 0) === 0) {
               if (a.lastIndexOf(PREFIX, 0) === 0) { state.record(a); }
               if (a.indexOf(' DELIVERED #') > 0) { state.receipt(a); }
            } else if (a.charCodeAt(0) === 86 && BARE_RX.test(a)) { state.receipt(a); }
         }
      } catch (e) {}
      return orig.apply(console, arguments);
   }

   try { console.log = tap; } catch (e) { state.on = false; return; }

   state.off = function () {
      state.on = false;
      state.rows = {};
      state.n = 0;
      state.receipts = {};
      state.rn = 0;
      try { if (console.log === tap) { console.log = orig; } } catch (e) {}
   };

   function ask() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(ask, 250); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var t = o && o['mods.aoc'];
            if (t && typeof t === 'object' && (t.fix_status === false || t.patches_enabled === false)) { state.off(); }
         });
   }
   ask();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b38e6231 */
