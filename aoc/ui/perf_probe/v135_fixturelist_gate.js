(window._aocUiEntries = window._aocUiEntries || []).push('v135_fixturelist_gate');
// V-135 (gate mods.aoc.v135_fix, default ON -- explicit false is the
// kill switch; cell mods.aoc.v135_cell):
// ACE's ModeManager precreates BuildMode -> Designer3 -> FixtureList
// hidden right after game load (mode_manager.js:57-64, build_mode.js:
// 27-32,62). FixtureList registers a process-long JobController change
// callback with an immediate first run (fixture_list.js:56-58) that is
// NOT visibility-gated (unlike the inventory trace callback at :41-49),
// so every job/level change rescans all jobs, recipe categories and
// recipes and rebuilds Ember arrays for a view nobody sees.
//
// Narrow form: gate _updateItems itself -- while the view (or its
// parent) is hidden, set a dirty flag and do nothing. The stock reveal
// path _reactToVisibilityChanged (:156-161) already runs
// _updateInventoryData -> _updateItems on every reveal, so the visible
// list is rebuilt from FRESH job + inventory data with no extra flush
// logic. Teardown and all visible-path behavior stay stock.
//
// Declared deviation (board contract "binding trap"): stock can show
// historically stale category properties after a hidden unlock->lock,
// because _updateView never clears vanished categories. The gated
// reveal rebuilds from final state and can therefore show CORRECT
// content where stock showed stale -- flagged for Codex GO before any
// default-on.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v135_fixturelist_gate';
   var C = { deferred: 0, origCalls: 0, dirtySets: 0 };
   window._aocV135 = C;   // evidence surface for the cell/matrix driver
                          // (C.installed marks an ACTIVE wrap)

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function hiddenPair(view) {
      // The exact double check stock itself uses (:46, :158); a missing
      // parentView counts as hidden (never scan during teardown).
      try {
         var parent = view.get('parentView');
         return !(view.get('isVisible') && parent && parent.get('isVisible'));
      } catch (e) { return true; }
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthBuildingFixtureListView;
      if (!View || !View.reopen || !View.proto) { return false; }

      var proto;
      try { proto = View.proto(); } catch (e) { return false; }
      var orig = proto && proto._updateItems;
      var reveal = proto && proto._reactToVisibilityChanged;
      if (typeof orig !== 'function' || typeof reveal !== 'function') { return false; }

      // Source-shape guards: the wrapped body must be the known stock
      // form and the reveal path must actually flush, or we leave the
      // view untouched (fail-open to stock).
      var oSrc = '', rSrc = '';
      try { oSrc = String(orig.wrappedFunction || orig); } catch (e1) {}
      try { rSrc = String(reveal.wrappedFunction || reveal); } catch (e2) {}
      if (oSrc.indexOf('_inventoryData') < 0 || oSrc.indexOf('craftableProducts') < 0) {
         jslog(TAG + ' SKIPPED (unsupported _updateItems shape -- stock behavior kept)');
         return true;
      }
      if (rSrc.indexOf('_updateInventoryData') < 0) {
         jslog(TAG + ' SKIPPED (reveal path lacks _updateInventoryData -- stock behavior kept)');
         return true;
      }
      if (orig._sperfV135Wrapped) { return true; }

      var wrapped = function () {
         var self = this;
         if (hiddenPair(self)) {
            C.deferred++;
            if (!self._sperfV135Dirty) { self._sperfV135Dirty = true; C.dirtySets++; }
            return;
         }
         self._sperfV135Dirty = false;
         C.origCalls++;
         return orig.apply(self, arguments);
      };
      wrapped._sperfV135Wrapped = true;
      wrapped.wrappedFunction = orig;

      View.reopen({ _updateItems: wrapped });
      // Ember applies reopen lazily; the ModeManager instance is
      // precreated, so force the prototype flush (M12 family trap).
      try { View.proto(); } catch (e3) {}

      C.installed = true;
      jslog(TAG + ' INSTALLED (hidden FixtureList job-callback deferred; reveal flushes via stock _reactToVisibilityChanged)');
      return true;
   }

   function findFixtureList() {
      try {
         var found = null;
         for (var id in Ember.View.views) {
            var v = Ember.View.views[id];
            if (v && v.get && v.get('templateName') === 'fixtureList') { found = v; }
         }
         return found;
      } catch (e) { return null; }
   }

   function runCell() {
      var view = findFixtureList();
      var fails = [];
      function check(cond, name) { if (!cond) { fails.push(name); } }
      if (!view) {
         jslog('[aoc] V135CELL SKIPPED (ingen precreatad FixtureList hittad)');
         return;
      }
      var hidden = hiddenPair(view);
      check(hidden, 'arm1: precreatad vy dold');
      var d0 = C.deferred, o0 = C.origCalls;
      // Arm 2: a hidden job-callback-style call defers -- no scan runs.
      view._updateItems();
      check(C.deferred === d0 + 1, 'arm2: dold _updateItems deferrar');
      check(C.origCalls === o0, 'arm2b: ingen orig-korning dold');
      check(view._sperfV135Dirty === true, 'arm3: dirtyflagga satt');
      jslog('[aoc] V135CELL ' + (fails.length === 0 ? 'PASS' : 'FAIL')
         + ' arms=4 ' + JSON.stringify(C)
         + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               // Default ON per the U9 full-green delivery (deferral,
               // reveal-exactly-one, digest, pixel pair, teardown, F5);
               // explicit false is the kill switch.
               if (cfg.v135_fix === false) {
                  jslog(TAG + ' SKIPPED (kill switch)');
                  return;
               }
               var tries = 0;
               (function attempt() {
                  if (apply()) {
                     if (cfg.v135_cell === true) { setTimeout(runCell, 25000); }
                     return;
                  }
                  tries++;
                  if (tries < 40) { setTimeout(attempt, 1000); }
                  else { jslog(TAG + ' SKIPPED (FixtureList view class never appeared)'); }
               })();
            })
            .fail(function () { jslog(TAG + ' SKIPPED (config unreadable -- fail-closed)'); });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 55817133 */
