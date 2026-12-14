// NAME_INPUT_NFC (default on; kill switch mods.aoc.name_input_nfc=false).
// Live report 2026-09-01 (two captures): typing a/o/u-umlauts into name
// fields renders phantom gaps and mixed fonts, and the "space" cannot be
// deleted. Root cause: the input path can deliver DECOMPOSED unicode
// (base letter + combining mark, NFD). The game's display font lacks
// combining marks, so those runs fall back to another font, and an
// uncombined mark renders with its own advance width -- the phantom gap.
// The player's stored names show precomposed bytes, so composition is
// inconsistent across the path; normalizing at the input boundary makes
// it deterministic.
// Fix: normalize text-input values to NFC on input events, preserving
// the caret. NFC normalization is lossless: already-composed strings are
// identity, real spaces are untouched by construction.
(window._aocUiEntries = window._aocUiEntries || []).push('name_input_nfc');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   if (typeof ''.normalize !== 'function') {
      jslog('[aoc] PATCH name_input_nfc SKIPPED (String.normalize unavailable in CEF)');
      return;
   }
   var counters = { normalized: 0 };

   function install() {
      // Delegated: covers every current and future text input (name
      // fields, roster, templates) without touching any view code.
      $(document).on('input.aocNfc', 'input[type="text"], input:not([type])', function () {
         var el = this;
         var v = el.value;
         if (typeof v !== 'string' || v.length === 0) { return; }
         var n = v.normalize('NFC');
         if (n === v) { return; }
         var pos = el.selectionStart;
         var removed = v.length - n.length;
         el.value = n;
         try {
            var p = Math.max(0, Math.min(n.length, pos - removed));
            el.setSelectionRange(p, p);
         } catch (e) {}
         counters.normalized++;
         if (counters.normalized <= 3) {
            jslog('[aoc] name_input_nfc: NFD normalized to NFC (' + counters.normalized + ')');
         }
      });
      jslog('[aoc] PATCH name_input_nfc INSTALLED (NFC at the input boundary)');
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var sub = o && o['mods.aoc'];
            if (sub && typeof sub === 'object' &&
                  (sub.patches_enabled === false || sub.name_input_nfc === false)) {
               jslog('[aoc] PATCH name_input_nfc SKIPPED (config off)');
               return;
            }
            install();
         })
         .fail(function () {});
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 811d0bc0 */
