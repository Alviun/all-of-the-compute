(window._aocUiEntries = window._aocUiEntries || []).push('citizens_undefined_guard');
// Guard citizen observers until the first population payload arrives.
// v6 (V-462, G-657 p7): the core flow is exported with injectable
// dependencies so the mock cell (v462_cell.js) exercises the EXACT
// shipped functions -- config-reject, delayed true + late class, false
// and repeated callbacks -- without a full game run. Production wiring
// at the bottom injects the real radiant/App. The master config is
// resolved BEFORE the class reopen, the retry timer and the install
// line; false or a config failure touches nothing; true installs
// exactly once even when the class appears late. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH b7_citizens_undefined_guard';

   // deps: { getApp(), call(name, arg) -> {done,fail}, log(msg),
   //         setTimeout(fn, ms) }
   // Returns a state object the cell can assert on.
   function makeB7(deps) {
      var state = {
         installed: 0,     // reopen count -- must be exactly 0 or 1
         timers: 0,        // retry timers armed
         configAsked: 0,
         skipped: null,
         tries: 0,
         MAX_TRIES: 150
      };

      function apply() {
         if (state.installed > 0) { return; }
         var App = deps.getApp();
         if (!App || !App.StonehearthCitizensView || !App.StonehearthCitizensView.reopen) {
            state.tries++;
            if (state.tries < state.MAX_TRIES) {
               state.timers++;
               deps.setTimeout(apply, 100);
            } else {
               state.skipped = 'class_never_appeared';
               deps.log(TAG + ' SKIPPED (view class never appeared)');
            }
            return;
         }
         var proto = App.StonehearthCitizensView.proto();
         if (typeof proto._updateCitizensArray !== 'function' || typeof proto._onSortChanged !== 'function') {
            state.skipped = 'signature_mismatch';
            deps.log(TAG + ' SKIPPED (signature mismatch -- observer methods missing)');
            return;
         }
         state.installed = state.installed + 1;
         App.StonehearthCitizensView.reopen({
            _updateCitizensArray: function () {
               if (!this.get('model.citizens')) {
                  return;   // pre-sync; observer refires when citizens arrive
               }
               return this._super();
            }.observes('model.citizens'),
            _onSortChanged: function () {
               if (!this.get('model.citizens')) {
                  return;
               }
               return this._super();
            }.observes('sortKey', 'sortDirection')
         });
         App.StonehearthCitizensView.proto();
         deps.log(TAG + ' INSTALLED v6 (master resolved before reopen)');
      }

      function configGate() {
         state.configAsked++;
         deps.call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  state.skipped = 'master_off';
                  deps.log(TAG + ' SKIPPED (master av -- prototyp/observers ororda)');
                  return;
               }
               apply();
            })
            .fail(function () {
               state.skipped = 'config_failed';
               deps.log(TAG + ' SKIPPED (configuration request failed; fail-closed -- ingenting rort)');
            });
      }

      return { state: state, configGate: configGate, apply: apply };
   }

   // Export for the V-462 mock cell.
   window._aocB7 = { makeB7: makeB7, TAG: TAG };

   // Production wiring: real deps, gated on document.ready.
   $(document).ready(function () {
      (function waitBridge() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(waitBridge, 1000);
            return;
         }
         var b7 = makeB7({
            getApp: function () { return (typeof App !== 'undefined') ? App : null; },
            call: function (n, a) { return radiant.call(n, a); },
            log: function (m) {
               try { console.log(m); } catch (e) {}
               try { radiant.call('radiant:browser_log', m); } catch (e2) {}
            },
            setTimeout: function (fn, ms) { return setTimeout(fn, ms); }
         });
         b7.configGate();
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a945bdda */
