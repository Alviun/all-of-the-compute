(window._aocUiEntries = window._aocUiEntries || []).push('validator_caret_fix');
// Arrow keys in name fields (town upgrade dialog, building templates)
// snapped the caret to the end on every press: enforceStringLength
// (stonehearth validator.js) calls inputField.val(v) UNCONDITIONALLY, and
// jQuery .val() resets the caret even when the value is unchanged. The
// town-naming dialog runs it on keyup (town_upgrade_choice_dialog.js:40),
// and arrow keys fire keyup. Fix: write the value back only when it
// actually changed (truncation still applies). Kill switch
// mods.aoc.ui_caret_fix (default on). ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH validator_caret_fix';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      var v = App.stonehearth && App.stonehearth.validator;
      if (!v || typeof v.enforceStringLength !== 'function' || v._sperfCaretFix) {
         if (!v || typeof v.enforceStringLength !== 'function') {
            jslog(TAG + ' SKIPPED (validator API shape changed)');
         }
         return;
      }
      v._sperfCaretFix = true;
      // A wrapper cannot prevent the original's internal no-op write, so the
      // method is replaced with an equivalent body (validator.js, read
      // 2026-08-16) that only writes back when truncation changed the string.
      v.enforceStringLength = function (inputField, truncLength) {
         inputField = $(inputField);
         var max = (truncLength === undefined) ? 1024 : truncLength;
         if (inputField.attr('maxlength') != null) {
            max = inputField.attr('maxlength');
         }
         var inputString = inputField.val();
         if (inputString.length > max) {
            inputString = inputString.substr(0, max);
            inputField.val(inputString);
         }
         return inputString;
      };
      jslog(TAG + ' INSTALLED (no-op value rewrites no longer reset the caret)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call || typeof App === 'undefined') {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_caret_fix')
                  .done(function (o2) {
                     if (o2['mods.aoc.ui_caret_fix'] === false) {
                        jslog(TAG + ' SKIPPED (ui_caret_fix=false)');
                        return;
                     }
                     var tries = 0;
                     (function arm() {
                        if (App.stonehearth && App.stonehearth.validator) { apply(); return; }
                        tries++;
                        if (tries < 30) { setTimeout(arm, 2000); }
                     })();
                  });
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 396ea2e6 */
