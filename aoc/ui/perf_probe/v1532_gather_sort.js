(window._aocUiEntries = window._aocUiEntries || []).push('v1532_gather_sort');
// V-1532 (gate mods.aoc.v1532_fix, default on, kill switch mods.aoc.v1532_fix=false; client page only, no save state;
// with ACE). ACE's Citizens list sorts its gather column by the citizen's MINE work-order refs (citizens.js:969-971, a
// copy of the mine row), so a hearthling with gather tasks and no mining tasks (herbalist, farmer, trapper, shepherd,
// carpenter, geomancer, brewer) sorts as gather-off although its box is ticked. Only the sort is wrong; the checkbox
// reads the gather refs (citizens.js:746-812).
//
// Fix: the comparator in use is AOC V-892's literal copy of ACE's factory (v892_citizen_sort_memo.js); its gather key
// reads this module's switch at every sort and takes the gather refs while api.on is true. This module waits for V-892's
// own verdict: with V-892's copy installed the switch goes on; with V-892 off or skipped ACE's own comparator stays and
// this module is SKIPPED (a second copy of the comparator would collide with V-892's install check). ES5.
(function () {
   var TAG = '[aoc] PATCH v1532_fix';
   var counters = { install_state: 'none', waits: 0 };
   var api = window._aocV1532 = { on: false, counters: counters };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function skip(reason) {
      api.on = false;
      counters.install_state = 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
   }
   // V-892 decides once per page: installed, or skipped/failed with ACE's comparator kept
   function awaitV892(tries) {
      var v = window._aocV892;
      var st = v && v.counters && v.counters.install_state;
      if (st === 'installed' && v.ace_gather === true) { skip('ACE 0.9.6.23b sorts the gather column by the gather refs itself; V-892\'s copy follows it'); return; }
      if (st === 'installed' && typeof v.replica === 'function') {
         api.on = true;
         counters.install_state = 'installed';
         jslog(TAG + ' INSTALLED (the Citizens list sorts the gather column by the gather work order through V-892\'s comparator; '
            + 'kill switch mods.aoc.v1532_fix=false)');
         return;
      }
      if (st === 'skipped' || st === 'failed') { skip('V-892\'s comparator is not in use (' + st + '); ACE\'s own sort kept'); return; }
      if (tries >= 120) { skip('V-892 never settled; ACE\'s own sort kept'); return; }
      counters.waits++;
      setTimeout(function () { awaitV892(tries + 1); }, 1000);
   }
   api.awaitV892 = awaitV892;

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
         query('mods.aoc.v1532_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1532_fix=false'); return; }
            awaitV892(0);
         });
      });
   }
   api.gate = gate;
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cf5cfc76 */
