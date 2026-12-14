(window._aocUiEntries = window._aocUiEntries || []).push('stockpile_timer_gate');
// ACE polls storage_mark_changed once per second to support its multiplayer
// network throttling. Single-player storage already publishes immediately, so
// follow the live presence state: stop the timer in SP and recreate it in MP.
// Unknown state fails open by retaining the timer. Vanilla has no such timer.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH a3_stockpile_sp_timer_gate';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.StonehearthStockpileView || !App.StonehearthStockpileView.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (stockpile view class never appeared)');
         }
         return;
      }

      // Presence can change during a session, so subscribe to the same live
      // multiplayer state used by ACE's storage throttle.
      var CB_SEQ = 0;

      App.StonehearthStockpileView.reopen({
         didInsertElement: function () {
            this._super();
            var self = this;
            if (!self._updateTimer) {
               return;   // Vanilla view: nothing to gate.
            }

            // Keep ACE's original polling body.
            var makeTimer = function () {
               return setInterval(function () {
                  var uri = self.get('uri');
                  if (uri) {
                     radiant.call('stonehearth_ace:storage_mark_changed', uri);
                  }
               }, 1000);
            };

            var applyMp = function (isMultiplayer) {
               if (self.isDestroyed || self.isDestroying) {
                  return;
               }
               if (isMultiplayer === false) {
                  if (self._updateTimer) {
                     clearInterval(self._updateTimer);
                     // Stock teardown guards this field, so null is safe.
                     self._updateTimer = null;
                  }
               } else if (isMultiplayer === true && !self._updateTimer) {
                  // ACE starts throttling after a hot join, so restore polling.
                  self._updateTimer = makeTimer();
               }
               // Unknown state fails open without touching the timer.
            };

            CB_SEQ++;
            self._sperfPresenceCb = 'sperf_stockpile_' + CB_SEQ;
            var subscribed = false;
            try {
               if (App.presenceClient && App.presenceClient.addChangeCallback) {
                  App.presenceClient.addChangeCallback(self._sperfPresenceCb,
                     function (presenceData, isMultiplayer) {
                        applyMp(isMultiplayer);
                     }, true);   // Push the current state immediately.
                  subscribed = true;
               }
            } catch (e) {
               subscribed = false;
            }

            if (!subscribed) {
               // Fall back to a one-shot query; failure leaves polling intact.
               self._sperfPresenceCb = null;
               radiant.call('aoc:sperf_is_multiplayer')
                  .done(function (o) {
                     if (o) {
                        applyMp(o.mp);
                     }
                  });
            }
         },

         willDestroyElement: function () {
            if (this._sperfPresenceCb) {
               try { App.presenceClient.removeChangeCallback(this._sperfPresenceCb); } catch (e) {}
               this._sperfPresenceCb = null;
            }
            this._super();
         }
      });
      App.StonehearthStockpileView.proto();
      jslog(TAG + ' INSTALLED');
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
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 19505865 */
