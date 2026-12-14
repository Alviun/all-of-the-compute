// PROMOTE_DIALOG_FIT (default on; kill switch mods.aoc.promote_dialog_fit=false).
// Live report 2026-09-01: the promote bulletin dialog has a fixed parchment
// height and the stock game does not bound the perk list, so kingdoms with
// two long perks (NA Archer) overflow onto the OK/Character Sheet buttons.
// Fix: bound the perk container inside the promote dialog and let it
// scroll. Injected stylesheet only; no markup or behavior changes.
// With ACE the sheet is not injected: since 0.9.6.22 ACE bounds the perk list
// itself (promote_bulletin_dialog.less: #content max-height 382px, overflow-y
// auto), and a second scrolling box around it would only add a scrollbar.
(window._aocUiEntries = window._aocUiEntries || []).push('promote_dialog_fit');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };

   function inject() {
      if (document.getElementById('aocPromoteDialogFit')) { return; }
      var style = document.createElement('style');
      style.id = 'aocPromoteDialogFit';
      // The parchment div is literally id="scroll" but never got its
      // overflow set; long perk lists (NA race perks -- amplified by an
      // unclosed <h2> typo in ACE's race-perk template) spill over the
      // buttons. Contain and scroll within the parchment's own box.
      style.textContent =
         '#promoteBulletinDialog #scroll {' +
         '   overflow-y: auto;' +
         '   overflow-x: hidden;' +
         '}';
      document.head.appendChild(style);
      jslog('[aoc] PATCH promote_dialog_fit INSTALLED (perk parchment scrolls)');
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
                  (sub.patches_enabled === false || sub.promote_dialog_fit === false)) {
               jslog('[aoc] PATCH promote_dialog_fit SKIPPED (config off)');
               return;
            }
            if (typeof stonehearth_ace !== 'undefined') {
               jslog('[aoc] PATCH promote_dialog_fit SKIPPED (ACE bounds the perk list itself)');
               return;
            }
            inject();
         })
         .fail(function () {});
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2f7c1fb9 */
