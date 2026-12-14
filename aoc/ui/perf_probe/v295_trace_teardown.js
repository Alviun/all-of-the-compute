(window._aocUiEntries = window._aocUiEntries || []).push('v295_trace_teardown');

(function () {
   'use strict';

   var TAG = '[aoc] PATCH v295_trace_teardown';
   var counters = { expansions: 0, cascades: 0, descendants_torn: 0 };
   // V-1323 (player report 2026-11-25 through Alviun; kill switch mods.aoc.v1323_fix, default on; rides this replica):
   // an object delivered again with exactly the same content is not expanded again. Stock (trace.js _expand_uri)
   // re-expands on every delivery: every traced child gets a new trace and a new object, so every view of it sees a new
   // model. V-1214 marks the town's entity records changed with an unchanged value (to release dead traces), and each
   // time the selected hearthling's record came round the unit frame got a new model and ordered a new portrait (ACE's
   // _updatePortrait observes stonehearth:unit_info): the reported flicker, once per V-1214 pass (portraitflick:
   // 178 s in Cyber's town, 0 with v1214_fix=false). The delivery's JSON text is compared with the last one this node
   // expanded; only an identical text is skipped, so the live children keep their own updates and the consumer keeps
   // the model it has. Texts over MAX_SAME characters are never compared (that node stops comparing). The V-295 lab
   // cell sends identical pushes on purpose and runs with the check off.
   // The skipped delivery is still passed on, with the object the node last delivered, once the current batch of
   // deliveries has run (one timer per node): stock's trace.js notifies a parent only on an expansion's first update,
   // so a consumer that recomputes on each delivery (the delivery quest's gold sum: the inventory re-sends its tracker
   // unchanged after a stacks-only gold change) needs it, and its children's updates of the same batch are in the
   // object by then. Ember's set of the same object changes nothing, so a view keeps its model (no new portrait). Only
   // an object of the node's current expansion is passed on (one still resolving delivers its own); a newer expansion,
   // a null or a teardown before the timer drops it.
   // V-1414 (player report 2026-11-27 against 0.98.5: a crafter's order kept its count until the order was finished;
   // kill switch mods.aoc.v1414_fix, default on): an array whose elements are expanded (the craft order list's orders,
   // a list of order references) passes its elements' later updates on to nobody. Stock trace.js sets earr[i] without a
   // notice after the array's first update (_expand_array_properties), and the view sees an order's new count only
   // through the next re-expansion of the list, which CraftOrder:_on_changed asks for by marking the list changed with
   // the same text (craft_order.lua:108-110). A node whose expansion holds such an array is therefore never kept.
   // V-1460 (player report 2026-11-28 against 0.98.6: «Cannot read property 'match' of null» in ACE's craft order
   // tooltip): a node that is an element of an expanded array is never passed on again. Stock trace.js
   // (_expand_array_properties, update_property) destroys the element it holds before it stores the incoming one, also
   // when both are the same object, so the pass-on of an unchanged crafter record left a destroyed crafter (__self null)
   // in the order's curr_crafters. Such an array tells its parent nothing after its first update anyway, and the element
   // it holds is the live object with its children's updates, so nothing is lost.
   var same = { on: false, cell_off: false, skips: 0, compared: 0, too_big: 0, delivered: 0, renotified: 0, dropped: 0,
                arrays_guard: true, array_nodes: 0, element_guard: true, elements_kept: 0 };
   window._aocV1323 = same;
   var MAX_SAME = 16384;
   // true: skip this delivery (same text as the node's last expansion)
   // true when the expansion of `obj` under `properties` expands a non-empty array (as stock _expand_object does:
   // a key's sub-properties are properties[k] or properties['*'], and a falsy value is set as it is)
   function expandsArray(obj, properties, depth) {
      if (!obj || typeof obj !== 'object' || !properties || typeof properties !== 'object' || depth > 32) { return false; }
      if (Array.isArray(obj)) { return obj.length > 0; }
      for (var k in obj) {
         if (!Object.prototype.hasOwnProperty.call(obj, k)) { continue; }
         var v = obj[k];
         var sub = properties[k] || properties['*'];
         if (sub === undefined || !v || typeof v !== 'object') { continue; }
         if (Array.isArray(v)) {
            if (v.length > 0) { return true; }
         } else if (expandsArray(v, sub, depth + 1)) {
            return true;
         }
      }
      return false;
   }
   same.expandsArray = expandsArray;
   function sameAsLast(node, json, properties) {
      if (!same.on || same.cell_off || node._aocNoCompare) { return false; }
      if (same.arrays_guard && expandsArray(json, properties, 0)) {
         same.array_nodes++;
         node._aocLastJson = null;
         return false;
      }
      var s = null;
      try { s = JSON.stringify(json); } catch (e) { s = null; }
      if (s === null || s.length > MAX_SAME) {
         node._aocNoCompare = true;
         node._aocLastJson = null;
         same.too_big++;
         return false;
      }
      same.compared++;
      if (node._aocExpanded && s === node._aocLastJson) {
         same.skips++;
         if (same.delivered === 0) {
            same.delivered = 1;
            jslog('[aoc] V1323 DELIVERED #1 an object delivered again with the same content kept the model of its views (no new expansion)');
         }
         return true;
      }
      node._aocLastJson = s;
      return false;
   }
   function renotify(node, deferred) {
      if (same.element_guard && node._aocArrayElement) { same.elements_kept++; return; }
      var obj = node._aocLastObj;
      if (obj === undefined || node._aocObjGen !== node._aocGen || node._aocRenotify) { return; }
      node._aocRenotify = true;
      var gen = node._aocGen;
      setTimeout(function () {
         node._aocRenotify = false;
         if (node._dead || node._aocGen !== gen || node._aocLastObj !== obj) { same.dropped++; return; }
         same.renotified++;
         deferred.notify(obj);
      }, 0);
   }
   // Live census exposure (G-393 F5 legs): readable via cef_eval. A
   // browser reload wipes window, so a fresh zeroed object per
   // generation IS the generation marker.
   window._aocV295 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   function install() {
      if (typeof RadiantTrace === 'undefined' || !RadiantTrace || !RadiantTrace.prototype) {
         jslog(TAG + ' SKIPPED (RadiantTrace missing)');
         return false;
      }
      var proto = RadiantTrace.prototype;
      var stockExpandUri = proto._expand_uri;
      if (typeof stockExpandUri !== 'function') {
         jslog(TAG + ' SKIPPED (_expand_uri missing)');
         return false;
      }
      var src = stockExpandUri.toString();
      if (src.indexOf('Must be after, to avoid uninstalling') === -1
         || src.indexOf('previousTraces') === -1
         || src.indexOf('self._traces[trace.get_id()] = trace') === -1) {
         jslog(TAG + ' SKIPPED (source mismatch -- prewrapper/drift)');
         return false;
      }
      if (proto._sperf_v295) {
         jslog(TAG + ' SKIPPED (already installed)');
         return false;
      }
      proto._sperf_v295 = true;
      proto._sperf_v295_stock_expand_uri = stockExpandUri;   // Cell oracle.

      // V-1460: the nodes an array expansion creates (synchronously, inside its loop) know they are its elements. The
      // wrapper shows the inner function's text and carries V-1376's markers, so V-1376 wraps it as the stock expander
      // or sees its own wrapper inside, whichever installs first.
      var innerExpandArray = proto._expand_array_properties;
      if (typeof innerExpandArray === 'function' && !innerExpandArray._aocV1460) {
         var flagArray = function () {
            var prev = this._aocInArray;
            this._aocInArray = true;
            try { return innerExpandArray.apply(this, arguments); } finally { this._aocInArray = prev; }
         };
         flagArray._aocV1460 = true;
         flagArray.toString = function () { return String(innerExpandArray); };
         if (innerExpandArray._aocV1376) { flagArray._aocV1376 = true; flagArray._aocV1376Stock = innerExpandArray._aocV1376Stock; }
         proto._expand_array_properties = flagArray;
      }
      proto._expand_uri = function (uri, properties, level) {
         var self = this;
         counters.expansions++;
         // V-1376: an inner node's Deferred is only read by its parent expansion (progress/fail); the top one
         // (level undefined, traceUri's) goes to consumers and stays jQuery's
         var light = window._aocV1376;
         var deferred = (typeof level === 'number' && light && light.on === true) ? light.make() : $.Deferred();
         var node = {
            _t: null,
            _children: [],
            _dead: false,
            _aocArrayElement: self._aocInArray === true,
            get_id: function () { return this._t.get_id(); },
            destroy: function () {
               if (this._dead) { return; }
               // G-392: every child stays in BOTH the parent list and
               // the registry until its native destroy has CONFIRMED
               // succeeded -- a throwing child is kept for retry, so a
               // live child handle is never left unowned.
               var kids = this._children;
               var survivors = [];
               for (var i = 0; i < kids.length; i++) {
                  var okChild = false;
                  try {
                     kids[i].destroy();
                     okChild = kids[i]._dead === true;
                  } catch (e) { okChild = false; }
                  if (okChild) {
                     try {
                        var kidId = kids[i].get_id();
                        if (self._traces[kidId] === kids[i]) { delete self._traces[kidId]; }
                     } catch (e) { }
                     counters.descendants_torn++;
                  } else {
                     survivors.push(kids[i]);
                     counters.destroy_faults = (counters.destroy_faults || 0) + 1;
                  }
               }
               this._children = survivors;
               // G-391: only a CONFIRMED native destroy marks the node
               // dead -- a throw keeps it retryable.
               var ok = true;
               try { this._t.destroy(); } catch (e) {
                  ok = false;
                  counters.destroy_faults = (counters.destroy_faults || 0) + 1;
               }
               if (ok && survivors.length === 0) { this._dead = true; }
            }
         };
         var trace = radiant.trace(uri)
            .progress(function (json) {
               if (json) {
                  if (sameAsLast(node, json, properties)) {
                     renotify(node, deferred);
                     return;
                  }
                  node._aocExpanded = true;
                  var gen = node._aocGen = (node._aocGen || 0) + 1;
                  var oldChildren = node._children;
                  // V-1060: the node being re-expanded is visible to _expand_object wrappers for the call's duration
                  var prevNode = self._aocExpandingNode;
                  self._aocExpandingNode = node;
                  var result;
                  try {
                     result = self._expand_object(json, properties, level != undefined ? level + 1 : 0);
                  } finally {
                     self._aocExpandingNode = prevNode;
                  }
                  var childDeferred = result[0];
                  node._children = result[1];
                  // ACE 0.9.6.22 (trace.js:121-125) puts the returned child traces back in the registry before it
                  // wires progress: a child whose entry an earlier retirement removed is owned again
                  for (var r = 0; r < node._children.length; r++) {
                     try { self._traces[node._children[r].get_id()] = node._children[r]; } catch (e) { }
                  }
                  childDeferred
                     .progress(function (eobj) {
                        if (node._aocGen === gen) { node._aocLastObj = eobj; node._aocObjGen = gen; }
                        deferred.notify(eobj);
                     })
                     .fail(function (o) {
                        deferred.reject(o);
                     });
                  if (oldChildren.length > 0) {
                     counters.cascades++;
                     // G-392: same keep-until-confirmed policy as the
                     // destroy body -- a throwing old child is
                     // retained (retried at the next teardown) instead
                     // of being orphaned out of the registry.
                     var kept = [];
                     for (var i = 0; i < oldChildren.length; i++) {
                        var okOld = false;
                        try {
                           oldChildren[i].destroy();
                           okOld = oldChildren[i]._dead === true;
                        } catch (e) { okOld = false; }
                        if (okOld) {
                           try {
                              var oldId = oldChildren[i].get_id();
                              if (self._traces[oldId] === oldChildren[i]) { delete self._traces[oldId]; }
                           } catch (e) { }
                           counters.descendants_torn++;
                        } else {
                           kept.push(oldChildren[i]);
                           counters.destroy_faults = (counters.destroy_faults || 0) + 1;
                        }
                     }
                     if (kept.length > 0) {
                        node._children = node._children.concat(kept);
                     }
                  }
               } else {
                  node._aocLastJson = null;
                  node._aocLastObj = undefined;
                  node._aocGen = (node._aocGen || 0) + 1;
                  deferred.notify(null);
               }
            })
            .fail(function (o) {
               deferred.reject(o);
            });
         node._t = trace;
         self._traces[trace.get_id()] = node;
         return [deferred, [node]];
      };

      jslog(TAG + ' INSTALLED (recursive descendant teardown)');
      return true;
   }

   // Synthetic trace cell enabled by mods.aoc.v295_cell.
   function runCell() {
      var registry = { alive: {}, nextId: 1, installs: [], destroys: [],
                       seq: 0, installSeq: {}, destroySeq: {} };
      var fakeData = {};
      function fakeTraceFactory(uri) {
         var id = registry.nextId++;
         var cbs = { progress: null, fail: null };
         var handle = {
            get_id: function () { return id; },
            progress: function (cb) { cbs.progress = cb; return handle; },
            fail: function (cb) { cbs.fail = cb; return handle; },
            destroy: function () {
               if (registry.alive[id]) {
                  delete registry.alive[id];
                  registry.destroys.push(uri);
                  if (registry.destroySeq[uri] === undefined) {
                     registry.destroySeq[uri] = registry.seq++;
                  }
               }
            },
            _push: function () {
               if (cbs.progress) { cbs.progress(fakeData[uri]); }
            },
            _uri: uri
         };
         registry.alive[id] = handle;
         registry.installs.push(uri);
         if (registry.installSeq[uri] === undefined) {
            registry.installSeq[uri] = registry.seq++;
         }
         return handle;
      }
      function aliveCount() {
         var n = 0;
         for (var k in registry.alive) { n++; }
         return n;
      }
      function pushAll(uri) {
         var hs = [];
         for (var k in registry.alive) { hs.push(registry.alive[k]); }
         for (var i = 0; i < hs.length; i++) {
            if (hs[i]._uri === uri) { hs[i]._push(); }
         }
      }

      var savedTrace = radiant.trace;
      same.cell_off = true;   // this cell pushes identical objects on purpose
      var k = { leak_control: -1, rebuild_first: -1, full_destroy: -1, null_update: -1,
                shared_uri: -1, array_teardown: -1, soak_slope: -1, destroy_retry: -1,
                child_destroy_retry: -1,
                control_seen: -1, err: 0 };
      try {
         radiant.trace = fakeTraceFactory;
         fakeData['root'] = { child: 'uri2' };
         fakeData['uri2'] = { grand: 'uri3' };
         fakeData['uri3'] = 'leaf-value';

         function drive(useStock) {
            var rt = new RadiantTrace();
            if (useStock) {
               rt._expand_uri = RadiantTrace.prototype._sperf_v295_stock_expand_uri;
            }
            rt.traceUri('root', { child: { grand: {} } });
            pushAll('root');   // Expand root through uri3.
            pushAll('uri2');
            pushAll('uri3');
            var before = aliveCount();
            pushAll('root');
            pushAll('uri2');
            pushAll('uri3');
            var after = aliveCount();
            return { rt: rt, before: before, after: after };
         }
         var fix = drive(false);
         var leakedFix = fix.after - fix.before;
         fix.rt.destroy();
         var fixResidual = aliveCount();
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         var stock = drive(true);
         var leakedStock = stock.after - stock.before;
         stock.rt.destroy();
         var stockResidual = aliveCount();
         k.leak_control = (leakedFix === 0 && leakedStock > 0) ? 1 : 0;
         k.control_seen = (leakedStock > 0) ? 1 : 0;
         k.full_destroy = (fixResidual === 0 && stockResidual === 0) ? 1 : 0;
         try { fix.rt.destroy(); } catch (e) { k.err++; }   // Idempotence check.

         registry.alive = {}; registry.installs = []; registry.destroys = [];
         var rt2 = new RadiantTrace();
         rt2.traceUri('root', { child: { grand: {} } });
         pushAll('root');
         registry.installs = []; registry.destroys = [];
         registry.seq = 0; registry.installSeq = {}; registry.destroySeq = {};
         pushAll('root');   // Update.
         var installIdx = registry.installs.indexOf('uri2');
         var destroyIdx = registry.destroys.indexOf('uri2');
         // G-504: presence is not enough -- the NEW child must be
         // built BEFORE the old one is destroyed. Global sequence
         // numbers carry the actual order across the two lists.
         k.rebuild_first = (installIdx !== -1 && destroyIdx !== -1
            && registry.installSeq['uri2'] < registry.destroySeq['uri2']) ? 1 : 0;
         rt2.destroy();

         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = null;
         var rt3 = new RadiantTrace();
         var notified = { n: 0 };
         rt3.traceUri('root', {}).progress(function (v) { if (v === null) { notified.n++; } });
         pushAll('root');
         k.null_update = notified.n === 1 ? 1 : 0;
         rt3.destroy();

         // Shared URI (row leg): two branches share one child uri;
         // expansion plus full destroy stays balanced -- no residual,
         // no premature or double destroy.
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = { a: 'uri2', b: 'uri2' };
         fakeData['uri2'] = 'leaf';
         var rt4 = new RadiantTrace();
         rt4.traceUri('root', { a: {}, b: {} });
         pushAll('root');
         pushAll('uri2');
         rt4.destroy();
         k.shared_uri = (aliveCount() === 0) ? 1 : 0;

         // Arrays (row leg): an array-valued property must tear down
         // fully whatever it expanded.
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = { list: ['uri2', 'uri3'] };
         fakeData['uri3'] = 'leaf3';
         var rt6 = new RadiantTrace();
         rt6.traceUri('root', { list: {} });
         pushAll('root');
         rt6.destroy();
         k.array_teardown = (aliveCount() === 0) ? 1 : 0;

         // Soak (row leg): 200 alternating parent updates must not
         // slope handles (zero handleslope), and a final destroy
         // leaves nothing alive.
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = { child: 'uri2' };
         var rt5 = new RadiantTrace();
         rt5.traceUri('root', { child: {} });
         pushAll('root');
         var base = aliveCount();
         var maxAlive = base;
         for (var s = 0; s < 200; s++) {
            fakeData['root'] = { child: (s % 2 === 0) ? 'uri3' : 'uri2' };
            pushAll('root');
            var av = aliveCount();
            if (av > maxAlive) { maxAlive = av; }
         }
         rt5.destroy();
         k.soak_slope = (maxAlive <= base + 1 && aliveCount() === 0) ? 1 : 0;

         // Destroy-throw ownership (G-391): a throwing native destroy
         // keeps the node retryable; the retry tears it exactly once.
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = {};   // object payload: string data derails _expand_object
         var rt7 = new RadiantTrace();
         rt7.traceUri('root', {});
         pushAll('root');
         var nodeId = null;
         for (var kk in rt7._traces) { nodeId = kk; }
         var node7 = rt7._traces[nodeId];
         var realDestroy7 = node7._t.destroy;
         var blow7 = true;
         node7._t.destroy = function () {
            if (blow7) { throw new Error('boom'); }
            return realDestroy7.call(node7._t);
         };
         node7.destroy();
         var retryable = (node7._dead !== true);
         blow7 = false;
         node7.destroy();
         k.destroy_retry = (retryable && node7._dead === true && aliveCount() === 0) ? 1 : 0;

         // Child-destroy-throw ownership (G-392 red arm): a throwing
         // CHILD keeps its place in both the parent list and the
         // registry; the parent retry then tears it exactly once.
         registry.alive = {}; registry.installs = []; registry.destroys = [];
         fakeData['root'] = { child: 'uri2' };
         fakeData['uri2'] = 'leaf';
         var rt8 = new RadiantTrace();
         rt8.traceUri('root', { child: {} });
         pushAll('root');
         var rootN = null;
         for (var kk8 in rt8._traces) {
            if (rt8._traces[kk8]._children.length > 0) { rootN = rt8._traces[kk8]; }
         }
         var childN = rootN._children[0];
         var childReal = childN._t.destroy;
         var blow8 = true;
         childN._t.destroy = function () {
            if (blow8) { throw new Error('childboom'); }
            return childReal.call(childN._t);
         };
         rootN.destroy();
         var keptOwned = (rootN._children.length === 1)
            && (rt8._traces[childN.get_id()] !== undefined)
            && rootN._dead !== true;
         blow8 = false;
         rootN.destroy();
         k.child_destroy_retry = (keptOwned && childN._dead === true
            && rootN._children.length === 0 && aliveCount() === 0) ? 1 : 0;
      } catch (e) {
         k.err++;
         jslog('[aoc] V295CELL korfel: ' + e);
      }
      radiant.trace = savedTrace;
      same.cell_off = false;
      jslog('[aoc] V295CELL RESULT schema=3 leak_control=' + k.leak_control
         + ' rebuild_first=' + k.rebuild_first + ' full_destroy=' + k.full_destroy
         + ' null_update=' + k.null_update + ' shared_uri=' + k.shared_uri
         + ' array_teardown=' + k.array_teardown + ' soak_slope=' + k.soak_slope
         + ' destroy_retry=' + k.destroy_retry
         + ' child_destroy_retry=' + k.child_destroy_retry
         + ' control_seen=' + k.control_seen + ' err=' + k.err);
   }

   $(document).ready(function () {
      var gateLogged = false;
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call
            || typeof RadiantTrace === 'undefined') {
            if (!gateLogged) {
               gateLogged = true;
               try {
                  jslog(TAG + ' gate vantar (radiant='
                     + (typeof radiant) + ' RadiantTrace=' + (typeof RadiantTrace) + ')');
               } catch (e) { }
            }
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  return;
               }
               // G-497 paired stock-control leg: v295_fix=false leaves
               // the STOCK _expand_uri in place (leaky descendants) so
               // the soak on the same uri carries the real leak.
               // Default true = fix installed as shipped.
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v295_fix')
                  .done(function (g) {
                     if (g['mods.aoc.v295_fix'] === false) {
                        jslog(TAG + ' SKIPPED (v295_fix=false -- stock control leg)');
                        return;
                     }
                     var ok = install();
                     if (!ok) {
                        jslog('[aoc] PATCH v1323_fix SKIPPED (the V-295 replica is not installed)');
                        return;
                     }
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1323_fix')
                        .done(function (s) {
                           if (s && s['mods.aoc.v1323_fix'] === false) {
                              jslog('[aoc] PATCH v1323_fix SKIPPED (kill switch mods.aoc.v1323_fix=false)');
                              return;
                           }
                           same.on = true;
                           jslog('[aoc] PATCH v1323_fix INSTALLED (an object delivered again with the same content is not expanded again; views keep their model)');
                           (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1414_fix')
                              .done(function (g) {
                                 if (g && g['mods.aoc.v1414_fix'] === false) {
                                    same.arrays_guard = false;
                                    jslog('[aoc] PATCH v1414_fix SKIPPED (kill switch mods.aoc.v1414_fix=false)');
                                    return;
                                 }
                                 jslog('[aoc] PATCH v1414_fix INSTALLED (a delivery whose expansion holds a list of references is always expanded again, so a crafter\'s order counts update)');
                              })
                              .fail(function () { jslog('[aoc] PATCH v1414_fix INSTALLED (config reply missing: the guard stays on)'); });
                        })
                        .fail(function () { jslog('[aoc] PATCH v1323_fix SKIPPED (config reply missing -- fail-closed)'); });
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v295_cell')
                        .done(function (c) {
                           if (c['mods.aoc.v295_cell'] === true) {
                              setTimeout(runCell, 15000);
                           }
                        });
                  });
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5ca36f54 */
