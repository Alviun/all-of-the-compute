(window._aocUiEntries = window._aocUiEntries || []).push('farm_palette_gate');
// Avoid rebuilding ACE's fertilizer palette every 500 ms when its inputs are
// unchanged. The replacement timer compares a content signature before calling
// the stock updater; inventory and preference changes still render normally.
// ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH a4_farm_fertilizer_gate';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // The palette depends on inventory stacks and the static fertilizer catalog.
   // Delimit fields so different inputs cannot produce the same signature.
   function computeSig(view) {
      var parts = [];
      var inv = view._inventoryFertilizerData;
      if (inv) {
         radiant.each(inv, function (id, item) {
            var stacks = item && item['stonehearth:stacks'];
            parts.push(id, item && item.uri, (stacks && stacks.stacks) || 0);
         });
      }
      return parts.join('\x01');
   }

   function apply() {
      if (typeof App === 'undefined' || !App.StonehearthFarmView || !App.StonehearthFarmView.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (farm view class never appeared)');
         }
         return;
      }

      App.StonehearthFarmView.reopen({
         didInsertElement: function () {
            this._super();
            var self = this;
            var takeoverTries = 0;
            var takeOver = function () {
               if (self.isDestroyed || self.isDestroying) {
                  return;
               }
               if (!self._periodicFertilizerUpdate) {
                  // ACE creates the interval asynchronously after the tracker resolves.
                  takeoverTries++;
                  if (takeoverTries <= 40) {   // Stop retrying after about 10 seconds.
                     setTimeout(takeOver, 250);
                  }
                  return;
               }
               clearInterval(self._periodicFertilizerUpdate);
               // Reuse ACE's field so its teardown clears this interval.
               self._periodicFertilizerUpdate = setInterval(function () {
                  if (self.isDestroyed || self.isDestroying) {
                     return;
                  }
                  var sig = computeSig(self);
                  if (sig === self._sp_lastFertSig &&
                      self._catalogFertilizers === self._sp_lastFertCatalog) {
                     return;   // The DOM already represents this exact input.
                  }
                  self._sp_lastFertSig = sig;
                  self._sp_lastFertCatalog = self._catalogFertilizers;
                  self._updateFertilizers(self);   // Preserve the stock render path.
               }, 500);
            };
            setTimeout(takeOver, 0);
         }
      });
      App.StonehearthFarmView.proto();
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aef845f1 */
