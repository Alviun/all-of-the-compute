(window._aocUiEntries = window._aocUiEntries || []).push('v810_savelist_delta');
// V-810 (gate mods.aoc.v810_fix, default on, kill switch mods.aoc.v810_fix=false; client page only, no save state; Codex
// G-1229 design, Alviun 2026-10-30 "allt som går att göra ifrån codex"). The save menu's list is an Ember {{#each}}
// (save_view.html:49-53); every publication sets a NEW saves array (save_view.js:99-103, and R-075's two publication
// sites in v075_saveview_lazy.js), so ember-1.8.1's CollectionView tears down and rebuilds every SaveSlot row although
// most rows are unchanged: on Ottoman (204 saves) the open after a list change waits about 0.47 s (CR-140).
//
// Fix: R-075's publication sites hand the newly formatted list to publish(). When the view already shows a list,
// the existing array is changed in place with replace() so only rows that differ are removed, inserted or replaced:
// a row is kept only when its key AND all its formatted data are equal (SaveSlot captures the rename key and the
// tooltip at creation, save_view.js:598-612), otherwise it is replaced. Saves with the same timestamp (or none) keep the
// order they are shown in: the page's sort is not stable, so stock reorders them at random whenever the listing changes
// (a real folder of 205 saves had 11 without a timestamp and 9 groups sharing one). The in-place change does not fire the 'saves'
// observer, so ACE's own _selectFirstSave runs once afterwards, as a new array would have run it. The first list, an
// order change between kept rows, more than max(8, n/4) row operations or any mismatch after the edit publish the new
// array exactly as before. One bounded `V810 DELIVERED #1` the first time a natural publication kept rows; cell
// traffic (window._aocV810.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v810_fix';
   var counters = { install_state: 'none', enabled: false, publishes: 0, deltas: 0, stock: 0, kept: 0, inserted: 0,
                    removed: 0, replaced: 0, fallback_first: 0, fallback_order: 0, fallback_size: 0, fallback_check: 0,
                    cell_deltas: 0, delivered: 0 };
   var api = window._aocV810 = { counters: counters, cell_active: false, enabled: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   // the formatted row as data: own enumerable keys in sorted order, Ember's bookkeeping keys excluded
   function canon(v) {
      if (v === null || typeof v !== 'object') { return JSON.stringify(v === undefined ? null : v); }
      if (Object.prototype.toString.call(v) === '[object Array]') {
         var a = [];
         for (var i = 0; i < v.length; i++) { a.push(canon(v[i])); }
         return '[' + a.join(',') + ']';
      }
      var keys = [];
      for (var k in v) {
         if (Object.prototype.hasOwnProperty.call(v, k) && k.indexOf('__ember') !== 0 && v[k] !== undefined && typeof v[k] !== 'function') { keys.push(k); }
      }
      keys.sort();
      var out = [];
      for (var j = 0; j < keys.length; j++) { out.push(JSON.stringify(keys[j]) + ':' + canon(v[keys[j]])); }
      return '{' + out.join(',') + '}';
   }
   function keyOf(row) { return row && typeof row.key === 'string' ? row.key : null; }
   // _formatSaves's sort key (save_view.js:138-143)
   function tsOf(row) { var g = row && row.gameinfo; return g && g.timestamp ? g.timestamp : 0; }

   // The order the edited list takes: next's order, except that within a run of saves with the same timestamp the rows
   // already shown keep their current order and new ones follow. Stock's order inside such a run is not defined (the
   // page's Array.prototype.sort is not stable) and changes between publications; null when next is not sorted by a
   // numeric timestamp (the stock publication then runs).
   function targetOrder(cur, next) {
      var pos = {}, i, out = [];
      for (i = 0; i < cur.length; i++) { pos['#' + keyOf(cur[i])] = i; }
      for (i = 0; i < next.length; i++) {
         var t = tsOf(next[i]);
         if (typeof t !== 'number' || t !== t || (i > 0 && tsOf(next[i - 1]) < t)) { return null; }
      }
      i = 0;
      while (i < next.length) {
         var j = i, ts = tsOf(next[i]), kept = [], fresh = [];
         while (j < next.length && tsOf(next[j]) === ts) {
            if (pos['#' + keyOf(next[j])] !== undefined) { kept.push(next[j]); } else { fresh.push(next[j]); }
            j++;
         }
         kept.sort(function (a, b) { return pos['#' + keyOf(a)] - pos['#' + keyOf(b)]; });
         out = out.concat(kept, fresh);
         i = j;
      }
      return out;
   }

   // edits `cur` in place towards `next`; returns false (cur untouched) when the stock publication must run
   function applyDelta(cur, next) {
      var n = next.length, i, k;
      var nextIdx = {}, curIdx = {};
      for (i = 0; i < n; i++) { k = keyOf(next[i]); if (k === null || nextIdx[k] !== undefined) { return 'check'; } nextIdx[k] = i; }
      for (i = 0; i < cur.length; i++) { k = keyOf(cur[i]); if (k === null || curIdx[k] !== undefined) { return 'check'; } curIdx[k] = i; }
      // rows kept by key must keep their relative order (both lists are sorted by timestamp)
      var last = -1;
      for (i = 0; i < cur.length; i++) {
         var at = nextIdx[keyOf(cur[i])];
         if (at !== undefined) { if (at < last) { return 'order'; } last = at; }
      }
      // plan: walk next, removing current rows that left and inserting/replacing the rest
      var ops = [], w = 0, j = 0, plan = cur.slice();
      while (j < n || w < plan.length) {
         if (w < plan.length && nextIdx[keyOf(plan[w])] === undefined) { ops.push(['remove', w]); plan.splice(w, 1); continue; }
         if (j >= n) { break; }
         if (w < plan.length && keyOf(plan[w]) === keyOf(next[j])) {
            if (canon(plan[w]) !== canon(next[j])) { ops.push(['replace', w, next[j]]); plan[w] = next[j]; }
            w++; j++; continue;
         }
         ops.push(['insert', w, next[j]]); plan.splice(w, 0, next[j]); w++; j++;
      }
      if (ops.length > Math.max(8, Math.floor(n / 4))) { return 'size'; }
      var tally = { kept: 0, inserted: 0, removed: 0, replaced: 0 };
      for (var o = 0; o < ops.length; o++) {
         var op = ops[o];
         if (op[0] === 'remove') { cur.replace(op[1], 1, []); tally.removed++; }
         else if (op[0] === 'insert') { cur.replace(op[1], 0, [op[2]]); tally.inserted++; }
         else { cur.replace(op[1], 1, [op[2]]); tally.replaced++; }
      }
      if (cur.length !== n) { return 'check_after'; }
      for (i = 0; i < n; i++) {
         if (keyOf(cur[i]) !== keyOf(next[i]) || (cur[i] !== next[i] && canon(cur[i]) !== canon(next[i]))) { return 'check_after'; }
         if (cur[i] !== next[i]) { tally.kept++; }
      }
      return tally;
   }

   // R-075's publication sites call this instead of self.set('saves', vals); true = published here
   api.publish = function (view, vals) {
      if (api.enabled !== true) { return false; }
      counters.publishes++;
      var cur = null;
      try { cur = view.get('saves'); } catch (e) { cur = null; }
      if (!cur || !cur.length || typeof cur.replace !== 'function' || !vals || typeof vals.length !== 'number') {
         counters.fallback_first++; counters.stock++;
         return false;
      }
      var target = targetOrder(cur, vals);
      var r = target ? applyDelta(cur, target) : 'check';
      if (typeof r === 'string') {
         if (r === 'order') { counters.fallback_order++; }
         else if (r === 'size') { counters.fallback_size++; }
         else { counters.fallback_check++; }
         counters.stock++;
         // nothing was edited before a plan was refused: the caller publishes the new array as before; a failed check
         // after editing is published here the same way (the new array replaces the edited one)
         if (r !== 'check_after') { return false; }
         view.set('saves', vals);
         return true;
      }
      counters.deltas++;
      counters.kept += r.kept; counters.inserted += r.inserted; counters.removed += r.removed; counters.replaced += r.replaced;
      // the 'saves' observer does not fire for an in-place change: ACE's own handler runs once, as for a new array
      view._selectFirstSave();
      if (api.cell_active === true) { counters.cell_deltas++; }
      else if (counters.delivered === 0 && r.kept > 0) {
         counters.delivered = 1;
         jslog('[aoc] V810 DELIVERED #1 the save list changed ' + (r.inserted + r.removed + r.replaced) + ' rows in place and kept ' + r.kept
            + ' (stock rebuilt all ' + vals.length + ')');
      }
      return true;
   };

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      var V = window.App && App.SaveView;
      if (!V || typeof V.proto !== 'function') { return skip('App.SaveView is not an Ember class'); }
      var P = V.proto();
      if (typeof P._selectFirstSave !== 'function' || typeof P._formatSaves !== 'function') { return skip('SaveView handlers missing'); }
      if (!Array.prototype.replace || !Array.prototype.arrayContentDidChange) { return skip('Ember array prototype extensions missing'); }
      api.enabled = true;
      counters.enabled = true;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the save list changes only rows that differ, through R-075\'s publication sites; first list, order change'
         + ' or more than max(8, n/4) row operations publish a new array; default on, kill switch mods.aoc.v810_fix=false)');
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
      if (window.App && App.SaveView && typeof App.SaveView.proto === 'function') {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('App.SaveView never became available'); return; }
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
         query('mods.aoc.v810_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v810_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 81462051 */
