(window._aocUiEntries = window._aocUiEntries || []).push('v436_partyframe');
// V-436 (CPU/UI #2, blue C). Default on (mods.aoc.v436_fix=false is the kill switch, mods.aoc.patches_enabled=false
// disables). Replaces the 2026-09-05 module, whose member.entity observers missed a replaced entity (C-948). Client page only: no server body, no save state, no new trace or RPC.
//
// Stock ACE unit_frame.js: _partyObserver (:1378-1381) observes model.stonehearth:party and
// model.stonehearth:party.members and schedules _partyTimerCheck (:1383-1429). For a selected party that builds a
// cache of every member's job status (_isJobEnabled :1365-1376), calls _updateJobToggleButton (:1298-1335) when an
// entry differs and re-arms itself with Ember.run.later(self, '_partyObserver', 100) (:1420) for as long as the party
// stays selected. The data is the view's own RadiantTrace (components :107-118): trace.js:183-197 sets every
// re-expanded child on its existing parent with eobj.set, so a work-order update replaces
// member.entity['stonehearth:work_order'] and a member entity JSON change (a component added) replaces member.entity
// itself, while a party component update replaces model['stonehearth:party'].
//
// Fix: the class _partyObserver is replaced through reopen (Ember 1.8 removes the replaced method's observer
// registration, ember-1.8.1.js:16400-16412; instances dispatch observers by method name). Per view the module owns
// two observers per member object of the current party, entity.stonehearth:work_order.work_order_statuses.job and
// entity.stonehearth:work_order.work_order_refs.job. Rooted at the member, each chain also follows a replaced member
// entity. A fire re-reads that member's _isJobEnabled and, only when the value differs from the one last seen (stock's
// per-member cache comparison, :1396-1413), coalesces one _updateJobToggleButton (Ember.run.once) after a lifecycle
// and token check; a work-order update that leaves the job status unchanged updates nothing, as in stock. Every
// reconcile cancels a pending stock timer, diffs the ledger by member key and object identity, removes old observers
// with their exact path, target and callback, attaches the new ones and schedules one button update. No party,
// deselection and willDestroyElement (before _super) remove the whole ledger.
//
// Fallback: a party whose members map or a member is not an Ember object (no set-driven notification), an add that
// throws, or a member whose earlier removal failed runs that party object on the exact stock poll: _partyObserver then
// schedules stock's _partyTimerCheck until the party object changes. Never a partial ledger.
//
// Receipt: one `V436 DELIVERED #1` row the first time, outside a cell window (window._aocV436.cell_active), a
// reconcile attaches a non-empty party ledger where stock would start its 100 ms poll. ES5.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v436_fix';
   var DEFAULT_ON = true;
   var MAX_FAULT_ROWS = 3;
   var P_STATUS = 'entity.stonehearth:work_order.work_order_statuses.job';
   var P_REFS = 'entity.stonehearth:work_order.work_order_refs.job';
   var OBSERVES = ['model.stonehearth:party', 'model.stonehearth:party.members'];
   // ACE 0.9.6.22 unit_frame.js (FE60E7FBCCA8DD3231649610A95E3E6801AF5DE979B04B90ECC66ABEEB4294DC), normalized text
   var PINS = {
      _partyObserver: '73ba4b68/72',
      _partyTimerCheck: '07df51b1/1275',
      _isJobEnabled: 'a7fe767c/285',
      _updateJobToggleButton: 'd288d211/640',
      _getCitizenMembers: '7533b577/625',
      _updateObserver: '6f063b11/78'
   };

   var counters = { install_state: 'none', installed: 0, reconciles: 0, cell_reconciles: 0, attached_parties: 0,
                    observers_added: 0, observers_removed: 0, observers_live: 0, replaced: 0, callbacks: 0,
                    stale_callbacks: 0, updates: 0, stale_updates: 0, stock_timers_cancelled: 0, fallbacks: 0,
                    stock_polls: 0, add_faults: 0, remove_faults: 0, unchanged: 0, delivered: 0 };
   var api = window._aocV436 = { counters: counters, cell_active: false, pins: PINS, paths: [P_STATUS, P_REFS] };
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function fault(msg) {
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' FAULT ' + msg); }
   }

   // ---- body guard (the v626/v683 form: normalized text, FNV-1a 32 + length) ------------------------------------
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
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }
   api.signatureOf = signatureOf;

   // ---- per-view ledger ---------------------------------------------------------------------------------------------
   function stateOf(view) {
      var s = view._v436State;
      if (!s) {
         s = { mode: 'event', stockParty: null, ledger: {} };
         view._v436State = s;
      }
      return s;
   }
   function ledgerSize(s) {
      var n = 0;
      for (var k in s.ledger) { if (hasOwn(s.ledger, k)) { n++; } }
      return n;
   }
   api.ledgerSize = function (view) { return (view && view._v436State) ? ledgerSize(view._v436State) : 0; };
   api.modeOf = function (view) { return (view && view._v436State) ? view._v436State.mode : 'none'; };

   // Removes the record's attached paths; a path whose removal throws stays owned for a later retry. The token is
   // cleared first, so the callback is inert from here on.
   function removeRecord(s, key) {
      var rec = s.ledger[key];
      var ok = true;
      rec.token = null;
      for (var i = 0; i < rec.paths.length; i++) {
         var p = rec.paths[i];
         var how = rec.attached[p];
         if (!how) { continue; }
         try {
            Ember.removeObserver(rec.obj, p, null, rec.cb);
            rec.attached[p] = false;
            if (how === 'counted') {
               counters.observers_removed++;
               counters.observers_live--;
            }
         } catch (e) {
            ok = false;
            counters.remove_faults++;
            fault('observer removal threw, kept for retry: ' + errText(e));
         }
      }
      if (ok) { delete s.ledger[key]; }
      return ok;
   }
   function teardown(s) {
      var clean = true;
      for (var key in s.ledger) {
         if (hasOwn(s.ledger, key) && !removeRecord(s, key)) { clean = false; }
      }
      return clean;
   }

   // The member's job value as stock's poll computes it (:1393); an unreadable value always refreshes the button.
   var UNREADABLE = {};
   function jobValue(view, member) {
      try {
         var ent = member.get('entity');
         return ent ? view._isJobEnabled(ent) : undefined;
      } catch (e) {
         return UNREADABLE;
      }
   }

   function makeCallback(view, s, key, token) {
      return function () {
         var rec = hasOwn(s.ledger, key) ? s.ledger[key] : null;
         if (view.isDestroyed || view.isDestroying || view._v436State !== s || s.mode !== 'event' || !rec || rec.token !== token) {
            counters.stale_callbacks++;
            return;
         }
         var v = jobValue(view, rec.obj);
         if (v !== UNREADABLE && v === rec.last) {
            counters.unchanged++;
            return;
         }
         rec.last = v;
         counters.callbacks++;
         Ember.run.once(view, '_v436RunUpdate');
      };
   }

   // The record is published before the first add, so a partly attached member is always owned.
   function addRecord(view, s, key, member) {
      var token = {};
      var rec = { obj: member, token: token, cb: null, paths: [P_STATUS, P_REFS], attached: {}, last: jobValue(view, member) };
      rec.cb = makeCallback(view, s, key, token);
      s.ledger[key] = rec;
      for (var i = 0; i < rec.paths.length; i++) {
         var p = rec.paths[i];
         try {
            Ember.addObserver(member, p, null, rec.cb);
         } catch (e) {
            counters.add_faults++;
            fault('observer add threw: ' + errText(e));
            // Ember adds the listener before it watches the path, so the throwing path may be half attached.
            rec.attached[p] = 'unknown';
            removeRecord(s, key);
            return false;
         }
         rec.attached[p] = 'counted';
         counters.observers_added++;
         counters.observers_live++;
      }
      return true;
   }

   function enterStock(view, s, party, why) {
      teardown(s);
      s.mode = 'stock';
      s.stockParty = party;
      counters.fallbacks++;
      fault('party object runs the stock poll: ' + why);
      counters.stock_polls++;
      Ember.run.once(view, '_partyTimerCheck');
   }

   function receipt(view, n) {
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      var uri = '';
      try { uri = String(view.get('uri')); } catch (e) {}
      jslog('[aoc] V436 DELIVERED #1 party UnitFrame ' + uri + ' watches ' + n + ' members through ' + (2 * n)
         + ' owned observers; stock polls their job status every 100 ms');
   }

   function reconcile(view) {
      if (view.isDestroyed || view.isDestroying) { return; }
      var s = stateOf(view);
      var cell = api.cell_active === true;
      if (cell) { counters.cell_reconciles++; } else { counters.reconciles++; }
      if (view._partyObserverTimer) {
         Ember.run.cancel(view._partyObserverTimer);
         view._partyObserverTimer = null;
         counters.stock_timers_cancelled++;
      }
      var party = view.get('model.stonehearth:party');
      var members = party ? party.members : undefined;   // read as stock reads it (:1385-1386)
      if (!party || !members) {
         teardown(s);
         s.mode = 'event';
         s.stockParty = null;
         view._partyMembersJobEnabledCache = null;        // stock :1427
         return;
      }
      if (!(members instanceof Ember.Object)) {
         enterStock(view, s, party, 'the members map is not an Ember object');
         return;
      }
      var desired = {};
      var keys = [];
      var bad = null;
      radiant.each(members, function (key, member) {
         if (bad !== null) { return; }
         if (!(member instanceof Ember.Object)) {
            bad = 'member ' + key + ' is not an Ember object';
            return;
         }
         desired[key] = member;
         keys.push(key);
      });
      if (bad !== null) {
         enterStock(view, s, party, bad);
         return;
      }
      var key;
      for (key in s.ledger) {
         if (!hasOwn(s.ledger, key)) { continue; }
         if (!hasOwn(desired, key) || desired[key] !== s.ledger[key].obj) {
            if (hasOwn(desired, key)) { counters.replaced++; }
            removeRecord(s, key);
         }
      }
      // A record whose removal failed stays owned (inert, retried at the next reconcile); it blocks only a key that
      // would otherwise be attached a second time.
      for (key in s.ledger) {
         if (hasOwn(s.ledger, key) && s.ledger[key].token === null && hasOwn(desired, key)) {
            enterStock(view, s, party, 'an earlier observer removal failed');
            return;
         }
      }
      for (var i = 0; i < keys.length; i++) {
         if (hasOwn(s.ledger, keys[i])) { continue; }
         if (!addRecord(view, s, keys[i], desired[keys[i]])) {
            enterStock(view, s, party, 'an observer add failed');
            return;
         }
      }
      s.mode = 'event';
      s.stockParty = null;
      if (keys.length > 0) {
         counters.attached_parties++;
         if (!cell) { receipt(view, keys.length); }
      }
      Ember.run.once(view, '_v436RunUpdate');
   }

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function precheck(View) {
      var proto = View.proto();
      if (proto._aocV436 !== undefined) { return 'already applied on this page'; }
      for (var k in PINS) {
         if (!hasOwn(PINS, k)) { continue; }
         var sig = signatureOf(proto[k]);
         if (sig !== PINS[k]) { return k + ' differs: read ' + sig; }
      }
      var obs = proto._partyObserver.__ember_observes__;
      if (!obs || obs.length !== 2 || obs[0] !== OBSERVES[0] || obs[1] !== OBSERVES[1]) { return '_partyObserver observes other paths'; }
      if (typeof proto.willDestroyElement !== 'function') { return 'willDestroyElement missing'; }
      if (typeof Ember.addObserver !== 'function' || typeof Ember.removeObserver !== 'function'
            || typeof Ember.run.once !== 'function' || typeof Ember.run.cancel !== 'function') { return 'Ember observer API missing'; }
      if (typeof radiant === 'undefined' || typeof radiant.each !== 'function') { return 'radiant.each missing'; }
      return null;
   }

   function partyObserverBody() {
      var s = this._v436State;
      if (s && s.mode === 'stock' && this.get('model.stonehearth:party') === s.stockParty) {
         counters.stock_polls++;
         Ember.run.once(this, '_partyTimerCheck');   // stock :1380 for the fallback party object
         return;
      }
      Ember.run.once(this, '_v436Reconcile');
   }

   function install() {
      var View = App.StonehearthUnitFrameView;
      var why = precheck(View);
      if (why) { return skip(why); }
      var partyObserver = Ember.observer(OBSERVES[0], OBSERVES[1], partyObserverBody);
      try {
         View.reopen({
            _aocV436: true,
            _partyObserver: partyObserver,
            _v436Reconcile: function () { reconcile(this); },
            _v436RunUpdate: function () {
               var s = this._v436State;
               if (this.isDestroyed || this.isDestroying || !s || s.mode !== 'event') {
                  counters.stale_updates++;
                  return;
               }
               counters.updates++;
               this._updateJobToggleButton();
            },
            willDestroyElement: function () {
               var s = this._v436State;
               if (s) {
                  try { teardown(s); } catch (e) { fault('teardown threw: ' + errText(e)); }
                  s.mode = 'dead';
               }
               return this._super.apply(this, arguments);
            }
         });
         View.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var live = View.proto()._partyObserver;
      if (live !== partyObserver && !(live && live.wrappedFunction === partyObserver)) {
         return skip('reopen did not land', 'failed');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (party UnitFrame job status through two owned observers per member; the 100 ms poll runs only'
         + ' for a party object that cannot be observed; default on, kill switch mods.aoc.v436_fix=false)');
      return true;
   }
   api.install = install;

   // ---- gate: master, then the fix flag, fail-closed on a missing reply ----------------------------------------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (typeof App !== 'undefined' && App.StonehearthUnitFrameView && typeof App.StonehearthUnitFrameView.proto === 'function'
            && typeof Ember !== 'undefined') {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('UnitFrame class never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v436_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v436_fix=false'); return; }
            // an unset key can come back as undefined or null
            if (val !== true && !((val === undefined || val === null) && DEFAULT_ON)) { skip('default off'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof window.jQuery === 'function') { window.jQuery(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0fee2da7 */
