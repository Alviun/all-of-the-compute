(window._aocUiEntries = window._aocUiEntries || []).push('controls_keynames_fix');
// Normalize known Swedish Windows key names for the English game UI. Unknown
// names pass through unchanged so unsupported layouts retain stock behavior.
// Supported scope: English game UI with a Swedish Windows keyboard layout.
// The wrap covers every getPrettyKeyComboNames consumer (Controls,
// conflict dialogs, hotkey tooltips) by design, so the same names appear
// everywhere. Literal letter keys (the actual Swedish key names) are never
// translated to a different physical key and therefore pass through.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH kn1_controls_keynames';
   var tries = 0;
   var MAX_TRIES = 60;

   // Title-cased forms, matching hotkey_manager.js:118-120. Non-ASCII letters
   // are written as \u escapes so the mapping is immune to how the script file
   // itself is decoded.
   var NAME_MAP = {
      'Blanksteg': 'Space',
      'Mellanslag': 'Space',
      'Uppil': 'Up',
      'Nedpil': 'Down',
      'V\u00e4nsterpil': 'Left',
      'H\u00f6gerpil': 'Right',
      'Skift': 'Shift',
      'V\u00e4nster Skift': 'Left Shift',
      'H\u00f6ger Skift': 'Right Shift',
      'V\u00e4nster Ctrl': 'Left Ctrl',
      'H\u00f6ger Ctrl': 'Right Ctrl',
      'V\u00e4nster Alt': 'Left Alt',
      'H\u00f6ger Alt': 'Alt Gr',
      'Retur': 'Enter',
      'Backsteg': 'Backspace',
      'Tabb': 'Tab',
      'Sida Upp': 'Page Up',
      'Sida Ned': 'Page Down',
      'Slut': 'End',
      'Paus': 'Pause',
      'Rullningsl\u00e5s': 'Scroll Lock',
      'Avbryt': 'Break',
      'Omljud': 'Umlaut',
      'Cirkumflex': 'Circumflex',
      'Akut': 'Accent',
      'Grav': 'Grave',
      'Paragraf': 'Section',
      'Apostrof': 'Apostrophe',
      'Komma': 'Comma',
      'Punkt': 'Period',
      'Bindestreck': 'Dash',
      'Snedstreck': 'Slash',
      'Omv\u00e4nt Snedstreck': 'Backslash',
      // Windows itself spells these with the "Crtl" transposition in the
      // Swedish layout strings.
      'V\u00e4nster Crtl': 'Left Ctrl',
      'H\u00f6ger Crtl': 'Right Ctrl',
      'V\u00e4nster Windows': 'Left Win',
      'H\u00f6ger Windows': 'Right Win'
   };

   function mapCombo(name) {
      if (typeof name !== 'string' || !name) { return name; }
      var parts = name.split('+');
      for (var i = 0; i < parts.length; i++) {
         var mapped = NAME_MAP[parts[i]];
         if (mapped) { parts[i] = mapped; }
      }
      return parts.join('+');
   }

   function install() {
      var hm = typeof App !== 'undefined' && App.hotkeyManager;
      if (!hm || typeof hm.getPrettyKeyComboNames !== 'function') {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(install, 1000); }
         else { console.log(TAG + ' SKIPPED (hotkeyManager did not become available)'); }
         return;
      }
      if (hm._sperfKn1) { return; }
      hm._sperfKn1 = true;

      var orig = hm.getPrettyKeyComboNames;
      hm.getPrettyKeyComboNames = function () {
         var promise = orig.apply(this, arguments);
         // radiant.call returns a jQuery-style Deferred; then() chains a new
         // promise resolved with the mapped array (hotkey_manager.js:116).
         if (promise && typeof promise.then === 'function') {
            return promise.then(function (names) {
               try {
                  if (names && names.map) { return names.map(mapCombo); }
               } catch (e) {}
               return names;
            });
         }
         return promise;
      };

      // The install is asynchronous. A Controls list rendered before the wrap
      // keeps its stock labels until the next legitimate recategorization
      // (rebind, reset, reopen) -- a cosmetic fail-open. Forcing an immediate
      // re-render here would race an in-flight pre-wrap name request that
      // could land last and write the older labels back.
      console.log(TAG + ' INSTALLED (' + Object.keys(NAME_MAP).length + ' name mappings)');
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o && o['mods.aoc.patches_enabled'] === false) {
               console.log(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            install();
         })
         .fail(function () {
            try { console.log(TAG + ' SKIPPED (configuration request failed; patch remains inactive)'); } catch (e) {}
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c42dd635 */
