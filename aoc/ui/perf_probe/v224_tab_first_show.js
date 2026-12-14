(window._aocUiEntries = window._aocUiEntries || []).push('v224_tab_first_show');
// V-224 (CPU #5, green; Codex pre-GO required, remoted): ACE's storage view (stockpile.js) builds every tab while only
// one is shown. Its tracker observers (:600-680) rebuild the contents and both auto-craft palettes in afterRender and
// _updateRecipesList (:761-805) re-renders the auto-craft recipe table on every recipe/order change, whatever tab is
// visible; all .tabPage are display:none (stock stockpile.less :11-12) until _resumeLastTab (:874-889) or the gui.js
// tab handler shows one. The trace projection (:10-91), every RPC and the workshop loading are NOT changed here.
//
// Fix (gate mods.aoc.v224_fix, default on since 0.95 after its fix/control cells, kill switch mods.aoc.v224_fix=false;
// client page only, no save state):
// construction for a tab page that has never been shown since the view's element was inserted is held and applied,
// unchanged and in the original order, when that page is first shown. Invariant: work is only delayed, never
// reordered, merged or skipped, except that it is dropped when the view is torn down before the page was shown.
//   * Palettes: the view's own three palette handles (view._inventoryPalette etc., created by didInsertElement
//     :209-242) get an own stonehearthItemPalette method. While the palette's page has never been shown, its
//     updateItems/setSkipCategories calls are queued; everything else goes to the widget bridge unchanged. The queue
//     is replayed through the bridge when the page is shown (its 'show' event from helpers.js $.fn.show, i.e. before
//     the display change; a MutationObserver on style/class is the backstop before the next paint), when an update
//     arrives while the page is already shown, at QUEUE_CAP updates, before any other widget method, and before an
//     update that would start item_palette.js :181-204 (farmer job trace / get_all_crops RPC), so those remote calls
//     keep their stock timing. Held maps are fresh per call and the client catalog is loaded once, so a replayed
//     update reads what the original would have read.
//   * Recipe list: _updateRecipesList runs its stock body at the stock time (all reads and throws unchanged) with
//     the view's set() captured for its single set('autoCraftRecipes', ...); the captured list is published when the
//     recipe page is first shown, inside Ember.run so the table renders before the display change, unless another
//     set('autoCraftRecipes') happened after the capture (then stock's last value is already in place).
// Seams: didInsertElement (wrapped as a black box; attaches after the live chain) and _updateRecipesList (stock body
// pinned, Ember observer called by name) on the class prototype, so later reopens chain onto them. The tracker
// observer slots belong to V-162 (default on) and are not touched; V-162's per-instance palette wrappers sit below
// the bridge, so a replay inside the 'show' event reaches them while the page is still hidden: V-162 applies the
// first and every membership-changing update and flushes the rest in its own MutationObserver, before the paint.
// A reused view (zones_mode.js :137 set('uri')) keeps its state: updates for every uri stay queued in call order.
// Teardown: the first palette 'destroy' from willDestroyElement (:113) drops queued work, unbinds the handler,
// disconnects the observer and deletes the handle methods; once every unit is live the view is released the same way.
// Install: the ACE extend hash with pinned didInsertElement, willDestroyElement, tracker observers,
// _updateShowCategories and _updateRecipesList bodies, the live _updateRecipesList still that body, the palette
// widget's raw updateItems/setSkipCategories/_getRootUri/_getCount pinned, MutationObserver present; otherwise SKIPPED.
// Bounded receipt: one `V224 DELIVERED #1` row the first time natural work for a hidden tab was held that a build
// would show: a palette map with an entry the palette displays (catalog icon, count > 0) or a non-empty recipe list.
// With V-162 on, the first such palette map is one V-162 would have built at once (its first update, or a
// membership change from an empty palette), so the receipt never claims V-162's compression. Cell traffic
// (window._aocV224.cell_active, or an own _aocV224Cell === true on the view) is booked as cell_held. ES5.
(function () {
   var TAG = '[aoc] PATCH v224_fix';
   var MAX_FAULT_ROWS = 3;
   var QUEUE_CAP = 4;
   // G-1072: skip-only calls are bounded separately so a skip flood cannot hold an unbounded queue; graduation at
   // either cap replays ALL queued ops in call order (at most 3 updates + 7 skips held, 11 at the crossing).
   var SKIP_CAP = 8;
   var WIDGET_DATA = 'stonehearth-stonehearthItemPalette';
   var STATE = '_aocV224';
   var TEMPLATE = 'stonehearthStockpile';
   var PALETTES = [['_inventoryPalette', 'contentsTab'], ['_ingredientPalette', 'autoCraftContentsTab'], ['_outputPalette', 'autoCraftContentsTab']];
   var RECIPE_TAB = 'autoCraftTab';
   var counters = { install_state: 'none', installed: 0, attached: 0, attach_skipped: 0, live_views: 0, released_views: 0,
                    held_updates: 0, held_skips: 0, cell_held: 0, released_show: 0, released_mo: 0, released_visible: 0,
                    graduated_cap: 0, graduated_skip_cap: 0, graduated_crop: 0, graduated_method: 0, replayed_ops: 0, dropped_ops: 0,
                    never_built: 0, recipe_captured: 0, recipe_published: 0, recipe_superseded: 0, recipe_dropped: 0,
                    faults: 0, delivered: 0 };
   var api = window._aocV224 = { counters: counters, cell_active: false, pins: null };
   var LIVE_DIE = null;   // the didInsertElement slot found at install
   var ORIG_URL = null;   // ACE _updateRecipesList
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function fault(where, e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault in ' + where + ' (stock order kept, error rethrown): ' + errText(e)); }
   }
   // A replayed stock call that throws is reported as stock would report it: uncaught, once.
   function rethrowLater(e) { setTimeout(function () { throw e; }, 0); }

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
   function signatureOf(fn) {
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }

   // ACE stockpile.js 100C78236723CE92BB9DD0C65DE6E0722EE0BC9EEF69EABEAF01746B2D20CDB6 (extend hash bodies) and
   // item_palette.js 163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394 (widget _proto bodies).
   var PINS = {
      didInsertElement: '44915882/11257', willDestroyElement: 'fe25edf2/1409', _updateStockedItems: '8233ac3b/1073',
      _updateIngredients: '7e92279b/862', _updateOutput: 'e8cdc461/850', _updateShowCategories: 'c4bc237f/376',
      _updateRecipesList: 'f38902f4/1161',
      updateItems: '77e4c40a/2002', setSkipCategories: '083939ff/135', _getRootUri: '54973df8/230', _getCount: '54cec8f0/151'
   };
   var VIEW_PINS = ['didInsertElement', 'willDestroyElement', '_updateStockedItems', '_updateIngredients', '_updateOutput',
                    '_updateShowCategories', '_updateRecipesList'];
   var WIDGET_PINS = ['updateItems', 'setSkipCategories', '_getRootUri', '_getCount'];
   api.pins = PINS;
   api.signatureOf = signatureOf;

   // ---- per view state ---------------------------------------------------------------------------------------------
   function stateOf(view) {
      var d = view && Object.getOwnPropertyDescriptor(view, STATE);
      return (d && hasOwn(d, 'value') && d.value && !d.value.done) ? d.value : null;
   }
   function shown(el) {
      try { return $.css(el, 'display') !== 'none'; } catch (e) { return true; }
   }
   function bridge() { return $.fn.stonehearthItemPalette; }
   function isCell(st) {
      if (api.cell_active === true) { return true; }
      var d = st.view && Object.getOwnPropertyDescriptor(st.view, '_aocV224Cell');
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function hasEntries(o) {
      var n = 0;
      radiant.each(o, function () { n++; });
      return n > 0;
   }
   // item_palette.js updateItems :153-179 and _updateItems :239: true when the map has an entry the palette displays.
   // A non-auto-crafter's auto-craft palettes are fed empty maps; those holds never book the receipt.
   function displayable(pu, itemMap) {
      var inst = pu.$p.data(WIDGET_DATA);
      if (!inst || !itemMap || typeof itemMap !== 'object') { return false; }
      var hit = false;
      radiant.each(itemMap, function (k, v) {
         if (hit || !v || typeof v !== 'object') { return; }
         var uri = inst._getRootUri(v);
         var cd = uri && App.catalog.getCatalogData(uri);
         if (cd && cd.icon && (inst.options.showZeroes || inst._getCount(v) > 0)) { hit = true; }
      });
      return hit;
   }
   // test() runs only while the receipt is still open, so a booked page pays nothing per hold.
   function book(st, what, test) {
      if (isCell(st)) { counters.cell_held++; return; }
      if (counters.delivered > 0 || !test()) { return; }
      counters.delivered = 1;
      jslog('[aoc] V224 DELIVERED #1 work for a hidden storage tab was held (' + what + '; stock builds it while the tab'
         + ' page is hidden, here it runs unchanged when the page is first shown and is dropped if it never is)');
   }

   // item_palette.js updateItems :153-204 decides the remote calls; this reads the same inputs without side effects.
   function wouldStartCrop(pu, itemMap) {
      var inst = pu.$p.data(WIDGET_DATA);
      if (!inst) { return true; }
      if (inst._unlocked_crops_trace != null && inst._all_crops) { return false; }
      var hit = false;
      radiant.each(itemMap, function (k, v) {
         if (hit) { return; }
         var uri = inst._getRootUri(v);
         if (uri) {
            var cd = App.catalog.getCatalogData(uri);
            if (cd && cd.icon && cd.unlocks_crop) { hit = true; }
         }
      });
      return hit;
   }
   function replay(pu) {
      var ops = pu.ops;
      pu.ops = [];
      pu.updates = 0;
      pu.skips = 0;
      for (var i = 0; i < ops.length; i++) {
         counters.replayed_ops++;
         try { bridge().apply(pu.$p, ops[i]); } catch (e) { fault('replay ' + pu.name, e); rethrowLater(e); }
      }
   }
   function goLive(st, pu, counter) {
      if (pu.mode !== 'staged') { return; }
      pu.mode = 'live';
      counters[counter]++;
      replay(pu);
   }
   function publishRecipes(st, u, counter) {
      if (u.mode !== 'staged') { return; }
      u.mode = 'live';
      counters[counter]++;
      if (!u.has) { return; }
      var view = st.view;
      var list = u.captured;
      var base = u.base;
      u.has = false;
      u.captured = null;
      u.base = null;
      if (view.get('autoCraftRecipes') !== base) { counters.recipe_superseded++; return; }
      try {
         Ember.run(function () { view.set('autoCraftRecipes', list); });
         counters.recipe_published++;
      } catch (e) { fault('recipe publish', e); rethrowLater(e); }
   }
   function settle(st) {
      for (var i = 0; i < st.units.length; i++) { if (st.units[i].mode === 'staged') { return; } }
      release(st, false);
      counters.released_views++;
   }
   // Releases the view: nothing of this module stays on it. drop=true discards queued work (teardown).
   function release(st, drop) {
      if (st.done) { return; }
      st.done = true;
      for (var i = 0; i < st.units.length; i++) {
         var u = st.units[i];
         if (drop && u.mode === 'staged') {
            if (u.kind === 'palette') {
               counters.dropped_ops += u.ops.length;
               if (u.updates > 0) { counters.never_built++; }
               u.ops = [];
               u.updates = 0;
               u.skips = 0;
            } else if (u.has) {
               counters.recipe_dropped++;
               u.has = false;
               u.captured = null;
               u.base = null;
            }
         }
         u.mode = 'dead';
         if (u.kind === 'palette') { try { delete u.$p.stonehearthItemPalette; } catch (e) { fault('handle restore', e); } }
      }
      if (st.mo) { try { st.mo.disconnect(); } catch (e2) { fault('observer disconnect', e2); } st.mo = null; }
      if (st.showFn) { try { st.$root.off('show', '.tabPage', st.showFn); } catch (e3) { fault('show unbind', e3); } st.showFn = null; }
      try { delete st.view[STATE]; } catch (e4) { fault('state delete', e4); }
      counters.live_views--;
   }
   function onShown(st, el, counter) {
      if (st.done) { return; }
      for (var i = 0; i < st.units.length; i++) {
         var u = st.units[i];
         if (u.mode !== 'staged' || u.tab !== el) { continue; }
         if (u.kind === 'palette') { goLive(st, u, counter); } else { publishRecipes(st, u, counter); }
      }
      settle(st);
   }
   function onMutation(st) {
      for (var i = 0; i < st.units.length && !st.done; i++) {
         var u = st.units[i];
         if (u.mode === 'staged' && shown(u.tab)) { onShown(st, u.tab, 'released_mo'); }
      }
   }
   function holdUpdate(st, pu, $p, args) {
      if (shown(pu.tab)) {
         goLive(st, pu, 'released_visible');
         settle(st);
         return bridge().apply($p, args);
      }
      var start;
      try { start = wouldStartCrop(pu, args[1]); } catch (e) { start = true; }
      if (start) {
         goLive(st, pu, 'graduated_crop');
         settle(st);
         return bridge().apply($p, args);
      }
      pu.ops.push(args);
      pu.updates++;
      counters.held_updates++;
      try { book(st, pu.name + ' update', function () { return displayable(pu, args[1]); }); } catch (e2) { fault('receipt', e2); }
      if (pu.updates >= QUEUE_CAP) {
         goLive(st, pu, 'graduated_cap');
         settle(st);
      }
      return $p;
   }
   function handleFor(st, pu) {
      return function (method) {
         if (typeof method !== 'string' || st.done) { return bridge().apply(this, arguments); }
         if (method === 'destroy') {
            release(st, true);
            return bridge().apply(this, arguments);
         }
         if (pu.mode !== 'staged') { return bridge().apply(this, arguments); }
         var args = Array.prototype.slice.call(arguments);
         if (method === 'updateItems') { return holdUpdate(st, pu, this, args); }
         if (method === 'setSkipCategories') {
            pu.ops.push(args);
            pu.skips++;
            counters.held_skips++;
            if (pu.skips >= SKIP_CAP) {
               goLive(st, pu, 'graduated_skip_cap');
               settle(st);
            }
            return this;
         }
         goLive(st, pu, 'graduated_method');
         settle(st);
         return bridge().apply(this, arguments);
      };
   }
   function attach(view) {
      if (!view || view.isDestroying || view.isDestroyed || hasOwn(view, STATE)) { return; }
      var $root = view.$();
      if (!$root || $root.length !== 1) { counters.attach_skipped++; return; }
      var st = { view: view, $root: $root, units: [], recipe: null, showFn: null, mo: null, done: false };
      var i;
      var tabs = [];
      for (i = 0; i < PALETTES.length; i++) {
         var $p = view[PALETTES[i][0]];
         var tab = view.$('#' + PALETTES[i][1]);
         if (!$p || !$p.jquery || $p.length !== 1 || hasOwn($p, 'stonehearthItemPalette') || !$p.data(WIDGET_DATA)
               || tab.length !== 1 || $p.closest('.tabPage')[0] !== tab[0]) {
            counters.attach_skipped++;
            return;
         }
         st.units.push({ kind: 'palette', name: PALETTES[i][0], $p: $p, tab: tab[0], mode: shown(tab[0]) ? 'live' : 'staged',
                         ops: [], updates: 0, skips: 0 });
      }
      var rt = view.$('#' + RECIPE_TAB);
      if (rt.length === 1) {
         st.recipe = { kind: 'recipe', name: 'recipes', tab: rt[0], mode: shown(rt[0]) ? 'live' : 'staged', has: false, captured: null, base: null };
         st.units.push(st.recipe);
      }
      Object.defineProperty(view, STATE, { value: st, configurable: true, writable: true, enumerable: false });
      counters.attached++;
      counters.live_views++;
      for (i = 0; i < st.units.length; i++) {
         if (st.units[i].kind === 'palette') { st.units[i].$p.stonehearthItemPalette = handleFor(st, st.units[i]); }
         if (st.units[i].mode === 'staged' && tabs.indexOf(st.units[i].tab) < 0) { tabs.push(st.units[i].tab); }
      }
      if (!tabs.length) { settle(st); return; }
      st.showFn = function (e) {
         if (e.target !== this) { return; }
         try { onShown(st, this, 'released_show'); } catch (e2) { fault('show', e2); }
      };
      $root.on('show', '.tabPage', st.showFn);
      st.mo = new MutationObserver(function () {
         try { onMutation(st); } catch (e3) { fault('observer', e3); }
      });
      for (i = 0; i < tabs.length; i++) { st.mo.observe(tabs[i], { attributes: true, attributeFilter: ['style', 'class'] }); }
   }

   // ---- the two replaced prototype methods ---------------------------------------------------------------------------
   var WRAP_DIE = function () {
      var r = LIVE_DIE.apply(this, arguments);
      try { attach(this); } catch (e) { counters.attach_skipped++; fault('attach', e); }
      return r;
   };
   var WRAP_URL = function () {
      var st = stateOf(this);
      var u = st && st.recipe;
      if (!u || u.mode !== 'staged') { return ORIG_URL.apply(this, arguments); }
      if (shown(u.tab)) {
         publishRecipes(st, u, 'released_visible');
         settle(st);
         return ORIG_URL.apply(this, arguments);
      }
      if (hasOwn(this, 'set')) {
         publishRecipes(st, u, 'graduated_method');
         settle(st);
         return ORIG_URL.apply(this, arguments);
      }
      var self = this;
      var realSet = this.set;
      var base = this.get('autoCraftRecipes');
      var got = false;
      var value = null;
      this.set = function (key, v) {
         if (key === 'autoCraftRecipes' && !got) { got = true; value = v; return v; }
         return realSet.apply(this, arguments);
      };
      var r;
      try { r = ORIG_URL.apply(self, arguments); }
      finally { delete self.set; }
      if (got) {
         u.has = true;
         u.captured = value;
         u.base = base;
         counters.recipe_captured++;
         try { book(st, 'auto-craft recipe list', function () { return hasEntries(value); }); } catch (e) { fault('receipt', e); }
      }
      return r;
   };
   api.attach = attach;
   api.stateOf = stateOf;

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function findHashes(mixin, depth, out) {
      if (!mixin || depth > 40) { return; }
      var p = mixin.properties;
      if (p && p.templateName === TEMPLATE) { out.push(p); }
      var ms = mixin.mixins;
      if (ms && typeof ms.length === 'number') { for (var i = 0; i < ms.length; i++) { findHashes(ms[i], depth + 1, out); } }
   }
   function copyMeta(from, to) {
      var keys = ['__ember_observes__', '__ember_observesBefore__', '__ember_listens__'];
      for (var i = 0; i < keys.length; i++) { if (from && from[keys[i]]) { to[keys[i]] = from[keys[i]]; } }
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthStockpileView;
      if (!C || typeof C.proto !== 'function' || !C.PrototypeMixin) { return skip('App.StonehearthStockpileView is not an Ember class'); }
      if (typeof MutationObserver !== 'function') { return skip('MutationObserver missing'); }
      if (!window.Ember || typeof Ember.run !== 'function') { return skip('Ember.run missing'); }
      if (!App.catalog || typeof App.catalog.getCatalogData !== 'function') { return skip('App.catalog missing'); }
      if (typeof $.fn.stonehearthItemPalette !== 'function') { return skip('the item palette bridge is missing'); }
      var W = $.stonehearth && $.stonehearth.stonehearthItemPalette;
      if (!W || !W._proto) { return skip('the item palette widget is not a jQuery UI factory widget'); }
      var i;
      for (i = 0; i < WIDGET_PINS.length; i++) {
         if (signatureOf(W._proto[WIDGET_PINS[i]]) !== PINS[WIDGET_PINS[i]]) { return skip('item palette ' + WIDGET_PINS[i] + ' differs: read ' + signatureOf(W._proto[WIDGET_PINS[i]])); }
      }
      var hashes = [];
      findHashes(C.PrototypeMixin, 0, hashes);
      if (hashes.length !== 1) { return skip('expected one ' + TEMPLATE + ' extend hash, found ' + hashes.length); }
      var H = hashes[0];
      for (i = 0; i < VIEW_PINS.length; i++) {
         if (signatureOf(H[VIEW_PINS[i]]) !== PINS[VIEW_PINS[i]]) { return skip(VIEW_PINS[i] + ' body differs: read ' + signatureOf(H[VIEW_PINS[i]])); }
      }
      var P = C.proto();
      if (P.didInsertElement === WRAP_DIE || P._updateRecipesList === WRAP_URL) { return skip('already applied (the prototype carries this module)', 'installed'); }
      if (P._updateRecipesList !== H._updateRecipesList) { return skip('_updateRecipesList has another owner on the prototype'); }
      var names = ['didInsertElement', '_updateRecipesList'];
      for (i = 0; i < names.length; i++) {
         var d = Object.getOwnPropertyDescriptor(P, names[i]);
         if (!d || !hasOwn(d, 'value') || typeof d.value !== 'function' || d.writable !== true) { return skip('the prototype ' + names[i] + ' slot is not a plain writable function'); }
      }
      var liveDie = P.didInsertElement;
      var liveUrl = P._updateRecipesList;
      try {
         LIVE_DIE = liveDie;
         ORIG_URL = liveUrl;
         copyMeta(liveDie, WRAP_DIE);
         copyMeta(liveUrl, WRAP_URL);
         P.didInsertElement = WRAP_DIE;
         P._updateRecipesList = WRAP_URL;
         if (C.proto().didInsertElement !== WRAP_DIE || C.proto()._updateRecipesList !== WRAP_URL) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P.didInsertElement === WRAP_DIE) { P.didInsertElement = liveDie; } } catch (e2) {}
         try { if (P._updateRecipesList === WRAP_URL) { P._updateRecipesList = liveUrl; } } catch (e3) {}
         LIVE_DIE = null;
         ORIG_URL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.wraps = { didInsertElement: WRAP_DIE, _updateRecipesList: WRAP_URL };
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (hidden storage tab pages are built on first show: palette calls through the view\'s own handles '
         + 'are queued in order until the page is shown (show event, MutationObserver backstop; at most ' + QUEUE_CAP
         + ' updates; crop-unlock updates applied at once) and the recipe list ' + PINS._updateRecipesList
         + ' is published on first show; didInsertElement and _updateRecipesList replaced, tracker observers and trace '
         + 'projection untouched; default on, kill switch mods.aoc.v224_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply ---------------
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
         query('mods.aoc.v224_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v224_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 642564eb */
