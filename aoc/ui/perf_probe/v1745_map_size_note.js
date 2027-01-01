(window._aocUiEntries = window._aocUiEntries || []).push('v1745_map_size_note');
// V-1745 (UI; kill switch mods.aoc.v1745_fix=false, default on; Alviun 2026-12-28). Extra Map Options offers a "Large"
// world (radius 4: 2304 x 2304 against the game's own 1280 x 1280) and says nothing about its cost. The same town grown
// from one size to the other held 1.7 GB more memory and its save stop went from 1.2-1.4 to 3.4 s (research run 20). One
// line under the mod's size choice says so while Large is chosen. It only tells: nothing is changed, kept or refused.
// The mod marks its choice itself when its window opens, on a new biome and on its reset (map_options_to_ui), which
// raises no change event, so that method is followed too. Without the mod the view has no such method: SKIPPED.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1745_fix';
   var NOTE = 'aocMapSizeNote';
   var TEXT = 'The large world uses nearly 2 GB more memory than the normal one and takes longer to save.';
   var counters = { install_state: 'none', placed: 0, shown: 0, faults: 0, delivered: 0 };
   var api = window._aocV1745 = { counters: counters, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && (e.error || e.message)) || e); } catch (e2) { return '?'; } }
   function state(installed, why) {
      counters.install_state = installed ? 'installed' : 'skipped';
      jslog(TAG + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }
   function text() {
      try { var t = i18n.t('aoc:v1745.large_world', { defaultValue: TEXT }); return t && t !== 'aoc:v1745.large_world' ? t : TEXT; } catch (e) { return TEXT; }
   }
   // the line is made once per view and follows the mod's own radio button
   function update(view) {
      try {
         var box = view.$('#world_size'), large = view.$('#size4');
         if (!box || !box.length || !large.length) { return; }
         var note = box.find('#' + NOTE);
         if (!note.length) {
            // no width of its own: the line wraps inside the mod's row and the window keeps its size
            note = $('<p>').attr('id', NOTE).text(text())
               .css({ width: 0, 'min-width': '100%', 'margin-top': '6px', 'font-size': '18px', color: '#ffd98a', display: 'none' }).appendTo(box);
            counters.placed++;
         }
         var on = !!large.prop('checked');
         if (on && note.css('display') === 'none') {
            counters.shown++;
            if (!counters.delivered && !api.cell_active) {
               counters.delivered = 1;
               jslog('[aoc] V1745 DELIVERED #1 the note about the large world was shown');
            }
         }
         note.css('display', on ? 'block' : 'none');
      } catch (e) { counters.faults++; }
   }
   api.update = update;

   function install() {
      if (counters.install_state === 'installed') { return; }
      var C = window.App && App.StonehearthSelectSettlementView;
      if (typeof C.proto().map_options_to_ui !== 'function') { state(false, 'Extra Map Options is not on: no size choice'); return; }
      C.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments), view = this;
            try { view.$('#world_size').on('change.aocV1745', 'input', function () { update(view); }); } catch (e) { counters.faults++; }
            update(view);
            return r;
         },
         map_options_to_ui: function () {
            var r = this._super.apply(this, arguments);
            update(this);
            return r;
         }
      });
      C.proto();
      state(true, 'one line under Extra Map Options\' size choice while Large is chosen; default on, kill switch mods.aoc.v1745_fix=false');
   }
   api.install = install;

   var attempts = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthSelectSettlementView && typeof App.StonehearthSelectSettlementView.reopen === 'function') {
         try { install(); } catch (e) { state(false, 'install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { state(false, 'no map pick view'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { if (attempts < 3) { setTimeout(gate, 1000); return; } state(false, 'master gate unanswered -- fail-closed'); return; }
         if (master === false) { state(false, 'patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1745_fix', function (ok2, val) {
            if (!ok2) { if (attempts < 3) { setTimeout(gate, 1000); return; } state(false, 'config reply missing -- fail-closed'); return; }
            if (val === false) { state(false, 'kill switch mods.aoc.v1745_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 41108744 */
