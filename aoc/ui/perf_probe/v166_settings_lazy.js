(window._aocUiEntries = window._aocUiEntries || []).push('v166_settings_lazy');
// V-166: ACE's Settings view opens on the Graphics tab but its
// didInsertElement calls _updateControlsTabPage() unconditionally
// (settings.js:374), building 153 hidden binding rows / 306 native
// pretty-name lookups (settings.js:977-1017, hotkey_manager.js:53-69)
// for a tab most opens never visit.
//
// Fix (gate mods.aoc.v166_fix, default ON per G-473; explicit false is
// the kill switch, unreadable config stays fail-closed after the
// master gate): defer EXACTLY that one call to the first Controls-tab
// activation. Mechanism: during _super the method is swapped for a
// counting stub; afterwards
//   - captured === 1  -> arm a one-shot, generation-gated click
//     handler on .tab[tabPage="controlsTab"]; the stock body then runs
//     on first activation. categorizedKeyBindings is set ONCE inside
//     the RPC .done (settings.js:996-1015), so the snapshot publishes
//     atomically -- never a half-categorized list.
//   - captured !== 1  -> EXACT STOCK REPLAY fail-open: run the
//     original captured-many times immediately and arm nothing (an
//     unknown/drifted super keeps stock behavior to the call).
// Coalescing: the armed flag makes the lazy call exactly-once; a
// second click is a no-op. Close/F5 before activation: the view's
// willDestroyElement bumps the generation and unbinds the namespace,
// so a stale handler can never build against a dead view. Later
// rebind/reset paths use the stock body untouched.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v166_fix';
   var deliveries = 0;   // lazy Controls-tab builds actually performed on this page

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Extracted so the cell can drive it directly.
   function deferControls(view, runSuper) {
      var orig = view._updateControlsTabPage;
      if (typeof orig !== 'function') {
         runSuper();
         return { mode: 'no-method', captured: 0 };
      }
      var captured = 0;
      view._updateControlsTabPage = function () { captured++; };
      try {
         runSuper();
      } finally {
         view._updateControlsTabPage = orig;
      }
      if (captured !== 1) {
         // Exact stock replay: whatever the super did, do now.
         for (var i = 0; i < captured; i++) { orig.call(view); }
         return { mode: 'failopen', captured: captured };
      }
      // Field regression 2026-08-24 (Alviun, graphics-only OK click):
      // applyConfig(true) -> _saveNewKeyBindings reads keyBindings,
      // which only the deferred tab build seeds (settings.js:1023) --
      // undefined bindings made apply throw ('cam:pan:fwrd') and the
      // dialog stay open. Seed EXACTLY the stock data lines eagerly;
      // only the DOM/handler build stays deferred. A seed failure
      // fail-opens to the full stock build.
      // ACE's _categorizeKeyBindings observes keyBindings (settings.js:973-1017): a plain set here ran the whole
      // deferred build at once (153 rows, pretty-name lookups), so nothing was deferred (2026-10-09 delivery boots: rows=153 on
      // the lazy view before any click). That one observer is suspended for the seed on this view only; the deferred
      // stock body sets a fresh deep copy (hotkey_manager.js:65) and the observer runs then.
      var seed = 'plain';
      try {
         view.set('categorizedKeyBindings', []);
         var bindings = App.hotkeyManager.getEffectiveBindings();
         if (typeof Ember !== 'undefined' && typeof Ember._suspendObserver === 'function'
               && typeof view._categorizeKeyBindings === 'function') {
            seed = 'suspended';
            Ember._suspendObserver(view, 'keyBindings', null, '_categorizeKeyBindings', function () {
               view.set('keyBindings', bindings);
            });
         } else {
            view.set('keyBindings', bindings);
         }
      } catch (eSeed) {
         orig.call(view);
         return { mode: 'failopen-seed', captured: 1 };
      }
      view._sperfV166Gen = (view._sperfV166Gen || 0) + 1;
      var gen = view._sperfV166Gen;
      var armed = false;
      // A search may need the bindings before the first tab click. Both
      // callers share this exact per-view one-shot, even before names arrive.
      view._aocEnsureControls = function () {
         if (armed) { return; }
         armed = true;
         if (view.isDestroyed || view.isDestroying) { return; }
         if (view._sperfV166Gen !== gen) { return; }
         try { orig.call(view); } catch (e) { armed = false; throw e; }
         // First real activation: Controls tab or Settings search.
         deliveries++;
         if (deliveries === 1) { jslog(TAG + ' DELIVERED #1 Controls tab built lazily on first activation'); }
      };
      view.$('.tab[tabPage="controlsTab"]').on('click.sperfV166', view._aocEnsureControls);
      return { mode: 'lazy', captured: 1, seed: seed };
   }

   function teardown(view) {
      delete view._aocEnsureControls;
      view._sperfV166Gen = (view._sperfV166Gen || 0) + 1;
      try { view.$('.tab[tabPage="controlsTab"]').off('.sperfV166'); } catch (e) {}
   }

   window._aocV166 = { deferControls: deferControls, teardown: teardown };

   function tryInstall() {
      if (typeof App === 'undefined' || !App.SettingsView
            || !App.SettingsView.reopen) {
         return false;
      }
      if (App.SettingsView._sperfV166) {
         return true;
      }
      App.SettingsView._sperfV166 = true;
      App.SettingsView.reopen({
         didInsertElement: function () {
            var self = this;
            var args = arguments;
            var res = deferControls(self, function () {
               self._super.apply(self, args);
            });
            jslog(TAG + ' aktiv (mode=' + res.mode + ' captured=' + res.captured + (res.seed ? ' seed=' + res.seed : '') + ')');
         },
         willDestroyElement: function () {
            teardown(this);
            return this._super.apply(this, arguments);
         }
      });
      jslog(TAG + ' INSTALLED (Controls-tab lazy build, exact-stock fail-open)');
      runCellIfWanted();
      return true;
   }

   // Cell (gate mods.aoc.v166_cell): synthetic view + real DOM tab --
   // lazy exactly-once, coalescing, drift fail-open replay (0 and 2),
   // and the generation/F5 red control.
   function runCellIfWanted() {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v166_cell')
         .done(function (o) {
            if (!o || o['mods.aoc.v166_cell'] !== true) { return; }
            try {
               var fails = [];
               var check = function (cond, name) { if (!cond) { fails.push(name); } };
               var mkView = function () {
                  var root = $('<div><div class="tab" tabPage="controlsTab"></div></div>')
                     .appendTo('body');
                  var v = {
                     isDestroyed: false, isDestroying: false,
                     built: 0,
                     seeded: {},
                     _updateControlsTabPage: function () { this.built++; },
                     // The eager data seed (field-regression fix) calls
                     // set(); record it so the cell can assert the seed.
                     set: function (k, val) { this.seeded[k] = val; },
                     $: function (sel) { return sel ? root.find(sel) : root; }
                  };
                  v._root = root;
                  return v;
               };

               // Arm 1: super calls it once -> deferred, zero builds,
               // and the keyBindings DATA is seeded eagerly (the
               // 2026-08-24 apply-regression guard).
               var v1 = mkView();
               var r1 = deferControls(v1, function () { v1._updateControlsTabPage(); });
               check(r1.mode === 'lazy' && v1.built === 0, 'arm1: deferred (' + r1.mode + '/' + v1.built + ')');
               check(typeof v1.seeded.keyBindings === 'object' && v1.seeded.keyBindings !== null
                  && Object.prototype.toString.call(v1.seeded.categorizedKeyBindings) === '[object Array]',
                  'arm1b: keyBindings-data seedad eagert');

               // Arm 2: first Controls click -> exactly one build.
               v1.$('.tab[tabPage="controlsTab"]').trigger('click');
               check(v1.built === 1, 'arm2: forsta klicket bygger (' + v1.built + ')');

               // Arm 3: second click -> still one (coalesced).
               v1.$('.tab[tabPage="controlsTab"]').trigger('click');
               check(v1.built === 1, 'arm3: coalescad (' + v1.built + ')');
               teardown(v1); v1._root.remove();

               // Arm 4: drifted super never calls it -> fail-open, zero
               // builds, no arm (click builds nothing).
               var v4 = mkView();
               var r4 = deferControls(v4, function () {});
               v4.$('.tab[tabPage="controlsTab"]').trigger('click');
               check(r4.mode === 'failopen' && r4.captured === 0 && v4.built === 0,
                  'arm4: drift-0 failopen (' + r4.mode + '/' + v4.built + ')');
               v4._root.remove();

               // Arm 5: super calls it twice -> exact replay of two
               // builds, no lazy arm.
               var v5 = mkView();
               var r5 = deferControls(v5, function () {
                  v5._updateControlsTabPage();
                  v5._updateControlsTabPage();
               });
               v5.$('.tab[tabPage="controlsTab"]').trigger('click');
               check(r5.mode === 'failopen' && r5.captured === 2 && v5.built === 2,
                  'arm5: drift-2 exakt replay (' + v5.built + ')');
               v5._root.remove();

               // Arm 6 (red control): teardown/F5 before activation ->
               // a click never builds against the dead generation.
               var v6 = mkView();
               deferControls(v6, function () { v6._updateControlsTabPage(); });
               teardown(v6);
               v6.$('.tab[tabPage="controlsTab"]').trigger('click');
               check(v6.built === 0, 'arm6: gen-gate efter teardown (' + v6.built + ')');
               v6._root.remove();

               jslog('[aoc] V166CELL ' + (fails.length === 0 ? 'PASS' : 'FAIL')
                  + ' arms=6' + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
            } catch (eC) {
               jslog('[aoc] V166CELL FAIL err=' + eC);
            }
         });
   }

   $(document).ready(function () {
      // Fail-closed gate order (G-438): the master switch is checked
      // FIRST, then the per-fix key; an unreadable config installs
      // nothing.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var cfg = (o && o['mods.aoc']) || {};
            if (cfg.patches_enabled === false) {
               jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
               return;
            }
            if (cfg.v166_fix === false) {
               jslog(TAG + ' SKIPPED (kill switch)');
               return;
            }
            if (tryInstall()) { return; }
            var tries = 0;
            var t = setInterval(function () {
               tries++;
               if (tryInstall() || tries > 40) { clearInterval(t); }
            }, 500);
         })
         .fail(function () { jslog(TAG + ' SKIPPED (config unreadable -- fail-closed)'); });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9b003c15 */
