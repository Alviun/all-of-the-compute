(window._aocUiEntries = window._aocUiEntries || []).push('quiet_log_ui');
// V-998 quiet player log for AOC's UI rows (gate quiet_log, the switch aoc/lib/quiet_log.lua reads for the Lua rows).
// AOC's UI scripts write '[aoc] ...' rows to the game log through radiant.call('radiant:browser_log', msg). This
// script, listed first among AOC's UI scripts, wraps radiant.call innermost (crashguard, settings_guard, perf_probe, the
// mood broker and the farm palette wrap on top of it later) and, in normal play, leaves out the '[aoc] ' rows that never
// help anyone reading a player's log: SKIPPED rows with a deliberate reason, setup and arming notes, and the receipts
// written on every load. Every other call and row, and console.log (which Advanced Settings' fix status reads), pass
// through unchanged. The decision comes from radiant:get_config('mods.aoc') as in fix_status_tap.js: quiet unless
// quiet_log is false or the session is a harness session (telemetry_enabled or drive_rpc); quiet_log=true forces it.
// Until the answer arrives the '[aoc]' rows wait in a bounded buffer and are then written in order; without an answer
// within 10 s, or on a failure, every buffered row is written and nothing is left out (fail-open). ES5 for Chromium 55.
// Addendum 2026-12-09 (ACE's Dani on a player's log: AOC's install rows were most of it): in normal play every
// '[aoc] PATCH <name> INSTALLED' row is left out too, and 15 s after the last row left out one summary row says how many
// fixes installed and how many rows were left out (at most five per page). Advanced Settings reads console.log, which
// this script never touches, so the settings page still sees every install row.
(function () {
   'use strict';
   if (typeof radiant === 'undefined' || typeof radiant.call !== 'function' || radiant._aocQuietLog) { return; }
   var real = radiant.call;
   var ROUTE = 'radiant:browser_log';
   var PREFIX = '[aoc] ';
   var WAIT_MS = 10000;
   var MAX_BUF = 3000;
   var state = 'pending';
   var buf = [];
   var stats = { state: state, dropped: 0, installed: 0, summaries: 0, buffered: 0, written_from_buffer: 0, overflow: 0 };
   var SUMMARY_MS = 15000;
   var MAX_SUMMARIES = 5;
   var summaryTimer = null;
   var summarized = 0;
   window._aocQuietLogUi = stats;

   // lower-case reason fragments of a deliberately disabled patch (the Lua list plus the UI's own reasons)
   var DELIBERATE = ['default off', 'gate off', 'gates off', 'gates av', 'quiet mode', 'disabled via config',
                     'disabled by default', 'telemetry off', 'kraver explicit', 'kräver explicit', 'requires explicit',
                     'not explicitly true', '(vanilla)', 'absent; stock untouched', 'never appeared',
                     'not applicable in this session', 'superseded by', 'ace aktiv'];
   // setup and arming notes, on the row after the '[aoc] ' prefix
   var SETUP = ['(^|\\s)(ARMED|armed)(\\s|\\(|$)', 'ARMED-PENDING', 'arming via ', 'DISABLED \\(default',
                'GAVE UP \\(DebugDockView never became available', 'MODE=broker', '^UIENTRYSWEEP PASS ',
                'settings ready; Apply enabled', '_matrix laddad', ' aktiv \\(mode=', '^FARMPAL gen=',
                'ui_page_gate (HOLDING|HELD|RELEASED)\\b', ' loaded$', '^LOADMUSIC playing ', ' prewarm done$',
                ' EVIDENCE ', 'ui_chain_guard OK \\('];
   for (var s = 0; s < SETUP.length; s++) { SETUP[s] = new RegExp(SETUP[s]); }
   var INSTALLED_RX = new RegExp('\\bINSTALLED\\b');
   var SKIPPED_RX = new RegExp('\\bSKIPPED\\b');
   var DELIVERED_RX = new RegExp('^(?:PATCH \\S+ )?(V\\d+) DELIVERED');
   // receipts written on every load (missing locale texts, the elementId guard, two startup passes)
   var ROUTINE = { V678: true, V888: true, V889: true, V959: true };

   function drop(msg) {
      var body = msg.substring(PREFIX.length);
      // the row's name part (before the first parenthesis) may hold words ('PATCH popin_lifecycle v123_x SKIPPED (...)');
      // an INSTALLED row is always kept, whatever its description says
      var head = body.split('(')[0];
      // an install row is left out (counted in the summary); any other row with INSTALLED in its name part is kept
      if (INSTALLED_RX.test(head)) { return head.lastIndexOf('PATCH ', 0) === 0 && head.length <= 140; }
      if (SKIPPED_RX.test(head) && head.length <= 100) {
         var low = body.toLowerCase();
         for (var i = 0; i < DELIBERATE.length; i++) {
            if (low.indexOf(DELIBERATE[i]) >= 0) { return true; }
         }
         return false;
      }
      for (var j = 0; j < SETUP.length; j++) {
         if (SETUP[j].test(body)) { return true; }
      }
      var d = DELIVERED_RX.exec(body);
      return !!(d && ROUTINE[d[1]]);
   }
   stats.drop = drop;

   function isInstall(msg) {
      var head = msg.substring(PREFIX.length).split('(')[0];
      return INSTALLED_RX.test(head) && head.lastIndexOf('PATCH ', 0) === 0;
   }

   function summarize() {
      summaryTimer = null;
      var n = stats.installed + stats.dropped;
      if (n <= summarized || stats.summaries >= MAX_SUMMARIES) { return; }
      summarized = n;
      stats.summaries++;
      try {
         real.call(radiant, ROUTE, PREFIX + 'quiet log (ui): ' + stats.installed + ' fixes installed and ' + stats.dropped +
            ' setup rows left out of this log; mods.aoc.quiet_log=false writes every row');
      } catch (e) {}
   }

   // one row left out: count it and write the summary once the page has been quiet for SUMMARY_MS
   function leftOut(msg) {
      if (isInstall(msg)) { stats.installed++; } else { stats.dropped++; }
      try {
         if (summaryTimer !== null && typeof clearTimeout === 'function') { clearTimeout(summaryTimer); }
         summaryTimer = setTimeout(summarize, SUMMARY_MS);
      } catch (e) {}
   }
   stats.summarize = summarize;

   function settled() {
      try {
         if (typeof $ !== 'undefined' && $ && typeof $.Deferred === 'function') { return $.Deferred().resolve().promise(); }
      } catch (e) {}
      var p = {};
      p.done = p.fail = p.always = p.then = p.progress = function () { return p; };
      return p;
   }

   function quietCall(name, msg) {
      if (name === ROUTE && typeof msg === 'string' && msg.lastIndexOf(PREFIX, 0) === 0) {
         try {
            if (state === 'pending') {
               if (buf.length < MAX_BUF) {
                  buf.push(Array.prototype.slice.call(arguments));
                  stats.buffered++;
                  return settled();
               }
               stats.overflow++;
            } else if (state === 'quiet' && drop(msg)) {
               leftOut(msg);
               return settled();
            }
         } catch (e) {}
      }
      return real.apply(this, arguments);
   }

   function settle(next) {
      if (state !== 'pending') { return; }
      state = next;
      stats.state = next;
      var rows = buf;
      buf = [];
      for (var i = 0; i < rows.length; i++) {
         try {
            if (next === 'quiet' && drop(rows[i][1])) { leftOut(rows[i][1]); continue; }
            stats.written_from_buffer++;
            real.apply(radiant, rows[i]);
         } catch (e) {}
      }
   }
   stats.settle = settle;

   radiant._aocQuietLog = true;
   radiant.call = quietCall;
   try {
      real.call(radiant, 'radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var t = o && o['mods.aoc'];
            var quiet = true;
            if (t && typeof t === 'object') {
               if (t.quiet_log === false) {
                  quiet = false;
               } else if (t.quiet_log !== true && (t.telemetry_enabled === true || t.drive_rpc === true)) {
                  quiet = false;
               }
            }
            settle(quiet ? 'quiet' : 'verbose');
         })
         .fail(function () { settle('verbose'); });
   } catch (e) {
      settle('verbose');
   }
   setTimeout(function () { settle('verbose'); }, WAIT_MS);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file db37e6a3 */
