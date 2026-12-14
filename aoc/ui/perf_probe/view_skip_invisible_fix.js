(window._aocUiEntries = window._aocUiEntries || []).push('view_skip_invisible_fix');
// Restore the intended skipInvisibleUpdates behavior in App.View.
// Stock recreates firstUpdate inside every _setModel call, so the hidden-view
// branch is unreachable. Keep the flag on each view instead; the existing
// visibility observer applies the cached model when the view is shown again.
// The source guard prevents patching versions where stock already fixed this.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH fps1_skip_invisible_fix';
   var tries = 0;
   var MAX_TRIES = 30;
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function apply() {
      if (typeof App === 'undefined' || !App.View || !App.View.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (App.View never appeared)'); }
         return;
      }
      var proto = App.View.proto();
      if (typeof proto._setModel !== 'function' ||
          typeof proto._reactToVisibilityChanged !== 'function') {
         jslog(TAG + ' SKIPPED (signature mismatch)');
         return;
      }
      // Patch only the known stock implementation.
      var src = proto._setModel.toString();
      if (src.indexOf('var firstUpdate = true') < 0 ||
          src.indexOf('skipInvisibleUpdates') < 0) {
         jslog(TAG + ' SKIPPED (stock _setModel does not match the affected implementation)');
         return;
      }
      App.View.reopen({
         _setModel: function (model) {
            var self = this;
            var modelProperty = self.uriProperty ? self.uriProperty : 'context';
            self._model = model;
            // The stock visibility path applies this cached model on reveal.
            if (self._spHadFirstModelUpdate && self.get('skipInvisibleUpdates') && !self.get('isVisible')) {
               // Hidden opt-in view; the model remains cached in self._model.
            } else {
               self._spHadFirstModelUpdate = true;
               self.set(modelProperty, model);
            }
         }
      });
      App.View.proto();   // Apply the mixin to existing singleton instances.
      // Mark this exact implementation for shims that must compose with it.
      App._sperfFps1Applied = true;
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9a7b64a */
