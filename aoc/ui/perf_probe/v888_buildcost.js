(window._aocUiEntries = window._aocUiEntries || []).push('v888_buildcost');
// V-888 (gate mods.aoc.v888_fix, default on, kill switch mods.aoc.v888_fix=false; client page only, no save state; Codex
// G-1228 SP07-H2, Alviun 2026-10-30 "allt som går att göra ifrån codex"). ACE's building designer recomputes the same
// cost projection three times when the selected building changes: StonehearthBuildingCostListView._onBuildingChanged
// (cost_list.js:41-59) observes 'model' and two of its fields, and each run calls _updateAvailable (the materials'
// inventory scan, a new building_cost array, a new afterRender tooltip job); StonehearthBuildingStatusView's three
// observers (building_status.js:80-107, :166-187) each call _updateCosts (:149-164: the item count text and a new
// resources array).
//
// Fix (both bodies pinned, normalized FNV-1a 32 + length): the cost list's _onBuildingChanged becomes a replica that
// sets its state at once, as stock, and schedules _updateAvailable once per run loop (Ember.run.once on the view, so
// it runs before render with the state of the last change); the status view's _updateCosts keeps the arguments of the
// latest call and runs the original once per run loop with them, so the result is the one stock's last call leaves.
// A destroyed view is not updated. Inventory and crafter updates still call _updateAvailable directly. One bounded
// `V888 DELIVERED #1` the first time a natural flush absorbed two or more requests; cell traffic
// (window._aocV888.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v888_fix';
   var counters = { install_state: 'none', installed: 0, list_requests: 0, list_runs: 0, status_requests: 0, status_runs: 0,
                    absorbed: 0, cell_absorbed: 0, dead_skipped: 0, delivered: 0 };
   var api = window._aocV888 = { counters: counters, cell_active: false, pins: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   function signatureOf(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   // ACE 0.9.6.22 cost_list.js :41-59 and building_status.js :149-164
   var PINS = { list_onBuildingChanged: 'c1e5fcde/325', status_updateCosts: '454904e4/368' };
   api.pins = PINS;
   api.signatureOf = signatureOf;

   function absorbed(view, n) {
      if (n < 2) { return; }
      if (api.cell_active === true) { counters.cell_absorbed += n - 1; return; }
      counters.absorbed += n - 1;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V888 DELIVERED #1 a building cost update ran once for ' + n + ' changes of the same run loop (stock ran it ' + n + ' times)');
      }
   }
   function dead(view) { return !view || view.isDestroyed || view.isDestroying; }

   // the replica of cost_list.js:41-59 (the observer keys stay on the prototype: Ember calls observers by name)
   var LIST_REPLICA = function () {
      var self = this;

      var building = self.get('model');
      if (!building) {
         return;
      }
      var building_c = building['stonehearth:build2:building'];

      if (!building_c) {
         return;
      }

      self._resource_cost = building_c.resource_cost;
      self._item_cost = self._getCondensedItemQualities(building_c.item_cost);

      counters.list_requests++;
      self._aocV888ListPending = (self._aocV888ListPending || 0) + 1;
      Ember.run.once(self, '_aocV888ListFlush');
   };
   var LIST_FLUSH = function () {
      var n = this._aocV888ListPending || 0;
      this._aocV888ListPending = 0;
      if (dead(this)) { counters.dead_skipped++; return; }
      counters.list_runs++;
      absorbed(this, n);
      this._updateAvailable();
   };

   var STATUS_ORIG = null;
   var STATUS_RECORDER = function (resources, items) {
      counters.status_requests++;
      this._aocV888StatusArgs = [resources, items];
      this._aocV888StatusPending = (this._aocV888StatusPending || 0) + 1;
      Ember.run.once(this, '_aocV888StatusFlush');
   };
   var STATUS_FLUSH = function () {
      var a = this._aocV888StatusArgs;
      var n = this._aocV888StatusPending || 0;
      this._aocV888StatusArgs = null;
      this._aocV888StatusPending = 0;
      if (!a) { return; }
      if (dead(this)) { counters.dead_skipped++; return; }
      counters.status_runs++;
      absorbed(this, n);
      return STATUS_ORIG.apply(this, a);
   };
   api.replicas = { list: LIST_REPLICA, status: STATUS_RECORDER };

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function plainSlot(P, key) {
      var d = Object.getOwnPropertyDescriptor(P, key);
      return !!d && Object.prototype.hasOwnProperty.call(d, 'value') && d.writable === true;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var L = window.App && App.StonehearthBuildingCostListView;
      var S = window.App && App.StonehearthBuildingStatusView;
      if (!L || typeof L.proto !== 'function' || !S || typeof S.proto !== 'function') { return skip('building designer views are not Ember classes'); }
      if (!window.Ember || !Ember.run || typeof Ember.run.once !== 'function') { return skip('Ember.run.once missing'); }
      var LP = L.proto(), SP = S.proto();
      if (LP._onBuildingChanged === LIST_REPLICA) { return skip('already applied', 'installed'); }
      if (signatureOf(LP._onBuildingChanged) !== PINS.list_onBuildingChanged) { return skip('cost list _onBuildingChanged differs: read ' + signatureOf(LP._onBuildingChanged)); }
      if (signatureOf(SP._updateCosts) !== PINS.status_updateCosts) { return skip('building status _updateCosts differs: read ' + signatureOf(SP._updateCosts)); }
      if (!plainSlot(LP, '_onBuildingChanged') || !plainSlot(SP, '_updateCosts')) { return skip('a pinned slot is not a plain writable prototype value'); }
      if (typeof LP._updateAvailable !== 'function' || typeof LP._getCondensedItemQualities !== 'function') { return skip('cost list helpers missing'); }
      if (LP._aocV888ListFlush !== undefined || SP._aocV888StatusFlush !== undefined) { return skip('flush slot taken'); }
      var liveList = LP._onBuildingChanged, liveStatus = SP._updateCosts;
      try {
         LP._aocV888ListFlush = LIST_FLUSH;
         SP._aocV888StatusFlush = STATUS_FLUSH;
         STATUS_ORIG = liveStatus;
         LP._onBuildingChanged = LIST_REPLICA;
         SP._updateCosts = STATUS_RECORDER;
         if (L.proto()._onBuildingChanged !== LIST_REPLICA || S.proto()._updateCosts !== STATUS_RECORDER) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (LP._onBuildingChanged === LIST_REPLICA) { LP._onBuildingChanged = liveList; } } catch (e2) {}
         try { if (SP._updateCosts === STATUS_RECORDER) { SP._updateCosts = liveStatus; } } catch (e3) {}
         try { delete LP._aocV888ListFlush; delete SP._aocV888StatusFlush; } catch (e4) {}
         return skip('install fault, prototypes restored: ' + errText(e), 'rolled_back');
      }
      api.original = { list: liveList, status: liveStatus };
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (building cost list and status run their cost projection once per run loop; _onBuildingChanged '
         + PINS.list_onBuildingChanged + ' replica, _updateCosts ' + PINS.status_updateCosts + ' latest-call recorder; default on, kill switch mods.aoc.v888_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthBuildingCostListView && App.StonehearthBuildingStatusView && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('building designer views never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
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
         query('mods.aoc.v888_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v888_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 417e1db7 */
