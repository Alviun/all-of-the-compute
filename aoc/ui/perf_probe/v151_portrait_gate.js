(window._aocUiEntries = window._aocUiEntries || []).push('v151_portrait_gate');
// Avoid hidden portrait renders from the Citizens view. setSelectedCitizen
// builds a Math.random()-busted /r/get_portrait URL on EVERY selection
// update, including data-driven ones while the view is hidden (ACE
// citizens.js:227-249; citizenChanged:199-206 calls it with
// userClicked=false). When the parent is hidden and the call
// is not a user click, update `selected` but create no portrait URL; an
// explicit click always runs stock. On first show, exactly one stock
// request runs for the current selection (or the stock null-clear). No
// long-lived portrait cache. Disable with mods.aoc.v151_fix=false.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v151_portrait_gate';
   var tries = 0;
   var MAX_TRIES = 60;
   var RAW_SET = null;

   var C = { suppressed: 0, flushedOnShow: 0, clicksPassthrough: 0, err: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function isHidden(view) {
      try {
         var el = view.$();
         if (!el || el.length === 0) { return true; }
         return !el.is(':visible');
      } catch (e) {
         return false;   // unknown visibility fails open to stock
      }
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthCitizensView;
      if (!View || !View.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (view class never appeared)'); }
         return;
      }
      try {
         RAW_SET = View.proto().setSelectedCitizen;
      } catch (eP) {}
      if (typeof RAW_SET !== 'function' || /_super/.test(RAW_SET.toString())) {
         jslog(TAG + ' SKIPPED (raw setSelectedCitizen unavailable)');
         return;
      }

      View.reopen({
         setSelectedCitizen: function (citizen, citizenId, userClicked) {
            if (userClicked) {
               C.clicksPassthrough++;
               this._sperfV151Dirty = false;
               return RAW_SET.call(this, citizen, citizenId, userClicked);
            }
            if (isHidden(this)) {
               C.suppressed++;
               this._sperfV151Dirty = true;
               this.set('selected', citizen);
               return;
            }
            return RAW_SET.call(this, citizen, citizenId, userClicked);
         },

         show: function () {
            var r = this._super.apply(this, arguments);
            if (this._sperfV151Dirty) {
               this._sperfV151Dirty = false;
               C.flushedOnShow++;
               try {
                  // Exactly one stock request for the current selection --
                  // or the stock null-clear when nothing is selected.
                  RAW_SET.call(this, this.get('selected'), this.get('citizenId'), false);
               } catch (e) {
                  C.err++;
               }
            }
            return r;
         }
      });
      jslog(TAG + ' INSTALLED (no hidden portrait churn; one stock request per reveal)');
      setTimeout(function () {
         if (!window._sperfTelemetryOn) { return; }
         jslog(TAG + ' SUMMARY ' + JSON.stringify(C));
      }, 90000);
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) { return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v151_fix')
                  .done(function (o2) {
                     if (o2['mods.aoc.v151_fix'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     apply();
                  });
            })
            .fail(function () { /* stock without config */ });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c819da39 */
