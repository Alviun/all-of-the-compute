(window._aocUiEntries = window._aocUiEntries || []).push('v484_roster_diag');
// V-484 client half of the roster-load ownership capture (gate
// mods.aoc.v484_diag, default OFF; G-737: diagnostics only, no fix).
// The server half (patches/v484_roster_diag.lua) logs saved slot ->
// generated_citizens[index] -> RPC entity. This file logs the last hop:
// which entity each StonehearthCitizenRosterEntryView row binds after the
// roster screen sets citizensArray, so a wrong-looking slot can be matched
// against the server rows. One row per model change, capped per boot.
// Nothing about the view's behaviour changes: the observer only reads.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] V484DIAG';
   var CAP = 96;
   var rows = 0;
   var installed = false;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { /* bridge not ready */ }
   }

   function str(v) {
      if (v === undefined || v === null) { return '-'; }
      return String(v);
   }

   function install() {
      var cls = App.StonehearthCitizenRosterEntryView;
      if (!cls || !cls.reopen) { return false; }
      if (cls._aocV484) { return true; }
      cls._aocV484 = true;
      cls.reopen({
         _aocV484ModelChanged: function () {
            if (rows >= CAP) { return; }
            var m = this.get('model');
            if (!m) { return; }
            rows++;
            jslog(TAG + ' view idx=' + str(this.get('index')) + ' self=' + str(m.__self)
               + ' uri=' + str(m.uri)
               + ' name=' + str(this.get('model.stonehearth:unit_info.custom_name'))
               + ' gender=' + str(this.get('model.render_info.model_variant'))
               + ' frozen=' + str(this.get('isFrozen')));
         }.observes('model')
      });
      jslog(TAG + ' INSTALLED (roster entry binding rows, cap=' + CAP + ')');
      return true;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false || cfg.v484_diag !== true) { return; }
               var polls = 0;
               var t = setInterval(function () {
                  polls++;
                  try { installed = install(); } catch (e) { jslog(TAG + ' install error: ' + e); installed = true; }
                  if (installed || polls >= 60) { clearInterval(t); }
               }, 2000);
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 625df2d6 */
