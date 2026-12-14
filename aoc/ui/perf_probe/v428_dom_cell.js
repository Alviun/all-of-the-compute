(window._aocUiEntries = window._aocUiEntries || []).push('v428_dom_cell');
(function () {
   'use strict';

   /*
      V-428 real-DOM Mods arm (gate mods.aoc.v428_dom_cell, default OFF).

      G-547 rejected the synthetic arm: the positive case must open the
      REAL StonehearthModsView, touch REAL checkboxes and run the LIVE
      _applyMods chain. This does that, and gets a direct stock-vs-fix
      A/B on the no-change path without ever restarting the client.

      HOW THE RESTART IS AVOIDED WITHOUT FAKING ANYTHING.
      radiant.call is wrapped for the duration of each invocation. The
      wrapper passes everything through EXCEPT
      radiant:client:return_to_main_menu, which it records and blocks --
      that one call is the whole subject of V-428, and letting it reach
      the engine would tear down the session the measurement lives in.
      Nothing else is altered: the checkbox scan, the change detection
      and set_workshop_polling_enabled all run for real.

      Layering: this wrapper is installed BEFORE _applyMods is entered,
      so the patch's own wrapper sits inside it and calls through to
      this one. With the patch on, return_to_main_menu is swallowed by
      the patch and never reaches here; with stock, it arrives here and
      is counted. That difference IS the measurement.

      WHAT IT CANNOT DO. The real-change leg ends in a genuine native
      restart, which needs external process control (G-547) and is not
      attempted from inside the page. It is reported as uncovered.
   */

   var TAG = '[aoc] v428_dom_cell';
   var RETURN_CALL = 'radiant:client:return_to_main_menu';
   var POLL_CALL = 'radiant:set_workshop_polling_enabled';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   var results = [];
   function check(name, ok, why) {
      results.push({ name: name, ok: !!ok, why: why || '' });
      if (!ok) { log('LEG FAIL ' + name + ' -- ' + (why || '')); }
   }

   // Runs one form of _applyMods against the live view and reports what
   // it tried to do.
   function drive(view, fn) {
      var seen = [];
      var navs = [];
      var realCall = radiant.call;
      var realNav = App.navigate;

      radiant.call = function (name) {
         seen.push(name);
         if (name === RETURN_CALL) {
            // Blocked ON PURPOSE -- see the header.
            try { return $.Deferred().resolve({}).promise(); } catch (e) { return undefined; }
         }
         return realCall.apply(this, arguments);
      };
      App.navigate = function (route) { navs.push(route); };

      var threw = null;
      try { fn.call(view); } catch (e) { threw = String(e); }

      radiant.call = realCall;
      App.navigate = realNav;
      return { seen: seen, navs: navs, threw: threw };
   }

   function countBoxes() {
      try { return $('input[type=checkbox]').length; } catch (e) { return -1; }
   }

   function findView() {
      try {
         var vs = App.shellView && App.shellView._views;
         if (vs) {
            for (var i = 0; i < vs.length; i++) {
               if (vs[i] && typeof vs[i]._applyMods === 'function') { return vs[i]; }
            }
         }
      } catch (e) {}
      // Ember keeps every live view in this registry; the route table
      // (shell.js:13) maps 'mods' to StonehearthModsView.
      try {
         for (var k in Ember.View.views) {
            var v = Ember.View.views[k];
            if (v && typeof v._applyMods === 'function') { return v; }
         }
      } catch (e2) {}
      return null;
   }

   /*
      G-549 p1: a checkbox COUNT proves only 137 -> 137. A run that
      checked one box and unchecked another would read as "unchanged".
      The digest is scoped to the found view and folds identity and
      state per box, so any flip, reorder, add or remove changes it.
   */
   function domDigest(view) {
      try {
         var parts = [];
         view.$('input[type=checkbox]').each(function () {
            var el = $(this);
            parts.push((el.attr('id') || el.attr('name') || '?')
               + ':' + (el.prop('checked') ? 1 : 0)
               + ':' + (el.prop('disabled') ? 1 : 0));
         });
         return parts.length + '|' + parts.join(',');
      } catch (e) { return 'DIGESTFEL:' + e; }
   }

   // One full stock-vs-fix no-change pass. Returns true when every leg
   // in the round held, so the caller can label the round.
   function runRound(view, V, round) {
      var p = 'runda' + round + ': ';
      var d0 = domDigest(view);

      var ctl = drive(view, V.original);
      var ctlRestart = 0, ctlPoll = 0;
      for (var i = 0; i < ctl.seen.length; i++) {
         if (ctl.seen[i] === RETURN_CALL) { ctlRestart++; }
         if (ctl.seen[i] === POLL_CALL) { ctlPoll++; }
      }
      // G-549 p1: a swallowed throw would fake a clean transcript.
      check(p + 'stock kastar inte', ctl.threw === null, 'kast=' + ctl.threw);
      check(p + 'stock: forsoker native omstart', ctlRestart === 1,
         'return_to_main_menu=' + ctlRestart);
      check(p + 'stock: stanger workshop-pollning', ctlPoll === 1, 'poll=' + ctlPoll);
      check(p + 'stock: ingen title-navigation', ctl.navs.length === 0,
         'navs=' + JSON.stringify(ctl.navs));

      var dMid = domDigest(view);
      check(p + 'DOM-digest oforandrad efter stock', dMid === d0,
         'digest andrad');

      var fix = drive(view, V.patched);
      var fixRestart = 0, fixPoll = 0;
      for (var j = 0; j < fix.seen.length; j++) {
         if (fix.seen[j] === RETURN_CALL) { fixRestart++; }
         if (fix.seen[j] === POLL_CALL) { fixPoll++; }
      }
      check(p + 'fix kastar inte', fix.threw === null, 'kast=' + fix.threw);
      check(p + 'fix: noll native omstart', fixRestart === 0,
         'return_to_main_menu=' + fixRestart);
      check(p + 'fix: samma polling-off bevarad', fixPoll === 1, 'poll=' + fixPoll);
      check(p + 'fix: exakt en title-navigation',
         fix.navs.length === 1 && fix.navs[0] === 'shell/title',
         'navs=' + JSON.stringify(fix.navs));

      var d1 = domDigest(view);
      check(p + 'DOM-digest oforandrad efter fix', d1 === d0, 'digest andrad');
   }

   function runAll(view) {
      var V = window._aocV428;
      var realCallRef = radiant.call;
      var realNavRef = App.navigate;
      var d0 = domDigest(view);
      var boxes = view ? view.$('input[type=checkbox]').length : 0;

      check('vy och DOM finns', view !== null && boxes > 0,
         'vy=' + (view !== null) + ' checkboxar=' + boxes);
      if (view === null || boxes <= 0) { report(boxes, d0); return; }
      check('digest matbar', d0.indexOf('DIGESTFEL') === -1, d0.substring(0, 40));

      try {
         // G-549: no-change x3 -- three full rounds against the same
         // live view, each with its own digest bracket.
         for (var round = 1; round <= 3; round++) {
            runRound(view, V, round);
         }
      } finally {
         /*
            G-549 p2. Both arms run stock's REAL
            set_workshop_polling_enabled(false) -- and because the cell
            blocks the navigation/restart that stock would follow with,
            the session used to be left sitting on a live Mods view with
            Workshop polling off. Stock's own contract is that polling
            is re-enabled when the screen is entered (didInsertElement
            starts it), so restoring true here puts the session back in
            the state the real screen guarantees.
         */
         try { realCallRef(POLL_CALL, true); } catch (e) {}
      }

      check('radiant.call aterstalld till originalidentitet',
         radiant.call === realCallRef, 'identitet andrad');
      check('App.navigate aterstalld till originalidentitet',
         App.navigate === realNavRef, 'identitet andrad');

      // G-549 p3: the writable test surface must not outlive its use.
      try { delete window._aocV428.original; } catch (e) {}
      try { delete window._aocV428.patched; } catch (e) {}
      check('testytan skrubbad',
         window._aocV428.original === undefined
            && window._aocV428.patched === undefined, 'kvar');

      report(boxes, d0);
   }

   function report(boxes, d0) {
      var pass = 0;
      for (var r = 0; r < results.length; r++) { if (results[r].ok) { pass++; } }
      log('V428DOM ' + (pass === results.length ? 'PASS' : 'FAIL')
         + ' schema=2 legs=' + results.length + ' pass=' + pass
         + ' checkboxar=' + boxes + ' digestlangd=' + d0.length
         + ' | uncovered=verklig-andring-restart(kraver extern processkontroll)');
      window._aocV428DomResults = results;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.v428_dom_cell !== true) { return; }
               // The patch installs on a poll (App.navigate arrives
               // late), so the cell must wait for it rather than read
               // once and declare failure.
               var waited = 0;
               (function waitForPatch() {
                  var V = window._aocV428;
                  if (V && V.original && V.patched) { start(); return; }
                  waited += 1000;
                  if (waited <= 60000) { setTimeout(waitForPatch, 1000); return; }
                  log('V428DOM FAIL patchen installerade aldrig pa 60s'
                     + ' (ACE aktiv, frammande kropp, eller App.navigate uteblev)');
               })();
            })
            .fail(function () { });
      }
      gate();

      // Navigate to the real mods screen, then wait for its view and
      // its checkboxes rather than assuming a fixed delay.
      function start() {
         setTimeout(function () {
            try {
               App.navigate('shell/mods');
            } catch (e) {
               log('V428DOM FAIL kunde inte navigera till shell/mods: ' + e);
               return;
            }
            var tries = 0;
            (function waitForView() {
               var v = findView();
               if (v !== null && countBoxes() > 0) {
                  try { runAll(v); } catch (e) { log('V428DOM FAIL korfel: ' + e); }
                  return;
               }
               if (++tries < 40) { setTimeout(waitForView, 500); }
               else {
                  log('V428DOM FAIL vyn eller checkboxarna dok aldrig upp'
                     + ' (vy=' + (findView() !== null) + ' boxar=' + countBoxes() + ')');
               }
            })();
         }, 6000);
      }
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 06a24ea3 */
