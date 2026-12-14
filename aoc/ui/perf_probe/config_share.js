(window._aocUiEntries = window._aocUiEntries || []).push('config_share');
// AOC's UI scripts read their own config as they install: ~140 of them ask radiant:get_config for
// mods.aoc.patches_enabled and then for their own mods.aoc.<key>, one bridge request each (127 master and 222 own-key
// reads in one page start, cells_fix_20261205_164026; a burst of 160 cost 247 ms more than one read on a busy start,
// cells_fix_20261205_163038). window._aocConfig.call takes radiant.call's place for those reads
// (`(window._aocConfig || radiant).call('radiant:get_config', key)`): during a page start a mods.aoc key joins the
// mods.aoc subtree read that is in flight at that moment, or starts one, and is answered from that reply in the shape
// an own read gets ({ key: value }, objects copied per caller). A read after the reply starts a new request, so no
// value outlives its request (no cache), and after SHARE_MS every call is radiant.call again. Any other call or key
// goes to radiant.call unchanged. A key the subtree lacks is answered the way the engine answers an own read of it,
// learnt once per page from one real own read (absent or null; anything else: such keys are read on their own).
// Scripts evaluate in arrival order (V-096): one that runs before this file reads directly, as before. Files that
// write mods.aoc keys keep their own reads (a read joined to a request sent before the write would miss it); pregate
// (tools/tests/config_share.test.js) holds the rest of aoc/ui to the shared form. One callback that throws does not
// stop the others (rethrown on its own tick). Control bit mods.aoc.config_share=false (read from the same reply):
// every waiting read is sent on its own and the page stays stock. ES5 for Chromium 55.
(function () {
   'use strict';
   if (window._aocConfig) { return; }
   var TAG = '[aoc] PATCH config_share';
   var ROOT = 'mods.aoc';
   var SHARE_MS = 30000;

   function create(shareMs) {
      var born = Date.now();
      var inflight = null;      // the batch whose subtree request is out: { waiters: [{ key, d }] }
      var shape = null;         // an own read of a key the subtree lacks: 'absent' | 'null' | 'own' (read it alone)
      var state = 'open';       // open | off | closed
      var logged = false;
      var stats = { reads: 0, requests: 0, joined: 0, alone: 0, direct: 0, faults: 0, shape: null, state: null };
      var api = { stats: stats };

      function jslog(msg) {
         try { console.log(msg); } catch (e) { }
         try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
      }
      function rethrowLater(e) { setTimeout(function () { throw e; }, 0); }
      function settle(d, ok, value) {
         try { if (ok) { d.resolve(value); } else { d.reject(value); } } catch (e) { stats.faults++; rethrowLater(e); }
      }
      function own(key) { return radiant.call('radiant:get_config', key); }
      function alone(w) {
         stats.alone++;
         own(w.key).done(function (o) { settle(w.d, true, o); }).fail(function (e) { settle(w.d, false, e); });
      }
      function copy(v) { return (v !== null && typeof v === 'object') ? JSON.parse(JSON.stringify(v)) : v; }
      // { found, value } for key inside the mods.aoc subtree
      function pick(tree, key) {
         if (key === ROOT) { return { found: tree !== undefined, value: tree }; }
         var path = key.substring(ROOT.length + 1).split('.');
         var v = tree;
         for (var i = 0; i < path.length; i++) {
            if (v === null || typeof v !== 'object' || !Object.prototype.hasOwnProperty.call(v, path[i])) { return { found: false }; }
            v = v[path[i]];
         }
         return { found: true, value: v };
      }
      function reply(key, value, present) { var o = {}; if (present) { o[key] = copy(value); } return o; }
      function note() {
         if (logged) { return; }
         logged = true;
         stats.shape = shape;
         stats.state = state;
         if (state === 'off') { jslog(TAG + ' SKIPPED (mods.aoc.config_share=false -- every config read sent on its own)'); return; }
         jslog(TAG + ' INSTALLED (AOC UI reads of mods.aoc keys during a page start share the subtree read in flight)');
      }
      function answer(batch, tree) {
         var missing = [];
         for (var i = 0; i < batch.waiters.length; i++) {
            var w = batch.waiters[i];
            var p = pick(tree, w.key);
            if (p.found) { settle(w.d, true, reply(w.key, p.value, true)); } else { missing.push(w); }
         }
         if (!missing.length) { return; }
         if (shape === 'absent' || shape === 'null') {
            for (var j = 0; j < missing.length; j++) { settle(missing[j].d, true, reply(missing[j].key, null, shape === 'null')); }
            return;
         }
         if (shape === 'own') { for (var k = 0; k < missing.length; k++) { alone(missing[k]); } return; }
         // not learnt yet: the first missing key is read on its own, its reply decides the rest
         var first = missing[0];
         stats.alone++;
         own(first.key).done(function (o) {
            var has = !!o && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, first.key);
            if (shape === null) { shape = !has ? 'absent' : (o[first.key] === null ? 'null' : 'own'); stats.shape = shape; }
            settle(first.d, true, o);
            answer({ waiters: missing.slice(1) }, tree);
         }).fail(function (e) {
            settle(first.d, false, e);
            for (var m = 1; m < missing.length; m++) { alone(missing[m]); }
         });
      }

      api.call = function (fn, key) {
         if (state === 'open' && Date.now() - born > shareMs) { state = 'closed'; }
         if (state !== 'open' || arguments.length !== 2 || fn !== 'radiant:get_config' || typeof key !== 'string'
               || (key !== ROOT && key.indexOf(ROOT + '.') !== 0) || typeof $ !== 'function' || !$.Deferred) {
            stats.direct++;
            return radiant.call.apply(radiant, arguments);
         }
         stats.reads++;
         var w = { key: key, d: $.Deferred() };
         if (inflight) { inflight.waiters.push(w); stats.joined++; return w.d; }
         var batch = inflight = { waiters: [w] };
         stats.requests++;
         own(ROOT).done(function (o) {
            if (inflight === batch) { inflight = null; }
            var tree = (o && typeof o === 'object') ? o[ROOT] : undefined;
            if (tree && typeof tree === 'object' && tree.config_share === false) {
               state = 'off';
               note();
               for (var i = 0; i < batch.waiters.length; i++) { alone(batch.waiters[i]); }
               return;
            }
            note();
            answer(batch, tree);
         }).fail(function () {
            if (inflight === batch) { inflight = null; }
            for (var i = 0; i < batch.waiters.length; i++) { alone(batch.waiters[i]); }
         });
         return w.d;
      };
      api.receipt = function () {
         if (stats.joined > 0) {
            jslog('[aoc] CONFIG_SHARE DELIVERED #1 ' + stats.reads + ' reads over ' + stats.requests + ' shared requests ('
               + stats.alone + ' read alone)');
         }
      };
      return api;
   }

   window._aocConfig = create(SHARE_MS);
   window._aocConfig.create = create;   // the cell's parity arm builds its own instance
   setTimeout(function () { try { window._aocConfig.receipt(); } catch (e) { } }, SHARE_MS + 1000);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1a3b5ee4 */
