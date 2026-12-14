(window._aocUiEntries = window._aocUiEntries || []).push('v1567_backpack');
// V-1567 (error review 2026-12-11, diagnostics 777d5b4f; client page only, no save state; kill switch mods.aoc.v1567_fix).
// ACE's citizen character sheet (citizen_character_sheet.js _updateBackpackItems :944-956, ACE overrides the game's file)
// schedules the backpack palette update for after the render and there reads the citizen's storage item tracker. When
// the sheet's citizen changes or its storage is not there yet by then, the tracker is undefined and :955 stops with
// "Cannot read property 'tracking_data' of undefined". Fix (one reopen layer on the sheet class): the same observer with
// the same body, and without a tracker the scheduled update does nothing (the next tracker change fills the palette).
// Installed only when the method is ACE's shape (text pinned, comments and spaces ignored); one bounded DELIVERED row
// the first time it skipped outside a cell (window._aocV1567.cell_active). ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var counters = { install_state: 'none', skipped_updates: 0, delivered: 0, cell: 0 };
   var api = window._aocV1567 = { counters: counters, on: false, cell_active: false };
   var EXPECT = "function() { if (!this.get('uri')) return; var self = this; Ember.run.scheduleOnce('afterRender', this, function() { " +
      "if (!self._backpackItemsPalette) { return; } var tracker = self.get('model.stonehearth:storage.item_tracker'); " +
      "self._backpackItemsPalette.stonehearthItemPalette('updateItems', tracker.tracking_data); }); }";

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function norm(s) { return String(s).replace(/\/\/[^\n]*/g, '').replace(/\s+/g, ' ').replace(/function \(/g, 'function(').trim(); }
   function protoOf(View) {
      try { if (typeof View.proto === 'function') { return View.proto(); } } catch (e) {}
      return View.prototype;
   }
   function booked() {
      if (api.cell_active === true) { counters.cell++; return; }
      counters.skipped_updates++;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V1567 DELIVERED #1 the character sheet skipped a backpack update without a storage tracker instead of an error');
      }
   }

   function fix(View) {
      var p = protoOf(View);
      var fn = p._updateBackpackItems;
      if (typeof fn !== 'function' || norm(fn) !== norm(EXPECT)) { throw '_updateBackpackItems is not ACE\'s shape'; }
      View.reopen({
         _updateBackpackItems: function () {
            if (!this.get('uri')) return;
            var self = this;
            Ember.run.scheduleOnce('afterRender', this, function () {
               if (!self._backpackItemsPalette) {
                  return;
               }
               var tracker = self.get('model.stonehearth:storage.item_tracker');
               if (!tracker) {
                  booked();
                  return;
               }
               self._backpackItemsPalette.stonehearthItemPalette('updateItems', tracker.tracking_data);
            });
         }.observes('model.stonehearth:storage.item_tracker')
      });
   }

   function skip(reason) {
      counters.install_state = 'skipped';
      jslog(TAG + 'v1567_fix SKIPPED (' + reason + ')');
   }
   function arm(tries) {
      var View = window.App && App.StonehearthCitizenCharacterSheetView;
      if (!View || !View.reopen || typeof Ember === 'undefined') {
         if (tries >= 60) { skip('the character sheet class did not become available'); return; }
         setTimeout(function () { arm(tries + 1); }, 1000);
         return;
      }
      try {
         fix(View);
         api.on = true;
         counters.install_state = 'installed';
         jslog(TAG + 'v1567_fix INSTALLED (the character sheet skips a backpack update without a storage tracker instead of an error)');
      } catch (e) { skip(errText(e)); }
   }

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1567_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1567_fix=false'); return; }
            arm(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 06fd1377 */
