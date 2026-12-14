(window._aocUiEntries = window._aocUiEntries || []).push('v885_trace_replay');
// V-885 (gate mods.aoc.v885_fix, default on, kill switch mods.aoc.v885_fix=false; client page only, no save state;
// Codex G-1227 SP06-H1, Alviun 2026-10-30 "allt som går att göra ifrån codex"). radiant's Tracer.addTrace
// (js/radiant/object.js:67-83) replays the tracer's last progress to a new trace on a 0 ms timer. When a real progress
// arrives before that timer, the broadcast (:38-47) hands the new trace B and the timer then hands it the same B again;
// RadiantTrace._expand_uri builds a second expanded object for the same snapshot.
//
// Fix: Tracer.prototype.addTrace (normalized body pinned, FNV-1a 32 + length) becomes a replica that, from the add to
// the replay, records which progress objects the trace's own Deferred is handed, and skips only that pending replay
// when the trace has already been handed exactly the tracer's current progress object. A trace with nothing delivered
// (the idle warm case) still gets the replay; jQuery's progress memory hands a callback registered later the last
// value either way. Every real broadcast, resolve, reject and repeated event is unchanged; a trace added during a
// broadcast is not handed that broadcast (the iteration length is captured) and still gets its replay. The prototype
// is reached through the first live tracer in radiant._tracerMap, as V-572 does. One bounded `V885 DELIVERED #1` the
// first time a natural duplicate replay was skipped; cell traffic (window._aocV885.cell_active) is booked separately.
// ES5.
(function () {
   var TAG = '[aoc] PATCH v885_fix';
   var counters = { install_state: 'none', installed: 0, adds: 0, replays: 0, skipped: 0, cell_skipped: 0, faults: 0, delivered: 0 };
   var api = window._aocV885 = { counters: counters, cell_active: false, pin: null };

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
      if (typeof fn !== 'function') { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   var PIN = '077c8002/494';   // radiant js/radiant/object.js Tracer.addTrace :67-83
   api.pin = PIN;
   api.signatureOf = signatureOf;

   // records the progress objects handed to this trace's Deferred until stop(); owner-exact unwrap
   function watch(trace) {
      var rec = { last: undefined, live: true };
      var d = trace._deferred;
      if (!d || typeof d.notify !== 'function') { return { stop: function () { return rec; } }; }
      var inner = d.notify;
      var wrapper = function (data) {
         if (rec.live) { rec.last = data; }
         return inner.apply(this, arguments);
      };
      d.notify = wrapper;
      return { stop: function () {
         rec.live = false;
         if (d.notify === wrapper) { d.notify = inner; }   // a later wrapper on top keeps ours as an inert pass-through
         return rec;
      } };
   }

   // the replica of object.js:67-83
   var REPLICA = function (trace) {
      counters.adds++;
      this._traces.push(trace);
      if (this._result) {
         trace._deferred.resolve(this._result);
      } else if (this._error) {
         trace._deferred.reject(this._error);
      } else if (this._progress) {
         // Must do this async, since the progress calls aren't saved, and the callback may not be registered yet.
         var self = this;
         var w = null;
         try { w = watch(trace); } catch (e) { counters.faults++; }
         setTimeout(function () {
            var rec = null;
            try { rec = w && w.stop(); } catch (e2) { counters.faults++; }
            if (self._traces.indexOf(trace) >= 0 && trace._deferred) {  // Haven't removed it yet.
               if (rec && rec.last !== undefined && rec.last === self._progress) {
                  if (api.cell_active === true) {
                     counters.cell_skipped++;
                  } else {
                     counters.skipped++;
                     if (counters.delivered === 0) {
                        counters.delivered = 1;
                        jslog('[aoc] V885 DELIVERED #1 a new trace already had the tracer\'s latest update; its replay of the same update was skipped (' + String(self._uri) + ')');
                     }
                  }
                  return;
               }
               counters.replays++;
               trace._deferred.notify(self._progress);
            }
         }, 0);
      }
      return trace;
   };
   api.replica = REPLICA;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (typeof radiant === 'undefined' || !radiant._tracerMap) { return null; }
      var tracer = null;
      for (var uri in radiant._tracerMap) {
         if (!Object.prototype.hasOwnProperty.call(radiant._tracerMap, uri)) { continue; }
         var t = radiant._tracerMap[uri];
         if (t && t._traces) { tracer = t; break; }
      }
      if (!tracer) { return null; }   // not yet: the caller retries
      var P = Object.getPrototypeOf(tracer);
      if (P.addTrace === REPLICA) { return skip('already applied', 'installed'); }
      if (signatureOf(P.addTrace) !== PIN) { return skip('Tracer.addTrace body differs: read ' + signatureOf(P.addTrace)); }
      var d = Object.getOwnPropertyDescriptor(P, 'addTrace');
      if (!d || !Object.prototype.hasOwnProperty.call(d, 'value') || d.writable !== true) { return skip('Tracer.addTrace is not a plain writable prototype slot'); }
      var live = P.addTrace;
      try {
         P.addTrace = REPLICA;
         if (Object.getPrototypeOf(tracer).addTrace !== REPLICA) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P.addTrace === REPLICA) { P.addTrace = live; } } catch (e2) {}
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a new trace skips its replay of an update it already received; Tracer.addTrace ' + PIN
         + ' replaced by its replica; default on, kill switch mods.aoc.v885_fix=false)');
      return true;
   }
   api.install = install;

   var tries = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
         var cfg = (o && o['mods.aoc']) || {};
         if (cfg.patches_enabled === false) { skip('patches_enabled=false'); return; }
         if (cfg.v885_fix === false) { skip('kill switch mods.aoc.v885_fix=false'); return; }
         (function tick() {
            tries++;
            var r = null;
            try { r = install(); } catch (e) { r = skip('install fault: ' + errText(e)); }
            if (r === null) {
               if (tries < 120) { setTimeout(tick, 1000); return; }
               skip('no live tracer within 120 s');
            }
         })();
      }).fail(function () { skip('configuration request failed -- fail-closed'); });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ec8fe852 */
