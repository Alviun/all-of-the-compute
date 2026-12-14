(window._aocUiEntries = window._aocUiEntries || []).push('input_arrow_guard');
// Arrow keys typed in a text field must edit the text, not drive whatever
// screen-global handler sits behind the dialog (player report 2026-08-16:
// arrows in the settlement-name box pan/snap the embark map behind it).
// Bubble-phase guard attached ON the focused text element (via focusin):
// element-level handlers bound earlier (e.g. the debug console's) run
// first, then our stopPropagation blocks the document-level screen
// handlers. Default behavior (cursor movement) is preserved --
// preventDefault is never called. Kill switch mods.aoc.ui_input_arrow_guard
// (default on). ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH input_arrow_guard';
   var C = { guarded: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function isTextTarget(el) {
      if (!el) { return false; }
      var tag = (el.tagName || '').toLowerCase();
      if (tag === 'textarea') { return true; }
      if (tag === 'input') {
         var type = (el.type || 'text').toLowerCase();
         return type === 'text' || type === 'search' || type === 'password'
            || type === 'number' || type === 'email' || type === 'url';
      }
      return el.isContentEditable === true;
   }

   // Vanilla bug report 2026-08-20 (Bruno): the old document-CAPTURE
   // stopPropagation killed the event before it reached the TARGET
   // element's own handlers -- the debug console's history/autocomplete
   // arrows (console.js:27-46, bound directly on #input) went dead.
   // New mechanism: attach the guard ON the focused text element at
   // bubble phase. Element-level handlers added earlier (the console's)
   // run first; our stop then still blocks the document-level screen
   // handlers (the embark-map pan this guard exists for).
   function guardKey(e) {
      var k = e.keyCode;
      if (k >= 37 && k <= 40) {
         e.stopPropagation();
         C.guarded++;
      }
   }

   function attachTo(el) {
      if (!el || el._sperfArrowGuarded || !isTextTarget(el)) { return; }
      el._sperfArrowGuarded = true;
      el.addEventListener('keydown', guardKey, false);
      el.addEventListener('keyup', guardKey, false);
   }

   function apply() {
      if (window._sperfArrowGuard) { return; }
      window._sperfArrowGuard = true;
      document.addEventListener('focusin', function (e) {
         attachTo(e.target);
      }, true);
      attachTo(document.activeElement);
      jslog(TAG + ' INSTALLED (arrows stay in text fields; element-level bubble)');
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
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_input_arrow_guard')
                  .done(function (o2) {
                     if (o2['mods.aoc.ui_input_arrow_guard'] === false) {
                        jslog(TAG + ' SKIPPED (ui_input_arrow_guard=false)');
                        return;
                     }
                     apply();
                  });
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df1e4f1d */
