(window._aocUiEntries = window._aocUiEntries || []).push('v1735_rostersave');
// V-1735 (UI; kill switch mods.aoc.v1735_fix=false, default on; with ACE). A saved starting crew holds the hearthlings
// on the screen.
// The dice of one hearthling picks a gender too, and each gender is its own entity (game_creation_service.lua
// _regenerate_citizen_stats_and_appearance -> _select_citizen_at_index), so the reply can name another entity. The row
// takes it (ACE select_roster.js regenerateCitizenStatsAndAppearance and setGender: self.set('uri', e.citizen)), but the
// screen's _citizensArray, which showSaveRosterDialog hands to save_starting_roster_command, keeps the replaced one:
// the crew was saved with the hearthling from before the dice. The world itself starts from the server's list and was
// always right.
// Fix: when a row's entity changes, the same place in _citizensArray takes it. The list is replaced by a copy, never
// changed in place, because the shown citizensArray is the same array and must not redraw. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1735_fix';
   var counters = { install_state: 'none', installed: 0, kept: 0, faults: 0, delivered: 0 };
   var api = window._aocV1735 = { counters: counters, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // the row's new entity takes its place in the list that is saved
   function rowChanged(row) {
      var uri = row.get('uri');
      var i = row._viewIndex;   // set when the row is on the screen; before that it shows what the list holds
      var roster = row.rosterView;
      if (typeof uri !== 'string' || typeof i !== 'number' || !roster || roster.isDestroying || roster.isDestroyed) { return false; }
      var list = roster._citizensArray;
      if (!list || i < 0 || i >= list.length || list[i] === uri) { return false; }
      list = list.slice();
      list[i] = uri;
      roster._citizensArray = list;
      counters.kept++;
      if (counters.delivered === 0 && !api.cell_active) {
         counters.delivered = 1;
         jslog('[aoc] V1735 DELIVERED #1 a rerolled hearthling took its place in the list a saved crew is made from');
      }
      return true;
   }
   api.rowChanged = rowChanged;

   // the save action of the screen hands _citizensArray on; without it there is nothing to keep
   function savesList(RV) {
      var actions = RV.proto()._actions || {};
      var fn = actions.showSaveRosterDialog;
      if (typeof fn !== 'function') { return false; }
      var body = String(fn.wrappedFunction || fn);
      return body.indexOf('save_starting_roster_command') !== -1 && body.indexOf('_citizensArray') !== -1;
   }

   function install() {
      if (counters.install_state === 'installed') { return; }
      var RV = App.StonehearthSelectRosterView, EV = App.StonehearthCitizenRosterEntryView;
      if (!savesList(RV)) {
         counters.install_state = 'skipped';
         jslog(TAG + ' SKIPPED (this start screen does not save its crew from _citizensArray)');
         return;
      }
      EV.reopen({
         _aocV1735Row: function () {
            if (this.isDestroying || this.isDestroyed) { return; }
            try { rowChanged(this); } catch (e) { counters.faults++; }
         }.observes('uri')
      });
      EV.proto();
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a saved starting crew holds the hearthlings on the screen, also after the dice or the gender button of one; default on, kill switch mods.aoc.v1735_fix=false)');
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
      if (window.App && App.StonehearthSelectRosterView && App.StonehearthCitizenRosterEntryView) {
         try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + String(e && e.message || e) + ')'); }
         return;
      }
      if (tries >= 60) { jslog(TAG + ' SKIPPED (no crew screen to install on)'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)'); return; }
         if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         query('mods.aoc.v1735_fix', function (ok2, val) {
            if (!ok2) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1735_fix=false)'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1957f23 */
