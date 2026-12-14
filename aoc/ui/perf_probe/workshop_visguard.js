// WORKSHOP_VISGUARD (default on; kill switch mods.aoc.workshop_visguard=false).
// Live soft-lock 2026-09-01: ACE's StonehearthTeamCrafterView has an
// isVisible observer that calls _destroyModifyOrderDiv(), which reads
// self.$().find('.modifyOrder') unguarded. When the observer fires while
// the view has no element (preloaded-but-not-inserted, or torn down),
// self.$() is undefined => TypeError inside Ember's observer flush, the
// chain aborts and the crafting window can no longer open (player hit
// this on the blacksmith). Destroying a nonexistent div is semantically
// a no-op, so the guard is behavior-preserving by construction.
(window._aocUiEntries = window._aocUiEntries || []).push('workshop_visguard');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   var counters = { guarded: 0 };

   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof App !== 'undefined' && App.StonehearthTeamCrafterView
               && App.StonehearthTeamCrafterView.reopen) {
            var proto = App.StonehearthTeamCrafterView.proto();
            var body = proto._destroyModifyOrderDiv && proto._destroyModifyOrderDiv.toString();
            if (!body || body.indexOf('.modifyOrder') < 0) {
               jslog('[aoc] PATCH workshop_visguard SKIPPED (body drifted; stock retained)');
               return;
            }
            App.StonehearthTeamCrafterView.reopen({
               _destroyModifyOrderDiv: function () {
                  if (!this.$()) {
                     // No element => nothing to destroy; skipping is the
                     // exact semantic outcome of the stock body on an
                     // empty selection, minus the crash.
                     counters.guarded++;
                     this._isModifyingOrder = false;
                     if (counters.guarded <= 3) {
                        jslog('[aoc] workshop_visguard: no element, destroy no-op (' + counters.guarded + ')');
                     }
                     return;
                  }
                  return this._super.apply(this, arguments);
               }
            });
            App.StonehearthTeamCrafterView.proto();
            jslog('[aoc] PATCH workshop_visguard INSTALLED (element-less _destroyModifyOrderDiv is a no-op)');
            return;
         }
      } catch (e) {
         jslog('[aoc] PATCH workshop_visguard SKIPPED err=' + e);
         return;
      }
      if (tries < 60) { setTimeout(arm, 1000); }
   };

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var sub = o && o['mods.aoc'];
            if (sub && typeof sub === 'object' &&
                  (sub.patches_enabled === false || sub.workshop_visguard === false)) {
               jslog('[aoc] PATCH workshop_visguard SKIPPED (config off)');
               return;
            }
            arm();
         })
         .fail(function () {});
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8479a6c2 */
