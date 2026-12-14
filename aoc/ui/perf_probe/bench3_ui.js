(window._aocUiEntries = window._aocUiEntries || []).push('bench3_ui');
// SPEC v3 UI layer (benchmarks/SPEC.md "Benchmark spec v3"): fixed-work scenarios timed in the CEF page under the rules
// of aoc/benchmark/bench3/core.lua. Gate mods.aoc.bench3 (read through radiant:get_config, fail-closed); without it the
// page only carries window._aocBench3Ui = { state, reason } and nothing else runs or logs.
//   window.aocBench3Ui.list()                    -> [{ name, group, kind, ops }] in run order
//   window.aocBench3Ui.run(name, reps, warmup)   -> { name, ok, ops, reps, us_op_med, us_op_min, us_op_p10, us_op_p90,
//                                                    mad_pct, bytes_op, fp, fp_stable, res_us, timer, rep_ms_min, gc, err }
// One run: setup -> warmup + timed reps -> teardown in one task, so no page work can interleave. A rep's time is its rep
// plus its optional cleanup; the untimed check between them returns the fingerprint, which must be identical on every
// rep. bytes_op is -1 (no allocation counter in the page). A run stops with ok=0 once it has used BUDGET_MS, so one CEF
// eval (cef_eval answers within 10 s) always carries the whole result.
// Clock: CEF 55's performance.now() advances in ~1 ms ticks with occasional 5 us offsets (the live A/A rows are integer
// milliseconds +-5 us). At READY the page spins on both clocks and logs the effective tick (res_us: the median step of the
// changes that carry the clock's net advance; jitter steps are reported as res_min_us and never mistaken for the tick).
// With a tick above EDGE_MIN_US every timed segment starts right after a tick edge and ends by spinning to the next edge;
// the reads that spin took, at a rate calibrated per run on whole ticks, place the end inside the last tick, so a rep is
// not quantized to whole ticks. A clock with a finer tick is read plainly. Every scenario does a fixed amount of work
// sized to ~40-60 ms per rep on the reference machine (DESIGN below), i.e. 40x the tick before interpolation.
// GC: the page cannot collect on demand unless CEF exposes window.gc (--js-flags=--expose-gc); then it runs untimed
// before every rep (gc=window.gc), otherwise gc=none and garbage collection stays inside reps. Inputs are built in
// setup and reusable outputs are reused, so the garbage a rep leaves is its own work's; the minimum over the reps is
// the figure least affected by collections.
// Isolation: every palette, view and list is built on a detached element (no document observer, style or layout work),
// is owned by the scenario and removed by it. While a run is active every window._aocV<id> module object with a boolean
// cell_active is raised to true and restored afterwards, and palettes/views carry the modules' own cell markers, so
// bench traffic is booked as cell traffic and never consumes a product receipt. No game window is opened.
// Item palettes: ACE's search filter is one $.throttle(500) wrapper shared by every palette on the page, so whether it
// runs inside an update depends on wall time. Bench palettes get an own no-op _updateAllItemsSearchFilter (the shared
// throttle state is never touched); ui_palette_filter and ui_palette_search run the filter's statements (ACE
// item_palette.js :389-408) explicitly and deterministically through the palette's own find and the live
// _updateItemSearchFilter. Items come from the real catalog: categories with distinct ACE ordinals (a total category
// order, so V8's unstable sort cannot permute ties), round-robin, no crop unlocks (those issue server calls). ES5.
//
// DESIGN (ops per rep and expected ms per rep from the live A/A minimum per-op costs, fast boot .. slow boot):
//   ui_json_codec      50 stringify+parse of a 250-entry payload            0.90-1.1 ms/op   ~45-55 ms
//   ui_i18n_keys       24 x 612 i18n.t                                     1.6-3.3 us/op    ~24-48 ms
//   ui_jquery_list     6 lists x 200 rows built and removed                 25-40 us/op      ~30-48 ms
//   ui_catalog_model   8 x 1000 catalog entries grouped/translated/sorted   4-7 us/op        ~32-56 ms
//   ui_palette_build   2 palettes x 300 items built and destroyed           77-93 us/op      ~46-56 ms
//   ui_palette_count   4 count-only updates x 300 items                     29-56 us/op      ~35-67 ms
//   ui_palette_full    2 x (150-item update + 300-item update)              51-62 us/op      ~46-56 ms
//   ui_palette_filter  32 filter passes                                     1.6-1.75 ms/op   ~52-56 ms
//   ui_palette_search  7 x 4 searches x 300 items                           5.8 us/op        ~49 ms
//   ui_ember_view      2 views: create, render, rerender, destroy           22-32 ms/op      ~44-65 ms
// With 5 warmup + 31 timed reps a run takes ~2-3 s (slow boot ~3.5 s) inside the 6 s budget.
(function () {
   'use strict';

   var TAG = '[aoc] BENCH3UI';
   var GATE_KEY = 'mods.aoc.bench3';
   var DEFAULT_REPS = 31;
   var DEFAULT_WARMUP = 5;
   var BUDGET_MS = 6000;
   var SEED = 0x3B3C3D;
   var EDGE_MIN_US = 20;          // a coarser tick is timed from tick edges with spin interpolation
   var CLOCK_WINDOW_MS = 60;      // performance.now() observation window at READY
   var DATE_WINDOW_MS = 100;      // Date.now() observation window at READY
   var SPIN_CAP = 20000000;       // reads before a clock that never advances is reported as broken
   var CAL_TICKS = 4;             // whole ticks per spin-rate calibration (once per run)
   var N_PALETTE = 300;
   var N_CATALOG = 1000;
   var N_JQ_ROWS = 200;
   var N_JSON = 250;
   var JSON_ROUNDS = 50;
   var I18N_ROUNDS = 24;
   var JQ_LISTS = 6;
   var CATALOG_ROUNDS = 8;
   var BUILD_PALETTES = 2;
   var FULL_CYCLES = 2;
   var FILTER_PASSES = 32;
   var SEARCH_ROUNDS = 7;
   var N_VIEWS = 2;
   var N_VIEW_ROWS = 60;
   var SEARCHES = ['wood', 'stone', 'cloth', 'zq'];
   var ITEM_SEL = '.item:not(.notInSearchFilter)';
   var UI_KEYS = [
      ['stonehearth:ui.game.show_workshop.placeholder', null],
      ['stonehearth:ui.game.show_workshop.level_requirement_level', null],
      ['stonehearth_ace:ui.game.entities.tooltip_crafted_by', null],
      ['stonehearth_ace:ui.game.entities.tooltip_wanted_item_higher', { factor: 25 }],
      ['stonehearth_ace:ui.game.entities.tooltip_wanted_item_lower_quantity', { factor: 10, quantity: 3 }],
      ['stonehearth_ace:ui.game.entities.tooltip_unwanted_item', { factor: 50 }],
      ['stonehearth_ace:ui.game.entities.tooltip_crop_unlocked', null],
      ['stonehearth:data.buffs.buff_duration_days', { days: 2 }],
      ['stonehearth:data.buffs.buff_duration_hours', { hours: 5 }],
      ['stonehearth:data.buffs.buff_duration_minutes', { minutes: 30 }],
      ['stonehearth:ui.game.entities.item_categories.food', null],
      ['stonehearth:ui.game.entities.item_categories.resources', null]
   ];
   var EMBER_TPL = '<div class="aocB3Ember"><h3>{{view.title}}</h3>{{#each row in view.rows}}'
      + '<div class="aocB3Row" {{bind-attr data-k=row.k}}><span class="n">{{row.name}}</span><span class="c">{{row.count}}</span>'
      + '{{#if row.flag}}<b>*</b>{{/if}}</div>{{/each}}</div>';

   var gateState = window._aocBench3Ui = { state: 'pending', reason: '' };

   function jslog(msg) {
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }
   function errText(e) { try { return String((e && (e.message || e)) || e).substring(0, 300); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function NOOP() {}

   // ---- deterministic inputs and fingerprints (the Core.rng / Core.fingerprint hash, over UTF-16 code units) -----------
   function hashStr(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) { h = (h * 33 + s.charCodeAt(i)) % 2147483647; }
      return h;
   }
   function fingerprint(s) {
      var x = hashStr(String(s)).toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   function makeRng(name) {
      var st = (SEED + hashStr(String(name))) % 2147483647;
      if (st === 0) { st = 1; }
      var R = {
         next: function () { st = (st * 16807) % 2147483647; return st; },
         int: function (lo, hi) { return lo + (R.next() % (hi - lo + 1)); }
      };
      return R;
   }

   // ---- statistics (Core.stats) ----------------------------------------------------------------------------------------
   function sorted(a) { var c = a.slice(); c.sort(function (x, y) { return x - y; }); return c; }
   function quantile(s, q) {
      if (!s.length) { return -1; }
      var pos = 1 + (s.length - 1) * q;
      var lo = Math.floor(pos);
      var hi = Math.min(s.length, lo + 1);
      return s[lo - 1] + (s[hi - 1] - s[lo - 1]) * (pos - lo);
   }
   function stats(samples) {
      var s = sorted(samples);
      var med = quantile(s, 0.5);
      var dev = [];
      for (var i = 0; i < s.length; i++) { dev.push(Math.abs(s[i] - med)); }
      var mad = quantile(sorted(dev), 0.5);
      return { n: s.length, med: med, min: s.length ? s[0] : -1, max: s.length ? s[s.length - 1] : -1,
               p10: quantile(s, 0.1), p90: quantile(s, 0.9), mad_pct: med > 0 ? mad / med * 100 : -1 };
   }
   function r2(x) { return Math.floor(x * 100 + 0.5) / 100; }
   // Core._sig5: per-op times keep five significant digits
   function sig5(x) {
      if (x === 0) { return 0; }
      var f = Math.pow(10, 4 - Math.floor(Math.log(Math.abs(x)) / Math.LN10));
      return Math.floor(x * f + 0.5) / f;
   }

   // ---- clock ----------------------------------------------------------------------------------------------------------
   // Effective tick of a clock read in ms: spin for windowMs and record every forward step. Steps under EDGE_MIN_US
   // (offset jitter, or a genuinely fine clock) and coarser steps are summed separately; when the coarse steps carry at
   // least half of the net advance the clock ticks coarsely and its tick is their median, otherwise the median fine step.
   function measureClock(read, windowMs) {
      var first = read(), last = first, v, n = 0;
      var fine = [], coarse = [], fineSum = 0, coarseSum = 0, minStep = -1;
      for (;;) {
         v = read();
         n++;
         if (v > last) {
            var d = (v - last) * 1000;
            if (minStep < 0 || d < minStep) { minStep = d; }
            if (d < EDGE_MIN_US) { if (fine.length < 100000) { fine.push(d); } fineSum += d; }
            else { if (coarse.length < 100000) { coarse.push(d); } coarseSum += d; }
         }
         last = v;
         if (v - first >= windowMs || n >= SPIN_CAP) { break; }
      }
      var net = (v - first) * 1000;
      if (net <= 0) { return { res_us: -1, min_us: -1, steps: 0, reads: n }; }
      var useCoarse = coarse.length > 0 && coarseSum >= net / 2;
      var pick = useCoarse ? coarse : fine;
      return { res_us: r2(quantile(sorted(pick), 0.5)), min_us: r2(minStep), steps: fine.length + coarse.length, reads: n,
               coarse: useCoarse };
   }
   var CLOCK = { res_us: -1, res_min_us: -1, date_res_us: -1, mode: 'plain', edge_ms: 0, gc: 'none' };
   function measureClocks(perf) {
      var p = measureClock(function () { return perf.now(); }, CLOCK_WINDOW_MS);
      var d = measureClock(function () { return Date.now(); }, DATE_WINDOW_MS);
      CLOCK.res_us = p.res_us;
      CLOCK.res_min_us = p.min_us;
      CLOCK.date_res_us = d.res_us;
      CLOCK.mode = p.res_us > EDGE_MIN_US ? 'edge' : 'plain';
      CLOCK.edge_ms = CLOCK.mode === 'edge' ? p.res_us / 2000 : 0;   // an advance of half a tick is an edge, jitter is not
      // only V8's own gc (--js-flags=--expose-gc), never a page script's function of that name
      CLOCK.gc = (typeof window.gc === 'function' && /\[native code\]/.test(Function.prototype.toString.call(window.gc))) ? 'window.gc' : 'none';
      return CLOCK;
   }
   // Spins to the next tick edge after `from`; returns the clock value there and the reads it took.
   function toEdge(perf, from) {
      var v, n = 0;
      do { v = perf.now(); n++; } while (v - from < CLOCK.edge_ms && n < SPIN_CAP);
      if (n >= SPIN_CAP) { throw new Error('performance.now() did not advance within ' + SPIN_CAP + ' reads'); }
      return { t: v, n: n };
   }
   // Reads per ms of the spin loop, over CAL_TICKS whole ticks.
   function calibrate(perf) {
      var e = toEdge(perf, perf.now());
      var start = e.t, cur = e.t, reads = 0;
      for (var k = 0; k < CAL_TICKS; k++) {
         var x = toEdge(perf, cur);
         reads += x.n;
         cur = x.t;
      }
      return reads / (cur - start);
   }
   // One timed segment in ms.
   function timeSegment(perf, rate, fn, st, ctx, i) {
      if (CLOCK.mode !== 'edge') {
         var p0 = perf.now();
         fn(st, ctx, i);
         return perf.now() - p0;
      }
      var s = toEdge(perf, perf.now()).t;
      fn(st, ctx, i);
      var a = perf.now();
      var e = toEdge(perf, a);
      var whole = e.t - s;
      var d = whole - (e.n + 1) / rate;
      var lo = whole - 2 * CLOCK.edge_ms * 1.5;   // the end lies inside the last tick (with offset jitter)
      return Math.max(lo > 0 ? lo : 0, Math.min(whole, d));
   }

   // ---- cell provenance for the product modules ------------------------------------------------------------------------
   function raiseCellFlags() {
      var saved = [];
      var keys = Object.keys(window);
      for (var i = 0; i < keys.length; i++) {
         if (!/^_aocV\d/.test(keys[i])) { continue; }
         var api = window[keys[i]];
         if (api && typeof api === 'object' && typeof api.cell_active === 'boolean') {
            saved.push({ api: api, was: api.cell_active });
            api.cell_active = true;
         }
      }
      return saved;
   }
   function restoreCellFlags(saved) {
      for (var i = 0; i < saved.length; i++) { saved[i].api.cell_active = saved[i].was; }
   }

   // ---- page surfaces --------------------------------------------------------------------------------------------------
   function need(cond, what) { if (!cond) { throw new Error(what + ' unavailable'); } }
   function catalogAll() {
      need(window.App && App.catalog, 'App.catalog');
      var all = typeof App.catalog.getAllCatalogData === 'function' ? App.catalog.getAllCatalogData() : App.catalog._catalogData;
      need(all && typeof all === 'object', 'catalog data');
      return all;
   }
   function needPalette() {
      need(window.jQuery && jQuery.stonehearth && typeof jQuery.stonehearth.stonehearthItemPalette === 'function', 'item palette widget');
      need(window.stonehearth_ace && typeof stonehearth_ace.getItemCategory === 'function', 'stonehearth_ace.getItemCategory');
      need(window.i18n && typeof i18n.t === 'function', 'i18n');
      need(window.radiant && typeof radiant.each === 'function', 'radiant.each');
   }
   // ACE _addCategoryForItem's ordinal as the palette's sort reads it back from the attribute
   function ordinalOf(cat) {
      var d = stonehearth_ace.getItemCategory(cat) || {};
      return +String(isNaN(d.ordinal) ? 999 : d.ordinal);
   }
   function pickPaletteItems(n) {
      var all = catalogAll();
      var byCat = {};
      for (var u in all) {
         if (!hasOwn(all, u)) { continue; }
         var cd = all[u];
         if (!cd || !cd.icon || typeof cd.category !== 'string' || !cd.category || typeof cd.display_name !== 'string' || cd.unlocks_crop) { continue; }
         (byCat[cd.category] = byCat[cd.category] || []).push(u);
      }
      var cats = Object.keys(byCat).sort();
      var seen = {};
      var use = [];
      for (var c = 0; c < cats.length; c++) {
         var o = ordinalOf(cats[c]);
         if (isNaN(o) || seen[o]) { continue; }
         seen[o] = 1;
         use.push({ c: cats[c], o: o, uris: byCat[cats[c]].sort() });
      }
      use.sort(function (a, b) { return a.o - b.o; });
      var out = [];
      var added = true;
      for (var idx = 0; out.length < n && added; idx++) {
         added = false;
         for (var k = 0; k < use.length && out.length < n; k++) {
            if (idx < use[k].uris.length) { out.push(use[k].uris[idx]); added = true; }
         }
      }
      if (out.length < n) {
         throw new Error('only ' + out.length + ' eligible catalog items in ' + use.length + ' distinct-ordinal categories (need ' + n + ')');
      }
      return { uris: out, cats: use.length };
   }
   function invMap(uris, bump, keep) {
      var m = {};
      for (var k = 0; k < uris.length; k++) {
         if (keep && !keep(k)) { continue; }
         m[uris[k] + '+1'] = { uri: uris[k], count: (k % 7) + 1 + bump, item_quality: 1 };
      }
      return m;
   }
   function countOf(m) { var n = 0; for (var k in m) { if (hasOwn(m, k)) { n++; } } return n; }

   function makePalette() {
      var host = $('<div class="aocB3Host">');
      host.stonehearthItemPalette({ cssClass: 'aocB3Item' });
      var inst = host.data('stonehearth-stonehearthItemPalette');
      if (!inst || !inst.palette || !inst.palette[0]) { host.remove(); throw new Error('item palette widget did not build'); }
      inst._aocV680Cell = true;
      inst._aocV694Cell = true;
      inst.palette[0]._aocV681Cell = true;
      inst._updateAllItemsSearchFilter = NOOP;
      return { host: host, inst: inst };
   }
   function dropPalette(P) {
      var err = null;
      try { P.host.stonehearthItemPalette('destroy'); } catch (e) { err = e; }
      P.host.remove();
      if (err) { throw err; }
   }
   function update(P, map) { P.host.stonehearthItemPalette('updateItems', map); }
   function paletteDigest(P) {
      var parts = [];
      var items = 0;
      var hidden = 0;
      $(P.inst.palette[0]).find('.category').each(function () {
         var cat = $(this);
         parts.push('C' + cat.attr('category') + '@' + cat.attr('ordinal') + ':' + cat.children('h2').text()
            + (cat.hasClass('notInSearchFilter') ? '!' : ''));
         cat.find('.item').each(function () {
            var it = $(this);
            items++;
            if (it.hasClass('notInSearchFilter')) { hidden++; }
            parts.push(it.attr('uri') + '#' + it.find('.num').text());
         });
      });
      return fingerprint(parts.join('|')) + ':' + items + ':' + hidden;
   }
   // ACE item_palette.js :404-408 (the searchBox branch is absent: bench palettes have no search box)
   function categoryPass(inst) {
      var hasUnhidden = inst.palette.find('.category').has(ITEM_SEL);
      hasUnhidden.removeClass('notInSearchFilter');
      inst.palette.find('.category').not(hasUnhidden).addClass('notInSearchFilter');
      return hasUnhidden.length;
   }
   // ACE item_palette.js :401 (no search text)
   function clearPass(inst) { inst.palette.find('.notInSearchFilter').removeClass('notInSearchFilter'); }
   // ACE item_palette.js :390-398 with the live _updateItemSearchFilter
   function searchPass(inst, search) {
      radiant.each(inst._itemElements, function (uri, elements) {
         radiant.each(elements, function (quality, $el) {
            var parent = $el && $el.parent() && $el.parent().parent();
            if (parent) {
               var category = parent.find('h2').text().toLowerCase();
               inst._updateItemSearchFilter(search, $el, category, inst._searchTags[uri]);
            }
         });
      });
   }
   function preparePalette(st) {
      needPalette();
      var pick = pickPaletteItems(N_PALETTE);
      st.uris = pick.uris;
      st.input = fingerprint(pick.uris.join(',')) + '/' + pick.cats;
      st.m0 = invMap(st.uris, 0);
   }
   function teardownPalette(st) { if (st.P) { var P = st.P; st.P = null; dropPalette(P); } }

   // ---- scenarios ------------------------------------------------------------------------------------------------------
   // def: { name, group, ops, setup(st, ctx), rep(st, ctx, i), check(st, ctx, i) -> fp, cleanup?(st, ctx, i), teardown?(st),
   //        parts?(st) -> per-component digests reported once as fp_parts }
   // setup fills a runner-owned state object, so teardown always runs, also after a partial setup.
   // Determinism: every input set is built from sorted keys and every sort below is a total order (ties broken on uri), so
   // the result never depends on catalog insertion order or on V8 5.5's unstable sort; no Date, random or locale compare.
   var ORDER = [];
   var SCEN = {};
   function register(def) {
      if (!def || !/^[A-Za-z0-9_]+$/.test(def.name || '')) { throw new Error('scenario name must be [A-Za-z0-9_]'); }
      if (hasOwn(SCEN, def.name)) { throw new Error('duplicate scenario ' + def.name); }
      if (typeof def.setup !== 'function' || typeof def.rep !== 'function' || typeof def.check !== 'function') { throw new Error(def.name + ': setup, rep and check are required'); }
      if (!(def.ops >= 1)) { throw new Error(def.name + ': ops must be >= 1'); }
      def.group = def.group || 'ui';
      SCEN[def.name] = def;
      ORDER.push(def.name);
      return def;
   }

   register({
      name: 'ui_json_codec', group: 'ui_json', ops: JSON_ROUNDS,
      setup: function (st, ctx) {
         var items = [];
         var index = {};
         for (var k = 0; k < N_JSON; k++) {
            items.push({ uri: 'stonehearth:bench3:item_' + k, count: ctx.rng.int(0, 5000), quality: 1 + (k % 4),
                         pos: { x: ctx.rng.int(-500, 500), y: ctx.rng.int(0, 60), z: ctx.rng.int(-500, 500) },
                         tags: ['tag' + (k % 13), 'mat' + (k % 7), 'kind' + (k % 5)], flag: (k % 3) === 0, ratio: k / 7, note: null });
            index['stonehearth:bench3:item_' + k] = k;
         }
         st.payload = { version: 3, name: 'bench3 ui json', items: items, index: index };
      },
      rep: function (st) {
         var len = 0, cnt = 0, o = null;
         for (var r = 0; r < JSON_ROUNDS; r++) {
            var s = JSON.stringify(st.payload);
            o = JSON.parse(s);
            len += s.length;
            cnt += o.items.length;
         }
         st.len = len; st.cnt = cnt; st.sample = o.items[17];
      },
      check: function (st) { return fingerprint(st.len + ':' + st.cnt + ':' + JSON.stringify(st.sample)); }
   });

   register({
      name: 'ui_i18n_keys', group: 'ui_i18n', ops: I18N_ROUNDS * (2 * N_PALETTE + UI_KEYS.length),
      setup: function (st) {
         needPalette();
         var all = catalogAll();
         var uris = pickPaletteItems(N_PALETTE).uris;
         var keys = [];
         for (var k = 0; k < uris.length; k++) {
            var cd = all[uris[k]];
            keys.push(cd.display_name);
            keys.push(typeof cd.description === 'string' ? cd.description : cd.display_name);
         }
         st.keys = keys;
         st.out = new Array(keys.length + UI_KEYS.length);
      },
      rep: function (st) {
         var keys = st.keys, out = st.out, n = keys.length, k, j;
         for (var r = 0; r < I18N_ROUNDS; r++) {
            for (k = 0; k < n; k++) { out[k] = i18n.t(keys[k]); }
            for (j = 0; j < UI_KEYS.length; j++) {
               out[n + j] = UI_KEYS[j][1] ? i18n.t(UI_KEYS[j][0], UI_KEYS[j][1]) : i18n.t(UI_KEYS[j][0]);
            }
         }
      },
      check: function (st) { return fingerprint(st.out.join('\u0001')) + ':' + st.out.length; }
   });

   register({
      name: 'ui_jquery_list', group: 'ui_dom', ops: JQ_LISTS * N_JQ_ROWS,
      setup: function (st, ctx) {
         need(window.jQuery, 'jQuery');
         var words = ['oak', 'stone', 'bread', 'plank', 'berry', 'cloth', 'iron', 'clay'];
         st.rows = [];
         for (var k = 0; k < N_JQ_ROWS; k++) {
            st.rows.push({ k: 'r' + k, name: 'Row ' + k + ' ' + words[ctx.rng.int(0, words.length - 1)], count: String(ctx.rng.int(1, 999)) });
         }
         st.$c = null;
         st.sumFn = function () { st.sum += +this.textContent; };
      },
      rep: function (st) {
         st.sum = 0;
         for (var l = 0; l < JQ_LISTS; l++) {
            var $c = $('<div class="aocB3Jq">');
            st.$c = $c;
            for (var k = 0; k < N_JQ_ROWS; k++) {
               var d = st.rows[k];
               $('<div class="row">').attr('data-k', d.k).addClass(k % 2 ? 'odd' : 'even')
                  .append($('<span class="n">').text(d.name))
                  .append($('<span class="c">').text(d.count))
                  .appendTo($c);
            }
            $c.find('.row.odd').addClass('alt');
            $c.find('.c').each(st.sumFn);
            if (l < JQ_LISTS - 1) { st.$c = null; $c.remove(); }
         }
      },
      check: function (st) { return fingerprint(st.$c[0].innerHTML) + ':' + st.sum; },
      cleanup: function (st) { var $c = st.$c; st.$c = null; $c.remove(); },
      teardown: function (st) { if (st.$c) { st.$c.remove(); st.$c = null; } }
   });

   register({
      name: 'ui_catalog_model', group: 'ui_catalog', ops: CATALOG_ROUNDS * N_CATALOG,
      setup: function (st) {
         needPalette();
         var all = catalogAll();
         var eligible = [];
         for (var u in all) {
            if (hasOwn(all, u) && all[u] && all[u].icon && typeof all[u].display_name === 'string') { eligible.push(u); }
         }
         eligible.sort();
         if (eligible.length < N_CATALOG) { throw new Error('only ' + eligible.length + ' catalog entries with icon and name (need ' + N_CATALOG + ')'); }
         st.nEligible = eligible.length;
         st.uris = [];
         st.rowObjs = [];
         for (var k = 0; k < N_CATALOG; k++) {
            st.uris.push(eligible[Math.floor(k * eligible.length / N_CATALOG)]);
            st.rowObjs.push({ uri: st.uris[k], cat: '', name: '', worth: 0, mats: 0, eq: 0 });
         }
         // ACE fills stonehearth_ace._equipment_types with one fire-and-forget $.getJSON at script load (no error path,
         // no retry); a lost request leaves getEquipmentTypesArray() undefined for the whole session, which silently
         // zeroes every equipment count. Such a page is refused by name instead of yielding a second fingerprint.
         st.eq = typeof stonehearth_ace.getEquipmentTypesArray === 'function';
         st.eqTypes = 'none';
         if (st.eq) {
            var tab = stonehearth_ace._equipment_types;
            var nTypes = (tab && typeof tab === 'object') ? Object.keys(tab).length : 0;
            if (nTypes < 1) { throw new Error('ACE equipment types table not loaded on this page (stonehearth_ace._equipment_types empty)'); }
            st.eqTypes = nTypes;
         }
         st.groups = {};
         st.order = [];
         st.stamp = 0;
         st.cmpGroups = function (a, b) { return (a.ord - b.ord) || (a.cat < b.cat ? -1 : (a.cat > b.cat ? 1 : 0)); };
         st.cmpRows = function (a, b) {
            if (a.name !== b.name) { return a.name < b.name ? -1 : 1; }
            return a.uri < b.uri ? -1 : (a.uri > b.uri ? 1 : 0);
         };
      },
      // groups and rows are reused objects; every round recomputes every field, so each round is the full model build
      rep: function (st) {
         var groups = st.groups, order = st.order, rows = st.rowObjs;
         for (var r = 0; r < CATALOG_ROUNDS; r++) {
            var stamp = ++st.stamp;
            order.length = 0;
            for (var k = 0; k < N_CATALOG; k++) {
               var row = rows[k];
               var cd = App.catalog.getCatalogData(row.uri);
               var cat = (typeof cd.category === 'string' && cd.category) ? cd.category : 'none';
               var g = groups[cat];
               if (!g) { g = groups[cat] = { cat: cat, ord: 0, title: '', rows: [], stamp: 0 }; }
               if (g.stamp !== stamp) {
                  var d = stonehearth_ace.getItemCategory(cat) || {};
                  g.stamp = stamp;
                  g.ord = isNaN(d.ordinal) ? 999 : +d.ordinal;
                  g.title = i18n.t(d.display_name || ('stonehearth:ui.game.entities.item_categories.' + cat));
                  g.rows.length = 0;
                  order.push(g);
               }
               var mats = cd.materials;
               if (typeof mats === 'string') { mats = mats.split(' '); }
               var eq = (st.eq && cd.equipment_types) ? stonehearth_ace.getEquipmentTypesArray(cd.equipment_types) : null;
               row.cat = cat;
               row.name = i18n.t(cd.display_name);
               row.worth = cd.net_worth || 0;
               row.mats = mats ? mats.length : 0;
               row.eq = eq ? eq.length : 0;
               g.rows.push(row);
            }
            order.sort(st.cmpGroups);
            for (var i = 0; i < order.length; i++) { order[i].rows.sort(st.cmpRows); }
         }
      },
      check: function (st) {
         var parts = [st.eq ? 'eq' : 'noeq'];
         for (var i = 0; i < st.order.length; i++) {
            var g = st.order[i], worth = 0, mats = 0, eq = 0;
            for (var r = 0; r < g.rows.length; r++) { worth += g.rows[r].worth; mats += g.rows[r].mats; eq += g.rows[r].eq; }
            parts.push(g.cat + '@' + g.ord + ':' + g.title + ':' + g.rows.length + ':' + g.rows[0].uri + ':' + g.rows[g.rows.length - 1].uri
               + ':' + worth + ':' + mats + ':' + eq);
         }
         return fingerprint(parts.join('|')) + ':' + st.order.length;
      },
      // one hash per input component, in uri order: a cross-boot difference names the component that changed
      parts: function (st) {
         var cats = [], names = [], titles = [], worth = 0, mats = 0, eq = 0;
         for (var k = 0; k < N_CATALOG; k++) {
            var row = st.rowObjs[k];
            cats.push(row.cat);
            names.push(row.name);
            worth += row.worth; mats += row.mats; eq += row.eq;
         }
         for (var i = 0; i < st.order.length; i++) { titles.push(st.order[i].cat + '@' + st.order[i].ord + ':' + st.order[i].title); }
         return 'n=' + st.nEligible + ',set=' + fingerprint(st.uris.join(',')) + ',cat=' + fingerprint(cats.join(',')) + ',name='
            + fingerprint(names.join('\u0001')) + ',title=' + fingerprint(titles.join('|')) + ',worth=' + worth + ',mats=' + mats
            + ',eq=' + eq + ',eqtab=' + st.eqTypes;
      }
   });

   register({
      name: 'ui_palette_build', group: 'ui_palette', ops: BUILD_PALETTES * N_PALETTE,
      setup: function (st) { preparePalette(st); st.P = null; },
      rep: function (st) {
         for (var b = 0; b < BUILD_PALETTES; b++) {
            var P = makePalette();
            st.P = P;
            update(P, st.m0);
            if (b < BUILD_PALETTES - 1) { st.P = null; dropPalette(P); }
         }
      },
      check: function (st) { return st.input + ':' + paletteDigest(st.P); },
      cleanup: function (st) { var P = st.P; st.P = null; dropPalette(P); },
      teardown: teardownPalette
   });

   register({
      name: 'ui_palette_count', group: 'ui_palette', ops: 4 * N_PALETTE,
      setup: function (st) {
         preparePalette(st);
         st.m1 = invMap(st.uris, 1);
         st.m2 = invMap(st.uris, 2);
         st.m3 = invMap(st.uris, 3);
         st.P = makePalette();
         update(st.P, st.m0);
      },
      rep: function (st) { update(st.P, st.m1); update(st.P, st.m2); update(st.P, st.m3); update(st.P, st.m0); },
      check: function (st) { return st.input + ':' + paletteDigest(st.P); },
      teardown: teardownPalette
   });

   register({
      name: 'ui_palette_full', group: 'ui_palette', ops: FULL_CYCLES * (N_PALETTE + N_PALETTE / 2),
      setup: function (st) {
         preparePalette(st);
         st.mh = invMap(st.uris, 0, function (k) { return k % 2 === 0; });
         if (countOf(st.mh) !== N_PALETTE / 2) { throw new Error('half map size ' + countOf(st.mh)); }
         st.P = makePalette();
         update(st.P, st.m0);
      },
      rep: function (st) { for (var c = 0; c < FULL_CYCLES; c++) { update(st.P, st.mh); update(st.P, st.m0); } },
      check: function (st) { return st.input + ':' + paletteDigest(st.P); },
      teardown: teardownPalette
   });

   register({
      name: 'ui_palette_filter', group: 'ui_palette', ops: FILTER_PASSES,
      setup: function (st) {
         preparePalette(st);
         st.P = makePalette();
         update(st.P, st.m0);
         // a fixed two-thirds of the items marked hidden, as a search result would leave them
         var items = st.P.inst.palette.find('.item');
         st.$hide = items.filter(function (i) { return i % 3 !== 0; });
      },
      rep: function (st) {
         var inst = st.P.inst, shown = 0;
         for (var p = 0; p < FILTER_PASSES; p++) {
            st.$hide.addClass('notInSearchFilter');
            shown += categoryPass(inst);
            clearPass(inst);
            shown += categoryPass(inst);
         }
         st.shown = shown;
      },
      check: function (st) { return st.input + ':' + st.shown + ':' + paletteDigest(st.P); },
      teardown: function (st) { st.$hide = null; teardownPalette(st); }
   });

   register({
      name: 'ui_palette_search', group: 'ui_palette', ops: SEARCH_ROUNDS * SEARCHES.length * N_PALETTE,
      setup: function (st) {
         preparePalette(st);
         st.P = makePalette();
         update(st.P, st.m0);
         need(typeof st.P.inst._updateItemSearchFilter === 'function', 'palette _updateItemSearchFilter');
         st.res = new Array(2 * SEARCHES.length + 1);
      },
      rep: function (st) {
         var inst = st.P.inst, res = st.res;
         for (var r = 0; r < SEARCH_ROUNDS; r++) {
            for (var s = 0; s < SEARCHES.length; s++) {
               searchPass(inst, SEARCHES[s]);
               res[2 * s] = categoryPass(inst);
               res[2 * s + 1] = inst.palette.find('.item.notInSearchFilter').length;
            }
            clearPass(inst);
            res[2 * SEARCHES.length] = categoryPass(inst);
         }
      },
      check: function (st) { return st.input + ':' + st.res.join(',') + ':' + paletteDigest(st.P); },
      teardown: teardownPalette
   });

   register({
      name: 'ui_ember_view', group: 'ui_ember', ops: N_VIEWS,
      setup: function (st, ctx) {
         need(window.Ember && Ember.Handlebars && typeof Ember.Handlebars.compile === 'function' && typeof Ember.run === 'function', 'Ember');
         st.View = (window.App && App.View && typeof App.View.create === 'function') ? App.View : Ember.View;
         st.kind = st.View === Ember.View ? 'ember' : 'app';
         st.tpl = Ember.Handlebars.compile(EMBER_TPL);
         st.rows = [];
         for (var k = 0; k < N_VIEW_ROWS; k++) {
            st.rows.push({ k: 'v' + k, name: 'Entry ' + k, count: ctx.rng.int(0, 99), flag: ctx.rng.int(0, 3) === 0 });
         }
         st.hosts = [];
         st.views = [];
         st.titles = [];
         for (var v = 0; v < N_VIEWS; v++) { st.hosts.push(document.createElement('div')); st.titles.push('bench3 ' + v); }
         st.base = Object.keys(Ember.View.views).length;
         st.create = function () {
            for (var v = 0; v < N_VIEWS; v++) {
               var view = st.View.create({ template: st.tpl, title: st.titles[v], rows: st.rows, _aocV678Cell: true });
               st.views[v] = view;
               view.appendTo(st.hosts[v]);
            }
         };
         st.rerender = function () { for (var v = 0; v < N_VIEWS; v++) { st.views[v].rerender(); } };
         st.destroy = function () { for (var v = 0; v < N_VIEWS; v++) { var view = st.views[v]; st.views[v] = null; view.destroy(); } };
      },
      rep: function (st) {
         Ember.run(st.create);
         Ember.run(st.rerender);
      },
      check: function (st) {
         var parts = [st.kind, Object.keys(Ember.View.views).length - st.base];
         for (var v = 0; v < N_VIEWS; v++) {
            var h = $(st.hosts[v]);
            parts.push(h.text());
            parts.push(h.find('.aocB3Row').map(function () { return this.getAttribute('data-k'); }).get().join(','));
         }
         return fingerprint(parts.join('|'));
      },
      cleanup: function (st) { Ember.run(st.destroy); },
      teardown: function (st) {
         if (!st.views) { return; }
         var live = [];
         for (var v = 0; v < st.views.length; v++) { if (st.views[v]) { live.push(st.views[v]); st.views[v] = null; } }
         if (live.length) { Ember.run(function () { for (var i = 0; i < live.length; i++) { live[i].destroy(); } }); }
         for (var h = 0; h < st.hosts.length; h++) { st.hosts[h].innerHTML = ''; }
         var left = Object.keys(Ember.View.views).length - st.base;
         if (left !== 0) { throw new Error(left + ' Ember views left registered'); }
      }
   });

   // ---- runner ---------------------------------------------------------------------------------------------------------
   function toInt(v, dflt, min) {
      var n = parseInt(v, 10);
      return (isNaN(n) || n < min) ? dflt : n;
   }
   function writeRow(r) {
      jslog('[aoc] BENCH3 SCEN name=' + r.name + ' group=' + r.group + ' kind=sync vm=ui ops=' + r.ops + ' reps=' + r.reps
         + ' us_op_med=' + r.us_op_med + ' us_op_min=' + r.us_op_min + ' us_op_p10=' + r.us_op_p10 + ' us_op_p90=' + r.us_op_p90
         + ' mad_pct=' + r.mad_pct + ' bytes_op=' + r.bytes_op + ' res_us=' + r.res_us + ' timer=' + r.timer + ' rep_ms_min='
         + r.rep_ms_min + ' gc=' + r.gc + ' fp=' + r.fp + (r.fp_parts ? ' fp_parts=' + r.fp_parts : '') + ' fp_stable=' + r.fp_stable
         + ' ok=' + r.ok + ' err=' + r.err);
   }
   function run(name, reps, warmup) {
      var def = hasOwn(SCEN, name) ? SCEN[name] : null;
      var r = { name: String(name), group: def ? def.group : '', kind: 'sync', vm: 'ui', ops: def ? def.ops : 0, reps: 0, ok: 0,
                us_op_med: -1, us_op_min: -1, us_op_p10: -1, us_op_p90: -1, mad_pct: -1, bytes_op: -1, fp: '', fp_parts: '', fp_stable: 0,
                res_us: CLOCK.res_us, timer: CLOCK.mode, rep_ms_min: -1, gc: CLOCK.gc, err: '' };
      if (!def) { r.err = 'unknown scenario ' + name; writeRow(r); return r; }
      reps = toInt(reps, DEFAULT_REPS, 1);
      warmup = toInt(warmup, DEFAULT_WARMUP, 0);
      r.reps = reps;
      var perf = window.performance;
      if (!perf || typeof perf.now !== 'function') { r.err = 'performance.now unavailable'; writeRow(r); return r; }
      if (CLOCK.res_us < 0) { r.err = 'clock not measured'; writeRow(r); return r; }
      var flags = raiseCellFlags();
      var st = {};
      var ctx = { rng: makeRng(def.name), name: def.name };
      var gcFn = CLOCK.gc === 'window.gc' ? window.gc : null;
      var tRun = perf.now();
      try {
         def.setup(st, ctx);
         var rate = CLOCK.mode === 'edge' ? calibrate(perf) : 0;
         if (CLOCK.mode === 'edge' && !(rate > 0)) { throw new Error('spin rate calibration failed'); }
         var us = [];
         var repMin = -1;
         var fp0 = null;
         var stable = true;
         var total = warmup + reps;
         for (var i = 1; i <= total; i++) {
            if (gcFn) { gcFn(); }
            var d = timeSegment(perf, rate, def.rep, st, ctx, i);
            var fp = String(def.check(st, ctx, i));
            if (def.cleanup) { d += timeSegment(perf, rate, def.cleanup, st, ctx, i); }
            if (fp0 === null) { fp0 = fp; } else if (fp !== fp0) { stable = false; }
            if (i > warmup) {
               us.push(d * 1000 / def.ops);
               if (repMin < 0 || d < repMin) { repMin = d; }
            }
            if (i < total && perf.now() - tRun > BUDGET_MS) {
               throw new Error('time budget ' + BUDGET_MS + ' ms used after ' + i + ' of ' + total + ' reps');
            }
         }
         var s = stats(us);
         r.us_op_med = sig5(s.med); r.us_op_min = sig5(s.min); r.us_op_p10 = sig5(s.p10); r.us_op_p90 = sig5(s.p90);
         r.mad_pct = r2(s.mad_pct);
         r.rep_ms_min = sig5(repMin);
         if (def.parts) { r.fp_parts = String(def.parts(st, ctx)); }
         r.fp = fp0;
         r.fp_stable = stable ? 1 : 0;
         r.ok = stable ? 1 : 0;
         if (!stable) { r.err = 'fingerprint changed between reps'; }
      } catch (e) {
         r.ok = 0;
         r.err = errText(e);
      }
      if (def.teardown) {
         try { def.teardown(st, ctx); } catch (e2) { r.ok = 0; r.err = (r.err ? r.err + ' ' : '') + 'teardown: ' + errText(e2); }
      }
      restoreCellFlags(flags);
      writeRow(r);
      return r;
   }
   function list() {
      var out = [];
      for (var i = 0; i < ORDER.length; i++) {
         var d = SCEN[ORDER[i]];
         out.push({ name: d.name, group: d.group, kind: 'sync', ops: d.ops });
      }
      return out;
   }

   var API = {
      list: list,
      run: run,
      clock: CLOCK,
      // offline suites and harness diagnostics
      _internal: { stats: stats, sig5: sig5, fingerprint: fingerprint, makeRng: makeRng, register: register, budgetMs: BUDGET_MS,
                   measureClock: measureClock, measureClocks: measureClocks, timeSegment: timeSegment, calibrate: calibrate }
   };

   // ---- gate: mods.aoc.bench3 must be exactly true; a missing reply is fail-closed --------------------------------------
   var attempts = 0;
   var bridgeWaits = 0;
   function off(reason) { gateState.state = 'off'; gateState.reason = reason; }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function ready() {
      var perf = window.performance;
      if (perf && typeof perf.now === 'function') {
         try { measureClocks(perf); } catch (e) { CLOCK.res_us = -1; gateState.reason = 'clock: ' + errText(e); }
      }
      window.aocBench3Ui = API;
      gateState.state = 'ready';
      jslog(TAG + ' READY scenarios=' + ORDER.length + ' budget_ms=' + BUDGET_MS + ' res_us=' + CLOCK.res_us + ' res_min_us='
         + CLOCK.res_min_us + ' date_res_us=' + CLOCK.date_res_us + ' timer=' + CLOCK.mode + ' gc=' + CLOCK.gc);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { off('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query(GATE_KEY, function (ok, val) {
         if (!ok) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            off('config reply missing -- fail-closed');
            return;
         }
         if (val !== true) { off(GATE_KEY + ' is not true'); return; }
         ready();
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6dec3b53 */
