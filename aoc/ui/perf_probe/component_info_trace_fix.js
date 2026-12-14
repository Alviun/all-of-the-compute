(window._aocUiEntries = window._aocUiEntries || []).push('component_info_trace_fix');
// Repair ComponentInfoView trace ownership. Destroy the owning RadiantTrace,
// which also releases its child traces, then clear the Deferred fields without
// treating them as trace handles. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH y2_component_info_trace_cleanup';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (typeof App === 'undefined' || !App.ComponentInfoView || !App.ComponentInfoView.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (ComponentInfoView never appeared)');
         }
         return;
      }

      App.ComponentInfoView.reopen({
         _destroyTraces: function () {
            var self = this;

            if (self._tracer) {
               // The owning RadiantTrace tears down every child trace.
               self._tracer.destroy();
               self._tracer = null;
            }

            // traceUri returns Deferreds, not handles.
            self.selectedEntityTrace = null;
            self.selectedEntityInfoTrace = null;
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e75270d8 */
