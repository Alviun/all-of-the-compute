(window._aocUiEntries = window._aocUiEntries || []).push('v1047_census');

// V-1047 census (gate mods.aoc.v1047_census, default off; diagnostics only, changes nothing): in which order the
// children of a traced array answer in this UI. RadiantTrace._expand_array_properties (radiant/js/radiant/trace.js
// :220-282) counts every child answer as one finished slot, so a child that answers twice before a sibling's first
// answer makes the array publish without that sibling. Booked per array expansion, with pass-through wrappers on the
// dispatcher and the array body (the technique of v530_census.js: a dispatcher call entered at the array body's own
// depth is one of its direct children): answers before the array's first publish, repeats among them, and at the
// publish how many children had not answered yet; answers after the publish separately. A progress callback added to
// each child's own deferred before the body adds its own, and one on the array's deferred: nothing is replaced.
// Readable via cef_eval as window._aocV1047; window._aocV1047.row() writes one summary row to the game log.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1047_census';
   var c = { arrays: 0, children: 0, published: 0, answers_before: 0, repeats_before: 0, incomplete: 0, missing: 0,
      max_missing: 0, widest: 0, widest_incomplete: 0, late: 0, empty: 0, falsy: 0, errors: 0, installed: false };
   window._aocV1047 = c;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   c.row = function () {
      jslog('V1047CENSUS arrays=' + c.arrays + ' published=' + c.published + ' children=' + c.children + ' widest=' + c.widest +
         ' answers_before=' + c.answers_before + ' repeats_before=' + c.repeats_before + ' incomplete=' + c.incomplete +
         ' missing=' + c.missing + ' max_missing=' + c.max_missing + ' widest_incomplete=' + c.widest_incomplete +
         ' late=' + c.late + ' empty=' + c.empty + ' falsy=' + c.falsy + ' errors=' + c.errors);
      return c;
   };

   function install() {
      if (typeof RadiantTrace === 'undefined' || !RadiantTrace || !RadiantTrace.prototype) {
         jslog(TAG + ' SKIPPED (RadiantTrace missing)');
         return;
      }
      var proto = RadiantTrace.prototype;
      if (proto._sperf_v1047_census) { jslog(TAG + ' SKIPPED (already installed)'); return; }
      var dispatch = proto._expand_object, arrBody = proto._expand_array_properties;
      if (typeof dispatch !== 'function' || typeof arrBody !== 'function') {
         jslog(TAG + ' SKIPPED (expansion methods missing)');
         return;
      }
      var stack = [], depth = 0;

      function watchChild(frame, deferred) {
         var slot = frame.next++;
         deferred.progress(function () {
            try {
               if (frame.published) { c.late++; return; }
               c.answers_before++;
               if (frame.answered[slot]) { c.repeats_before++; } else { frame.answered[slot] = true; frame.distinct++; }
            } catch (e) { c.errors++; }
         });
      }

      proto._sperf_v1047_census = true;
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
            try { if (r && r[0] && typeof r[0].progress === 'function') { watchChild(top, r[0]); } } catch (e) { c.errors++; }
         }
         return r;
      };
      proto._expand_array_properties = function (arr) {
         var frame = { depth: depth, next: 0, answered: {}, distinct: 0, published: false, width: 0 };
         try {
            for (var i = 0; i < arr.length; i++) { if (arr[i]) { frame.width++; } else { c.falsy++; } }
            c.arrays++;
            c.children += frame.width;
            if (frame.width > c.widest) { c.widest = frame.width; }
            if (arr.length === 0) { c.empty++; }
         } catch (e) { c.errors++; }
         stack.push(frame);
         var r;
         try {
            r = arrBody.apply(this, arguments);
         } finally {
            stack.pop();
         }
         try {
            if (r && r[0] && typeof r[0].progress === 'function') {
               r[0].progress(function () {
                  try {
                     if (frame.published) { return; }
                     frame.published = true;
                     c.published++;
                     var missing = frame.width - frame.distinct;
                     if (missing > 0) {
                        c.incomplete++;
                        c.missing += missing;
                        if (missing > c.max_missing) { c.max_missing = missing; }
                        if (frame.width > c.widest_incomplete) { c.widest_incomplete = frame.width; }
                     }
                  } catch (e) { c.errors++; }
               });
            }
         } catch (e2) { c.errors++; }
         return r;
      };
      c.installed = true;
      jslog(TAG + ' INSTALLED (answer order of traced array children: repeats before the first publish and incomplete publishes; pass-through, diagnostics only)');
   }
   c.install = install;

   try {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1047_census').done(function (o) {
         if (o && o['mods.aoc.v1047_census'] === true) { install(); }
      });
   } catch (e) { }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9320ca77 */
