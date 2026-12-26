(window._aocUiEntries = window._aocUiEntries || []).push('v572_trace_fault_isolation');
// V-572 (kill switch mods.aoc.v572_fix=false; default ON after the batch144 fix/control pair and the
// G-918 reporter correction 2026-09-11; P2 contract 2026-09-11, client-local): a throwing trace subscriber in radiant's object.js escapes through
// Tracer._protectTraceList (:54-65, no finally: protect flag left true, dead traces never
// drained) into the tracer's own Deferred callbacks (jQuery 2.1.4 Callbacks.fire :3091-3116
// has no try/finally: `firing` stays true, later notifies queue forever), then through
// $(top).trigger inside _start_poll's done handler (:184-186): the rest of the event batch is
// dropped and the `always` that starts the next poll (:191-193) is never reached.
//
// Fix, at the exact callback owner, in two layers:
//  1. Trace.prototype.progress/done/fail/always (:115-133) register an isolating wrapper
//     instead of the raw callback: a throw is reported visibly (console.error with the original
//     error, one bounded `V572 callback fault` row per uri+kind) and counted, never re-thrown,
//     so the trace's own Callbacks list stays unlocked and its other subscribers still run. The
//     reporter itself never throws: every read of the error (stack/message/toString) and of its
//     owner (tracer uri, trace id) is guarded with a static fallback, so a poisoned error object
//     cannot turn the isolation into the escaping fault (G-918).
//  2. Every trace's Deferred verbs (notify/resolve/reject) are wrapped -- new traces through
//     Trace.prototype.init, traces alive at install through a one-time sweep -- so a callback
//     registered before install (raw registrar) is still contained at the trace boundary: the
//     tracer, the poll batch and the next poll are never reached by the fault.
// Tracer.prototype._protectTraceList becomes the shipped body with a try/finally so the
// protect flag and the dead-trace drain always recover. _start_poll is untouched; nothing is
// re-delivered; every other trace receives the same data exactly once and `always` starts
// exactly one next poll. Both prototypes are module-local in object.js and are reached through
// the first live tracer/trace in radiant._tracerMap. One bounded `V572 DELIVERED #1` receipt
// the first time a natural fault is isolated.
//  3. The page's three receivers of server replies (object.js:140-169: a reply to a radiant.call that the server
//     answers later) carry the same fault: a throwing done/fail/progress callback of ONE call escapes into the poll's
//     batch loop, and the page never asks for events again -- every number, window and click stands still until the
//     game is restarted. Each receiver runs inside a try; the error is thrown again on its own a moment later, so it
//     reaches the console and window.onerror exactly as before. `V572 DELIVERED #2` the first time.
(function () {
   var TAG = 'PATCH v572_trace_fault_isolation';
   // console.log too: the fix-status tap (fix_status_tap.js) reads the rows and receipts there, for the settings page
   // and the voluntary diagnostics
   function jslog(s) {
      var msg = '[aoc] ' + s;
      try { console.log(msg); } catch (e0) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }
   var MAX_OWNER_ROWS = 40;
   var state = { installed: false, wraps: 0, verb_wraps: 0, swept: 0, faults: 0, callback_faults: 0, verb_faults: 0, owner_rows: 0, protect_recoveries: 0, cell_faults: 0, unprintable_errors: 0, reporter_faults: 0, delivered: 0, replies: 0, reply_faults: 0, skipped: null };
   var ownerRows = {};
   window._aocV572 = { state: state, cell_active: false };

   function normalise(s) { return String(s).replace(/\/\/[^\n]*/g, '').replace(/\s+/g, ''); }
   function tokensInOrder(src, tokens) {
      var pos = 0;
      for (var i = 0; i < tokens.length; i++) {
         var at = src.indexOf(normalise(tokens[i]), pos);
         if (at < 0) { return false; }
         pos = at + 1;
      }
      return true;
   }
   var PROTECT_TOKENS = ['_protect_traces=true', 'fn()', '_protect_traces=false', '_dead_traces', 'removeTrace(trace)', '_dead_traces=[]'];
   var INIT_TOKENS = ['_nextTraceId++', 'this._deferred=$.Deferred()', 'this._tracer=tracer', 'addTrace(this)'];
   function registrarTokens(kind) { return ['this._deferred.' + kind + '(cb)', 'return this']; }

   // String(v) with a static fallback: a poisoned toString never reaches the caller.
   function safeStr(v, fallback) {
      try { return String(v); } catch (e) { return fallback; }
   }
   // A printable description of the error: stack, then message, then String(err), each read
   // guarded; a value that refuses every read is counted and described statically.
   function describe(err) {
      var s = null;
      try { var st = err && err.stack; if (st) { s = safeStr(st, null); } } catch (e1) { s = null; }
      if (s === null) { try { var m = err && err.message; if (m) { s = safeStr(m, null); } } catch (e2) { s = null; } }
      if (s === null) { s = safeStr(err, null); }
      if (s === null) {
         state.unprintable_errors++;
         s = '<unprintable error: every read threw (typeof ' + typeof err + ')>';
      }
      try { return s.split('\n').slice(0, 2).join(' | ').replace(/\s+/g, ' ').slice(0, 300); } catch (e3) { return '<unprintable error>'; }
   }
   // The reporter never throws (G-907/G-918): owner and error reads are guarded, the original
   // value goes to console.error protected, and the caller wraps this whole function once more.
   function report(trace, kind, err, layer) {
      state.faults++;
      if (layer === 'verb') { state.verb_faults++; } else { state.callback_faults++; }
      if (window._aocV572.cell_active) { state.cell_faults++; }
      var uri = '?', id = '?';
      try { var tracer = trace && trace._tracer; uri = safeStr((tracer && tracer._uri) || '?', '?'); } catch (e1) { uri = '?'; }
      try { id = (trace && typeof trace.get_id === 'function') ? safeStr(trace.get_id(), '?') : '?'; } catch (e2) { id = '?'; }
      kind = safeStr(kind, '?');
      layer = safeStr(layer, '?');
      var msg = describe(err);
      try { console.error('[aoc] V572 callback fault', uri, id, kind, err); } catch (e3) {}
      var key = uri + '|' + kind;
      if (!ownerRows[key] && state.owner_rows < MAX_OWNER_ROWS) {
         ownerRows[key] = true;
         state.owner_rows++;
         jslog('V572 callback fault uri=' + uri + ' trace=' + id + ' kind=' + kind + ' layer=' + layer + ' err=' + msg);
      }
      if (!window._aocV572.cell_active && state.delivered === 0) {
         state.delivered = 1;
         jslog('V572 DELIVERED #1 (a throwing ' + kind + ' callback on ' + uri + ' was isolated at the ' + layer + ' layer; shipped, the fault escapes into that trace\'s jQuery callback list and locks it -- a fault raised inside the poll delivery also drops the batch tail and the next poll)');
      }
   }
   // The catch sites call this: a reporter fault is counted, never re-thrown.
   function reportSafe(trace, kind, err, layer) {
      try { report(trace, kind, err, layer); } catch (e) { state.reporter_faults++; }
   }

   // Layer 1: the isolating wrapper keeps jQuery's context, arguments and return value; the
   // fault never escapes. Deferred registration accepts (nested) arrays of callbacks: every
   // element is wrapped on its own, so one throwing element never blocks its siblings, and
   // jQuery's "memory" replay on late registration runs through the same wrapper.
   function isolate(trace, kind, cb) {
      if (Array.isArray(cb)) {
         var out = [];
         for (var i = 0; i < cb.length; i++) { out.push(isolate(trace, kind, cb[i])); }
         return out;
      }
      if (typeof cb !== 'function') { return cb; }
      state.wraps++;
      return function () {
         try {
            return cb.apply(this, arguments);
         } catch (e) {
            reportSafe(trace, kind, e, 'callback');
            return undefined;
         }
      };
   }

   // Layer 2: the trace's Deferred verbs. A fault from a raw (pre-install) subscriber is
   // contained here; that trace's own list stays locked by jQuery (its owner is reported),
   // every other trace and the poll are untouched.
   function wrapVerbs(trace) {
      var d = trace && trace._deferred;
      if (!d || d._aoc_v572) { return false; }
      var verbs = ['notify', 'resolve', 'reject'];
      verbs.forEach(function (verb) {
         var orig = d[verb];
         if (typeof orig !== 'function') { return; }
         d[verb] = function () {
            try {
               return orig.apply(this, arguments);
            } catch (e) {
               reportSafe(trace, verb, e, 'verb');
               return d;
            }
         };
      });
      d._aoc_v572 = true;
      state.verb_wraps++;
      return true;
   }

   // Shipped _protectTraceList (:54-65) with the recovery in finally.
   function protectTraceListFixed(fn) {
      var self = this;
      this._protect_traces = true;
      try {
         fn();
      } catch (e) {
         state.protect_recoveries++;
         throw e;
      } finally {
         this._protect_traces = false;
         _.each(self._dead_traces, function (trace) {
            self.removeTrace(trace);
         });
         this._dead_traces = [];
      }
   }

   // Layer 3: the receivers as jQuery holds them, found by their own source.
   var FORWARD_TOKENS = ['self._pendingCalls[o.call_id]', "'radiant_call_progress':d.notify", "'radiant_call_done':d.resolve", "'radiant_call_fail':d.reject", 'f(o.data)'];
   var FINISH_TOKENS = ['foward_fn(e,o)', 'delete self._pendingCalls[o.call_id]'];
   function protectReplies() {
      var held = jQuery._data(window.top, 'events') || {}, found = [];
      ['radiant_call_progress', 'radiant_call_done', 'radiant_call_fail'].forEach(function (type) {
         (held[type] || []).forEach(function (h) {
            if (h && typeof h.handler === 'function' && tokensInOrder(normalise(h.handler.toString()), type === 'radiant_call_progress' ? FORWARD_TOKENS : FINISH_TOKENS)) { found.push({ h: h, last: type !== 'radiant_call_progress' }); }
         });
      });
      if (found.length !== 3) { return found.length + ' of 3 reply receivers known'; }
      found.forEach(function (f) {
         var h = f.h, orig = h.handler;
         h.handler = function (e, o) {
            try {
               return orig.apply(this, arguments);
            } catch (err) {
               state.reply_faults++;
               setTimeout(function () { throw err; }, 0);
               // the last receiver takes the call off the page's list after it has answered (object.js:164-165): run for
               // a type that no answer has, it does only that
               if (f.last) { try { orig.call(this, { type: 'aoc_v572_done' }, o); } catch (e2) {} }
               if (state.reply_faults === 1 && !window._aocV572.cell_active) {
                  jslog('V572 DELIVERED #2 (a throwing callback of a server reply no longer stops the page: ' + safeStr(e && e.type, '?') + ' err=' + describe(err) + ')');
               }
            }
         };
         state.replies++;
      });
      return 'ok';
   }

   function install() {
      if (typeof radiant === 'undefined' || !radiant._tracerMap) { return 'radiant._tracerMap missing'; }
      var tracer = null, trace = null;
      for (var uri in radiant._tracerMap) {
         if (!radiant._tracerMap.hasOwnProperty(uri)) { continue; }
         var t = radiant._tracerMap[uri];
         if (t && t._traces && t._traces.length) { tracer = t; trace = t._traces[0]; break; }
      }
      if (!tracer || !trace) { return null; }   // not yet: caller retries
      var TracerProto = Object.getPrototypeOf(tracer);
      var TraceProto = Object.getPrototypeOf(trace);
      if (TracerProto._aoc_v572 || TraceProto._aoc_v572) { return 'already patched'; }
      if (typeof TracerProto._protectTraceList !== 'function' || !tokensInOrder(normalise(TracerProto._protectTraceList.toString()), PROTECT_TOKENS)) { return '_protectTraceList body drifted'; }
      if (typeof TraceProto.init !== 'function' || !tokensInOrder(normalise(TraceProto.init.toString()), INIT_TOKENS)) { return 'Trace.init body drifted'; }
      var kinds = ['progress', 'done', 'fail', 'always'];
      for (var k = 0; k < kinds.length; k++) {
         var fn = TraceProto[kinds[k]];
         if (typeof fn !== 'function' || !tokensInOrder(normalise(fn.toString()), registrarTokens(kinds[k]))) { return 'Trace.' + kinds[k] + ' body drifted'; }
      }
      // All guards passed: install every seam together.
      TracerProto._aoc_v572_original = TracerProto._protectTraceList;
      TracerProto._protectTraceList = protectTraceListFixed;
      TracerProto._aoc_v572 = true;
      TraceProto._aoc_v572_original = { init: TraceProto.init };
      TraceProto.init = function () {
         var r = TraceProto._aoc_v572_original.init.apply(this, arguments);
         wrapVerbs(this);
         return r;
      };
      kinds.forEach(function (kind) {
         TraceProto._aoc_v572_original[kind] = TraceProto[kind];
         TraceProto[kind] = function (cb) {
            this._deferred[kind](isolate(this, kind, cb));
            return this;
         };
      });
      TraceProto._aoc_v572 = true;
      // Traces alive before install: their Deferreds get the verb layer once.
      for (var u in radiant._tracerMap) {
         if (!radiant._tracerMap.hasOwnProperty(u)) { continue; }
         var tr = radiant._tracerMap[u];
         var list = (tr && tr._traces) || [];
         for (var i = 0; i < list.length; i++) { if (wrapVerbs(list[i])) { state.swept++; } }
      }
      return 'ok';
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (o) {
         if (o['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v572_fix').done(function (c) {
            if (c['mods.aoc.v572_fix'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v572_fix=false)'); return; }
            var tries = 0;
            function tick() {
               tries++;
               var r = null;
               try { r = install(); } catch (e) { r = 'install threw: ' + e; }
               if (r === null) {
                  if (tries < 120) { setTimeout(tick, 1000); return; }
                  r = 'no live tracer with a trace within 120 s';
               }
               if (r !== 'ok') { state.skipped = r; jslog(TAG + ' SKIPPED (' + r + ')'); return; }
               state.installed = true;
               var replies;
               try { replies = protectReplies(); } catch (e2) { replies = 'threw: ' + e2; }
               jslog(TAG + ' INSTALLED (trace subscriber faults isolated at the callback and trace layers, swept=' + state.swept + '; _protectTraceList recovers in finally; server replies: ' + replies + '; client-local)');
            }
            tick();
         }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
      }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
   }
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9ed4a26 */
