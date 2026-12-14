(window._aocUiEntries = window._aocUiEntries || []).push('v178_census');
// V-178 read-only census, page half (gate mods.aoc.v178_census, default off; diagnostics only, changes nothing). The
// server half is aoc/patches/v178_census.lua under the same gate.
//
// ACE's root asks for the whole merchant catalogue on every page's stonehearthReady (stonehearth_ace.js:403-407) and
// stores the answer as stonehearth_ace._mercantile_data. This file wraps nothing: it registers with the page-generation
// coordinator (ui_page_gate.js) so its own stonehearthReady handler is in place before the root view triggers the
// event (root_view.js:236-239); jQuery runs ACE's handler (registered at ACE's script load) first, so the RPC is
// already in flight when this one starts. It records, once per page:
//   - ready -> first requestAnimationFrame (first visible frame after ready; everything the page does then counts),
//   - ready -> the first frame at which the catalogue is present, that frame's interval (it contains the bridge's
//     parse and ACE's callback) and the largest frame interval of the window,
//   - after the window closes (never inside it): canonical full and first-party projection byte counts and djb2
//     digests of the RECEIVED object (the same canonical form as the server half: sorted keys, integers plain, other
//     numbers toFixed(6), null/undefined members omitted, empty arrays as {}), and a JSON stringify/parse proxy of the
//     bridge's decode cost (the same V8 parser over a comparable string; not the bridge's own call).
// Readable via cef_eval as window._aocV178; one V178UI row per page through the browser_log bridge. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v178_census';
   var DEADLINE_MS = 30000;
   var TAIL_FRAMES = 3;
   var MAX_GAPS = 600;
   var s = {
      installed: 0, skipped: null, ready_seen: 0, data_at_ready: 0, first_raf_ms: -1, arrival_ms: -1, arrival_frames: -1,
      arrival_gap_ms: -1, max_gap_ms: 0, frames: 0, timed_out: 0, done: 0, measured: 0, errors: 0, last_error: '',
      full_bytes: -1, proj_bytes: -1, categories_bytes: -1, full_digest: '', proj_digest: '', merchants: -1, exclusives: -1,
      with_shop_info: -1, categories: -1, stringify_ms: -1, parse_ms: -1
   };
   window._aocV178 = s;
   var st = { t_ready: 0, last: 0, raf: null, deadline: null, tail: -1, handler: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function now() { return (window.performance && typeof performance.now === 'function') ? performance.now() : Date.now(); }
   function fail(where, e) { s.errors++; s.last_error = where + ': ' + String(e && e.message || e); }
   function valid(d) {
      return !!(d && typeof d === 'object' && d.merchants && typeof d.merchants === 'object' && d.categories && typeof d.categories === 'object');
   }
   function data() { return window.stonehearth_ace && stonehearth_ace._mercantile_data; }

   // ---- canonical form (mirror of aoc/patches/v178_census.lua) --------------------------------------------------
   function esc(str) {
      return str.replace(/[\u0000-\u001f\u007f"\\]/g, function (ch) {
         if (ch === '"') { return '\\"'; }
         if (ch === '\\') { return '\\\\'; }
         return '\\u' + ('0000' + ch.charCodeAt(0).toString(16)).slice(-4);
      });
   }
   function canon(v, depth) {
      if (v === null || v === undefined) { return 'null'; }
      var t = typeof v;
      if (t === 'boolean') { return v ? 'true' : 'false'; }
      if (t === 'number') {
         if (v === Math.floor(v) && v > -1e15 && v < 1e15) { return String(v === 0 ? 0 : v); }
         return v.toFixed(6);
      }
      if (t === 'string') { return '"' + esc(v) + '"'; }
      if (t === 'object') {
         if (depth > 31) { throw new Error('canonical depth exceeded'); }
         var parts = [], i;
         if (Object.prototype.toString.call(v) === '[object Array]' && v.length > 0) {
            for (i = 0; i < v.length; i++) { parts.push(canon(v[i], depth + 1)); }
            return '[' + parts.join(',') + ']';
         }
         var keys = Object.keys(v).sort();
         for (i = 0; i < keys.length; i++) {
            var x = v[keys[i]];
            if (x === null || x === undefined) { continue; }
            parts.push('"' + esc(keys[i]) + '":' + canon(x, depth + 1));
         }
         return '{' + parts.join(',') + '}';
      }
      return '"<' + t + '>"';
   }
   function utf8(str) { return unescape(encodeURIComponent(str)); }
   function digest(bytes) {
      var h = 5381;
      for (var i = 0; i < bytes.length; i++) { h = (h * 33 + bytes.charCodeAt(i)) % 4294967296; }
      return ('00000000' + h.toString(16)).slice(-8);
   }
   function project(d) {
      var pm = {};
      var keys = Object.keys(d.merchants);
      for (var i = 0; i < keys.length; i++) {
         var m = d.merchants[keys[i]] || {};
         var p = {};
         if (m.category !== undefined) { p.category = m.category; }
         if (m.is_exclusive !== undefined) { p.is_exclusive = m.is_exclusive; }
         if (m.min_city_tier !== undefined) { p.min_city_tier = m.min_city_tier; }
         if (m.required_stall !== undefined) { p.required_stall = m.required_stall; }
         if (m.shop_info && typeof m.shop_info === 'object') { p.shop_info = { name: m.shop_info.name }; }
         pm[keys[i]] = p;
      }
      return { categories: d.categories, merchants: pm };
   }
   function measure(d) {
      var full = utf8(canon({ categories: d.categories, merchants: d.merchants }, 0));
      var proj = utf8(canon(project(d), 0));
      s.full_bytes = full.length;
      s.proj_bytes = proj.length;
      s.categories_bytes = utf8(canon(d.categories, 0)).length;
      s.full_digest = digest(full);
      s.proj_digest = digest(proj);
      var keys = Object.keys(d.merchants), ex = 0, shop = 0;
      for (var i = 0; i < keys.length; i++) {
         var m = d.merchants[keys[i]] || {};
         if (m.is_exclusive) { ex++; }
         if (m.shop_info && typeof m.shop_info === 'object') { shop++; }
      }
      s.merchants = keys.length;
      s.exclusives = ex;
      s.with_shop_info = shop;
      s.categories = Object.keys(d.categories).length;
      var t0 = now();
      var str = JSON.stringify(d);
      var t1 = now();
      JSON.parse(str);
      s.parse_ms = Math.round((now() - t1) * 1000) / 1000;
      s.stringify_ms = Math.round((t1 - t0) * 1000) / 1000;
      s.measured = 1;
   }
   s.canon = canon;
   s.digest = function (str) { return digest(utf8(str)); };
   s.project = project;

   function row() {
      jslog('V178UI ready=' + s.ready_seen + ' data_at_ready=' + s.data_at_ready + ' first_raf_ms=' + s.first_raf_ms +
         ' arrival_ms=' + s.arrival_ms + ' arrival_frames=' + s.arrival_frames + ' arrival_gap_ms=' + s.arrival_gap_ms +
         ' max_gap_ms=' + s.max_gap_ms + ' frames=' + s.frames + ' timed_out=' + s.timed_out + ' full_bytes=' + s.full_bytes +
         ' proj_bytes=' + s.proj_bytes + ' categories_bytes=' + s.categories_bytes + ' full_digest=' + s.full_digest +
         ' proj_digest=' + s.proj_digest + ' merchants=' + s.merchants + ' exclusives=' + s.exclusives +
         ' with_shop_info=' + s.with_shop_info + ' categories=' + s.categories + ' stringify_ms=' + s.stringify_ms +
         ' parse_ms=' + s.parse_ms + ' errors=' + s.errors);
   }
   s.row = row;

   function stop() {
      if (st.raf !== null) { try { cancelAnimationFrame(st.raf); } catch (e) { } st.raf = null; }
      if (st.deadline !== null) { clearTimeout(st.deadline); st.deadline = null; }
   }
   function finish() {
      if (s.done) { return; }
      s.done = 1;
      stop();
      // measured outside the observed frames
      setTimeout(function () {
         try { var d = data(); if (valid(d)) { measure(d); } } catch (e) { fail('measure', e); }
         row();
      }, 0);
   }
   function frame() {
      st.raf = null;
      try {
         var t = now();
         s.frames++;
         var gap = t - st.last;
         st.last = t;
         if (s.frames === 1) { s.first_raf_ms = Math.round((t - st.t_ready) * 1000) / 1000; }
         if (gap > s.max_gap_ms) { s.max_gap_ms = Math.round(gap * 1000) / 1000; }
         if (s.arrival_ms < 0 && valid(data())) {
            s.arrival_ms = Math.round((t - st.t_ready) * 1000) / 1000;
            s.arrival_frames = s.frames;
            s.arrival_gap_ms = Math.round(gap * 1000) / 1000;
            st.tail = TAIL_FRAMES;
         } else if (st.tail > 0) {
            st.tail--;
         }
         if (st.tail === 0 || s.frames >= MAX_GAPS) { finish(); return; }
      } catch (e) { fail('frame', e); finish(); return; }
      st.raf = requestAnimationFrame(frame);
   }
   function onReady() {
      if (s.ready_seen > 0) { s.ready_seen++; return; }
      s.ready_seen = 1;
      try {
         st.t_ready = now();
         st.last = st.t_ready;
         s.data_at_ready = valid(data()) ? 1 : 0;
         st.deadline = setTimeout(function () { st.deadline = null; s.timed_out = 1; finish(); }, DEADLINE_MS);
         st.raf = requestAnimationFrame(frame);
      } catch (e) { fail('ready', e); }
   }

   // ---- coordinator registration --------------------------------------------------------------------------------
   function preflight() {
      if (!window.stonehearth_ace) { return 'stonehearth_ace missing'; }
      if (typeof $ !== 'function' || typeof requestAnimationFrame !== 'function') { return 'jQuery or requestAnimationFrame missing'; }
      return true;
   }
   function install() {
      // never throws: a throw here would roll back the coordinator's whole package
      try {
         st.handler = onReady;
         $(document).on('stonehearthReady', st.handler);
         s.installed = 1;
         jslog(TAG + ' INSTALLED (read-only page half: ready->first frame, ready->catalogue frame and its interval, canonical full/projection bytes and digests of the received catalogue; wraps nothing)');
      } catch (e) { fail('install', e); }
   }
   function uninstall() {
      stop();
      try { if (st.handler) { $(document).off('stonehearthReady', st.handler); } } catch (e) { }
      st.handler = null;
      s.installed = 0;
   }
   function skipped(why) {
      s.skipped = why;
      if (why !== 'gate_off') { jslog(TAG + ' SKIPPED (' + why + ')'); }
   }
   try { window.addEventListener('unload', stop); } catch (e) { }
   var gate = window._aocPageGate;
   if (!gate || typeof gate.register !== 'function') {
      s.skipped = 'no_page_gate';
      return;
   }
   var reg = gate.register({ name: 'v178_census', gate: 'mods.aoc.v178_census', default_on: false, preflight: preflight,
                             install: install, uninstall: uninstall, skipped: skipped });
   if (!reg.accepted) { s.skipped = 'gate_refused:' + reg.why; }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3005c8a8 */
