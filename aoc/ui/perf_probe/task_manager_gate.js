(window._aocUiEntries = window._aocUiEntries || []).push('task_manager_gate');
// Skip ACE task-manager DOM work while the processing meter is hidden.
// ACE hides only the container; its subscription and throttled refresh continue
// sorting queues and writing styles. The first progress event after reveal
// repaints the bars. Hidden history is intentionally not charted. ES5 only.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH a5_task_manager_hidden_gate';
   var tries = 0;
   var MAX_TRIES = 30;
   var meterHidden = false;   // ACE default: show_processing_meter = true

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.StonehearthTaskManagerView || !App.StonehearthTaskManagerView.reopen ||
          typeof stonehearth_ace === 'undefined' || !stonehearth_ace.getModConfigSetting) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (ACE task manager view never appeared)');
         }
         return;
      }
      // The vanilla view has no visibility toggle, so only patch ACE's version.
      if (!App.StonehearthTaskManagerView.proto()._initCharts) {
         jslog(TAG + ' SKIPPED (vanilla task manager -- no hide toggle)');
         return;
      }

      // Track the toggle with our own namespaced listener on the same event ACE
      // uses (payload shape {value: bool} in both trigger sites).
      $(top).off('show_processing_meter_changed.aoc');
      $(top).on('show_processing_meter_changed.aoc', function (_, e) {
         meterHidden = !!(e && e.value === false);
      });
      // Initial state (we may have missed the didInsertElement trigger).
      stonehearth_ace.getModConfigSetting('stonehearth_ace', 'show_processing_meter', function (value) {
         meterHidden = (value === false);
      });

      App.StonehearthTaskManagerView.reopen({
         _refresh: function () {
            if (meterHidden) {
               // Skip hidden-panel work. If charts remain active, tear them down
               // once so ACE rebuilds them from history when details reopen.
               if (this._selectedCategoryChart || this._overallChart) {
                  if (this.details) {
                     $(this.details).addClass('hidden');
                  }
                  this._selectedCategoryChart = null;
                  this._overallChart = null;
                  if (typeof d3 !== 'undefined') {
                     d3.select('#charts').selectAll('svg').remove();
                  }
               }
               return;
            }
            return this._super();
         }
      });
      // Apply the mixin to the already-created singleton prototype.
      App.StonehearthTaskManagerView.proto();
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7293075d */
