(window._aocUiEntries = window._aocUiEntries || []).push('v162_hidden_palette_defer');
// V-162 palette part (P11; default on per C-720 after the fix/control cells, Codex G-1050 -- the canon's design is not closed, this is only its UI palette part):
// ACE's storage view builds all three item palettes (stockpile.js :209-242) and its tracker observers rebuild them on
// every tracker delivery (:600-680) whatever tab is shown; only one .tabPage is visible (:874-889, gui.js :43-52). A
// palette rebuild (item_palette.js updateItems :148-225 -> _updateItems :227-310) maps every entry through the
// catalog, sorts, touches every item element and re-sorts and re-appends every category. The trace projection, the
// workshop/recipe path (:710-805) and every remoted read are NOT changed here.
//
// Fix (gate mods.aoc.v162_fix, default on, kill switch mods.aoc.v162_fix=false; client page only, no save state):
// per palette instance of a storage view, an update that arrives while the palette's own .tabPage is display:none is
// deferred when it cannot change the palette's DOM order -- its item membership (uri, quality, category of every entry
// the palette would show, computed exactly as updateItems/_updateItems include them) equals the membership of the
// last update the palette really applied. Such an update only rewrites counts and re-runs the category sort, so:
//   * the latest deferred map is kept (older ones are superseded) together with the number K of deferred updates;
//   * when the tab page is shown (a MutationObserver on its style/class, i.e. before the next paint) the original
//     updateItems runs once with the latest map after K-1 replays of the palette's own category sort (:303-307), so
//     the DOM -- counts, element order, category order even under an unstable sort -- is what K stock updates leave;
//   * an update with a different membership, or one that would start the crop-unlock trace/RPC (:181-204), first
//     replays the K pending sorts and then runs the original at once, exactly in stock's order;
//   * setSkipCategories (the view's _updateShowCategories) flushes first; destroy drops the pending map and
//     disconnects the observer.
// The first update of a palette, a visible tab, a non-default palette filter and any unknown shape run the original.
// Seams: prefilters on the view's three tracker observers (:600-680, called by name by Ember) wrap each palette
// instance once (own updateItems/setSkipCategories/destroy that call the widget's prototype methods, then the
// marker), published only after the tab's reveal observer is observing. A failed observer leaves the instance stock
// and unmarked, so the next delivery retries; a failed publish is rolled back to the earlier own slots. The view's
// didInsertElement/willDestroyElement are left to their current owners (stockpile_timer_gate, popin_lifecycle_fixes).
// Install: the three observer bodies, the palette widget's raw bodies (constructor._proto: updateItems, _updateItems,
// setSkipCategories, _getRootUri, _getUri, _getCount) and MutationObserver must be present and pinned; otherwise
// SKIPPED and the page keeps the original.
// Bounded receipt: one `V162 DELIVERED #1` row the first time a natural update for a hidden tab was deferred. Cell
// traffic (window._aocV162.cell_active, or an own _aocV162Cell === true on the view) is booked as cell_deferred and
// never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v162_fix';
   var MAX_FAULT_ROWS = 3;
   var WIDGET_DATA = 'stonehearth-stonehearthItemPalette';
   var counters = { install_state: 'none', installed: 0, wrapped: 0, updates: 0, applied: 0, deferred: 0, cell_deferred: 0,
                    flushes: 0, flushed_updates: 0, replayed_sorts: 0, membership_changed: 0, crop_now: 0, first_update: 0,
                    visible: 0, foreign_filter: 0, skip_toggle_flushes: 0, dropped_on_destroy: 0, faults: 0, delivered: 0 };
   var api = window._aocV162 = { counters: counters, cell_active: false, pins: null };
   var ORIG = {};       // the view's three observer bodies
   var PROTO = null;    // the palette widget prototype (factory proxies)
   var DEFAULT_FILTER = null;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function fault(where, e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault in ' + where + ' (stock path kept): ' + errText(e)); }
   }

   // ---- body guard (the v683_focus_owner form: normalized text, FNV-1a 32 + length) ---------------------------------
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
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196 },
      { fnv: 'ee49ae14', len: 308 }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length === w.len && fnv1a(outer) === w.fnv) { return true; }
      }
      return false;
   }
   function signatureOf(fn) {
      if (typeof fn !== 'function') { return null; }
      var body;
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         body = normText(fn.wrappedFunction);
      } else {
         body = normText(fn);
      }
      return fnv1a(body) + '/' + body.length;
   }

   // ACE stockpile.js (100C78236723CE92BB9DD0C65DE6E0722EE0BC9EEF69EABEAF01746B2D20CDB6) and item_palette.js
   // (163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394).
   var PINS = {
      _updateStockedItems: '8233ac3b/1073', _updateIngredients: '7e92279b/862', _updateOutput: 'e8cdc461/850',
      updateItems: '77e4c40a/2002', _updateItems: '46eaa831/2293', setSkipCategories: '083939ff/135',
      _getRootUri: '54973df8/230', _getUri: '5ed50dec/119', _getCount: '54cec8f0/151'
   };
   var OBSERVERS = [['_updateStockedItems', '_inventoryPalette'], ['_updateIngredients', '_ingredientPalette'], ['_updateOutput', '_outputPalette']];

   // ---- membership: item_palette.js updateItems :153-179 and _updateItems :237-277 without touching DOM or items --------
   // Returns { keys: sorted text, crop: bool } or null for an unknown shape.
   function membership(inst, itemMap) {
      if (!itemMap || typeof itemMap !== 'object') { return null; }
      var keys = [];
      var crop = false;
      for (var k in itemMap) {
         if (!hasOwn(itemMap, k) || k.indexOf('__') === 0) { continue; }
         var v = itemMap[k];
         if (!v || typeof v !== 'object') { return null; }
         var root = inst._getRootUri(v);
         if (!root) { continue; }
         var cd = App.catalog.getCatalogData(root);
         if (!(cd && cd.icon)) { continue; }
         if (cd.unlocks_crop) { crop = true; }
         if (!(inst.options.showZeroes || inst._getCount(v) > 0)) { continue; }
         keys.push(String(inst._getUri(v)) + '\u0001' + String(v.item_quality || 1) + '\u0001' + String(v.category || cd.category));
      }
      keys.sort();
      return { keys: keys.join('\u0002'), crop: crop };
   }
   // item_palette.js _updateItems :303-307, the palette's own category sort
   function categorySort(self) {
      var categories = $(self.palette).find('.category');
      categories.sort(function(a, b) {
         return +$(a).attr('ordinal') - +$(b).attr('ordinal');
      });
      categories.appendTo(self.palette);
   }
   function tabHidden(st) {
      return !!st.tab && st.tab.nodeType === 1 && $.css(st.tab, 'display') === 'none';
   }
   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }

   // ---- per palette state ------------------------------------------------------------------------------------------------
   function replay(st, inst, n) {
      for (var i = 0; i < n; i++) { categorySort(inst); counters.replayed_sorts++; }
   }
   function flush(st, inst, why) {
      if (!st.pending) { return; }
      var map = st.pending;
      var k = st.k;
      st.pending = null;
      st.k = 0;
      counters.flushes++;
      counters.flushed_updates += k;
      if (why === 'toggle') { counters.skip_toggle_flushes++; }
      replay(st, inst, k - 1);
      PROTO.updateItems.call(inst, map);
      counters.applied++;
   }
   function booked(st) {
      if (api.cell_active === true || ownTrue(st.view, '_aocV162Cell')) { counters.cell_deferred++; return; }
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V162 DELIVERED #1 a storage palette update for a hidden tab was deferred (' + st.name + ', '
         + st.keysCount + ' items; stock rebuilds the hidden palette now, the deferred map is applied when the tab is shown)');
   }
   function update(st, inst, itemMap) {
      counters.updates++;
      var m = null;
      var hidden = false;
      try {
         hidden = tabHidden(st);
         if (inst.options.filter !== DEFAULT_FILTER) { counters.foreign_filter++; m = null; }
         else { m = membership(inst, itemMap); }
      } catch (e) {
         fault('membership', e);
         m = null;
      }
      var cropNow = !!(m && m.crop && (inst._unlocked_crops_trace == null || !inst._all_crops));
      if (m && hidden && st.keys !== null && m.keys === st.keys && !cropNow && !inst.isDestroyed) {
         st.pending = itemMap;
         st.k++;
         counters.deferred++;
         try { booked(st); } catch (e2) { fault('receipt', e2); }
         return;
      }
      if (!hidden) { counters.visible++; }
      else if (st.keys === null) { counters.first_update++; }
      else if (cropNow) { counters.crop_now++; }
      else { counters.membership_changed++; }
      // stock's order: the pending updates' sorts first, then this update
      var k = st.k;
      st.pending = null;
      st.k = 0;
      replay(st, inst, k);
      var r = PROTO.updateItems.call(inst, itemMap);
      counters.applied++;
      st.keys = m ? m.keys : null;
      st.keysCount = m ? (m.keys ? m.keys.split('\u0002').length : 0) : 0;
      return r;
   }
   // the instance slots a wrap publishes; the marker last, so it is only set once every method is in place
   var OWN_SLOTS = ['updateItems', 'setSkipCategories', 'destroy', '_aocV162'];
   function ownValue(o, k) {
      var d = Object.getOwnPropertyDescriptor(o, k);
      return (d && hasOwn(d, 'value')) ? d.value : undefined;
   }
   function disconnect(mo) {
      try { mo.disconnect(); return true; } catch (e) { fault('observer disconnect', e); return false; }
   }
   // Undoes a partial publish: a slot that still holds our value gets its earlier own descriptor back (none: deleted);
   // a slot another owner has taken since is left alone. True when none of our values is left on the instance.
   function unpublish(inst, saved, own) {
      var clean = true;
      for (var i = saved.length - 1; i >= 0; i--) {
         var s = saved[i];
         try {
            if (ownValue(inst, s.key) !== own[s.key]) { continue; }
            if (s.desc) { Object.defineProperty(inst, s.key, s.desc); } else { delete inst[s.key]; }
            if (ownValue(inst, s.key) === own[s.key]) { clean = false; }
         } catch (e) { clean = false; fault('rollback ' + s.key, e); }
      }
      return clean;
   }
   function wrap(view, prop) {
      var $p = view[prop];
      if (!$p || typeof $p.data !== 'function' || $p.length !== 1) { return; }
      var inst = $p.data(WIDGET_DATA);
      if (!inst || inst._aocV162 || typeof inst !== 'object') { return; }
      var tab = $p.closest('.tabPage');
      var st = { view: view, name: prop, tab: tab.length === 1 ? tab[0] : null, keys: null, keysCount: 0, pending: null, k: 0, mo: null };
      if (!st.tab) {   // marked, never deferred: not inside a tab page
         try { Object.defineProperty(inst, '_aocV162', { value: st, configurable: true, writable: true, enumerable: false }); } catch (e) {}
         return;
      }
      // The reveal observer is armed before anything is published. If its construction or observe throws, the instance
      // keeps stock's methods and carries no marker, and the next tracker delivery tries again.
      var mo = new MutationObserver(function () {
         if (!st.pending || tabHidden(st)) { return; }
         try { flush(st, inst, 'shown'); } catch (e3) { fault('flush', e3); }
      });
      try { mo.observe(st.tab, { attributes: true, attributeFilter: ['style', 'class'] }); }
      catch (e4) { disconnect(mo); throw e4; }
      st.mo = mo;
      var own = {
         updateItems: function (itemMap) { return update(st, this, itemMap); },
         setSkipCategories: function () {
            flush(st, this, 'toggle');
            return PROTO.setSkipCategories.apply(this, arguments);
         },
         destroy: function () {
            if (st.pending) { counters.dropped_on_destroy += st.k; }
            st.pending = null;
            st.k = 0;
            if (st.mo) { try { st.mo.disconnect(); } catch (e2) { fault('observer disconnect', e2); } st.mo = null; }
            return PROTO.destroy.apply(this, arguments);
         },
         _aocV162: st
      };
      var saved = [];
      try {
         for (var i = 0; i < OWN_SLOTS.length; i++) {
            var key = OWN_SLOTS[i];
            saved.push({ key: key, desc: Object.getOwnPropertyDescriptor(inst, key) });
            Object.defineProperty(inst, key, { value: own[key], configurable: true, writable: true, enumerable: key !== '_aocV162' });
            if (ownValue(inst, key) !== own[key]) { throw new Error(key + ' did not land'); }
         }
      } catch (e5) {
         // the observer is kept only while one of our methods could not be removed (its pending map still needs a reveal)
         if (unpublish(inst, saved, own) && disconnect(mo)) { st.mo = null; }
         throw e5;
      }
      counters.wrapped++;
   }
   function ensure(view) {
      if (!view || view.isDestroying || view.isDestroyed) { return; }
      for (var i = 0; i < OBSERVERS.length; i++) {
         try { wrap(view, OBSERVERS[i][1]); } catch (e) { fault('wrap', e); }
      }
   }
   function prefilter(name) {
      return function () {
         ensure(this);
         return ORIG[name].apply(this, arguments);
      };
   }
   var WRAPS = {};
   for (var w = 0; w < OBSERVERS.length; w++) { WRAPS[OBSERVERS[w][0]] = prefilter(OBSERVERS[w][0]); }
   api.wraps = WRAPS;
   api.membership = membership;
   api.signatureOf = signatureOf;
   api.pins = PINS;

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthStockpileView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthStockpileView is not an Ember class'); }
      if (typeof MutationObserver !== 'function') { return skip('MutationObserver missing'); }
      if (!window.App.catalog || typeof App.catalog.getCatalogData !== 'function') { return skip('App.catalog missing'); }
      var W = $.stonehearth && $.stonehearth.stonehearthItemPalette;
      if (!W || !W.prototype || !W._proto) { return skip('the item palette widget is not a jQuery UI factory widget'); }
      var raw = ['updateItems', '_updateItems', 'setSkipCategories', '_getRootUri', '_getUri', '_getCount'];
      for (var i = 0; i < raw.length; i++) {
         if (signatureOf(W._proto[raw[i]]) !== PINS[raw[i]]) { return skip('item palette ' + raw[i] + ' differs: read ' + signatureOf(W._proto[raw[i]])); }
         if (typeof W.prototype[raw[i]] !== 'function') { return skip('item palette ' + raw[i] + ' missing on the prototype'); }
      }
      if (typeof W.prototype.destroy !== 'function' || !W.prototype.options || typeof W.prototype.options.filter !== 'function') { return skip('item palette options/destroy missing'); }
      var P = C.proto();
      var lives = {};
      for (var j = 0; j < OBSERVERS.length; j++) {
         var n = OBSERVERS[j][0];
         var live = P[n];
         if (live === WRAPS[n]) { return skip('already applied (the prototype carries this prefilter)', 'installed'); }
         if (signatureOf(live) !== PINS[n]) { return skip(n + ' body differs: read ' + signatureOf(live)); }
         var d = Object.getOwnPropertyDescriptor(P, n);
         if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype ' + n + ' slot is not a plain writable value'); }
         lives[n] = live;
      }
      try {
         for (var a = 0; a < OBSERVERS.length; a++) {
            ORIG[OBSERVERS[a][0]] = lives[OBSERVERS[a][0]];
            P[OBSERVERS[a][0]] = WRAPS[OBSERVERS[a][0]];
         }
         for (var b = 0; b < OBSERVERS.length; b++) {
            if (C.proto()[OBSERVERS[b][0]] !== WRAPS[OBSERVERS[b][0]]) { throw new Error('assignment did not land'); }
         }
      } catch (e) {
         for (var c = 0; c < OBSERVERS.length; c++) {
            try { if (P[OBSERVERS[c][0]] === WRAPS[OBSERVERS[c][0]]) { P[OBSERVERS[c][0]] = lives[OBSERVERS[c][0]]; } } catch (e2) {}
         }
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      PROTO = W.prototype;
      DEFAULT_FILTER = W.prototype.options.filter;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (storage palettes on hidden tabs defer membership-preserving updates until shown, with the '
         + 'category sort replayed per deferred update; prefilters on _updateStockedItems ' + PINS._updateStockedItems
         + ', _updateIngredients ' + PINS._updateIngredients + ', _updateOutput ' + PINS._updateOutput + '; palette updateItems '
         + PINS.updateItems + '; trace projection untouched; default on, kill switch mods.aoc.v162_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply -------------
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
      if (window.App && App.StonehearthStockpileView && window.Ember && $.stonehearth && $.stonehearth.stonehearthItemPalette) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('storage view class never became ready'); return; }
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
         query('mods.aoc.v162_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v162_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d8b610ab */
