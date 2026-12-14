(window._aocUiEntries = window._aocUiEntries || []).push('v1026_dq_observers');
// V-1026 client half (gate mods.aoc.v1026_fix, default on, kill switch mods.aoc.v1026_fix=false; client page only, no
// save state). The delivery quest dialog's _recalculateRequirements (delivery_quest_dialog.js:59-182, ACE's file and
// the game's) builds the net worth and placed item rows from netWorth and placedItemCounts but does not observe them,
// so those two rows were refreshed only by the server republishing the bulletin after every recalculation the dialog
// asks for. Through the class reopen the original body runs on its eight observed paths plus those two. Then the page
// tells the server (aoc:v1026_client_ready, once at install and once per dialog) that this player's dialog refreshes
// them itself; only then does the server half (patches/v1023_quests.lua) leave an unchanged answer unpublished, so a
// page without this file (another AOC version, a failed pin) keeps the game's republishing. Pinned bodies (normalized
// FNV-1a 32 + length) and the exact observed list. ES5.
(function () {
   var TAG = '[aoc] PATCH v1026_fix';
   var OBSERVED = ['model.data.requirements', 'itemCounts', 'materialCounts', 'jobLevels', 'citizensHappiness', 'goldOnHand',
                   'tradeStats', 'itemQualityCounts'];
   var ADDED = ['netWorth', 'placedItemCounts'];
   var counters = { install_state: 'none', installed: 0, body: '', calls: 0, views: 0, ready_sent: 0, ready_ok: 0, ready_fail: 0 };
   var api = window._aocV1026 = { counters: counters, observed: OBSERVED, added: ADDED };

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
   // delivery_quest_dialog.js :59-182, ACE's and the game's (they differ in the placed item row's count)
   var PINS = { ace: 'a15a2348/5717', stock: '07d19a86/5694' };
   api.pins = PINS;
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }
   function sameList(a, b) {
      if (!a || !b || a.length !== b.length) { return false; }
      for (var i = 0; i < a.length; i++) { if (a[i] !== b[i]) { return false; } }
      return true;
   }

   // this player's word to the server; the server counts it once per player and session
   function ready() {
      counters.ready_sent++;
      try {
         radiant.call('aoc:v1026_client_ready')
            .done(function () { counters.ready_ok++; })
            .fail(function () { counters.ready_fail++; });
      } catch (e) {
         counters.ready_fail++;
      }
   }
   api.ready = ready;

   var RECALC = function () {
      counters.calls++;
      if (!this.__aocV1026Seen) {
         // a new dialog says it again: a server started after this page (a loaded save) learns it before its first skip
         this.__aocV1026Seen = true;
         counters.views++;
         ready();
      }
      return this._super.apply(this, arguments);
   };
   api.recalc = RECALC;

   function install() {
      var W = App.StonehearthDeliveryQuestBulletinDialog;
      var orig = W.proto()._recalculateRequirements;
      if (typeof orig !== 'function') { return skip('the delivery quest dialog has no _recalculateRequirements', 'absent'); }
      var sig = signatureOf(orig);
      var which = sig === PINS.ace ? 'ace' : (sig === PINS.stock ? 'stock' : '');
      if (!which) { return skip('_recalculateRequirements is not a pinned body (' + sig + ', pinned ' + PINS.ace + ' / ' + PINS.stock + ')', 'drift'); }
      if (!sameList(orig.__ember_observes__, OBSERVED)) {
         return skip('_recalculateRequirements observes ' + JSON.stringify(orig.__ember_observes__ || null) + ', not the pinned list', 'drift');
      }
      var fn = RECALC.observes.apply(RECALC, OBSERVED.concat(ADDED));
      try {
         W.reopen({ _recalculateRequirements: fn });
         W.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = W.proto()._recalculateRequirements;
      if (!(now === fn || (now && now.wrappedFunction === fn)) || !sameList(now.__ember_observes__, OBSERVED.concat(ADDED))) {
         return skip('reopen did not land', 'failed');
      }
      counters.installed = 1;
      counters.body = which;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the delivery quest dialog refreshes its net worth and placed item rows itself, so the server '
         + 'need not republish an unchanged answer; _recalculateRequirements ' + which + ' ' + sig + ' through the class reopen; '
         + 'default on, kill switch mods.aoc.v1026_fix=false)');
      ready();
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
      if (window.App && App.StonehearthDeliveryQuestBulletinDialog && typeof App.StonehearthDeliveryQuestBulletinDialog.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('delivery quest dialog class never became available'); return; }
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
         query('mods.aoc.v1026_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1026_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   api.gate = gate;
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e6bfb33a */
