(window._aocUiEntries = window._aocUiEntries || []).push('v1491_reembark_gold');
// V-1491 (Codex G-1394/G-1401, CR-722; client page only, no save state; kill switch mods.aoc.v1491_fix). The
// reembarkation dialog (stock reembarkation_dialog.js and ACE's override, _updateItems) builds the gold bag row from a
// shallow copy of the town's gold item and then writes gold_per_bag into that copy's 'stonehearth:stacks', which is
// still the tracker's own object: the town's 1 000 gold reads as 500 at the next recount, so two bags become one, also
// in the confirm payload after two were chosen. The server's balance is not touched.
// Fix (one reopen layer on the dialog class, same observers): while _updateItems runs, the gold entry's items map is a
// copy whose items and stacks components are copies, so the bag row's write lands on a copy; the tracker's own map is
// put back afterwards (also on an error). Everything else the body does is unchanged, in the stock dialog and in ACE's.
// Installed only when the body carries the known bag-row write; one bounded DELIVERED row the first time a recount
// would have written into the tracker. ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var GOLD = 'stonehearth:loot:gold';
   var STACKS = 'stonehearth:stacks';
   var WRITE = "srcItems[key].items[itemKey]['stonehearth:stacks'].stacks = App.constants.reembarkation.gold_per_bag;";
   var COPY = 'radiant.shallow_copy(uriEntry.items[itemKey])';
   var counters = { install_state: 'none', recounts: 0, kept: 0, faults: 0, delivered: 0 };
   var api = window._aocV1491 = { counters: counters, on: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function norm(s) { return String(s).replace(/\s+/g, ' '); }
   function protoOf(View) {
      try { if (typeof View.proto === 'function') { return View.proto(); } } catch (e) {}
      return View.prototype;
   }
   function own(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function shallow(o) { var c = {}; for (var k in o) { if (own(o, k)) { c[k] = o[k]; } } return c; }

   // the gold entry's items with their stacks components copied; [copy, {itemKey: original stacks value}]
   function isolate(items) {
      var copy = {}, before = {};
      for (var k in items) {
         if (!own(items, k)) { continue; }
         var it = items[k];
         if (it && typeof it === 'object') {
            var c = shallow(it);
            if (it[STACKS] && typeof it[STACKS] === 'object') { c[STACKS] = shallow(it[STACKS]); before[k] = it[STACKS].stacks; }
            copy[k] = c;
         } else {
            copy[k] = it;
         }
      }
      return [copy, before];
   }

   function fix(View) {
      var p = protoOf(View);
      var fn = p._updateItems;
      var body = norm(fn && fn.wrappedFunction ? fn.wrappedFunction : fn);
      if (body.indexOf(norm(WRITE)) < 0 || body.indexOf(COPY) < 0) { throw '_updateItems is not the known shape (bag row write)'; }
      var replacement = function () {
         var data = this.get('ownedItemsTrackingData');
         var entry = data && data[GOLD];
         var items = entry && entry.items;
         if (!items || typeof items !== 'object') { return this._super.apply(this, arguments); }
         var iso;
         try { iso = isolate(items); } catch (e) { counters.faults++; return this._super.apply(this, arguments); }
         counters.recounts++;
         entry.items = iso[0];
         try {
            return this._super.apply(this, arguments);
         } finally {
            entry.items = items;
            try {
               for (var k in iso[1]) {
                  var c = iso[0][k];
                  if (own(iso[1], k) && c && c[STACKS] && c[STACKS].stacks !== iso[1][k]) {
                     counters.kept++;
                     if (counters.delivered === 0) {
                        counters.delivered = 1;
                        jslog('[aoc] V1491 DELIVERED #1 the reembarkation gold bags were counted without changing the town\'s gold (' + iso[1][k] + ')');
                     }
                     break;
                  }
               }
            } catch (e2) { counters.faults++; }
         }
      };
      View.reopen({ _updateItems: replacement.observes('sellableItemsTrackingData', 'ownedItemsTrackingData') });
   }

   function skip(reason) {
      counters.install_state = 'skipped';
      jslog(TAG + 'v1491_fix SKIPPED (' + reason + ')');
   }
   function arm(tries) {
      var View = window.App && App.StonehearthReembarkationBulletinDialog;
      if (!View || !View.reopen || typeof Ember === 'undefined' || typeof Function.prototype.observes !== 'function') {
         if (tries >= 90) { skip('the reembarkation dialog class did not become available'); return; }
         setTimeout(function () { arm(tries + 1); }, 1000);
         return;
      }
      try {
         fix(View);
         api.on = true;
         counters.install_state = 'installed';
         jslog(TAG + 'v1491_fix INSTALLED (the reembarkation dialog counts gold bags without writing into the town\'s gold)');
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
         query('mods.aoc.v1491_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1491_fix=false'); return; }
            arm(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1408b366 */
