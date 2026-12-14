(window._aocUiEntries = window._aocUiEntries || []).push('engine_probe');
// Optional probes for native trace, spatial-cache, and memory statistics.
// Record each response shape before interpreting it, and disable a route after
// failure. Sampling is bounded to limit observer cost. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] ENGINEPROBE';
   var TOP_N = 12;

   var ROUTES = [
      { key: 'trace', route: 'radiant:dump_trace_stats' },
      { key: 'cache', route: 'radiant:dump_cache_stats' },
      { key: 'mem',   route: 'radiant:dump_memory_stats' }
   ];

   // Sample times within the 300-second benchmark window.
   var SAMPLES = [45000, 165000, 285000];

   var baseline = {};   // key -> first successful flattened sample
   var dead = {};       // key -> route failed; never call it again
   var seen = {};       // key -> response shape already logged

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Flatten an unknown nested response into numeric path values.
   function flatten(obj, prefix, out, depth) {
      if (depth > 4 || obj === null || obj === undefined) {
         return out;
      }
      if (typeof obj === 'number') {
         out[prefix || '(rot)'] = obj;
         return out;
      }
      if (typeof obj === 'string') {
         var n = parseFloat(obj);
         if (!isNaN(n) && isFinite(n)) { out[prefix || '(rot)'] = n; }
         return out;
      }
      if (typeof obj !== 'object') {
         return out;
      }
      for (var k in obj) {
         if (!obj.hasOwnProperty(k)) { continue; }
         var p = prefix ? (prefix + '.' + k) : k;
         flatten(obj[k], p, out, depth + 1);
      }
      return out;
   }

   function total(map) {
      var s = 0;
      for (var k in map) { if (map.hasOwnProperty(k)) { s += map[k]; } }
      return s;
   }

   function count(map) {
      var n = 0;
      for (var k in map) { if (map.hasOwnProperty(k)) { n++; } }
      return n;
   }

   // Format the largest values compactly.
   function topList(map, n) {
      var arr = [];
      for (var k in map) { if (map.hasOwnProperty(k)) { arr.push([k, map[k]]); } }
      arr.sort(function (a, b) { return b[1] - a[1]; });
      var parts = [];
      for (var i = 0; i < arr.length && i < n; i++) {
         parts.push(arr[i][0] + '=' + arr[i][1]);
      }
      return parts.join(' ');
   }

   // Report fields that grew from the first successful sample.
   function growth(base, now, n) {
      var arr = [];
      for (var k in now) {
         if (!now.hasOwnProperty(k)) { continue; }
         var b = base.hasOwnProperty(k) ? base[k] : 0;
         var d = now[k] - b;
         if (d > 0) { arr.push([k, d, b, now[k]]); }
      }
      arr.sort(function (a, b) { return b[1] - a[1]; });
      var parts = [];
      for (var i = 0; i < arr.length && i < n; i++) {
         parts.push(arr[i][0] + ' +' + arr[i][1] + ' (' + arr[i][2] + '->' + arr[i][3] + ')');
      }
      return { list: parts.join(' | '), grown: arr.length };
   }

   function sampleOne(spec, label) {
      if (dead[spec.key]) {
         return;
      }
      var call;
      try {
         call = radiant.call(spec.route);
      } catch (e) {
         dead[spec.key] = true;
         jslog(TAG + ' ' + spec.key + ' DISABLED (call failed: ' + e + ')');
         return;
      }
      if (!call || !call.done) {
         dead[spec.key] = true;
         jslog(TAG + ' ' + spec.key + ' DISABLED (no Deferred returned)');
         return;
      }
      call.done(function (data) {
         try {
            var flat = flatten(data, '', {}, 0);
            var n = count(flat);

            if (!seen[spec.key]) {
               seen[spec.key] = true;
               // Log each route's response shape once before using its data.
               var rootKeys = [];
               if (data && typeof data === 'object') {
                  for (var rk in data) {
                     if (data.hasOwnProperty(rk)) { rootKeys.push(rk); }
                  }
               }
               jslog(TAG + ' SHAPE ' + spec.key + ' root_keys=[' + rootKeys.join(',') +
                     '] platta_talfalt=' + n + ' typ=' + (typeof data));
            }

            if (n === 0) {
                  jslog(TAG + ' ' + label + ' ' + spec.key + ' EMPTY (response contained no numbers)');
               return;
            }

            if (!baseline[spec.key]) {
               baseline[spec.key] = flat;
                  jslog(TAG + ' ' + label + ' ' + spec.key + ' BASELINE n=' + n +
                     ' summa=' + total(flat) + ' topp: ' + topList(flat, TOP_N));
            } else {
               var g = growth(baseline[spec.key], flat, TOP_N);
               jslog(TAG + ' ' + label + ' ' + spec.key + ' n=' + n +
                     ' summa=' + total(flat) +
                     ' vaxande_falt=' + g.grown +
                     ' | ' + g.list);
            }
         } catch (inner) {
               jslog(TAG + ' ' + spec.key + ' processing error: ' + inner);
         }
      });
      if (call.fail) {
         call.fail(function (e) {
            dead[spec.key] = true;
            jslog(TAG + ' ' + spec.key + ' DISABLED (route failed: ' + e + ')');
         });
      }
   }

   function sampleAll(label) {
      for (var i = 0; i < ROUTES.length; i++) {
         // ES5 needs an IIFE to capture each loop value.
         (function (spec) {
            try { sampleOne(spec, label); } catch (e) {
               jslog(TAG + ' ' + spec.key + ' unexpected error: ' + e);
            }
         })(ROUTES[i]);
      }
   }

   function arm() {
      for (var i = 0; i < SAMPLES.length; i++) {
         (function (idx) {
            setTimeout(function () {
               sampleAll('T' + Math.round(SAMPLES[idx] / 1000) + 's');
            }, SAMPLES[idx]);
         })(i);
      }
      jslog(TAG + ' ARMED (' + SAMPLES.length + ' samples: 45s/165s/285s)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         // These native routes have caused an access violation when sampled
         // together during simulation. Keep the probe disabled by default and
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.engine_probe')
            .done(function (o) {
               var pick = o['mods.aoc.engine_probe'];
               if (!pick) {
                  jslog(TAG + ' DISABLED (default; see the safety note in this file)');
                  return;
               }
               var kept = [];
               for (var i = 0; i < ROUTES.length; i++) {
                  if (ROUTES[i].key === pick) { kept.push(ROUTES[i]); }
               }
               if (kept.length === 0) {
                  jslog(TAG + ' DISABLED (unknown route key "' + pick + '")');
                  return;
               }
               ROUTES = kept;
               jslog(TAG + ' SINGLE ROUTE: ' + pick + ' (the test run may crash)');
               arm();
            })
            .fail(function () {
            jslog(TAG + ' DISABLED (configuration could not be read)');
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d0734e57 */
