(window._aocUiEntries = window._aocUiEntries || []).push('boot_watch');
// V-765 (Start/save-load #1): a black start screen with music, which players clear with F5. The UI's readiness is
// released only by App._loadModules' `Promise.all(deferreds).then(...)` (references/stonehearth/ui/root/js/app.js:53-66).
// A template or constants request that fails rejects it; a LESS failure kills the stylesheet deferred (app.js:145-154);
// a request that never answers leaves it pending for good (native carrier: a template held under an exclusive file
// lock while the UI started was never answered, even after the lock was gone -- benchmarks/logs/v765pair_20261012_224624).
// Completing that start in place is never shown safe from here: the script deferreds and the LESS chain cannot be
// proven finished (G-1146; Resource Timing is full at this point: 150 entries, 37 of 338 scripts --
// benchmarks/logs/cells_fix_20261012_223957). So this module never touches the bootstrap. Its recovery is the
// player's own F5: one UI page reload through the stock call `radiant:reload_browser` (the engine navigates the same
// browser to the page for the current state: stonehearthd x64 0x22EB40; stock loading_screen.js:80 uses it too),
// which runs the whole stock bootstrap again.
//   stall   the shared page gate (ui_page_gate.js) is still ARMED STALL_MS after this script ran (a healthy start
//           takes ~0.2 s: benchmarks/logs/v763flow_20261012_211508 legA/legB);
//   proof   at the first moment no jQuery request is pending: constants absent (their success handlers store
//           synchronously, app.js:73-89), a template file whose templates are absent (fetched again, read only), a
//           LESS failure or a failed bootstrap request seen -- reload now. Otherwise reload once the release is still
//           missing STALL_MS + HUNG_MS after this script ran (a request still open then is hung). That deadline is the
//           poll's own and holds while the idle check waits; one decision per page, a late idle answer changes nothing;
//   cap     the reload is recorded in sessionStorage first; no record, no reload. At most one automatic reload per
//           RELOAD_WINDOW_MS; a page that stalls again inside that window is left alone and says so;
//   receipt the reloaded page books `V765 DELIVERED #1` when its own readiness is released.
// Healthy pages: one INSTALLED row, nothing else. Kill switch mods.aoc.boot_watch=false (asked only at the stall);
// master mods.aoc.patches_enabled. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH boot_watch';
   var STALL_MS = 15000;
   var HUNG_MS = 30000;
   var POLL_MS = 1000;
   var REFETCH_TIMEOUT_MS = 10000;
   var RELOAD_WINDOW_MS = 600000;
   var RECEIPT_WAIT_MS = 180000;
   var RECEIPT_POLL_MS = 500;
   var KEY = 'aoc.v765.reload';
   var BOOT_URLS = ['/stonehearth/data/constants.json', '/stonehearth/ui/data/constants.json', 'css/style.less'];
   var st = { phase: 'evaluating', seen: { less: 0, ajax: [] }, proof: null, cause: null, reloaded: 0, delivered: 0 };
   var M = { state: st, KEY: KEY };
   window._aocBootWatch = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function now() { return new Date().getTime(); }
   function readRecord() {
      try {
         var raw = window.sessionStorage.getItem(KEY);
         var r = raw ? JSON.parse(raw) : null;
         return r && typeof r.at === 'number' ? r : null;
      } catch (e) { return null; }
   }
   function writeRecord(r) {
      try {
         window.sessionStorage.setItem(KEY, JSON.stringify(r));
         var back = readRecord();
         return !!back && back.at === r.at && back.done === r.done;
      } catch (e) { return false; }
   }

   var App = window.App;

   // A page this module reloaded: its receipt once its own readiness is released (Ember's deferral count at 0).
   var record = readRecord();
   M.record = record;
   if (record && !record.done && now() - record.at >= 0 && now() - record.at < RELOAD_WINDOW_MS) {
      st.receipt = 'waiting';
      var waited = 0;
      var wait = function () {
         if (App && App._readinessDeferrals === 0) {
            record.done = 1;
            writeRecord(record);
            st.receipt = 'booked';
            st.delivered = 1;
            jslog('[aoc] V765 DELIVERED #1 the start screen came up after one automatic UI reload (cause: ' + record.cause + ')');
            return;
         }
         waited += RECEIPT_POLL_MS;
         if (waited >= RECEIPT_WAIT_MS) {
            st.receipt = 'not_up';
            jslog(TAG + ' the page reloaded for a stall (' + record.cause + ') was not up ' + RECEIPT_WAIT_MS + ' ms after it ran');
            return;
         }
         setTimeout(wait, RECEIPT_POLL_MS);
      };
      setTimeout(wait, RECEIPT_POLL_MS);
   }

   var gate = window._aocPageGate;
   if (!gate || !gate.state || gate.state.phase !== 'armed' || !App) {
      // the gate is the only proof of where the bootstrap stands; without it this module does nothing
      st.phase = 'inactive';
      jslog(TAG + ' SKIPPED (page gate not armed: ' + (gate && gate.state ? gate.state.phase : 'absent') + '; stock untouched)');
      return;
   }
   function released() {
      return gate.state.phase !== 'armed' || !!gate.state.held || !!gate.state.released;
   }

   // failures after this script ran are seen directly; earlier ones are found by the check at the stall
   try {
      window.addEventListener('error', function (ev) {
         var m = ev && ev.message ? String(ev.message) : '';
         if (m.indexOf('toCSS') >= 0) { st.seen.less++; }
      });
   } catch (e) { }
   try {
      $(document).ajaxError(function (ev, xhr, settings) {
         if (st.seen.ajax.length < 50) { st.seen.ajax.push({ url: String(settings && settings.url), status: xhr ? xhr.status : '?' }); }
      });
   } catch (e2) { }

   var t0 = now();
   var timer = setTimeout(onStall, STALL_MS);
   st.phase = 'watching';
   jslog(TAG + ' INSTALLED (watching the start; acts only if readiness is still held ' + STALL_MS + ' ms from now)');
   try { window.addEventListener('unload', function () { clearTimeout(timer); st.phase = 'unloaded'; }); } catch (e3) { }

   function ask(key, cb) {
      var d;
      try { d = (window._aocConfig || radiant).call('radiant:get_config', key); } catch (e) { cb(undefined); return; }
      if (!d || typeof d.done !== 'function') { cb(undefined); return; }
      d.done(function (o) { cb(o ? o[key] : undefined); }).fail(function () { cb(undefined); });
   }

   function onStall() {
      if (released()) { st.phase = 'not_stalled'; return; }
      st.phase = 'stalled';
      ask('mods.aoc.patches_enabled', function (master) {
         if (master === false) { st.phase = 'master_off'; jslog(TAG + ' SKIPPED (stall seen; master off; nothing changed)'); return; }
         ask('mods.aoc.boot_watch', function (own) {
            if (own === false) { st.phase = 'off'; jslog(TAG + ' SKIPPED (stall seen; kill switch mods.aoc.boot_watch=false; nothing changed)'); return; }
            st.phase = 'watching_stall';
            poll();
         });
      });
   }

   function releasedLate() {
      st.decided = 1;
      st.phase = 'released_late';
      jslog(TAG + ' the start was released on its own ' + (now() - t0) + ' ms after this script ran; nothing changed');
   }

   // One decision per page (reload, cap, no record or released). The poll owns the deadline and keeps running while
   // the idle check waits on its own requests (G-1149: a manifest request that never answers must not lose the cap);
   // an idle answer that arrives after the decision changes nothing.
   function poll() {
      if (st.decided) { return; }
      if (released()) { releasedLate(); return; }
      var elapsed = now() - t0;
      if (elapsed >= STALL_MS + HUNG_MS) {
         var pending = typeof $.active === 'number' ? $.active : '?';
         reload('no readiness ' + elapsed + ' ms after this script ran, ' + pending + ' request(s) pending' + (st.proof === null ? '' : ', idle check: ' + st.proof));
         return;
      }
      if (st.proof === null && typeof $.active === 'number' && $.active === 0) {
         st.proof = 'running';
         idleProof(function (found) {
            if (st.decided) { st.late_proof = found.length ? found.join(', ') : 'nothing absent'; return; }
            st.proof = found.length ? found.join(', ') : 'nothing absent';
            if (found.length) { reload('failed load: ' + st.proof); }
         });
      }
      setTimeout(poll, POLL_MS);
   }

   // Read only. With no jQuery request pending every template and constants request has finished; their success
   // handlers store the result synchronously, so a result still absent means its original request failed (or threw
   // while storing) and stock's Promise.all can never resolve.
   function idleProof(cb) {
      var found = [];
      if (!App.constants) { found.push('constants.json'); }
      if (!App.uiConstants) { found.push('ui constants.json'); }
      if (st.seen.less) { found.push('stylesheet (LESS error)'); }
      for (var i = 0; i < st.seen.ajax.length; i++) {
         var a = st.seen.ajax[i];
         for (var j = 0; j < BOOT_URLS.length; j++) {
            if (a.url === BOOT_URLS[j] && found.indexOf(a.url + ':' + a.status) < 0) { found.push(a.url + ':' + a.status); }
         }
      }
      var d;
      try { d = radiant.call('radiant:get_loaded_manifests'); } catch (e) { cb(found); return; }
      if (!d || typeof d.done !== 'function') { cb(found); return; }
      d.done(function (manifests) { absentTemplates(manifests, function (urls) { cb(found.concat(urls)); }); })
       .fail(function () { cb(found); });
   }

   function absentTemplates(manifests, cb) {
      var urls = [];
      $.each(manifests || {}, function (name, data) {
         if (data && data.ui && data.ui.html) { $.each(data.ui.html, function (i, u) { urls.push(u); }); }
      });
      var absent = [];
      var left = urls.length;
      if (left === 0) { cb(absent); return; }
      $.each(urls, function (i, url) {
         var settled = false;
         function settle() { if (settled) { return; } settled = true; left--; if (left === 0) { cb(absent); } }
         var guard = setTimeout(settle, REFETCH_TIMEOUT_MS);
         $.ajax({ url: url, dataType: 'text', timeout: REFETCH_TIMEOUT_MS }).done(function (response) {
            if (settled) { return; }
            var missing = 0;
            $(response).filter('script[type="text/x-handlebars"]').each(function () {
               var name = $(this).attr('data-template-name');
               if (name && !Ember.TEMPLATES[name]) { missing++; }
            });
            if (missing) { absent.push('template ' + url); }
         }).always(function () { clearTimeout(guard); settle(); });
      });
   }

   function reload(cause) {
      if (st.decided) { return; }
      if (released()) { releasedLate(); return; }
      st.decided = 1;
      st.cause = cause;
      var prev = readRecord();
      if (prev && now() - prev.at >= 0 && now() - prev.at < RELOAD_WINDOW_MS) {
         st.phase = 'capped';
         jslog(TAG + ' stall again ' + Math.round((now() - prev.at) / 1000) + ' s after an automatic UI reload (' + cause + '); nothing more is done');
         return;
      }
      if (!writeRecord({ at: now(), cause: cause, done: 0 })) {
         st.phase = 'no_record';
         jslog(TAG + ' stall (' + cause + '): session storage unavailable, so a reload could not be capped; nothing changed');
         return;
      }
      st.phase = 'reloading';
      st.reloaded = 1;
      jslog(TAG + ' stall (' + cause + '); reloading the UI page once');
      var d;
      try { d = radiant.call('radiant:reload_browser'); } catch (e) { st.phase = 'reload_failed'; jslog(TAG + ' the reload call threw: ' + e); return; }
      if (d && typeof d.fail === 'function') {
         d.fail(function (err) { st.phase = 'reload_failed'; jslog(TAG + ' the reload call failed: ' + (err && err.message ? err.message : String(err))); });
      }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2f1408d9 */
