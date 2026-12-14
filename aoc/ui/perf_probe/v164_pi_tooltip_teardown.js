(window._aocUiEntries = window._aocUiEntries || []).push('v164_pi_tooltip_teardown');
// V-164: PeriodicInteraction rebuilds its mode selector but the cleanup
// selector.find('tooltipster') matches an ELEMENT NAME (no dot), so the
// Tooltipster plugin's destroy never runs and a removed container can
// leave stale plugin state, external popups and a dangling _modeSelector
// (ACE periodic_interaction.js:71-109). Fix: reopen ONLY
// _updateModeSelection -- destroy '.tooltipstered' on the OLD selector
// before the stock body, then null _modeSelector only when it still
// points at the now-detached old container. The stock willDestroyElement
// cleanup (:33-46) already uses the correct class and is untouched.
// M12: the stock member carries .observes(); the wrapper must carry the
// SAME annotation or rebuilt views never observe the model changes.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v164_pi_tooltip_teardown';
   var tries = 0;
   var MAX_TRIES = 60;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.AcePeriodicInteractionView
            || !App.AcePeriodicInteractionView.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (view class never appeared)');
         }
         return;
      }
      var proto = App.AcePeriodicInteractionView.proto();
      if (typeof proto._updateModeSelection !== 'function') {
         jslog(TAG + ' SKIPPED (bodyguard: _updateModeSelection missing)');
         return;
      }
      if (proto.__sperfV164) { return; }

      App.AcePeriodicInteractionView.reopen({
         __sperfV164: true,
         _updateModeSelection: function () {
            var old = this._modeSelector;
            try {
               if (old && old.find) {
                  // The class selector the stock cleanup meant to use.
                  old.find('.tooltipstered').tooltipster('destroy');
               }
            } catch (e) {
               jslog(TAG + ' pre-destroy error: ' + e);
            }
            var r = this._super();
            try {
               if (old && this._modeSelector === old
                     && old.closest && old.closest('html').length === 0) {
                  // Stock removed the container without creating a new one:
                  // the field still points at detached DOM. Never null a
                  // newly created selector from the stock body.
                  this._modeSelector = null;
               }
            } catch (e2) {
               jslog(TAG + ' post-null error: ' + e2);
            }
            return r;
         }.observes('model.stonehearth_ace:periodic_interaction.ui_data',
                    'model.stonehearth_ace:periodic_interaction.allow_mode_selection')
      });
      jslog(TAG + ' INSTALLED (tooltipster destroy before selector rebuild)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               apply();
            })
            .fail(function () {
               jslog(TAG + ' SKIPPED (configuration request failed; fail-closed)');
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0787d06e */
