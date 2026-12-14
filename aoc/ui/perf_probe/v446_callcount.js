(window._aocUiEntries = window._aocUiEntries || []).push('v446_callcount');
// V-446 diagnostic (G-1112 GO; default off, mods.aoc.v446_callcount=true, harness only): counts the page's radiant.call
// traffic -- every UI RPC crosses threads as a JSON copy inside the browser request job -- by caller (an AOC script vs
// stock/ACE, read from the call's stack) and by the endpoint's namespace only. No arguments or payloads are read or
// logged, no timer is added and nothing polls; the original context, arguments and return value pass through untouched.
// A cell reads and resets the counts through window._aocV446Calls; uninstall() restores radiant.call if it is still ours,
// otherwise (another wrapper was installed on top later) it disarms ours into a plain pass-through.
(function () {
   var GATE = 'mods.aoc.v446_callcount';
   var C = { total: 0, aoc: 0, stock: 0, byNs: {}, byAocScript: {}, skippedWrappers: {}, since: 0 };
   var disarmed = false;
   function bucketOf() {
      var st = '';
      try { st = String(new Error().stack || ''); } catch (e) { st = ''; }
      var lines = st.split('\n');
      // Frame 0 is Error, then this file. Any wrapper later assigned to radiant.call runs ABOVE ours and shows up as a
      // frame V8 names `radiant.call`; it passes the call through, so it is skipped (and booked) and the caller is the
      // first frame below the wrappers.
      for (var i = 1; i < lines.length; i++) {
         var l = lines[i];
         if (l.indexOf('v446_callcount.js') >= 0) { continue; }
         var m = l.match(/\/(aoc\/[^\s:)]+\.js)/);
         if (/\bradiant\.call\b/.test(l)) {
            var w = m ? m[1].replace(/^.*\//, '') : 'stock';
            C.skippedWrappers[w] = (C.skippedWrappers[w] || 0) + 1;
            continue;
         }
         if (m) { return { src: 'aoc', script: m[1].replace(/^.*\//, '') }; }
         if (/\.js|\.html/.test(l)) { return { src: 'stock', script: '' }; }
      }
      return { src: 'stock', script: '' };
   }
   function install() {
      var orig = radiant.call;
      if (typeof orig !== 'function' || orig._aocV446Count) { return; }
      var wrapped = function (fn) {
         if (disarmed) { return orig.apply(this, arguments); }
         try {
            var b = bucketOf();
            var ns = (typeof fn === 'string' && fn.indexOf(':') > 0) ? fn.substring(0, fn.indexOf(':')) : '?';
            C.total++;
            C[b.src]++;
            C.byNs[b.src + ':' + ns] = (C.byNs[b.src + ':' + ns] || 0) + 1;
            if (b.script) { C.byAocScript[b.script] = (C.byAocScript[b.script] || 0) + 1; }
         } catch (e) { /* counting never affects the call */ }
         return orig.apply(this, arguments);
      };
      wrapped._aocV446Count = true;
      radiant.call = wrapped;
      C.since = Date.now();
      window._aocV446Calls = {
         read: function () { return JSON.parse(JSON.stringify({ total: C.total, aoc: C.aoc, stock: C.stock, byNs: C.byNs, byAocScript: C.byAocScript, skippedWrappers: C.skippedWrappers, ms: Date.now() - C.since })); },
         reset: function () { C.total = 0; C.aoc = 0; C.stock = 0; C.byNs = {}; C.byAocScript = {}; C.skippedWrappers = {}; C.since = Date.now(); return true; },
         // A foreign wrapper on top keeps a reference to ours, so ours is never unlinked under it: it is disarmed instead.
         uninstall: function () { if (radiant.call === wrapped) { radiant.call = orig; return true; } disarmed = true; return 'disarmed'; }
      };
      try { orig('radiant:browser_log', '[aoc] v446_callcount armed (diagnostic, counts radiant.call by caller and namespace)'); } catch (e) { }
   }
   function ask() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(ask, 250); return; }
      (window._aocConfig || radiant).call('radiant:get_config', GATE)
         .done(function (o) { if (o && o[GATE] === true) { install(); } })
         .fail(function () { });
   }
   ask();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 122c2451 */
