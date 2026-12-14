(window._aocUiEntries = window._aocUiEntries || []).push('v163_tip_race_fix');
// V-163: tool tips could get stuck on screen. showTipWithKeyBindings resolves
// getPrettyKeyComboNames asynchronously (ACE stonehearth_client.js:297-310),
// so a tool's success/cancel cleanup can run hideTip while _currentTip is
// still null; the late response then creates the popup AFTER every hide path
// has passed, and it stays until the next tool opens. Fix: a monotonic
// request generation. Every hide/destroy/show invalidates pending requests;
// a late response whose generation is stale is dropped instead of shown.
// Kill switch mods.aoc.v163_fix (default on). ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v163_tip_race_fix';
   var C = { late_drops: 0, shows: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      var client = App.stonehearthClient;
      if (!client || client._sperfV163) {
         if (!client) { jslog(TAG + ' SKIPPED (App.stonehearthClient missing)'); }
         return;
      }
      if (typeof client.showTipWithKeyBindings !== 'function'
            || typeof client.showTip !== 'function'
            || typeof client.hideTip !== 'function'
            || typeof client._destroyCurrentTip !== 'function'
            || typeof App.hotkeyManager === 'undefined'
            || typeof App.hotkeyManager.getPrettyKeyComboNames !== 'function') {
         jslog(TAG + ' SKIPPED (tip API shape changed)');
         return;
      }
      client._sperfV163 = true;
      client._sperfTipGen = 0;

      var oldDestroy = client._destroyCurrentTip;
      client._destroyCurrentTip = function () {
         this._sperfTipGen++;
         return oldDestroy.apply(this, arguments);
      };
      var oldShow = client.showTip;
      client.showTip = function () {
         this._sperfTipGen++;
         C.shows++;
         return oldShow.apply(this, arguments);
      };

      // Replica of ACE showTipWithKeyBindings (stonehearth_client.js:297-310)
      // with the generation check at resolution. The combo mapping and the
      // unbound fallback are byte-equivalent to the original body.
      client.showTipWithKeyBindings = function (title, description, keyBindings) {
         var self = this;
         var gen = ++self._sperfTipGen;
         var combos = Object.values(keyBindings).map(function (actionName) {
            var hotkey = App.hotkeyManager.getHotKey(actionName);
            var combo = hotkey && (hotkey.combo1 || hotkey.combo2);
            return combo;
         });
         App.hotkeyManager.getPrettyKeyComboNames(combos).done(function (names) {
            if (gen !== self._sperfTipGen) {
               // A hide or newer tip has passed since this lookup started:
               // showing now would orphan the popup (the reported bug).
               C.late_drops++;
               return;
            }
            Object.keys(keyBindings).forEach(function (key, i) {
               keyBindings[key] = names[i] || i18n.t('stonehearth:ui.shell.settings.controls_tab.unbound');
            });
            self.showTip(i18n.t(title), i18n.t(description, keyBindings));
         });
      };

      jslog(TAG + ' INSTALLED (request generation guards late tip responses)');

      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (ot) {
            if (ot['mods.aoc.telemetry_enabled'] !== true) { return; }
            setInterval(function () {
               jslog(TAG + ' V163COUNTERS shows=' + C.shows + ' late_drops=' + C.late_drops);
            }, 60000);
         });
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call || typeof App === 'undefined') {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v163_fix')
                  .done(function (o2) {
                     if (o2['mods.aoc.v163_fix'] === false) {
                        jslog(TAG + ' SKIPPED (v163_fix=false)');
                        return;
                     }
                     // App.stonehearthClient exists only on the game page and
                     // may arrive after ready; retry briefly.
                     var tries = 0;
                     (function arm() {
                        if (App.stonehearthClient) { apply(); return; }
                        tries++;
                        if (tries < 30) { setTimeout(arm, 2000); }
                     })();
                  });
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c551a00 */
