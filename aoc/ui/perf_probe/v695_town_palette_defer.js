(window._aocUiEntries = window._aocUiEntries || []).push('v695_town_palette_defer');
// V-695 (CPU/UI #2): ACE town.js feeds every basic_inventory_tracker delivery (:214-217) through a 250 ms throttle
// (:243) into a URI x quality merge and the FULL item palette update (:286: conversion, sort, search tags, per-item DOM,
// category re-append, search filter), also while Overview, Journal or Bonuses is the visible tab. The same callback
// publishes inventory_item_count (:288), which drives the capacity warning on the Inventory tab button (:531-574) even
// while the palette is hidden.
//
// Fix (default on; kill switch mods.aoc.v695_fix=false; client page only, no server body, no save state; G1093 repair
// contract): ACE's Town body, its throttle and its count publication run unchanged. Only the palette call is deferred:
//   * a prefilter on the Town prototype's _updateItems (the throttle entry, same this/arguments, the captured throttle
//     wrapper called once) gives the view's own _inventoryPalette jQuery object an own stonehearthItemPalette method;
//     every call other than updateItems(map) goes straight to the real widget bridge;
//   * updateItems(map) is deferred only while #inventoryTab is certainly hidden (inline display none, or no inline
//     display and a computed display none) and the palette has Town's default options. The deferred map is a complete
//     snapshot; a later map replaces it only when applying the pair in sequence cannot differ from applying the later
//     one: both have the same membership signature (every converted entry in map order: element key, quality, category,
//     catalog display name and icon, included flag), or the pending one matches what the palette already shows. A map
//     with a different membership first applies the pending one (hidden), so item and category creation order stays
//     exactly stock. More than ten categories with an equal or non-numeric ordinal are never deferred (V8's sort above
//     ten elements reorders ties on every re-sort);
//   * the pending map is applied before the tab is shown: a Town-owned click handler on #inventoryTabButton runs before
//     the generic tab delegate (gui.js :43-52) shows the page, and a MutationObserver on #inventoryTab's style/class
//     applies it at the next microtask checkpoint (before paint) for any other show.
// State per palette epoch (one per palette object): every map gets a revision r; pending = { map, sig, r }; the pending
// map stays pending until the bridge returns. The epoch is armed by a journal: own method -> exact click handler ->
// own observer -> view slot, each with its undo; a fault undoes the journal in reverse and that palette never re-arms.
// A bridge throw quarantines the epoch for good: no deferral, no certificate, and a failed map is never replayed; the
// caller's own map rethrows into the Town body as in stock, a pending map applied at a boundary or a reveal rethrows
// asynchronously (declared deviation: in stock that map's throw ended its own delivery before the count publication;
// a deferred map's count was already published, and its error now surfaces once from a timer). A delivery that arrives
// while a map is being applied, also inside a boundary application, quarantines the epoch and goes to the bridge in
// stock order. Any other palette call applies the pending map first. Destroy retires the epoch: pending dropped,
// journal undone (exact handler, own observer, own slots only).
// Declared deviations: the shared 500 ms search-filter throttle of all item palettes sees fewer calls from a hidden
// Town palette, so with a search typed the items a reveal adds can show unfiltered until the throttle's tail or the
// next update runs the filter; a pending map is converted with the catalog current at application time; a hidden
// palette DOM is stale until shown; one-time crop RPCs of a palette with crop items run when the map is applied.
// Install: the Town's live _updateItems must be the jquery.ba-throttle-debounce wrapper (no reopen before us), its
// getItemsFromUri, _updateInventoryCountClass and willDestroyElement and the palette's raw updateItems, _updateItems and
// _addCategoryForItem must match their pins; the prefilter goes in with View.reopen (the class's own mixin chain) and
// is enabled only after the reopen is confirmed. A prefilter that landed without confirmation stays an inert
// pass-through to the captured throttle.
// Bounded receipt: one `V695 DELIVERED #1` row the first time a natural delivery is deferred on a live Town. Cell
// traffic (window._aocV695.cell_active, or an own _aocV695Cell === true on the Town view) is booked as deferred_cell. ES5.
(function () {
   var TAG = '[aoc] PATCH v695_fix';
   var MAX_FAULT_ROWS = 3;
   var STATE = '_aocV695';
   var counters = { install_state: 'none', installed: 0, calls: 0, hooked: 0, hook_refused: 0, refused_epoch: 0, maps: 0,
                    applied: 0, applied_trace: 0, applied_tail: 0, applied_visible: 0, applied_unknown: 0, applied_ties: 0,
                    applied_quarantined: 0, deferred: 0, deferred_cell: 0, replaced: 0, flush_boundary: 0, flush_click: 0,
                    flush_mutation: 0, flush_none: 0, dropped: 0, released: 0, quarantined: 0, nested: 0, debt_cleared: 0,
                    retired_debt: 0, undo_faults: 0, faults: 0, delivered: 0 };
   var api = window._aocV695 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null };
   var enabled = false;
   var depth = 0;         // > 0 while the throttle runs a delivery synchronously inside the prefilter
   var DEFAULT_FILTER = null;
   var REFUSED = typeof WeakMap === 'function' ? new WeakMap() : null;   // palette elements whose epoch faulted
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- full-body guard (normalized text, FNV-1a 32 + length; Ember superWrapper in both shipped builds) ------------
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
   var EMBER_SUPERWRAPPERS = ['67af46d8/196', 'ee49ae14/308'];   // ember-1.8.1.min.js as loaded, ember-1.8.1.js
   function sigText(t) { return fnv1a(t) + '/' + t.length; }
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || EMBER_SUPERWRAPPERS.indexOf(sigText(normText(fn))) < 0) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
   }
   function signatureOf(fn) { var b = normBody(fn); return b === null ? null : sigText(b); }
   function describe(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && EMBER_SUPERWRAPPERS.indexOf(sigText(normText(fn))) < 0) { return 'UNKNOWN OUTER WRAPPER ' + sigText(normText(fn)); }
      var b = normBody(fn);
      return b === null ? 'unreadable' : sigText(b) + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + b.substring(0, 80) + '"';
   }
   // ACE 0.9.6.22 town.js 5E12988C5934D2886722D9199ADF2D92B2ACB70BE6DAA9B6D23D5C285BFE6BEE
   var TOWN_THROTTLE = '42e0a631/213';      // _updateItems :243 is $.throttle(250, ...): the ba-throttle 1.1 wrapper
   var TOWN_ITEMS = '2f90138d/631';         // getItemsFromUri :612-636
   var TOWN_COUNT = 'b7b8403c/1462';        // _updateInventoryCountClass :531-574
   var TOWN_TEARDOWN = '04f9ff54/627';      // willDestroyElement :291-311 (palette destroy)
   // ACE item_palette.js 163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394
   var PAL_UPDATE = '77e4c40a/2002';        // updateItems :148-225 (complete map per call)
   var PAL_INNER = '46eaa831/2293';         // _updateItems :227-310 (creation order, category sort)
   var PAL_CATEGORY = 'b6aed426/872';       // _addCategoryForItem :322-353 (ordinal)

   // ---- the membership signature ------------------------------------------------------------------------------------
   function sigOf(inst, map) {
      var o = inst.options;
      if (!o || o.filter !== DEFAULT_FILTER || o.showZeroes || o.skipCategories || o.sortField !== 'display_name') { return null; }
      if (!map || typeof map !== 'object') { return null; }
      var list = [];
      var cats = [];
      var seen = {};
      var bad = false;
      radiant.each(map, function (k, v) {
         if (bad) { return; }
         if (!v || typeof v !== 'object') { bad = true; return; }
         var uri = inst._getRootUri(v);
         if (!uri) { return; }
         var cd = App.catalog.getCatalogData(uri);
         if (!(cd && cd.icon)) { return; }
         var ekey = inst._getUri(v);
         if (typeof ekey !== 'string') { bad = true; return; }
         var cat = v.category || cd.category;
         var inc = inst._getCount(v) > 0 ? 1 : 0;
         list.push(ekey, v.item_quality || 1, cat, cd.display_name, cd.icon, inc);
         if (inc && !hasOwn(seen, cat)) { seen[cat] = 1; cats.push(cat); }
      });
      return bad ? null : { list: list, cats: cats };
   }
   function sameSig(a, b) {
      if (!a || !b || a.list.length !== b.list.length) { return false; }
      for (var i = 0; i < a.list.length; i++) { if (a.list[i] !== b.list[i]) { return false; } }
      return true;
   }
   // more than ten categories with an equal or non-numeric ordinal (as _addCategoryForItem writes it)
   function ties(sig) {
      if (sig.cats.length <= 10) { return false; }
      var seen = {};
      for (var i = 0; i < sig.cats.length; i++) {
         var d = (window.stonehearth_ace && stonehearth_ace.getItemCategory(sig.cats[i])) || {};
         var n = +String(isNaN(d.ordinal) ? 999 : d.ordinal);
         if (n !== n || hasOwn(seen, String(n))) { return true; }
         seen[String(n)] = 1;
      }
      return false;
   }

   // ---- visibility -------------------------------------------------------------------------------------------------
   function alive(view) { return !!view && !view.isDestroyed && !view.isDestroying; }
   function hiddenCertain(st) {
      if (!st.live || !alive(st.view)) { return false; }
      var root = st.view.$ && st.view.$();
      if (!root || !root[0] || !root[0].contains(st.tab)) { return false; }
      var inline = st.tab.style ? st.tab.style.display : '';
      if (inline === 'none') { return true; }
      if (inline) { return false; }
      var cs = window.getComputedStyle ? window.getComputedStyle(st.tab) : null;
      return !!cs && cs.display === 'none';
   }
   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function fault(e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault (palette updated as shipped): ' + errText(e)); }
   }
   function booked(st) {
      if (api.cell_active === true || ownTrue(st.view, '_aocV695Cell')) { counters.deferred_cell++; return; }
      counters.deferred++;
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V695 DELIVERED #1 a Town inventory delivery left the hidden palette untouched (Inventory tab hidden; count and '
         + 'capacity warning published as shipped; the palette is updated before the tab is shown)');
   }

   // ---- the epoch: revisions, quarantine, application ------------------------------------------------------------------
   function quarantine(st, r) {
      st.quarantined = true;
      st.applied = null;
      st.pending = null;           // always the failed map or an older one
      st.debt = { r: r };          // diagnostic only, never a replay permission
      if (REFUSED) { REFUSED.set(st.pal[0], true); }   // a new wrapper of the same element never re-arms it
      counters.quarantined++;
   }
   // a map straight through the bridge on a quarantined epoch; success settles the debt up to it
   function throughBridge(st, self, args, r) {
      var out = jQuery.fn.stonehearthItemPalette.apply(self, args);
      if (st.debt && st.debt.r <= r) { st.debt = null; counters.debt_cleared++; }
      return out;
   }
   // one map through the real bridge; a throw quarantines the epoch and rethrows (sync) or surfaces once (async)
   function applyEntry(st, e, tag, async) {
      var r0 = st.r;
      var out;
      st.inFlight = true;
      try {
         out = jQuery.fn.stonehearthItemPalette.call(st.pal, 'updateItems', e.map);
      } catch (err) {
         st.inFlight = false;
         quarantine(st, e.r);
         if (async) { setTimeout(function () { throw err; }, 0); return { ok: false }; }
         throw err;
      }
      st.inFlight = false;
      if (st.pending && st.pending.r <= e.r) { st.pending = null; }
      if (st.debt && st.debt.r <= e.r) { st.debt = null; counters.debt_cleared++; }
      // a certificate only when nothing crossed this application; it is the map's arrival signature (the palette
      // converts the applied map in place, so a signature read after the call is not comparable with arrival ones)
      st.applied = (!st.quarantined && st.r === r0) ? e.sig : null;
      if (tag) { counters['flush_' + tag]++; }
      return { ok: true, out: out };
   }
   function undo(st) {
      for (var i = st.j.length - 1; i >= 0; i--) {
         try { st.j[i](); } catch (e) { counters.undo_faults++; }
      }
      st.j = [];
   }
   function retire(st) {
      if (st.retired) { return; }
      st.retired = true;
      st.live = false;
      if (st.pending) { counters.dropped++; st.pending = null; }
      if (st.debt) { counters.retired_debt++; st.debt = null; }
      undo(st);
      counters.released++;
   }
   function flush(st, why) {
      if (st.building) { st.revealRequested = true; return; }
      if (!st.live || st.quarantined || st.inFlight) { return; }
      if (!st.pending) { counters.flush_none++; return; }
      if (!alive(st.view) || st.view._inventoryPalette !== st.pal) { retire(st); return; }
      applyEntry(st, st.pending, why, true);
   }
   // { defer, sig, flushFirst }; sig null when the map or the palette is outside the admitted shape
   function decide(st, map) {
      var sig = sigOf(st.inst, map);
      if (!sig) { counters.applied_unknown++; return { defer: false, sig: null }; }
      if (!hiddenCertain(st)) { counters.applied_visible++; return { defer: false, sig: sig }; }
      if (ties(sig)) { counters.applied_ties++; return { defer: false, sig: sig }; }
      var keep = !st.pending || sameSig(st.pending.sig, sig) || (st.applied !== null && sameSig(st.pending.sig, st.applied));
      return { defer: true, sig: sig, flushFirst: !keep };
   }
   function makeOwn(st) {
      return function (method) {
         var bridge = jQuery.fn.stonehearthItemPalette;
         if (method === 'destroy') { retire(st); return bridge.apply(this, arguments); }
         if (this !== st.pal || !st.live) { return bridge.apply(this, arguments); }
         if (method !== 'updateItems' || arguments.length !== 2) {
            // any other palette call (option, categories, wanted items) sees the palette as stock would: the pending
            // map first, and no certificate survives it
            if (!st.quarantined && !st.inFlight && st.pending) { applyEntry(st, st.pending, 'boundary', true); }
            st.applied = null;
            return bridge.apply(this, arguments);
         }
         var map = arguments[1];
         counters.maps++;
         var r = ++st.r;
         if (st.quarantined) {
            counters.applied_quarantined++;
            return throughBridge(st, this, arguments, r);
         }
         if (st.inFlight) {
            // a delivery inside an application: stock call order, no certificate for either map
            st.quarantined = true;
            st.applied = null;
            st.pending = null;
            if (REFUSED) { REFUSED.set(st.pal[0], true); }
            counters.nested++;
            return bridge.apply(this, arguments);
         }
         var d = null;
         try { d = decide(st, map); } catch (e) { fault(e); d = null; }
         if (d && d.defer) {
            if (d.flushFirst) {
               // a failed or crossed boundary application quarantined the epoch: this map goes once through the bridge
               if (!applyEntry(st, st.pending, 'boundary', true).ok || st.quarantined) { return throughBridge(st, this, arguments, r); }
            } else if (st.pending) { counters.replaced++; }
            st.pending = { map: map, sig: d.sig, r: r };
            try { booked(st); } catch (e2) { fault(e2); }
            return this;
         }
         // applied now; a pending map goes first unless applying it cannot change what this map produces
         if (st.pending) {
            var drop = !!(d && d.sig) && (sameSig(st.pending.sig, d.sig) || (st.applied !== null && sameSig(st.pending.sig, st.applied)));
            if (drop) { st.pending = null; counters.replaced++; }
            else if (!applyEntry(st, st.pending, 'boundary', true).ok || st.quarantined) { return throughBridge(st, this, arguments, r); }
         }
         // the caller's own map: a throw reaches the Town body as in stock
         var res = applyEntry(st, { map: map, sig: d ? d.sig : null, r: r }, null, false);
         counters.applied++;
         counters[depth > 0 ? 'applied_trace' : 'applied_tail']++;
         return res.out;
      };
   }
   // the epoch of the view's current palette, armed on the first delivery after the palette exists
   function ensure(view) {
      var d = Object.getOwnPropertyDescriptor(view, STATE);
      // a slot that is not one of our epochs (an accessor, or another value) is foreign: left alone, no epoch
      if (d && !(hasOwn(d, 'value') && d.value && typeof d.value === 'object' && d.value.aocV695 === true)) { counters.hook_refused++; return null; }
      var st = d ? d.value : null;
      var pal = view._inventoryPalette;
      if (st && st.pal === pal && !st.retired) { return st; }
      if (st) { retire(st); }
      // preflight: nothing is written until every check passed
      if (!alive(view) || !pal || !(pal instanceof jQuery) || pal.length !== 1 || hasOwn(pal, 'stonehearthItemPalette') || !Object.isExtensible(pal)) { counters.hook_refused++; return null; }
      if (REFUSED && REFUSED.has(pal[0])) { counters.refused_epoch++; return null; }
      var root = typeof view.$ === 'function' ? view.$() : null;
      if (!root || !root[0]) { counters.hook_refused++; return null; }
      var tab = root.find('#inventoryTab');
      var btn = root.find('#inventoryTabButton');
      if (tab.length !== 1 || btn.length !== 1 || !tab[0].contains(pal[0])) { counters.hook_refused++; return null; }
      var inst = jQuery.data(pal[0], 'stonehearth-stonehearthItemPalette');
      var PW = jQuery.stonehearth.stonehearthItemPalette;
      if (!inst || !(inst instanceof PW) || !inst.options || inst.options.filter !== DEFAULT_FILTER) { counters.hook_refused++; return null; }
      if (typeof window.MutationObserver !== 'function' || !Object.getOwnPropertyDescriptor(view, STATE) && !Object.isExtensible(view)) { counters.hook_refused++; return null; }
      st = { aocV695: true, view: view, pal: pal, inst: inst, tab: tab[0], btn: btn[0], j: [], live: false, building: true, retired: false,
             quarantined: false, inFlight: false, revealRequested: false, r: 0, pending: null, debt: null,
             applied: inst._itemArr ? null : { list: [], cats: [] } };
      var own = makeOwn(st);
      var onClick = function () { flush(st, 'click'); };
      var obs = new MutationObserver(function () {
         if (st.building) { st.revealRequested = true; return; }
         if (st.pending && !hiddenCertain(st)) { flush(st, 'mutation'); }
      });
      // the journal: own method -> exact click handler -> own observer -> view slot. Each undo is booked BEFORE its
      // write and checks ownership, so a write that lands and then throws is undone too
      try {
         st.j.push(function () {
            var dp = Object.getOwnPropertyDescriptor(pal, 'stonehearthItemPalette');
            if (dp && dp.value === own) { delete pal.stonehearthItemPalette; }
         });
         Object.defineProperty(pal, 'stonehearthItemPalette', { value: own, writable: true, configurable: true, enumerable: false });
         // a direct handler on the tab button runs before the body delegate that shows the tab page
         st.j.push(function () { jQuery(st.btn).off('click.aocV695', onClick); });
         jQuery(st.btn).on('click.aocV695', onClick);
         st.j.push(function () { obs.disconnect(); });
         obs.observe(st.tab, { attributes: true, attributeFilter: ['style', 'class'] });
         st.j.push(function () {
            var dv = Object.getOwnPropertyDescriptor(view, STATE);
            if (dv && dv.value === st) { delete view[STATE]; }
         });
         Object.defineProperty(view, STATE, { value: st, writable: true, configurable: true, enumerable: false });
      } catch (e) {
         st.live = false;
         st.building = false;
         st.retired = true;
         undo(st);
         if (REFUSED) { REFUSED.set(pal[0], true); }
         fault(e);
         return null;
      }
      st.live = true;
      st.building = false;
      st.revealRequested = false;   // nothing can be pending while the epoch is armed
      counters.hooked++;
      return st;
   }

   api.signatureOf = signatureOf;
   api.stateOf = function (view) { var d = view && Object.getOwnPropertyDescriptor(view, STATE); return d ? d.value : null; };
   api.pins = { town_throttle: TOWN_THROTTLE, town_items: TOWN_ITEMS, town_count: TOWN_COUNT, town_teardown: TOWN_TEARDOWN,
                pal_update: PAL_UPDATE, pal_inner: PAL_INNER, pal_category: PAL_CATEGORY, superwrappers: EMBER_SUPERWRAPPERS.slice() };

   // ---- install -----------------------------------------------------------------------------------------------------
   // the prefilter on the Town's throttled _updateItems entry; the captured throttle wrapper runs once with the same
   // this/arguments, and it is never released: a prefilter that is not enabled passes every call straight to it
   function makeWrap(orig) {
      return function () {
         if (!enabled) { return orig.apply(this, arguments); }
         counters.calls++;
         try { ensure(this); } catch (e) { fault(e); }
         depth++;
         try { return orig.apply(this, arguments); } finally { depth--; }
      };
   }
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthTownView;
      if (!C || typeof C.proto !== 'function' || typeof C.reopen !== 'function') { return skip('App.StonehearthTownView is not an Ember class'); }
      var P = C.proto();
      var live = P._updateItems;
      if (api.wrapper && (live === api.wrapper || (live && live.wrappedFunction === api.wrapper))) { return skip('already applied (the prototype carries this prefilter)', enabled ? 'installed' : counters.install_state); }
      if (typeof live !== 'function' || live.wrappedFunction || signatureOf(live) !== TOWN_THROTTLE) { return skip('the Town _updateItems slot is not the throttle wrapper: read ' + describe(live)); }
      if (signatureOf(P.getItemsFromUri) !== TOWN_ITEMS) { return skip('Town getItemsFromUri body signature differs: read ' + describe(P.getItemsFromUri)); }
      if (signatureOf(P._updateInventoryCountClass) !== TOWN_COUNT) { return skip('Town _updateInventoryCountClass body signature differs: read ' + describe(P._updateInventoryCountClass)); }
      if (signatureOf(P.willDestroyElement) !== TOWN_TEARDOWN) { return skip('Town willDestroyElement body signature differs: read ' + describe(P.willDestroyElement)); }
      var PW = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette;
      if (typeof PW !== 'function' || !PW._proto || !PW.prototype.options) { return skip('the item palette is not a jQuery UI widget class'); }
      if (signatureOf(PW._proto.updateItems) !== PAL_UPDATE) { return skip('palette updateItems body signature differs: read ' + describe(PW._proto.updateItems)); }
      if (signatureOf(PW._proto._updateItems) !== PAL_INNER) { return skip('palette _updateItems body signature differs: read ' + describe(PW._proto._updateItems)); }
      if (signatureOf(PW._proto._addCategoryForItem) !== PAL_CATEGORY) { return skip('palette _addCategoryForItem body signature differs: read ' + describe(PW._proto._addCategoryForItem)); }
      if (typeof PW.prototype.options.filter !== 'function' || !window.radiant || typeof radiant.each !== 'function') { return skip('palette default filter or radiant.each missing'); }
      if (typeof window.MutationObserver !== 'function') { return skip('no MutationObserver on this page'); }
      var W = makeWrap(live);
      api.wrapper = W;
      api.original = live;
      DEFAULT_FILTER = PW.prototype.options.filter;
      try {
         C.reopen({ _updateItems: W });
         var now = C.proto()._updateItems;
         if (now !== W && !(now && now.wrappedFunction === W && EMBER_SUPERWRAPPERS.indexOf(sigText(normText(now))) >= 0)) { throw new Error('reopen did not land: ' + describe(now)); }
      } catch (e) {
         // the prefilter stays disabled: wherever Ember applied it, it passes every call to the captured throttle
         return skip('install fault (reopen not confirmed; the prefilter stays an inert pass-through): ' + errText(e), 'rolled_back');
      }
      enabled = true;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (prefilter on the Town _updateItems throttle entry ' + TOWN_THROTTLE + ': palette updates deferred while '
         + 'the Inventory tab is hidden, membership changes applied in order, the pending map applied before the tab is shown, '
         + 'a bridge throw quarantines the palette; count and capacity warning untouched; kill switch mods.aoc.v695_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the kill switch, fail-closed on a missing reply ---------------------------------------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthTownView && window.Ember && window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette && App.catalog) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('Town view class or item palette never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v695_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v695_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1f1c1ba9 */
