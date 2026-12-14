(window._aocUiEntries = window._aocUiEntries || []).push('loadout_template_fix');
// Resolve the duplicate global loadout template deterministically after boot.
// ACE's template owns the quit action, so it must be the final producer.
// Missing ACE resources fail open to the stock template race.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH lt1_loadout_template';
   var ACE_URL = '/stonehearth_ace/ui/shell/loadout_screen/loadout_screen.html';
   var NAME = 'stonehearthLoadoutScreen';
   var tries = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      // Wait until at least one racing producer has written the template, so
      // this overwrite settles the race instead of joining it early.
      var existing = typeof Ember !== 'undefined' && Ember.TEMPLATES && Ember.TEMPLATES[NAME];
      if (!existing) {
         tries++;
         if (tries < 30) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (template did not become available)'); }
         return;
      }

      // Mirror app.js `_loadTemplate` for this URL.
      $.ajax({
         url: ACE_URL,
         dataType: 'text',
         success: function (response) {
            var wrote = false;
            try {
               $(response).filter('script[type="text/x-handlebars"]').each(function () {
                  var templateName = $(this).attr('data-template-name');
                  if (templateName === NAME) {
                     Ember.TEMPLATES[templateName] = Ember.Handlebars.compile($(this).html());
                     wrote = true;
                  }
               });
            } catch (e) {
               jslog(TAG + ' SKIPPED (template compilation failed: ' + e + ')');
               return;
            }
            if (wrote) {
               jslog(TAG + ' INSTALLED (ACE template selected deterministically)');
            } else {
               jslog(TAG + ' SKIPPED (ACE template tag is missing; source shape changed)');
            }
         },
         error: function () {
            jslog(TAG + ' SKIPPED (ACE template file unavailable)');
         }
      });
   }

   // Keep the template overwrite out of baseline runs.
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
               // Allow both bootstrap requests to settle before replacing the template.
               setTimeout(apply, 5000);
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4fe109f7 */
