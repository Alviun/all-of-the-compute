(window._aocUiEntries = window._aocUiEntries || []).push('workshop_selection_fix');
// Prevent stale workshop selections from publishing or retaining old traces.
// Replace only ACE's namespaced handler, scope completion to the current
// selection, and destroy its trace after the first useful snapshot.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH y7_workshop_selection_fix';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.workshopManager || typeof RadiantTrace === 'undefined') {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (workshopManager/RadiantTrace never appeared)');
         }
         return;
      }

      // Replace the handler only after confirming that ACE registered it.
      // Otherwise ACE could install a second handler after this patch runs.
      var existed = false;
      try {
         var ev = $._data($(top)[0], 'events');
         if (ev && ev.radiant_selection_changed) {
            for (var i = 0; i < ev.radiant_selection_changed.length; i++) {
               if (ev.radiant_selection_changed[i].namespace === 'show_team_workshop') {
                  existed = true;
                  break;
               }
            }
         }
      } catch (e) {
         // Leave the handler untouched if jQuery's event table is unavailable.
         jslog(TAG + ' SKIPPED (ACE handler could not be verified)');
         return;
      }

      if (!existed) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (ACE handler did not become available)');
         }
         return;
      }

      // Remove only ACE's namespaced handler.
      $(top).off("radiant_selection_changed.show_team_workshop");

      $(top).on("radiant_selection_changed.show_team_workshop", function (_, e) {
         var mgr = App.workshopManager;

         // Release the previous trace before creating another.
         if (mgr.selectedEntityTrace) {
            try { mgr.selectedEntityTrace.destroy(); } catch (err) {}
            mgr.selectedEntityTrace = null;
         }

         // Bind completion to this selection generation.
         mgr._sperfSelGen = (mgr._sperfSelGen || 0) + 1;
         var gen = mgr._sperfSelGen;
         mgr._selectedEntityTraceDone = false;

         if (e && e.selected_entity) {
            // This consumer needs only the first valid snapshot. Later root
            // and child updates would expand data that the callback ignores.
            var tr = new RadiantTrace(e.selected_entity);
            mgr.selectedEntityTrace = tr;
            tr.progress(function (result) {
                  // A stale selection must never publish over a newer one.
                  if (mgr._sperfSelGen !== gen) {
                     return;
                  }
                  if (mgr._selectedEntityTraceDone) {
                     return;
                  }
                  mgr._selectedEntityTraceDone = true;

                  // Preserve ACE's publication logic.
                  var data = {};
                  if (result && result['stonehearth:workshop']) {
                     data.uri = result.uri;
                     data.entity = result;
                  }

                  if (!mgr.selectedWorkshopEntity || mgr.selectedWorkshopEntity.uri != data.uri) {
                     mgr.selectedWorkshopEntity = data;
                     $(top).trigger('selected_workshop_entity_changed', data);
                  }

                  // No later progress callback is consumed.
                  try { tr.destroy(); } catch (err2) {}
                  if (mgr.selectedEntityTrace === tr) {
                     mgr.selectedEntityTrace = null;
                  }
               });
         }
         else {
            var data = {};
            mgr.selectedWorkshopEntity = data;
            $(top).trigger('selected_workshop_entity_changed', data);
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
               // ACE registers from document.ready, so retry until it exists.
               setTimeout(apply, 2000);
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 427635d3 */
