(window._aocUiEntries = window._aocUiEntries || []).push('v1258_costlist_gate');
// V-1258 (gate mods.aoc.v1258_fix, default ON -- explicit false is the kill switch):
// the building designer's cost list (building_designer_3/cost_list/cost_list.js, the game's and ACE's) traces the
// player's usable-item tracker to show how much of a building's cost is in stock. It is written to trace only while
// it shows: becameVisible installs the trace, becameHidden destroys it. But init installs the trace as well, as soon
// as the tracker's address arrives, and the designer is created hidden right after the game loads (ACE's
// ModeManager precreates BuildMode -> Designer3). A view that has never been shown never gets becameHidden, so the
// trace lives from the load until the player has opened and closed build mode once. In a 105-hearthling town that
// tracker is 321 KB of JSON and it was sent to the page 96 times a minute with every window closed: 75 % of all the
// JSON the game wrote for the page (tools/cells/uitraffic.ps1 and uiwho.ps1, 2026-11-20).
//
// Narrow form: _installTrace does nothing while the view has not been shown. becameVisible, the game's own reveal,
// marks the view shown before the game's body runs, so the first opening installs the trace exactly as every later
// opening does (the game destroys it on every hide anyway); the list fills at the first delivery, a few milliseconds
// after it shows, as on every later opening. _updateAvailable already returns while no tracker data has arrived.
// A view that already traces while hidden when this installs (the fix arriving after the view) gets the game's own
// _destroyTrace once. Teardown and everything on the visible path stay the game's.
// One bounded `V1258 DELIVERED #1` the first time a hidden install is held back.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1258_costlist_gate';
   var C = { held: 0, installs: 0, late_destroys: 0, shown: 0, hidden: 0, delivered: 0, faults: 0 };
   window._aocV1258 = C;   // evidence surface for the cells (C.installed marks an active wrap)

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function src(fn) {
      try { return String((fn && fn.wrappedFunction) || fn); } catch (e) { return ''; }
   }

   // The view shows when it and every ancestor is visible and its element is laid out. Used only for a view the game
   // never told us about (becameVisible is the normal signal); anything unreadable counts as hidden.
   function laidOut(view) {
      try {
         var v = view, n = 0;
         while (v && n < 40) {
            if (v.get('isVisible') === false) { return false; }
            v = v.get('parentView');
            n++;
         }
         var el = view.$();
         return !!(el && el.length && el.is(':visible'));
      } catch (e) { return false; }
   }

   function receipt() {
      if (C.delivered) { return; }
      C.delivered = 1;
      jslog('[aoc] V1258 DELIVERED #1 the hidden building cost list does not trace the usable-item tracker until it is shown');
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthBuildingCostListView;
      if (!View || !View.reopen || !View.proto) { return false; }
      var proto;
      try { proto = View.proto(); } catch (e) { return false; }
      var install = proto && proto._installTrace;
      var destroy = proto && proto._destroyTrace;
      var visible = proto && proto.becameVisible;
      var hidden = proto && proto.becameHidden;
      if (typeof install !== 'function' || typeof destroy !== 'function' || typeof visible !== 'function' || typeof hidden !== 'function') { return false; }
      if (install._aocV1258Wrapped) { return true; }

      // Source-shape guards: the reveal must install, the hide must destroy, and the install must be the trace on
      // the usable-item tracker; any other shape keeps the game's behaviour.
      var iSrc = src(install), dSrc = src(destroy), vSrc = src(visible), hSrc = src(hidden);
      if (iSrc.indexOf('_playerUsableInventoryTrace') < 0 || iSrc.indexOf('StonehearthDataTrace(self.tracker') < 0) {
         jslog(TAG + ' SKIPPED (unsupported _installTrace shape -- stock behavior kept)');
         return true;
      }
      if (dSrc.indexOf('_playerUsableInventoryTrace.destroy()') < 0 || vSrc.indexOf('_installTrace()') < 0 || hSrc.indexOf('_destroyTrace()') < 0) {
         jslog(TAG + ' SKIPPED (the reveal does not install or the hide does not destroy -- stock behavior kept)');
         return true;
      }

      var wInstall = function () {
         if (!this._aocV1258Shown && !laidOut(this)) {
            C.held++;
            receipt();
            return;
         }
         C.installs++;
         return install.apply(this, arguments);
      };
      wInstall._aocV1258Wrapped = true;
      wInstall.wrappedFunction = install;
      var wVisible = function () {
         this._aocV1258Shown = true;
         C.shown++;
         return visible.apply(this, arguments);
      };
      wVisible.wrappedFunction = visible;
      var wHidden = function () {
         this._aocV1258Shown = false;
         C.hidden++;
         return hidden.apply(this, arguments);
      };
      wHidden.wrappedFunction = hidden;

      View.reopen({ _installTrace: wInstall, becameVisible: wVisible, becameHidden: wHidden });
      // Ember applies reopen lazily and the designer is precreated: force the prototype flush.
      try { View.proto(); } catch (e3) {}

      // A view created before this installed may already trace while hidden: the game's own teardown, once.
      try {
         var views = (window.Ember && Ember.View && Ember.View.views) || {};
         for (var id in views) {
            var v = views[id];
            if (v && v instanceof View && v._playerUsableInventoryTrace && !laidOut(v)) {
               destroy.call(v);
               C.late_destroys++;
               receipt();
            }
         }
      } catch (e4) { C.faults++; }

      C.installed = true;
      jslog(TAG + ' INSTALLED (the building cost list traces the usable-item tracker only once it has been shown)');
      return true;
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
               if (cfg.v1258_fix === false) {
                  jslog(TAG + ' SKIPPED (kill switch)');
                  return;
               }
               var tries = 0;
               (function attempt() {
                  if (apply()) { return; }
                  tries++;
                  if (tries < 40) { setTimeout(attempt, 1000); }
                  else { jslog(TAG + ' SKIPPED (cost list view class never appeared)'); }
               })();
            })
            .fail(function () { jslog(TAG + ' SKIPPED (config unreadable -- fail-closed)'); });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 836dbe46 */
