(window._aocUiEntries = window._aocUiEntries || []).push('v214_census');
// V-214 census (gate mods.aoc.v214_census, default OFF). Read-only census of the
// ACE BuildingDesigner3 unit-info projection that survives R-074
// (building_designer_3.js:5-12,33-43,123-125): how often the process-long
// trace re-expands, what it costs on the client, how large the lookup is, and
// who reads it. Nothing in the product path changes: every tap calls the
// original with the same arguments and returns its value; errors propagate.
//
// Taps (per live view instance, owner-exact, removed by uninstall()):
//   - `_building_lookup` becomes an accessor over the same slot: the setter
//     counts deliveries (the trace's top-level progress), the getter counts
//     direct reads and classifies the caller from the stack;
//   - an own `getBuildingById` wrapper counts public API calls, hits and
//     callers;
//   - own `_expand_object` / `_expand_uri` wrappers on the projection's
//     RadiantTrace instance count expansion events (one per native trace
//     update), expanded nodes, trace creations and the synchronous wall.
// A view whose slot is not a plain writable data property, or that already
// carries an own getBuildingById or trace wrapper, is left untouched (SKIP).
// Cell traffic (window._aocV214.cell_active) is booked separately and only
// records its classification, so a cell never moves the real counters.
// freshDigest() is an independent one-shot read of the current names
// (a separate RadiantTrace, destroyed after its first answer or timeout).
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] V214CENSUS';
   var PATCH_TAG = '[aoc] PATCH v214_census';   // install rows in the shape the boot/baseline tools parse
   var REPORT_MS = 300000;
   var WAIT_MS = 5000;
   var MAX_UNKNOWN = 8;
   var C = {
      state: 'none', views: 0, tapped: 0, skips: 0, retaps: 0,
      deliveries: 0, keys: 0, max_keys: 0, chars: 0, max_chars: 0,
      live_traces: 0, max_live_traces: 0,
      expand_events: 0, expand_nodes: 0, trace_creates: 0, expand_ms: 0, expand_max_ms: 0,
      api_calls: 0, api_hits: 0, api_misses: 0, api_tooltip: 0, api_aoc: 0, api_unknown: 0,
      direct_reads: 0, direct_tooltip: 0, direct_aoc: 0, direct_unknown: 0,
      cell_reads: 0, cell_last_kind: '', cell_last_class: '', reports: 0
   };
   var unknownCallers = [];
   var taps = [];
   var reportTimer = null;
   var api = window._aocV214 = { counters: C, unknown_callers: unknownCallers, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function now() { try { return (window.performance && performance.now) ? performance.now() : Date.now(); } catch (e) { return Date.now(); } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function keyCount(o) { try { return o ? Object.keys(o).length : 0; } catch (e) { return -1; } }
   function jsonSize(o) { try { return JSON.stringify(o).length; } catch (e) { return -1; } }

   // The first stack frame outside this module and outside getBuildingById itself.
   function callerFrame() {
      var st = '';
      try { st = String(new Error().stack || ''); } catch (e) { return 'nostack'; }
      var lines = st.split('\n');
      for (var i = 1; i < lines.length; i++) {
         var l = lines[i];
         if (l.indexOf('v214_census') >= 0 || l.indexOf('building_designer_3.js') >= 0) { continue; }
         if (!/\S/.test(l)) { continue; }
         return l.replace(/^\s*at\s+/, '').substring(0, 160);
      }
      return 'unknown';
   }
   function classify(frame) {
      if (frame.indexOf('show_team_workshop.js') >= 0) { return 'tooltip'; }
      if (frame.indexOf('/aoc/') >= 0) { return 'aoc'; }
      return 'unknown';
   }
   function onRead(kind) {
      var frame = callerFrame(), cls = classify(frame);
      if (api.cell_active === true) {
         C.cell_reads++;
         C.cell_last_kind = kind;
         C.cell_last_class = cls;
         return cls;
      }
      if (kind === 'direct') { C.direct_reads++; }
      C[kind + '_' + cls]++;
      if (cls === 'unknown' && unknownCallers.length < MAX_UNKNOWN && unknownCallers.indexOf(frame) < 0) { unknownCallers.push(frame); }
      return cls;
   }

   function liveTraces(rt) { try { return (rt && rt._traces) ? Object.keys(rt._traces).length : 0; } catch (e) { return -1; } }

   function untapTrace(rec) {
      try { if (rec.rt._expand_object === rec.eo) { delete rec.rt._expand_object; } } catch (e) {}
      try { if (rec.rt._expand_uri === rec.eu) { delete rec.rt._expand_uri; } } catch (e2) {}
   }

   function tapTrace(tap) {
      var sdt = tap.view._server_building_trace;
      var rt = sdt && sdt._radiantTrace;
      if (!rt || (tap.trace && tap.trace.rt === rt)) { return; }
      if (hasOwn(rt, '_expand_object') || hasOwn(rt, '_expand_uri')
            || typeof rt._expand_object !== 'function' || typeof rt._expand_uri !== 'function') {
         C.skips++;
         return;
      }
      // Both wrappers resolve the prototype method at call time, so a prototype owner such as
      // R-295 (v295_trace_teardown.js replaces RadiantTrace.prototype._expand_uri) keeps
      // running even when it installs after this tap.
      var depth = 0;
      var rec = { rt: rt, eo: null, eu: null };
      rec.eo = function () {
         C.expand_nodes++;
         var outer = depth === 0, t0 = 0;
         if (outer) { C.expand_events++; t0 = now(); }
         depth++;
         try { return Object.getPrototypeOf(this)._expand_object.apply(this, arguments); }
         finally {
            depth--;
            if (outer) { var dt = now() - t0; C.expand_ms += dt; if (dt > C.expand_max_ms) { C.expand_max_ms = dt; } }
         }
      };
      rec.eu = function () { C.trace_creates++; return Object.getPrototypeOf(this)._expand_uri.apply(this, arguments); };
      rt._expand_object = rec.eo;
      rt._expand_uri = rec.eu;
      // The previous projection trace is dead (R-074's re-arm or a stock re-init destroyed it).
      if (tap.trace) { untapTrace(tap.trace); C.retaps++; }
      tap.trace = rec;
   }

   function makeTap(view) {
      var desc = Object.getOwnPropertyDescriptor(view, '_building_lookup');
      if (!desc || !hasOwn(desc, 'value') || desc.writable !== true || desc.configurable !== true
            || hasOwn(view, 'getBuildingById') || typeof view.getBuildingById !== 'function') {
         C.skips++;
         return null;
      }
      var slot = desc.value, origApi = view.getBuildingById;
      var tap = { view: view, trace: null, inApi: false, enumerable: desc.enumerable, getter: null, setter: null, apiWrapper: null };
      tap.read = function () { return slot; };
      tap.getter = function () { if (!tap.inApi) { onRead('direct'); } return slot; };
      // Runs inside the outermost _expand_object of the delivering trace update, so it stays cheap:
      // the JSON size is taken by measure() outside any expansion.
      tap.setter = function (v) {
         slot = v;
         C.deliveries++;
         C.keys = keyCount(v);
         if (C.keys > C.max_keys) { C.max_keys = C.keys; }
         tapTrace(tap);
         C.live_traces = liveTraces(tap.trace && tap.trace.rt);
         if (C.live_traces > C.max_live_traces) { C.max_live_traces = C.live_traces; }
      };
      tap.apiWrapper = function (bid) {
         var r;
         tap.inApi = true;
         try { r = origApi.apply(this, arguments); }
         finally { tap.inApi = false; }
         if (api.cell_active !== true) {
            C.api_calls++;
            if (r !== undefined && r !== null) { C.api_hits++; } else { C.api_misses++; }
         }
         onRead('api');
         return r;
      };
      Object.defineProperty(view, '_building_lookup', { configurable: true, enumerable: desc.enumerable, get: tap.getter, set: tap.setter });
      view.getBuildingById = tap.apiWrapper;
      tapTrace(tap);
      return tap;
   }

   function untap(tap) {
      var v = tap.view;
      try {
         var d = Object.getOwnPropertyDescriptor(v, '_building_lookup');
         if (d && d.get === tap.getter) {
            Object.defineProperty(v, '_building_lookup', { value: tap.read(), writable: true, enumerable: tap.enumerable, configurable: true });
         }
      } catch (e) {}
      try { if (hasOwn(v, 'getBuildingById') && v.getBuildingById === tap.apiWrapper) { delete v.getBuildingById; } } catch (e2) {}
      if (tap.trace) { untapTrace(tap.trace); }
   }

   function tapped(view) { for (var i = 0; i < taps.length; i++) { if (taps[i].view === view) { return taps[i]; } } return null; }

   // Taps every live BuildingDesigner3 instance once; drops taps of destroyed views.
   function sweep() {
      var V = window.App && App.StonehearthBuildingDesignerTools3;
      if (!V || !window.Ember || !Ember.View) { return -1; }
      for (var i = taps.length - 1; i >= 0; i--) {
         var tv = taps[i].view;
         if (tv.isDestroyed || tv.isDestroying) { untap(taps[i]); taps.splice(i, 1); }
      }
      var views = Ember.View.views || {}, n = 0;
      for (var id in views) {
         if (!hasOwn(views, id)) { continue; }
         var v = views[id];
         if (!(v instanceof V) || v.isDestroyed || v.isDestroying) { continue; }
         n++;
         var t = tapped(v);
         if (t) { tapTrace(t); continue; }
         t = makeTap(v);
         if (t) { taps.push(t); }
      }
      C.views = n;
      C.tapped = taps.length;
      if (taps.length > 0 && taps[0].trace) { C.live_traces = liveTraces(taps[0].trace.rt); }
      return n;
   }

   // Lookup size of the first tapped view, taken outside any trace expansion.
   function measure() {
      if (!taps.length) { return -1; }
      C.chars = jsonSize(taps[0].read());
      if (C.chars > C.max_chars) { C.max_chars = C.chars; }
      return C.chars;
   }

   function report(tag) {
      sweep();
      measure();
      C.reports++;
      jslog(TAG + ' REPORT ' + (tag || 'demand') + ' state=' + C.state + ' views=' + C.views + ' tapped=' + C.tapped + ' skips=' + C.skips
         + ' deliveries=' + C.deliveries + ' keys=' + C.keys + '/' + C.max_keys + ' chars=' + C.chars + '/' + C.max_chars
         + ' live_traces=' + C.live_traces + '/' + C.max_live_traces + ' expand_events=' + C.expand_events + ' expand_nodes=' + C.expand_nodes
         + ' trace_creates=' + C.trace_creates + ' expand_ms=' + Math.round(C.expand_ms * 10) / 10 + ' expand_max_ms=' + Math.round(C.expand_max_ms * 10) / 10
         + ' api=' + C.api_calls + '/' + C.api_hits + '/' + C.api_misses + ' api_by=tooltip:' + C.api_tooltip + ',aoc:' + C.api_aoc + ',unknown:' + C.api_unknown
         + ' direct=' + C.direct_reads + ' direct_by=tooltip:' + C.direct_tooltip + ',aoc:' + C.direct_aoc + ',unknown:' + C.direct_unknown
         + ' cell_reads=' + C.cell_reads + ' unknown_callers=[' + unknownCallers.join(' ; ') + ']');
   }

   function namesOf(lookup) {
      var out = {};
      try {
         var ks = lookup ? Object.keys(lookup) : [];
         for (var i = 0; i < ks.length; i++) {
            var b = lookup[ks[i]], ui = b && b['stonehearth:unit_info'];
            out[ks[i]] = ui ? String(ui.custom_name || ui.display_name || '') : '';
         }
      } catch (e) {}
      return out;
   }

   // Names as the first tapped view's lookup holds them now (the slot, not the getter).
   api.lookupDigest = function () {
      if (!taps.length) { return null; }
      return namesOf(taps[0].read());
   };

   // An independent one-shot read of the current building names; cb({ names } | { err }).
   api.freshDigest = function (cb, timeoutMs) {
      var done = false, rt = null, timer = null;
      function finish(o) {
         if (done) { return; }
         done = true;
         if (timer) { clearTimeout(timer); }
         try { if (rt) { rt.destroy(); } } catch (e) {}
         try { cb(o); } catch (e2) {}
      }
      timer = setTimeout(function () { finish({ err: 'timeout' }); }, timeoutMs || 15000);
      try {
         radiant.call('stonehearth:get_service', 'building')
            .done(function (e) {
               if (done) { return; }
               try {
                  rt = new RadiantTrace();
                  rt.traceUri(e.result, { buildings: { '*': { 'stonehearth:unit_info': {} } } })
                     .progress(function (data) { finish({ names: namesOf(data && data.buildings) }); })
                     .fail(function () { finish({ err: 'trace failed' }); });
               } catch (x) { finish({ err: String(x) }); }
            })
            .fail(function () { finish({ err: 'get_service failed' }); });
      } catch (y) { finish({ err: String(y) }); }
   };

   api.report = report;
   api.sweep = sweep;
   api.measure = measure;
   api.uninstall = function () {
      for (var i = 0; i < taps.length; i++) { untap(taps[i]); }
      taps.length = 0;
      if (reportTimer) { clearInterval(reportTimer); reportTimer = null; }
      C.tapped = 0;
      C.state = 'uninstalled';
      jslog(TAG + ' REMOVED (taps removed, stock shape restored)');
   };

   function waitForView() {
      if (C.state !== 'waiting') { return; }
      var n = -1;
      try { n = sweep(); } catch (e) { jslog(TAG + ' sweep error: ' + e); }
      if (taps.length > 0 && taps[0].trace) {
         C.state = 'tapped';
         jslog(TAG + ' TAPPED views=' + n + ' tapped=' + taps.length + ' skips=' + C.skips + ' live_traces=' + C.live_traces);
         report('first');
         reportTimer = setInterval(function () { report('periodic'); }, REPORT_MS);
         return;
      }
      setTimeout(waitForView, WAIT_MS);
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) { C.state = 'skipped'; return; }
               if (cfg.v214_census !== true) { C.state = 'skipped'; jslog(PATCH_TAG + ' SKIPPED (default off)'); return; }
               C.state = 'waiting';
               jslog(PATCH_TAG + ' INSTALLED (read-only unit-info projection census; taps arm when the BuildingDesigner3 view exists)');
               waitForView();
            })
            .fail(function () { C.state = 'skipped'; });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 651bcddc */
