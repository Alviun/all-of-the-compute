(window._aocUiEntries = window._aocUiEntries || []).push('v530_census');

// V-530 carrier census (gate mods.aoc.v530_census, default off; diagnostics only, changes nothing): how wide the
// sibling lists of RadiantTrace's object/array expansions really are in this UI, and how many element copies the
// stock `childTraces = childTraces.concat(elementTraces)` joins cost for them (each join copies the whole prefix).
// Pass-through wrappers on the dispatcher and the two expansion bodies: a parent pushes a frame at the current dispatch
// depth, a dispatcher call entered at that same depth is one of its direct children and books its trace-list length,
// and the parent's pop books its width and the concat work sum_i(prefix_i + len_i). A URI child's own synchronous
// progress expansion runs one dispatch level deeper and is never booked on the parent (_expand_uri is not wrapped, so
// R295's own source check is unaffected). No body replica, no Array patch, no hot-path toString. Readable via cef_eval as
// window._aocV530; `window._aocV530.row()` writes one summary row to the game log.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v530_census';
   var BUCKETS = [0, 1, 2, 20, 100, 500];   // widths 0, 1, 2-19, 20-99, 100-499, >=500
   var c = { parents: 0, children: 0, max_width: 0, copies: 0, max_copies: 0, widths: [0, 0, 0, 0, 0, 0], errors: 0,
      installed: false };
   window._aocV530 = c;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   function bucket(n) {
      var b = 0;
      for (var i = 0; i < BUCKETS.length; i++) { if (n >= BUCKETS[i]) { b = i; } }
      return b;
   }

   c.row = function () {
      jslog('V530CENSUS parents=' + c.parents + ' children=' + c.children + ' max_width=' + c.max_width +
         ' widths[0,1,2-19,20-99,100-499,500+]=' + c.widths.join('/') + ' copies=' + c.copies + ' max_copies=' + c.max_copies +
         ' errors=' + c.errors);
      return c;
   };

   function install() {
      if (typeof RadiantTrace === 'undefined' || !RadiantTrace || !RadiantTrace.prototype) {
         jslog(TAG + ' SKIPPED (RadiantTrace missing)');
         return;
      }
      var proto = RadiantTrace.prototype;
      if (proto._sperf_v530_census) { jslog(TAG + ' SKIPPED (already installed)'); return; }
      var dispatch = proto._expand_object, objBody = proto._expand_object_properties, arrBody = proto._expand_array_properties;
      if (typeof dispatch !== 'function' || typeof objBody !== 'function' || typeof arrBody !== 'function') {
         jslog(TAG + ' SKIPPED (expansion methods missing)');
         return;
      }
      var stack = [], depth = 0;

      function parent(body) {
         return function () {
            var frame = { lens: [], depth: depth };
            stack.push(frame);
            var r;
            try {
               r = body.apply(this, arguments);
            } finally {
               stack.pop();
               try {
                  var n = frame.lens.length, prefix = 0, work = 0;
                  for (var i = 0; i < n; i++) { prefix += frame.lens[i]; work += prefix; }
                  c.parents++;
                  c.children += n;
                  if (n > c.max_width) { c.max_width = n; }
                  c.widths[bucket(n)]++;
                  c.copies += work;
                  if (work > c.max_copies) { c.max_copies = work; }
               } catch (e) { c.errors++; }
            }
            return r;
         };
      }

      proto._sperf_v530_census = true;
      proto._expand_object = function () {
         var top = stack.length ? stack[stack.length - 1] : null;
         var direct = top !== null && top.depth === depth;
         depth++;
         var r;
         try {
            r = dispatch.apply(this, arguments);
         } finally {
            depth--;
         }
         if (direct) {
            try { top.lens.push(r && r[1] && typeof r[1].length === 'number' ? r[1].length : 0); } catch (e) { c.errors++; }
         }
         return r;
      };
      proto._expand_object_properties = parent(objBody);
      proto._expand_array_properties = parent(arrBody);
      c.installed = true;
      jslog(TAG + ' INSTALLED (sibling widths and concat copy work of RadiantTrace expansions; pass-through, diagnostics only)');
   }

   try {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v530_census').done(function (o) {
         if (o && o['mods.aoc.v530_census'] === true) { install(); }
      });
   } catch (e) { }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bf946671 */
