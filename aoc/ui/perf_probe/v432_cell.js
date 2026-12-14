(window._aocUiEntries = window._aocUiEntries || []).push('v432_cell');
(function () {
   'use strict';

   /*
      V-432 deterministic cell (gate mods.aoc.v432_cell, default OFF).

      G-550's matrix, on the REAL App.StonehearthTeamCrafterView and the
      REAL ACE bodies. What must hold:

        with a root      exactly one delegation, return value identical
                         to ACE's (true when a .modifyOrder div existed,
                         undefined otherwise -- :222 branches on it);
        hidden, rootless zero delegation, _isModifyingOrder === false,
                         and NO throw from either of ACE's two cleanups;
        unguarded        the same rootless call must throw, or the cell
                         has not reproduced the operator's bug at all.

      That last leg is the positive control: without it, "no throw" is
      indistinguishable from "the situation never arose".

      A view is built and destroyed by the cell, so no live workshop
      window is touched and nothing is left behind.
   */

   var TAG = '[aoc] v432_cell';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   var results = [];
   function check(name, ok, why) {
      results.push({ name: name, ok: !!ok, why: why || '' });
      if (!ok) { log('LEG FAIL ' + name + ' -- ' + (why || '')); }
   }

   // A stand-in for a view whose element is gone: $() answers undefined
   // exactly as Ember 1.8 does in preRender/destroyed state. The
   // methods under test are the REAL ones taken off the live prototype.
   function rootlessView(proto) {
      return {
         _isModifyingOrder: true,
         $: function () { return undefined; },
         get: function (k) { return k === 'isVisible' ? false : undefined; },
         _super: function () { return undefined; },
         _destroyModifyOrderDiv: proto._destroyModifyOrderDiv,
         _reactToVisibilityChanged: proto._reactToVisibilityChanged,
         _onOrdersUpdated: function () {},
         _onSecondaryOrdersUpdated: function () {},
         _onOrderCountUpdated: function () {}
      };
   }

   // Same shape, but WITH a root: $() returns a jQuery set, so the
   // guard must step aside and let ACE run.
   function rootedView(proto, $root) {
      var delegated = 0;
      return {
         view: {
            _isModifyingOrder: true,
            $: function (sel) { return sel ? $root.find(sel) : $root; },
            get: function (k) { return k === 'isVisible' ? false : undefined; },
            _super: function () { return undefined; },
            _destroyModifyOrderDiv: function () {
               delegated++;
               return proto._destroyModifyOrderDiv.apply(this, arguments);
            },
            _reactToVisibilityChanged: proto._reactToVisibilityChanged,
            _onOrdersUpdated: function () {},
            _onSecondaryOrdersUpdated: function () {},
            _onOrderCountUpdated: function () {}
         },
         delegated: function () { return delegated; }
      };
   }

   function runAll() {
      var proto = App.StonehearthTeamCrafterView.proto();
      var G = window._aocV432;
      var guarded = proto._aocV432 === true;

      // NOT a pass/fail: the control leg deliberately runs with the
      // guard off, and returning here would make that leg measure
      // nothing at all. The state is recorded, and the synthetic legs
      // (which need the guard) are skipped -- but the REAL leg runs
      // either way, because it is what decides the case.
      log('vakt=' + guarded + ' state='
         + (G && G.counters ? G.counters.install_state : 'okand'));
      if (!guarded) {
         realLeg(proto, function () { report(proto, G, guarded); });
         return;
      }

      // --- rootless destroy: no throw, flag cleared, no delegation ---
      var before = G.counters.destroy_delegated;
      var v = rootlessView(proto);
      var threw = null;
      try { v._destroyModifyOrderDiv(); } catch (e) { threw = String(e); }
      check('rotlos destroy kastar inte', threw === null, 'kast=' + threw);
      check('rotlos destroy nollar flaggan', v._isModifyingOrder === false,
         'flagga=' + v._isModifyingOrder);
      check('rotlos destroy delegerar inte',
         G.counters.destroy_delegated === before,
         'delegated ' + before + ' -> ' + G.counters.destroy_delegated);

      // --- hidden + rootless observer: neither cleanup may run ---
      var v2 = rootlessView(proto);
      var threw2 = null;
      try { v2._reactToVisibilityChanged(); } catch (e) { threw2 = String(e); }
      check('rotlos hidden-observer kastar inte', threw2 === null, 'kast=' + threw2);
      check('rotlos hidden-observer nollar flaggan', v2._isModifyingOrder === false,
         'flagga=' + v2._isModifyingOrder);

      // --- POSITIVE CONTROL: unguarded ACE must throw on the same input ---
      // Without this, "no throw" could simply mean the rootless state
      // was never actually reached.
      var raw = proto._aocV432OrigDestroy;
      if (typeof raw === 'function') {
         var v3 = rootlessView(proto);
         var threw3 = null;
         try { raw.call(v3); } catch (e) { threw3 = String(e); }
         check('positiv kontroll: oskyddad ACE kastar',
            threw3 !== null && threw3.indexOf('find') !== -1,
            'kast=' + threw3);
      } else {
         check('positiv kontroll: oskyddad ACE kastar', false,
            'originalet exponeras inte -- kontrollen kunde inte koras');
      }

      // --- with a root: exactly one delegation, ACE's return preserved ---
      var $root = $('<div><div class="modifyOrder"></div></div>');
      var r = rootedView(proto, $root);
      // Delegation is counted from the GUARD's own ledger. A wrapper on
      // the view never sees it, because the guard calls origDestroy
      // directly -- the first version measured 0 and blamed the guard.
      var delBefore = G.counters.destroy_delegated;
      var ret = null, threw4 = null;
      try { ret = proto._destroyModifyOrderDiv.call(r.view); } catch (e) { threw4 = String(e); }
      check('med rot: kastar inte', threw4 === null, 'kast=' + threw4);
      check('med rot: delegerar exakt en gang',
         G.counters.destroy_delegated === delBefore + 1,
         'delegationer=' + (G.counters.destroy_delegated - delBefore));
      check('med rot: ACE:s retur bevarad (true nar div fanns)', ret === true,
         'retur=' + ret);
      check('med rot: diven borttagen', $root.find('.modifyOrder').length === 0,
         'kvar=' + $root.find('.modifyOrder').length);

      // --- with a root but no div: ACE returns undefined, :222 relies on it ---
      var $empty = $('<div></div>');
      var r2 = rootedView(proto, $empty);
      var ret2 = proto._destroyModifyOrderDiv.call(r2.view);
      check('med rot utan div: retur undefined', ret2 === undefined, 'retur=' + ret2);

      // The synthetic legs above prove the guard's LOGIC. They cannot
      // attribute the operator's crash, because they never go through
      // Ember's observer chain -- which is exactly where V-399 sits.
      // The real leg below does, and it is the one that decides.
      realLeg(proto, function () { report(proto, G, guarded); });
   }

   function report(proto, G, guarded) {
      var pass = 0;
      for (var i = 0; i < results.length; i++) { if (results[i].ok) { pass++; } }
      // The control leg (guard off) is EXPECTED to record a throw, so
      // its verdict is read from the throw itself, not from pass/fail.
      log('V432CELL ' + (pass === results.length ? 'PASS' : 'FAIL')
         + ' schema=3 legs=' + results.length + ' pass=' + pass
         + ' vakt=' + guarded
         + ' v399=' + (proto._aocV399 === true)
         + ' | ' + JSON.stringify(G && G.counters ? G.counters : {}));
      window._aocV432CellResults = results;
   }

   /*
      REAL REPRODUCTION.

      ACE creates the view with App.gameView.addView (show_team_workshop
      .js:86-87). The operator's state is: element gone, then isVisible
      flipped false during modal teardown -- so the observer runs
      rootless and ACE's two DOM cleanups hit undefined.

      destroyElement() removes the element but keeps the view alive,
      which is precisely that state, and set('isVisible', false) then
      fires the REAL observer chain -- including V-399's wrapper when it
      is installed. This is what makes attribution possible; the
      synthetic legs cannot see V-399 at all.

      Both arms run in ONE process: guarded, then with the original
      method temporarily restored on that one instance. No second boot
      needed for the V-432 axis.
   */
   function realLeg(proto, done) {
      /*
         WHY create() AND NOT addView()+destroyElement().

         The first real leg rendered the view and then destroyed its
         element; flipping isVisible afterwards tripped Ember's own
         re-render assertion ("re-render after it rendered but before it
         was inserted") BEFORE ACE's method was ever reached -- zero
         find-errors, nothing attributed. And addView needs App.gameView,
         which the micro-world does not have.

         A NEVER-rendered instance is the state the operator's crash
         actually needs: Ember 1.8 returns undefined from $() for a view
         with no element, no re-render machinery is armed because
         nothing was ever rendered, and set('isVisible', false) fires
         the REAL observer chain synchronously -- V-399's wrapper first
         when installed, then ACE's hidden branch, which hits the
         rootless $() at :725. The view's heavy setup lives in
         didInsertElement (never called here); create() runs only the
         base App.View init.
      */
      var view = null;
      function cleanup() {
         try { if (view && !view.isDestroyed) { view.destroy(); } } catch (e) {}
      }

      var okCreate = false;
      try {
         view = App.StonehearthTeamCrafterView.create({});
         okCreate = !!view;
      } catch (e) {
         check('verklig instans skapad', false, 'create kastade: ' + e);
         done(); return;
      }
      check('verklig instans skapad', okCreate, 'view=' + okCreate);
      if (!okCreate) { done(); return; }

      var rootless = false;
      try { rootless = (view.$() === undefined || view.$() === null); } catch (e) { rootless = true; }
      check('instansen ar rotlos (aldrig renderad)', rootless, 'rot=' + !rootless);

      // Ember defaults isVisible to true, so this transition fires the
      // observer chain exactly once, hidden branch.
      var guardOn = (proto._aocV432 === true);
      var threw = null;
      try { view.set('isVisible', false); } catch (e) { threw = String(e); }
      var isFindError = (threw !== null && threw.indexOf('find') !== -1);
      if (guardOn) {
         check('verklig rotlos observerkedja: vakten haller',
            threw === null, 'kast=' + threw);
         check('vaktens rotlosa rakneverk rorde sig',
            window._aocV432.counters.vis_rootless > 0,
            'vis_rootless=' + window._aocV432.counters.vis_rootless);
      } else {
         // The decisive control: without the guard, the REAL chain must
         // reproduce the operator's exact error. If it does not, the
         // reproduction is not real and nothing else here matters.
         check('KONTROLL: verklig rotlos observerkedja kastar find-felet utan vakt',
            isFindError, 'kast=' + threw
               + (threw === null ? ' -- REPRODUKTIONEN AR INTE VERKLIG' : ''));
      }

      cleanup();
      done();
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
               if (cfg.v432_cell !== true) { return; }
               // V-399 installs on its own 3 s poll, and the previous
               // run measured v399=false in a leg that was supposed to
               // have it ON -- the cell simply ran first, so the axis
               // G-550 asks about was never varied. When V-399 is
               // expected, the cell now waits for its marker.
               var v399Expected = (cfg.patches_enabled !== false)
                  && (cfg.v399_fix !== false);
               var waited = 0;
               (function wait() {
                  var proto = null;
                  try {
                     proto = App.StonehearthTeamCrafterView
                        && App.StonehearthTeamCrafterView.proto();
                  } catch (e) {}
                  var ready = !!proto
                     && (!v399Expected || proto._aocV399 === true || waited >= 30000);
                  if (ready) {
                     if (v399Expected && proto._aocV399 !== true) {
                        log('VARNING: v399 forvantad men aldrig installerad efter '
                           + waited + 'ms -- axeln ar OMATT i detta ben');
                     }
                     try { runAll(); } catch (e) { log('V432CELL FAIL korfel: ' + e); }
                     return;
                  }
                  waited += 1000;
                  if (waited <= 60000) { setTimeout(wait, 1000); }
                  else { log('V432CELL FAIL vyn dok aldrig upp'); }
               })();
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 94ad254e */
