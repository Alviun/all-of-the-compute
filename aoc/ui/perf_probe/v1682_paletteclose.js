(window._aocUiEntries = window._aocUiEntries || []).push('v1682_paletteclose');
/*
   V-1682 A closed item list lets go of its window (default on; kill switch mods.aoc.v1682_fix=false; the game's own item
   palette and ACE's).

   The item palette (crates, stockpiles, the shop, trading, workshops) takes off its click handler when it is closed, but not
   the one for the right mouse button, and ACE takes off "return" where it had put "mousedown" on the search box
   (item_palette.js _destroy). jQuery keeps what still has a handler, and the handler keeps the palette's options, so
   where a window gave the palette a click function, the whole closed window stayed in memory until the game was closed.

   Fix: after the game's own _destroy, the two that were forgotten are taken off in the same way as the click handler.
   Found by Codex (CX-20). ES5 for Chromium 55.
*/
(function () {
   'use strict';
   if (window.__aocV1682) { return; }
   var api = window.__aocV1682 = { on: false, palettes: 0, boxes: 0, faults: 0, delivered: false };
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function palette() { return window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette; }

   function install() {
      var P = palette().prototype, stock = P._destroy;
      P._destroy = function () {
         var out = stock.apply(this, arguments);
         if (api.on) {
            try {
               if (this.palette) { this.palette.off('contextmenu', '.item'); api.palettes++; }
               if (this.searchBox) { this.searchBox.off('mousedown'); api.boxes++; }
               if (!api.delivered) { api.delivered = true; jslog('[aoc] V1682 DELIVERED #1 a closed item list let go of its window'); }
            } catch (e) { api.faults++; }
         }
         return out;
      };
      P._destroy._aocWraps = stock;
      api.on = true;
      return 'INSTALLED (a closed item list lets go of its window)';
   }
   api.install = install;

   function report(text) { jslog('[aoc] PATCH v1682_fix ' + text); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var reg = window._aocPageGate.register({
         name: 'v1682_paletteclose', gate: 'mods.aoc.v1682_fix', default_on: true,
         preflight: function () { var W = palette(); return W && W.prototype && typeof W.prototype._destroy === 'function' ? true : 'the item palette is absent'; },
         install: function () { report(install()); },
         uninstall: function () { api.on = false; },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1682_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dda4d2d9 */
