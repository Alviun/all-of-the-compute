(window._aocUiEntries = window._aocUiEntries || []).push('notification_timer_fix');
// Track bulletin auto-hide timers so callbacks cannot reach destroyed views.
// Capture timers only while the stock method runs, then clear them during
// teardown without replacing the original implementation.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH nt1_notification_timer';
   var tries = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthBaseBulletinNotification;
      if (!View || !View.reopen) {
         tries++;
         if (tries < 30) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (view did not become available)'); }
         return;
      }

      View.reopen({
         _updateBulletin: function () {
            var self = this;
            var origSetTimeout = window.setTimeout;
            window.setTimeout = function () {
               var id = origSetTimeout.apply(window, arguments);
               if (!self._sperfTimers) { self._sperfTimers = []; }
               self._sperfTimers.push(id);
               return id;
            };
            try {
               return this._super.apply(this, arguments);
            } finally {
               window.setTimeout = origSetTimeout;
            }
         },

         willDestroyElement: function () {
            if (this._sperfTimers) {
               for (var i = 0; i < this._sperfTimers.length; i++) {
                  try { clearTimeout(this._sperfTimers[i]); } catch (e) {}
               }
               this._sperfTimers = null;
            }
            return this._super.apply(this, arguments);
         }
      });

      jslog(TAG + ' INSTALLED (scoped timeout capture with teardown cleanup)');
   }

   // Keep the prototype patch out of baseline runs.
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f2f4f361 */
