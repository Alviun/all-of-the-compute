(window._aocUiEntries = window._aocUiEntries || []).push('v183_pulse');
// V-183 browser pulse. It remains available during a global game pause and
// is inactive unless the V-183 cell is enabled.
(function () {
   'use strict';
   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v183_cell')
            .done(function (o) {
               if (!o || o['mods.aoc.v183_cell'] !== true) { return; }
               setInterval(function () {
                  try {
                     radiant.call('aoc:v183_pulse');
                  } catch (e) {}
               }, 1000);
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 72a28ad6 */
