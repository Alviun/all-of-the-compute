(window._aocUiEntries = window._aocUiEntries || []).push('v488_pipeline_identity');
// V-488 identity leg (G-967: an override-aware read of what the Selected stage uses). The engine's http://radiant
// handler serves override-resolved files (batch294: the HQ pipeline came back byte-equal to stock). The page reads every
// pinned file and sends one verdict (length + djb2 per file) to the client guard, which compares it with its pins; a
// failed or different read keeps the Selected stage on. V-901: it reads again for every newer guard generation the client
// publishes (a runtime manifest after the first read). Off with mods.aoc.v488_fix=false or the AOC master off; ES5 for Chromium 55.
(function () {
   'use strict';
   var FILES = ['stonehearth/data/horde/pipelines/forward_postprocess.pipeline.xml', 'stonehearth/data/horde/shaders/tjunctionfix.shader',
      'stonehearth/data/horde/shaders/voxel/flat_color.shader', 'stonehearth/data/horde/shaders/voxel/selected_screenspace.shader',
      'stonehearth/data/horde/states/voxel/blend.state', 'stonehearth/data/horde/states/voxel/replace.state',
      'stonehearth/data/horde/states/voxel/replace_nodepth.state', 'stonehearth/data/horde/states/voxel/add.state',
      'stonehearth/data/horde/materials/selectable.material.json', 'stonehearth/data/horde/materials/selected.material.json'];

   function djb2(t) { var h = 5381; for (var i = 0; i < t.length; i++) { h = ((h * 33) + t.charCodeAt(i)) >>> 0; } return ('00000000' + h.toString(16)).slice(-8); }

   // one verdict for all pinned files; any failed read is sent as such and keeps the Selected stage on. The token and
   // generation are fetched BEFORE the read and travel with the verdict, so a read started before a generation change
   // is discarded by the guard (G-971).
   function read(req, after) {
      var files = {}, left = FILES.length;
      function finish() { if (after) { after(); } }
      function done() {
         if (--left !== 0) { return; }
         try { radiant.call('aoc:v488_page_verdict', { token: req.token, gen: req.gen, files: files }).always(finish); } catch (e) { finish(); }
      }
      FILES.forEach(function (p) {
         try {
            var x = new XMLHttpRequest();
            x.open('GET', 'http://radiant/' + p, true);
            x.onreadystatechange = function () {
               if (x.readyState !== 4) { return; }
               var t = x.responseText || '';
               files[p] = (x.status === 200 || x.status === 0) && t.length ? { length: t.length, djb2: djb2(t) } : { length: -1, djb2: 'status ' + x.status };
               done();
            };
            x.send();
         } catch (e) { files[p] = { length: -1, djb2: 'exception' }; done(); }
      });
   }

   // V-901 (mods.aoc.v901_fix, default on): one read at a time; every newer generation the client publishes asks for a
   // new token and reads again (the latest one wins, older ones merge); a failed token request retries three times.
   var R = { busy: false, readGen: -1, want: -1, tries: 0 };
   function request() {
      R.busy = true;
      radiant.call('aoc:v488_page_token').done(function (req) {
         if (!req || !req.token) { retry(); return; }
         R.tries = 0;
         R.readGen = typeof req.gen === 'number' ? req.gen : R.readGen;
         read(req, function () { R.busy = false; if (R.want > R.readGen) { request(); } });
      }).fail(retry);
   }
   function retry() {
      R.busy = false;
      if (++R.tries > 3) { return; }
      setTimeout(function () { if (!R.busy) { request(); } }, 1000 * R.tries);
   }
   function onGeneration(d) {
      var g = (d && typeof d.gen === 'number') ? d.gen : -1;
      if (g > R.want) { R.want = g; }
      if (!R.busy && R.want > R.readGen) { request(); }
   }
   window._aocV901 = R;
   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         // the AOC master first (an explicit false or an unreadable answer reads nothing), then the module's kill switch
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (m) {
            if (!m || typeof m !== 'object' || m['mods.aoc.patches_enabled'] === false) { return; }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v488_fix').done(function (o) {
               // default on (G-972); only the kill switch false reads nothing
               if (!(o && typeof o === 'object' && o['mods.aoc.v488_fix'] !== false)) { return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v901_fix').done(function (q) {
                  if (q && typeof q === 'object' && q['mods.aoc.v901_fix'] === false) {
                     radiant.call('aoc:v488_page_token').done(function (req) { if (req && req.token) { read(req); } });
                     return;
                  }
                  request();
                  radiant.call('aoc:v488_page_generation').done(function (g) {
                     if (g && g.tracker) { R.trace = radiant.trace(g.tracker).progress(onGeneration); }
                  });
               });
            });
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f1706d42 */
