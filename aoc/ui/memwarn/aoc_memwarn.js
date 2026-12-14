(window._aocUiEntries = window._aocUiEntries || []).push('aoc_memwarn');
// V-1288 A warning before the game's interface runs out of memory (Alviun 2026-11-23: one box a session, with the
// advice to save and restart; at about 90 % of the ceiling since 0.98.5, about 85 % before; gate
// mods.aoc.ui_memory_warning, default on, kill switch mods.aoc.ui_memory_warning=false; client page only).
// Why: the UI page's JavaScript heap has a ceiling. The page itself reports it (performance.memory.jsHeapSizeLimit):
// 1459 MB in an ordinary start (cells_control_20261123_105637), which is exactly the highest reading in the players'
// diagnostics. Of 685 noted ends without Exit, 5 had the page at that reading and 4 of those were followed by a
// restart within three minutes (export 2026-11-22); 17 of 178 installs have reported 1000 MB or more. A page that
// reaches the ceiling stops working, and the player loses what was not saved.
// What: once a minute in a loaded world the page reads its own two numbers. When used / limit reaches WARN_AT, the
// game's own confirm dialog says so, once per page (a return to the menu loads a new page). The share is taken from
// the page's own limit, so a higher ceiling (the browser switch --js-flags=--max-old-space-size on the command line)
// moves the warning with it. Nothing is changed, saved or freed: the dialog only tells.
// Chromium rounds both numbers to steps of about 6 % and renews them at most every 20 minutes unless it was started
// with --enable-precise-memory-info, so the warning can come up to 20 minutes after the heap passed the mark. Under
// the usual ceiling the page only ever reports 84, 89, 94 or 100 % in this range; 0.88 takes the 89 % step (1297 of
// 1459 MB), the one nearest 90 %. The dialog waits for any other confirm dialog to close. One bounded
// `V1288 DELIVERED #1` row.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH ui_memory_warning';
   var MOD = 'mods.aoc';
   var KEY = 'ui_memory_warning';
   var POLL_MS = 60000, BUSY_RETRY_MS = 5000, CALL_WAIT_MS = 8000;
   var WARN_AT = 0.88;
   var MB = 1048576;
   var T = {
      title: 'Interface memory almost full',
      message: function (usedMb, limitMb) {
         return 'The game\'s interface is using ' + usedMb + ' MB of the ' + limitMb + ' MB it can use. If it runs out, the interface stops working and ' +
            'the game has to be closed. Save your game and restart Stonehearth soon.';
      },
      btnOk: 'OK'
   };
   var counters = { install_state: '', polls: 0, shown: 0, closed: 0, busy: 0, faults: 0, delivered: 0, last_share: -1 };
   var api = window._aocMemWarn = { counters: counters, T: T, WARN_AT: WARN_AT };
   var poll = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function state(installed, why) {
      counters.install_state = installed ? 'installed' : 'skipped';
      jslog(TAG + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }
   // the page's own two numbers, or null when the page does not report them
   function reading() {
      var m = null;
      try { m = window.performance && window.performance.memory; } catch (e) { m = null; }
      if (!m) { return null; }
      var used = Number(m.usedJSHeapSize), limit = Number(m.jsHeapSizeLimit);
      if (!(used >= 0) || !(limit > 0)) { return null; }
      return { used: used, limit: limit, share: used / limit };
   }
   function otherDialogOpen() {
      try {
         var kids = (App.gameView && App.gameView.get('childViews')) || [];
         for (var i = 0; i < kids.length; i++) {
            var v = kids[i];
            if (v && !v.isDestroyed && !v.isDestroying && v instanceof App.StonehearthConfirmView) { return true; }
         }
      } catch (e) { }
      return false;
   }
   // the game's own confirm dialog: the button's click runs and the dialog destroys itself
   function show(r) {
      var usedMb = Math.round(r.used / MB), limitMb = Math.round(r.limit / MB);
      counters.shown++;
      App.gameView.addView(App.StonehearthConfirmView, {
         title: T.title,
         message: T.message(usedMb, limitMb),
         buttons: [{ id: 'aocMemWarnOk', label: T.btnOk, click: function () { } }],
         onDestroy: function () { counters.closed++; }
      });
      if (!counters.delivered) {
         counters.delivered = 1;
         jslog('[aoc] V1288 DELIVERED #1 the interface memory warning was shown at ' + Math.round(r.share * 100) + ' % (' + usedMb + ' of ' + limitMb + ' MB)');
      }
   }
   function stop() { if (poll !== null) { clearTimeout(poll); poll = null; } }
   function next(ms) { stop(); poll = setTimeout(check, ms); }
   function check() {
      poll = null;
      if (counters.shown) { return; }
      counters.polls++;
      var r = reading();
      if (!r) { next(POLL_MS); return; }
      counters.last_share = Math.round(r.share * 1000) / 1000;
      if (r.share < WARN_AT) { next(POLL_MS); return; }
      // a world only, and never on top of another question
      var inWorld = false;
      try { inWorld = !!(App.gameView && !document.getElementById('titlescreen')); } catch (e) { inWorld = false; }
      if (!inWorld) { next(POLL_MS); return; }
      if (otherDialogOpen()) { counters.busy++; next(BUSY_RETRY_MS); return; }
      try { show(r); } catch (e2) { fault('show', e2); counters.shown = 0; next(POLL_MS); }
   }

   function run() {
      var settled = false;
      function finish(ok, reply) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read: no warning'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t[KEY] === false) { state(false, 'kill switch ' + MOD + '.' + KEY + '=false'); return; }
         if (t.patches_enabled === false) { state(false, 'patches disabled -- baseline mode'); return; }
         var r = reading();
         if (!r) { state(false, 'the page does not report its memory'); return; }
         state(true, 'one warning per page when the interface uses ' + Math.round(WARN_AT * 100) + ' % of its memory ceiling; ceiling ' +
            Math.round(r.limit / MB) + ' MB, read once a minute');
         next(POLL_MS);
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_config', MOD).done(function (o) { finish(true, o); }).fail(function () { finish(false); });
      } catch (e) { fault('settings', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS);
   }

   // a loaded world only: the title screen is waited out for as long as it stands
   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && App && App.StonehearthConfirmView;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      if (document.getElementById('titlescreen') || !App.gameView) { return; }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 1000);

   api._internals = { reading: reading, check: check, show: show, run: run, otherDialogOpen: otherDialogOpen, stop: stop };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a53ce730 */
