(window._aocUiEntries = window._aocUiEntries || []).push('town_mood_clear_fix');
// Clear the town mood presentation when the median key disappears.
// ACE leaves the previous icon and tooltip visible when the median is missing.
// Clear that stale state and leave the normal update path unchanged. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH z42_town_mood_clear';
   var tries = 0;
   var MAX_TRIES = 30;
   var C = { clears: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.StonehearthTownView || !App.StonehearthTownView.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (TownView did not become available)'); }
         return;
      }

      App.StonehearthTownView.reopen({
         _updateHappinessScore: function () {
            var scoreValue = this.get('score_data.median.happiness');
            if (!scoreValue) {
               C.clears++;
               this.set('morale_icon_style', '');
               try {
                  var mb = $('#moraleBanner');
                  if (mb && mb.hasClass('tooltipstered')) {
                     mb.tooltipster('destroy');
                  }
               } catch (e) {}
               jslog(TAG + ' CLEAR: missing median; stale mood display removed (total ' + C.clears + ')');
               return;
            }
            return this._super();
         }
      });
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 35ed206f */
