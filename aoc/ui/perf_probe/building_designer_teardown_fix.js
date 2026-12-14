(window._aocUiEntries = window._aocUiEntries || []).push('building_designer_teardown_fix');
// Repair teardown for the building designer's material and fixture lists.
// ACE targets a misspelled trace field and leaves a callback registered, while
// a duplicate teardown method hides tooltip cleanup. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH y6_building_designer_teardown';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function killTrace(self, field) {
      if (self[field]) {
         try { self[field].destroy(); } catch (e) {}
         self[field] = null;
      }
   }

   function apply() {
      if (typeof App === 'undefined') {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (App never appeared)'); }
         return;
      }

      var done = [];

      if (App.StonehearthBuildingMaterialListView && App.StonehearthBuildingMaterialListView.reopen) {
         App.StonehearthBuildingMaterialListView.reopen({
            destroy: function () {
               var self = this;
               // Destroy the actual fields, not ACE's misspelled field.
               killTrace(self, '_traceBrushes');
               killTrace(self, '_tracePopulation');

               // V-045 full revision. _super() reaches ACE's destroy body
               // (material_list.js:100-104), which destroys the never-assigned
               // _populationTrace and never calls its own super -- so the
               // generic App.View teardown (view.js:17-42) was unreachable and
               // Ember's chain stopped there. The two real traces are already
               // released above, so ACE's body has nothing left to contribute:
               // skip it and call the base contract directly, exactly once.
               // MaterialList inherits straight from App.View, and first-party
               // Team Workshop already uses this same direct base seam.
               if (App.View && App.View.prototype && App.View.prototype.destroy) {
                  App.View.prototype.destroy.call(self);
               } else {
                  // Unknown view hierarchy: fall back to the old behaviour
                  // rather than skipping teardown entirely.
                  self._populationTrace = { destroy: function () {} };
                  this._super();
               }
            }
         });
         done.push('MaterialList');
      }

      if (App.StonehearthBuildingFixtureListView && App.StonehearthBuildingFixtureListView.reopen) {
         App.StonehearthBuildingFixtureListView.reopen({
            willDestroyElement: function () {
               var self = this;
               killTrace(self, '_trace');
               // Restore the tooltip cleanup hidden by the source file's
               // second willDestroyElement definition.
               try { this.$().find('.tooltipstered').tooltipster('destroy'); } catch (e0) {}
               // JobController refuses to replace an occupied callback name.
               try {
                  if (App.jobController && App.jobController.removeChangeCallback) {
                     App.jobController.removeChangeCallback('fixture_list');
                  }
               } catch (e) {}
               this._super();
            },
            destroy: function () {
               var self = this;
               killTrace(self, '_trace');
               this._super();
               // The inventory RPC assigns _trace without a destroyed guard.
               // Install the guard after stock teardown. This assignment is
               // single-step, so a null getter is safe.
               try {
                  Object.defineProperty(self, '_trace', {
                     configurable: true,
                     get: function () { return null; },
                     set: function (v) {
                        if (v && typeof v.destroy === 'function') {
                           try { v.destroy(); } catch (eK) {}
                           jslog(TAG + ' LATE TRACE DESTROYED: FixtureList._trace after view teardown');
                        }
                     }
                  });
               } catch (e2) {}
            }
         });
         done.push('FixtureList');
      }

      if (done.length === 0) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (no target views appeared)'); }
         return;
      }
      jslog(TAG + ' INSTALLED (' + done.join(', ') + ')');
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7cca8b4e */
