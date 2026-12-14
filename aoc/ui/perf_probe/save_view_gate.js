// Defer save-list refreshes while SaveView is already hidden.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH sv1_saveview_refresh_gate';
   var tries = 0;
   var MAX_TRIES = 30;
   var C = { suppressed: 0, refreshes: 0, coalesced: 0, dropped: 0, rpcFail: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.SaveView;
      if (!View || !View.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (App.SaveView did not become available)'); }
         return;
      }

      View.reopen({
         // Mirror ACE's refresh body so the in-flight flag follows the actual
         // request. Overlapping calls share one response and retain `changed`.
         refreshSavesList: function (changed) {
            var self = this;
            // show() refreshes the list before a hidden view becomes visible.
            var el = self.$();
            if (el && !el.is(':visible')) {
               C.suppressed++;
               if (C.suppressed === 1 || C.suppressed % 25 === 0) {
                  jslog(TAG + ' SUMMARY ' + JSON.stringify(C));
               }
               return;
            }
            if (changed) { self._sperfChangedAcc = true; }
            if (self._sperfInFlight) {
               // The active response uses the accumulated change flag.
               C.coalesced++;
               return;
            }
            self._sperfInFlight = true;
            self._sperfGen = (self._sperfGen || 0) + 1;
            var gen = self._sperfGen;
            C.refreshes++;
            radiant.call('radiant:client:get_save_games')
               .done(function (json) {
                  self._sperfInFlight = false;
                  if (self.isDestroyed || self.isDestroying) { return; }
                  if (gen !== self._sperfGen) { C.dropped++; return; }
                  var ch = self._sperfChangedAcc === true;
                  self._sperfChangedAcc = false;
                  // ACE's original update path, using the combined change flag.
                  if (!ch) {
                     if (self.cachedSaves) {
                        radiant.each(json, function (k, v) {
                           if (!self.cachedSaves[k]) { ch = true; }
                        });
                        radiant.each(self.cachedSaves, function (k, v) {
                           if (!json[k]) { ch = true; }
                        });
                     }
                  }
                  if (ch || !self.cachedSaves) {
                     stonehearth_ace.getModConfigSetting('stonehearth_ace', 'auto_save_max_files', function (value) {
                        var maxNum = parseInt(value);
                        if (maxNum && maxNum > 0) {
                           self._deleteOldAutoSaves(json, maxNum);
                        } else {
                           self._setSaves(json);
                        }
                     });
                  }
               })
               .fail(function () {
                  self._sperfInFlight = false;
                  C.rpcFail++;
               });
         }
      });

      jslog(TAG + ' INSTALLED v3 (request-completion single-flight with generation guard)');
   }

   // Keep the patch disabled during baseline runs.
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 930c14e1 */
