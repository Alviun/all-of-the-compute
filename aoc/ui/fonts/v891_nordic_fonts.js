(window._aocUiEntries = window._aocUiEntries || []).push('v891_nordic_fonts');
// V-891/V-480: the game's text fonts lack U+00E4/E5/F6/C4/C5/D6 (AutourOne has none; Grobold has only U+00E4, about
// 6.8 px too wide at 20 px), so those letters come from the system fallback font in the middle of a word. Two small
// AOC fonts (aoc/ui/fonts, SIL OFL, built by tools/build_nordic_fonts.py) are added as extra faces of the game's own
// families with a unicode-range of just those six letters: Chromium then takes those letters, and only those, from
// them. The game's font files and every other letter are untouched. Looks chosen by Alviun 2026-11-12 (CR-349).
// Disable with mods.aoc.v891_fix=false.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v891_nordic_fonts';
   var RANGE = 'U+00C4-00C5, U+00D6, U+00E4-00E5, U+00F6';
   var BASE = '/aoc/ui/fonts/';
   var FACES = [['AutourOneRegular', 'aoc_nordic_body.ttf'], ['groboldregular', 'aoc_nordic_header.ttf']];
   var state = window._aocNordicFonts = { installed: 0, skipped: '', faces: {} };

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   // Faces added through document.fonts rank after every stylesheet face of the family, so they win for the letters in
   // their range even where the game's face has one (Grobold's U+00E4). A @font-face rule does not: the game's own
   // stylesheet face kept U+00E4 (measured 2026-11-12, cells_fix_20261112_190758). Loading starts at once so the
   // letters are ready before text needs them; until then they are drawn as before.
   function install() {
      if (state.installed) { return; }
      if (typeof FontFace !== 'function' || !document.fonts || typeof document.fonts.add !== 'function') {
         state.skipped = 'no FontFace API';
         jslog(TAG + ' SKIPPED (no FontFace API)');
         return;
      }
      FACES.forEach(function (f) {
         var fam = f[0];
         try {
            var face = new FontFace(fam, 'url(' + BASE + f[1] + ')', { style: 'normal', weight: 'normal', unicodeRange: RANGE });
            document.fonts.add(face);
            state.faces[fam] = 'loading';
            face.load().then(function () { state.faces[fam] = 'loaded'; },
                             function (e) { state.faces[fam] = 'error ' + String(e && e.message || e); jslog(TAG + ' face ' + fam + ' failed: ' + state.faces[fam]); });
         } catch (x) {
            state.faces[fam] = 'error ' + x;
         }
      });
      state.installed = 1;
      jslog(TAG + ' INSTALLED (six Nordic letters from AOC Nordic Body/Header)');
   }

   function gate(tries) {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (tries < 60) { setTimeout(function () { gate(tries + 1); }, 500); }
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (o) {
         if (o && o['mods.aoc.patches_enabled'] === false) { state.skipped = 'patches_enabled=false'; return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v891_fix').done(function (o2) {
            if (o2 && o2['mods.aoc.v891_fix'] === false) {
               state.skipped = 'kill switch';
               jslog(TAG + ' SKIPPED (kill switch mods.aoc.v891_fix=false)');
               return;
            }
            install();
         });
      });
   }

   $(document).ready(function () { gate(0); });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 393a6b6f */
