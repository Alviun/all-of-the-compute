(window._aocUiEntries = window._aocUiEntries || []).push('v437_heatmap_cursor');
(function () {
   'use strict';

   /*
      V-437 + V-441 shared heatmap-cursor fix, v2 (gate
      mods.aoc.v437_fix, default ON; G-580's ownership corrections).

      Single-owner rule: at every moment exactly ONE proven owner --
      stock or AOC -- holds the readout, never both.

        - Takeover (exactly one fresh stock closure after a successful
          active call): stock's own namespace
          'mousemove.heatmapCursorReadout' is unbound in full (that
          also clears a pre-install stock handler that would otherwise
          survive beside us), and OUR handler is bound only if not
          already present -- an existing AOC handler stays in place so
          its order relative to foreign handlers never changes.
        - Unexpected delta (0 or 2+ fresh): revert to PURE stock by
          removing only our own namespace and leaving everything stock
          made untouched.
        - Off branch / teardown: our exact namespace is removed; stock
          removed its own.
        - Missing jQuery registry or a bind fault: restore the fresh
          stock closure under stock's namespace, drop ours -- stock
          owner, loudly counted.

      The owned handler runs stock's four readout lines verbatim
      (terrain_vision.js:280-283), including the second readout.width()
      after the left/top write. The readout is a shrink-to-fit
      position:fixed box, so near the right viewport edge its width
      depends on `left`; reusing the pre-write width moved the handle
      off-centre (V-437 payload v1, retired). Single ownership (V-441)
      is the only behavioural difference from stock.

      V441CELL (gate mods.aoc.v441_cell) and any page cell that sets
      window._aocV437.cell_active drive the installed wrapper as cell
      traffic: counted separately, never the V-441 DELIVERED receipt.
   */

   var TAG = '[aoc] v437_fix';
   var NS = 'mousemove.aocV437HeatmapCursorReadout';
   var NS_KEY = 'aocV437HeatmapCursorReadout';
   var STOCK_NS = 'mousemove.heatmapCursorReadout';
   var STOCK_KEY = 'heatmapCursorReadout';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function counterSet() {
      return { wraps: 0, switches: 0, takeovers: 0, kept_in_place: 0,
               off_cleans: 0, delta_mismatch: 0, reverts: 0, foreign_stock: 0 };
   }
   var _c = counterSet();       // real player/UI traffic
   var _cell = counterSet();    // synthetic V441CELL traffic (provenance)
   var IN_CELL = false;
   var api = { counters: _c, cell_counters: _cell, cell_active: false, readout: null };
   window._aocV437 = api;
   function inCell() { return IN_CELL || api.cell_active === true; }
   function cnt() { return inCell() ? _cell : _c; }

   var ownedActive = false;

   function mousemoveHandlers() {
      try {
         var ev = $._data(document, 'events');
         var list = ev && ev.mousemove;
         if (!list) { return []; }
         var out = [];
         for (var i = 0; i < list.length; i++) { out.push(list[i].handler); }
         return out;
      } catch (e) {
         return null;
      }
   }

   // Stock's callback body, line for line: both readout widths are live reads.
   function aocReadout(e) {
      var readout = $('#heatmapCursorReadout');
      readout.css({ left: e.pageX - readout.width() / 2 + 16, top: e.pageY });
      var handle = $('#heatmapCursorReadout .handle');
      handle.css({ left: readout.width() / 2 - handle.width() / 2 });
   }
   api.readout = aocReadout;

   function removeOwn() {
      try { $(document).off(NS); } catch (e) {}
      ownedActive = false;
   }

   function install() {
      var W = App.StonehearthTerrainVisionWidget;
      if (!W || typeof W.proto !== 'function') { return false; }
      var proto = W.proto();
      var fn = proto && proto.setHeatmapActive;
      if (typeof fn !== 'function') { return false; }
      if (proto._aocV437 === true) { return true; }
      var src = '';
      try { src = String(fn); } catch (e) {}
      if (src.indexOf('mousemove.heatmapCursorReadout') < 0
            || src.indexOf('show_heatmap_command') < 0
            || src.indexOf('hide_heatmap_command') < 0) {
         log('SKIPPED: setHeatmapActive har frammande kropp');
         return true;
      }
      var orig = fn;
      var wrapped = function (heatmapKey, isActive) {
         var before = mousemoveHandlers();
         var r = orig.call(this, heatmapKey, isActive);
         var active = !!(isActive && heatmapKey != null);
         if (!active) {
            removeOwn();
            cnt().off_cleans++;
            return r;
         }
         // No readable registry (before or after the call): stock owns. An
         // AOC handler from an earlier takeover is torn down here -- exactly
         // ours, nothing of stock's or a foreign mod's -- so the page never
         // carries AOC+stock together (G-813).
         if (before === null) {
            cnt().foreign_stock++;
            if (ownedActive) { cnt().reverts++; removeOwn(); }
            return r;
         }
         var after = mousemoveHandlers();
         if (after === null) {
            cnt().foreign_stock++;
            if (ownedActive) { cnt().reverts++; removeOwn(); }
            return r;
         }
         cnt().switches++;
         var fresh = [];
         for (var i = 0; i < after.length; i++) {
            if (before.indexOf(after[i]) < 0) { fresh.push(after[i]); }
         }
         if (fresh.length !== 1) {
            // Single-owner rule: uncertain state reverts to PURE
            // stock -- only our namespace is touched.
            cnt().delta_mismatch++;
            if (ownedActive) { cnt().reverts++; }
            removeOwn();
            return r;
         }
         try {
            // Stock's OWN namespace in full: clears the fresh closure
            // and any pre-install stock readout that would otherwise
            // survive beside us.
            $(document).off(STOCK_NS);
            if (!ownedActive) {
               $(document).on(NS, aocReadout);
               ownedActive = true;
               cnt().takeovers++;
            } else {
               // Existing AOC handler stays in place -- no rebind, no
               // reorder relative to foreign handlers.
               cnt().kept_in_place++;
               // V-441's outcome: an active-to-active switch where stock would
               // have added a second readout handler. One receipt per page;
               // cell traffic is never a receipt.
               if (!inCell() && _c.kept_in_place === 1) { log('V441 DELIVERED #1 active heatmap switch kept one readout handler (stock binds another per switch)'); }
            }
         } catch (e) {
            // Bind fault: restore the fresh stock closure under
            // stock's namespace and drop ours -- stock owner.
            try { $(document).on(STOCK_NS, fresh[0]); } catch (e2) {}
            removeOwn();
            cnt().foreign_stock++;
         }
         return r;
      };
      proto.setHeatmapActive = wrapped;
      proto._aocV437 = true;
      _c.wraps++;
      var oldWillDestroy = proto.willDestroyElement;
      if (typeof oldWillDestroy === 'function') {
         proto.willDestroyElement = function () {
            removeOwn();
            return oldWillDestroy.apply(this, arguments);
         };
      }
      log('PATCH v437_fix INSTALLED (v2: enagarregel; takeover rensar stockens namespace, AOC-handlern flyttas aldrig)');
      return true;
   }

   // ---------------------------------------------------------------------
   // V441CELL (gate mods.aoc.v441_cell): the handler-ownership matrix from the
   // V-437/V-441 handoff on the installed wrapper. The stock body runs for
   // real on a synthetic widget `this` (its own jQuery bind/unbind against the
   // live document); its server calls, tip and value trace are stubbed for the
   // synchronous call only, so the cell shows no heatmap and issues no RPC.
   // Foreign handlers are never touched; one foreign handler is planted first
   // and must survive every arm at its position.
   var CELL_ARMS = 14;
   var FOREIGN_NS = 'mousemove.aocV441Foreign';
   var FOREIGN_KEY = 'aocV441Foreign';
   var MUTANT_NS = 'mousemove.aocV441Mutant';
   var MUTANT_KEY = 'aocV441Mutant';
   var KEY_A = 'aoc:v441:a';
   var KEY_B = 'aoc:v441:b';

   function registry() {
      var r = { ok: false, aoc: 0, stock: 0, foreign: 0, mutant: 0, total: 0, aocIndex: -1, foreignIndex: -1, aocFn: null };
      var ev;
      try { ev = $._data(document, 'events'); } catch (e) { return r; }
      var list = (ev && ev.mousemove) || [];
      r.ok = true;
      r.total = list.length;
      for (var i = 0; i < list.length; i++) {
         var ns = list[i].namespace || '';
         if (ns === NS_KEY) { r.aoc++; r.aocIndex = i; r.aocFn = list[i].handler; }
         else if (ns === STOCK_KEY) { r.stock++; }
         else if (ns === FOREIGN_KEY) { r.foreign++; r.foreignIndex = i; }
         else if (ns === MUTANT_KEY) { r.mutant++; }
      }
      return r;
   }

   // Stock's four readout lines (terrain_vision.js:279-284), verbatim, for the
   // output-parity arm.
   function stockReadoutCopy(e) {
      var readout = $('#heatmapCursorReadout');
      readout.css({ left: e.pageX - readout.width() / 2 + 16, top: e.pageY });
      var handle = $('#heatmapCursorReadout .handle');
      handle.css({ left: readout.width() / 2 - handle.width() / 2 });
   }

   function makeWidget(proto) {
      var w = Object.create(proto);
      w._p = {};
      w.set = function (k, v) { this._p[k] = v; };
      w.get = function (k) { return this._p[k]; };
      w._heatmaps = {};
      w._heatmaps[KEY_A] = { key: KEY_A, name: 'aoc v441 a', description: 'aoc v441 a' };
      w._heatmaps[KEY_B] = { key: KEY_B, name: 'aoc v441 b', description: 'aoc v441 b' };
      w._heatmapServiceAddress = 'object://aoc/v441/none';
      w.isDestroyed = false;
      w.isDestroying = false;
      return w;
   }

   // Stubs live only for the synchronous call: no server RPC, no tip, no trace.
   // A `hidden` reply is delivered right after the body, where the real
   // deferred would resolve; `mutant` makes a foreign handler appear inside
   // the body (unexpected delta 2).
   function withStubs(opts, fn) {
      var oldCallObj = radiant.call_obj, oldClient = App.stonehearthClient, oldTrace = window.RadiantTrace;
      var calls = [], pending = [];
      radiant.call_obj = function (obj, method) {
         calls.push(method);
         var d = {
            done: function (cb) { if (opts.hidden && method === 'show_heatmap_command') { pending.push(cb); } return d; },
            fail: function () { return d; },
            always: function () { return d; }
         };
         return d;
      };
      App.stonehearthClient = {
         showTip: function () { if (opts.mutant) { $(document).on(MUTANT_NS, function () {}); } return { aocV441Tip: true }; },
         hideTip: function () {}
      };
      window.RadiantTrace = function () {
         this.traceUri = function () {
            var p = { progress: function () { return p; }, done: function () { return p; }, fail: function () { return p; } };
            return p;
         };
         this.destroy = function () {};
      };
      try {
         var r = fn(calls);
         for (var i = 0; i < pending.length; i++) { pending[i]({ hidden: true }); }
         return r;
      } finally {
         radiant.call_obj = oldCallObj;
         App.stonehearthClient = oldClient;
         window.RadiantTrace = oldTrace;
      }
   }

   function runCell(proto) {
      var fails = [], armsRun = 0;
      function arm(name, cond, detail) { armsRun++; if (!cond) { fails.push(name + (detail ? ': ' + detail : '')); } }
      var real0 = JSON.stringify(_c);
      IN_CELL = true;
      var w = makeWidget(proto);
      var foreignFn = function () {};
      try {
         // 1 registry readable; one foreign handler planted, nothing of ours or stock's live
         var r0 = registry();
         $(document).on(FOREIGN_NS, foreignFn);
         var r1 = registry();
         var startTotal = r0.total, foreignIndex0 = r1.foreignIndex;
         arm('arm1_registry', r0.ok && r1.ok && r1.foreign === 1 && r1.total === startTotal + 1 && r1.aoc === 0 && r1.stock === 0,
             'ok=' + r0.ok + ' aoc=' + r1.aoc + ' stock=' + r1.stock);

         // 2 on from off: exactly one AOC handler, stock namespace empty
         var t0 = _cell.takeovers;
         withStubs({}, function () { w.setHeatmapActive(KEY_A, true); });
         var r2 = registry();
         var aocFn0 = r2.aocFn, aocIndex0 = r2.aocIndex;
         arm('arm2_on_from_off', r2.aoc === 1 && r2.stock === 0 && r2.total === startTotal + 2 && _cell.takeovers === t0 + 1 && aocIndex0 > foreignIndex0,
             'aoc=' + r2.aoc + ' stock=' + r2.stock + ' total=' + r2.total + '/' + (startTotal + 2));

         // 3/4 active switches without off: one live AOC handler, same function, same slot
         function switches(n) {
            var bad = null, k0 = _cell.kept_in_place, s0 = _cell.switches;
            for (var i = 0; i < n && !bad; i++) {
               var key = (i % 2 === 0) ? KEY_B : KEY_A;
               withStubs({}, function () { w.setHeatmapActive(key, true); });
               var r = registry();
               if (!(r.aoc === 1 && r.stock === 0 && r.aocFn === aocFn0 && r.aocIndex === aocIndex0 && r.total === startTotal + 2)) {
                  bad = 'switch ' + (i + 1) + ': aoc=' + r.aoc + ' stock=' + r.stock + ' moved=' + (r.aocIndex !== aocIndex0) + ' same_fn=' + (r.aocFn === aocFn0) + ' total=' + r.total;
               }
            }
            if (!bad && !(_cell.kept_in_place === k0 + n && _cell.switches === s0 + n)) {
               bad = 'counters kept=' + (_cell.kept_in_place - k0) + ' switches=' + (_cell.switches - s0);
            }
            return bad;
         }
         var b3 = switches(10);
         arm('arm3_switch_10', b3 === null, b3);
         var b4 = switches(100);
         arm('arm4_switch_100', b4 === null, b4);

         // 5 output parity: our handler and stock's copy on the same element and event
         var readout = $('#heatmapCursorReadout');
         var handle = $('#heatmapCursorReadout .handle');
         var parity = 'readout element missing';
         if (readout.length > 0) {
            var ev = { pageX: 333, pageY: 222 };
            readout.css({ left: -1, top: -1 }); handle.css({ left: -1 });
            aocReadout(ev);
            var aocPos = [readout.css('left'), readout.css('top'), handle.css('left')].join(',');
            readout.css({ left: -1, top: -1 }); handle.css({ left: -1 });
            stockReadoutCopy(ev);
            var stockPos = [readout.css('left'), readout.css('top'), handle.css('left')].join(',');
            parity = (aocPos === stockPos && aocPos.indexOf('-1px') < 0) ? null : 'aoc=' + aocPos + ' stock=' + stockPos;
         }
         arm('arm5_output_parity', parity === null, parity);

         // 6 off: nothing of ours or stock's remains, the foreign handler is untouched
         var o0 = _cell.off_cleans;
         withStubs({}, function () { w.setHeatmapActive(); });
         var r6 = registry();
         arm('arm6_off', r6.aoc === 0 && r6.stock === 0 && r6.foreign === 1 && r6.total === startTotal + 1 && _cell.off_cleans === o0 + 1,
             'aoc=' + r6.aoc + ' stock=' + r6.stock + ' total=' + r6.total);

         // 7 invalid key while active=true: stock adds nothing (delta 0) -> no owner at all
         var d7 = _cell.delta_mismatch;
         withStubs({}, function () { w.setHeatmapActive('aoc:v441:missing', true); });
         var r7 = registry();
         arm('arm7_invalid_key_delta0', r7.aoc === 0 && r7.stock === 0 && _cell.delta_mismatch === d7 + 1,
             'aoc=' + r7.aoc + ' stock=' + r7.stock + ' mismatch=' + (_cell.delta_mismatch - d7));

         // 8 pre-active stock handler (late-install shape): adoption clears stock's namespace in full
         $(document).on(STOCK_NS, stockReadoutCopy);
         var r8a = registry();
         withStubs({}, function () { w.setHeatmapActive(KEY_A, true); });
         var r8 = registry();
         arm('arm8_pre_active_stock', r8a.stock === 1 && r8.aoc === 1 && r8.stock === 0 && r8.total === startTotal + 2,
             'pre=' + r8a.stock + ' aoc=' + r8.aoc + ' stock=' + r8.stock);
         withStubs({}, function () { w.setHeatmapActive(); });

         // 9 hidden reply: stock turns itself off after its bind; no owner remains
         var calls9 = null;
         withStubs({ hidden: true }, function (calls) { calls9 = calls; w.setHeatmapActive(KEY_A, true); });
         var r9 = registry();
         arm('arm9_hidden_reply', r9.aoc === 0 && r9.stock === 0 && !!calls9 && calls9.indexOf('show_heatmap_command') >= 0 && calls9.indexOf('hide_heatmap_command') >= 0,
             'aoc=' + r9.aoc + ' stock=' + r9.stock + ' calls=' + (calls9 || []).join('/'));

         // 10 unexpected delta 2 (a foreign mutant binds inside the body): pure stock, nothing foreign removed
         var d10 = _cell.delta_mismatch;
         withStubs({ mutant: true }, function () { w.setHeatmapActive(KEY_A, true); });
         var r10 = registry();
         var ok10 = r10.aoc === 0 && r10.stock === 1 && r10.mutant === 1 && _cell.delta_mismatch === d10 + 1;
         withStubs({}, function () { w.setHeatmapActive(); });
         $(document).off(MUTANT_NS);
         var r10b = registry();
         arm('arm10_delta2_pure_stock', ok10 && r10b.aoc === 0 && r10b.stock === 0 && r10b.mutant === 0,
             'aoc=' + r10.aoc + ' stock=' + r10.stock + ' mutant=' + r10.mutant + ' after_total=' + r10b.total);

         // 11 widget destroy: our handler goes, nothing else moves
         withStubs({}, function () { w.setHeatmapActive(KEY_A, true); });
         var r11a = registry();
         var destroyErr = '';
         if (typeof proto.willDestroyElement === 'function') {
            // The inherited stock destroy may object to a synthetic widget; ours runs first.
            try { withStubs({}, function () { proto.willDestroyElement.call(w); }); } catch (e) { destroyErr = ' (stock destroy threw: ' + e + ')'; }
         } else {
            destroyErr = ' no willDestroyElement';
         }
         var r11 = registry();
         arm('arm11_destroy', r11a.aoc === 1 && r11.aoc === 0 && r11.stock === 0 && r11.total === startTotal + 1,
             'before=' + r11a.aoc + ' aoc=' + r11.aoc + ' stock=' + r11.stock + destroyErr);

         // 13/14 (G-813): active takeover, then the registry becomes unreadable on the next
         // switch (both reads / the after read only) -> exactly the AOC owner is torn down,
         // stock's fresh handler and the foreign one stay.
         function registryFault(mode, body) {
            var realData = $._data, reads = 0;
            $._data = function () {
               reads++;
               if (mode === 'both' || reads >= 2) { throw new Error('aoc v441 cell: registry unreadable'); }
               return realData.apply(this, arguments);
            };
            try { return body(); } finally { $._data = realData; }
         }
         var modes = [['arm13_registry_throws_both', 'both'], ['arm14_registry_throws_after', 'after']];
         for (var mi = 0; mi < modes.length; mi++) {
            withStubs({}, function () { w.setHeatmapActive(KEY_A, true); });
            var rBefore = registry();
            var rv0 = _cell.reverts;
            registryFault(modes[mi][1], function () { withStubs({}, function () { w.setHeatmapActive(KEY_B, true); }); });
            var rAfter = registry();
            withStubs({}, function () { w.setHeatmapActive(); });
            var rOff = registry();
            arm(modes[mi][0], rBefore.aoc === 1 && rAfter.aoc === 0 && rAfter.stock === 1 && rAfter.foreign === 1 && _cell.reverts === rv0 + 1
               && rOff.aoc === 0 && rOff.stock === 0 && rOff.total === startTotal + 1,
               'before_aoc=' + rBefore.aoc + ' aoc=' + rAfter.aoc + ' stock=' + rAfter.stock + ' reverts=' + (_cell.reverts - rv0) + ' off_total=' + rOff.total);
         }

         // 12 the foreign handler survived every arm at its slot; real counters untouched; nothing of ours is live
         var r12 = registry();
         var foreignOk = r12.foreign === 1 && r12.foreignIndex === foreignIndex0 && r12.total === startTotal + 1;
         $(document).off(FOREIGN_NS);
         var r12b = registry();
         arm('arm12_foreign_and_provenance', foreignOk && r12b.foreign === 0 && r12b.total === startTotal && JSON.stringify(_c) === real0 && ownedActive === false,
             'foreign=' + r12.foreign + ' idx=' + r12.foreignIndex + '/' + foreignIndex0 + ' total=' + r12b.total + '/' + startTotal + ' real_changed=' + (JSON.stringify(_c) !== real0) + ' owned=' + ownedActive);
      } catch (e) {
         fails.push('kast: ' + e);
         // Only what the cell itself added: our namespace, the planted foreign/mutant handlers and the stock copy.
         try { $(document).off(NS); $(document).off(FOREIGN_NS); $(document).off(MUTANT_NS); $(document).off(STOCK_NS, stockReadoutCopy); } catch (e2) {}
         ownedActive = false;
      }
      IN_CELL = false;
      jslog('[aoc] V441CELL ' + ((fails.length === 0 && armsRun === CELL_ARMS) ? 'PASS' : 'FAIL') + ' arms=' + CELL_ARMS + ' ran=' + armsRun
         + ' cell_switches=' + _cell.switches + ' cell_takeovers=' + _cell.takeovers + ' kept=' + _cell.kept_in_place + ' mismatch=' + _cell.delta_mismatch
         + ' real_takeovers=' + _c.takeovers + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
   }

   function armCell() {
      var waited = 0;
      (function poll() {
         var ready = false;
         try { ready = $('#heatmapCursorReadout').length > 0; } catch (e) {}
         if (!ready && waited < 90000) { waited += 1000; setTimeout(poll, 1000); return; }
         var W = (typeof App !== 'undefined') && App.StonehearthTerrainVisionWidget;
         var proto = W && typeof W.proto === 'function' ? W.proto() : null;
         if (!proto || proto._aocV437 !== true) { jslog('[aoc] V441CELL FAIL arms=' + CELL_ARMS + ' fails=[fix not installed]'); return; }
         try { runCell(proto); } catch (e) { IN_CELL = false; jslog('[aoc] V441CELL FAIL arms=' + CELL_ARMS + ' fails=[kast: ' + e + ']'); }
      })();
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) { return; }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (cfg.v437_fix === false) { log('SKIPPED (kill switch: v437_fix=false)'); return; }
               var waited = 0;
               (function wait() {
                  var done = false;
                  try { done = install(); } catch (e) { log('installfel: ' + e); done = true; }
                  if (done) {
                     if (cfg.v441_cell === true) { armCell(); }
                     return;
                  }
                  waited += 1000;
                  if (waited <= 90000) { setTimeout(wait, 1000); }
                  else { log('SKIPPED: widgeten dok aldrig upp'); }
               })();
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1a3f9057 */
