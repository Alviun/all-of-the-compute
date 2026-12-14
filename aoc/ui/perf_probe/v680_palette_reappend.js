(window._aocUiEntries = window._aocUiEntries || []).push('v680_palette_reappend');
// V-680 (CPU #21, G916 source green): ACE item_palette.js _updateItems (:227-310) ends every update by sorting the
// palette's .category nodes by ordinal and re-appending all of them (:303-307). jQuery's appendTo -> append -> domManip
// -> buildFragment detaches every category into one fragment, scans each subtree and the fragment for scripts and
// inserts them again, even when the sorted nodes already are the palette's last children in that order.
//
// Fix (gate mods.aoc.v680_fix, default ON since G-1131, kill
// switch mods.aoc.v680_fix=false; client page only, no server body, no
// save state): a guarded replica of ACE _updateItems, identical to ACE's body except the one statement
// `categories.appendTo(self.palette);`, which runs unless the re-append provably would not change the DOM:
//   * the same sort runs first (same comparator, same input order), so the order checked is the order stock would apply;
//   * skipped only when the sorted nodes are exactly the last childNodes of the palette element (text and comment
//     nodes included), in that order, each with the palette element as direct parent;
//   * every category and its subtree must be inert under re-insertion: the category is one of the tags ACE builds and no
//     descendant matches anything outside that set (scripts, frames, media, form controls and custom elements go stock),
//     and the focused element (document.activeElement) is not inside a category;
//   * jQuery's live appendTo/append/domManip are the identities pinned at install (G-1077); a hook added later on any
//     of them runs stock, so the hook is called exactly as it would be without this module;
//   * G-1130: the inert and focus admission helpers are certified before they are called: each category is a div with
//     no own querySelector/contains slot whose prototype is the div prototype captured at install, no slot of any kind
//     sits between it and the captured owners, the owners still hold the captured native data values, and the
//     document resolves activeElement to the captured native prototype getter; all read through descriptors (no
//     getter runs). The helpers are then called through bound natives, never a property read;
//   * any doubt or fault runs the original append. The search filter call and all earlier statements are unchanged.
// Install: ACE's raw _updateItems (constructor._proto) must match its pin and the live prototype slot must be the
// jQuery UI 1.10.3 widget-factory proxy (min build as loaded, or the debug build); otherwise SKIPPED and ACE stays.
// V-694 owns _cacheSearchTags, V-681 owns _create; this module never reads or writes those slots. It owns an own
// _createWidget slot on the palette prototype only (a prefilter over the inherited, pinned jQuery UI body) that binds
// each new instance's cell ownership at construction.
// Bounded receipt: one `V680 DELIVERED #1` row the first time a natural update on a palette in the document keeps its
// categories in place. A palette constructed while a cell was active (its owner record, kept for the instance's
// lifetime, late callbacks included), window._aocV680.cell_active, an own _aocV680Cell === true on the widget instance,
// or a palette built before the install books kept_cell and never emits it. ES5.
// Addendum CR-757 (Codex G-1413, rule 9, same switch): ACE looks up the category's .downSection for every item row,
// but only a new row is appended to it (stock item_palette.js:114 already looks it up only then). The replica looks it
// up when the row is new, or when jQuery.fn.find or jQuery.find is no longer the pinned function captured at install
// (a foreign hook is still called exactly as stock calls it). Category creation and every append are unchanged.
(function () {
   var TAG = '[aoc] PATCH v680_fix';
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, calls: 0, kept: 0, kept_cell: 0, appended: 0, stock_empty: 0,
                    stock_parent: 0, stock_order: 0, stock_content: 0, stock_focus: 0, stock_hook: 0, stock_helper: 0,
                    owned: 0, check_faults: 0, delivered: 0, lookups_skipped: 0 };
   var api = window._aocV680 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null, inPlace: null };
   var ORIGINAL = null;
   var BASE_CW = null;
   var OWNER_KEY = '_aocV680Owner';
   var faultRows = 0;
   // G-1130 helper certification, captured at install: the div prototype, the owners of the native querySelector and
   // contains data slots and of the native activeElement getter, and bound calls of each
   var DIV_PROTO = null;
   var QS_OWNER = null;
   var NATIVE_QS = null;
   var CT_OWNER = null;
   var NATIVE_CT = null;
   var AE_OWNER = null;
   var AE_GET = null;
   var QS_CALL = null;
   var CT_CALL = null;
   var AE_CALL = null;
   var GOPD = Object.getOwnPropertyDescriptor;
   var GPO = Object.getPrototypeOf;
   var HAS_OWN = Function.prototype.call.bind(Object.prototype.hasOwnProperty);

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return HAS_OWN(o, k); }
   // native as Sizzle itself tests it (its rnative test on the function's text)
   function isNative(fn) {
      try { return typeof fn === 'function' && /^[^{]+\{\s*\[native \w/.test(String(fn)); }
      catch (e) { return false; }
   }
   function dataSlot(d) { return !!d && HAS_OWN(d, 'value') && !HAS_OWN(d, 'get') && !HAS_OWN(d, 'set'); }
   function getterSlot(d) { return !!d && HAS_OWN(d, 'get') && !HAS_OWN(d, 'value'); }
   // install only: the first object on o's chain with an own `name` slot, if that slot has the wanted native form
   function nativeOwner(o, name, accessor) {
      for (var depth = 0; o && depth < 16; depth++) {
         var d = GOPD(o, name);
         if (d) {
            if (accessor) { return (getterSlot(d) && isNative(d.get)) ? { owner: o, fn: d.get } : null; }
            return (dataSlot(d) && isNative(d.value)) ? { owner: o, fn: d.value } : null;
         }
         o = GPO(o);
      }
      return null;
   }
   // From o up to owner no object has a `name` slot of any kind, and owner still holds fn in the captured form. Read
   // through descriptors only, so no getter runs; a chain that never reaches owner is unknown.
   function chainHolds(o, name, owner, fn, accessor) {
      for (var depth = 0; o && depth < 16; depth++) {
         var d = GOPD(o, name);
         if (o === owner) { return accessor ? (getterSlot(d) && d.get === fn) : (dataSlot(d) && d.value === fn); }
         if (d) { return false; }
         o = GPO(o);
      }
      return false;
   }
   function helpersCertified(doc) {
      return chainHolds(DIV_PROTO, 'querySelector', QS_OWNER, NATIVE_QS, false)
         && chainHolds(DIV_PROTO, 'contains', CT_OWNER, NATIVE_CT, false)
         && chainHolds(doc, 'activeElement', AE_OWNER, AE_GET, true);
   }
   // one category: a div of the certified prototype with no own helper slot
   function categoryCertified(cat) {
      return GPO(cat) === DIV_PROTO && !GOPD(cat, 'querySelector') && !GOPD(cat, 'contains');
   }

   // ---- full-body guard (normalized text, FNV-1a 32 + length) --------------------------------------------------------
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
   function matches(pin, fn) { return signatureOf(fn) === pin; }
   function describe(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length + ' head="' + t.substring(0, 80) + '"';
   }
   // jQuery UI 1.10.3's per-method _super proxy: jquery-ui-1.10.3.min.js as loaded, and jquery-ui-1.10.3.js
   var FACTORY_PROXIES = ['152efe48/151', '25076c8a/263'];
   function isFactoryProxy(fn) { return FACTORY_PROXIES.indexOf(signatureOf(fn)) >= 0; }
   // ACE item_palette.js 163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394 _updateItems :227-310
   var ACE_UPDATE = '46eaa831/2293';
   // jQuery 2.1.4 as the page loads it (G-1077): the re-append chain appendTo -> append -> domManip. appendTo is the
   // text jQuery.each generates for every insertion alias, so the skip is certified on the live IDENTITIES captured at
   // install, not only on these signatures; a hook installed later on any of the three sends the update to stock.
   var JQ_PINS = { appendTo: '49e45ddb/146', append: '5aa52c67/152', domManip: '3d08f323/721' };
   // jQuery UI 1.10.3 $.Widget.prototype._createWidget: jquery-ui-1.10.3.min.js as loaded, and jquery-ui-1.10.3.js
   var CW_PINS = ['15af86ab/600', '02550f6f/869'];
   var JQ_LIVE = null;
   // jQuery 2.1.4's fn.find and Sizzle's jQuery.find (CR-757): pinned at install, compared by identity on every row
   var FIND_PINS = { fn: 'b5fbb480/289', engine: '3bbcfd97/958' };
   var JQ_FIND = null, JQ_ENGINE = null;
   // true when an existing row's .downSection lookup can be left out: its only reader is the append of a new row
   function lookupIdle(cat) {
      if (!JQ_FIND || !cat || cat.find !== JQ_FIND || jQuery.find !== JQ_ENGINE) { return false; }
      counters.lookups_skipped++;
      return true;
   }
   function chainIntact(categories) {
      var fn = window.jQuery && jQuery.fn;
      return !!(fn && JQ_LIVE && categories.appendTo === JQ_LIVE.appendTo && fn.appendTo === JQ_LIVE.appendTo
         && fn.append === JQ_LIVE.append && fn.domManip === JQ_LIVE.domManip);
   }

   // ---- the re-append decision ---------------------------------------------------------------------------------------
   // the tags ACE's palette and its callers build (category, title, item, icon, count text); anything else goes stock
   var INERT_TAGS = { DIV: 1, H2: 1, IMG: 1, SPAN: 1, P: 1, BR: 1, B: 1, I: 1, EM: 1, STRONG: 1 };
   var NOT_INERT = '*:not(div):not(h2):not(img):not(span):not(p):not(br):not(b):not(i):not(em):not(strong)';
   // 'kept' when appendTo would leave the DOM unchanged; otherwise the reason stock runs
   function inPlace(pal, cats) {
      var n = cats.length;
      if (!n) { return 'empty'; }
      if (!pal || pal.length !== 1 || !pal[0] || pal[0].nodeType !== 1) { return 'parent'; }
      var P = pal[0];
      var kids = P.childNodes;
      var off = kids.length - n;
      if (off < 0) { return 'order'; }
      for (var i = 0; i < n; i++) {
         var c = cats[i];
         if (!c || c.nodeType !== 1 || c.parentNode !== P) { return 'parent'; }
         if (kids[off + i] !== c) { return 'order'; }
      }
      var doc = P.ownerDocument;
      if (!doc || !helpersCertified(doc)) { return 'helper'; }
      for (var h = 0; h < n; h++) {
         if (!categoryCertified(cats[h])) { return 'helper'; }
      }
      var active = AE_CALL(doc);
      for (var j = 0; j < n; j++) {
         var cat = cats[j];
         if (INERT_TAGS[cat.nodeName] !== 1 || QS_CALL(cat, NOT_INERT) !== null) { return 'content'; }
         if (active && CT_CALL(cat, active)) { return 'focus'; }
      }
      return 'kept';
   }
   api.inPlace = inPlace;

   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function fault(e) {
      counters.check_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' check fault (categories re-appended as shipped): ' + errText(e)); }
   }
   function booked(self, n) {
      var od = GOPD(self, OWNER_KEY);
      var owner = dataSlot(od) ? od.value : null;
      if (!owner || owner.cell === true || api.cell_active === true || ownTrue(self, '_aocV680Cell')) { counters.kept_cell++; return; }
      counters.kept++;
      if (counters.delivered > 0) { return; }
      var P = self.palette[0];
      var doc = P.ownerDocument;
      if (!doc || !doc.body || !doc.body.contains(P)) { return; }
      counters.delivered = 1;
      jslog('[aoc] V680 DELIVERED #1 an item palette update kept ' + n + ' already ordered categories in place (stock detaches '
         + 'and re-appends every category on each update)');
   }
   // true: skip the re-append; false: run it as shipped
   function keep(self, categories) {
      counters.calls++;
      var intact;
      try { intact = chainIntact(categories); } catch (e0) { fault(e0); counters.appended++; return false; }
      if (!intact) { counters.stock_hook++; counters.appended++; return false; }
      var why;
      try { why = inPlace(self.palette, categories); } catch (e) { fault(e); counters.appended++; return false; }
      if (why !== 'kept') { counters['stock_' + why]++; counters.appended++; return false; }
      try { booked(self, categories.length); } catch (e2) { fault(e2); }
      return true;
   }

   // ACE _updateItems (:227-310) verbatim; the only change is the guarded re-append.
   var WRAP = function() {
      var self = this;

      // Start off with all items marked as not updated.
      var updated = {
         items: {},
         categories: {},
      };

      // Go through each item and update the corresponding DOM element for it.
      radiant.each(self._itemArr, function(i, item) {
         var itemCount = self._getCount(item);
         if (self.options.filter(item) && (self.options.showZeroes || itemCount > 0)) {
            var uri = self._getUri(item);
            var itemQuality = item.item_quality;
            var itemCategory = item.category;

            var itemElement = self._itemElements[uri] && self._itemElements[uri][itemQuality];
            var parent = self.palette;

            if (!self.options.skipCategories) {
               var categoryElement = self._categoryElements[itemCategory];

               if (!categoryElement) {
                  categoryElement = self._addCategoryForItem(item);
                  self._categoryElements[itemCategory] = categoryElement
               }
               if (!itemElement || !lookupIdle(categoryElement)) { parent = categoryElement.find('.downSection'); }
            }

            if (!self._searchTags[uri]) {
               // also cache search terms for this uri
               self._cacheSearchTags(uri, item);
            }

            if (!itemElement) {
               var itemElements = self._itemElements[uri];
               if (!itemElements) {
                  self._itemElements[uri] = {};
               }
               itemElement = self._addItemElement(item)
               self._itemElements[uri][itemQuality] = itemElement;
               parent.append(itemElement);
            }

            self._updateItemElement(itemElement, item, uri);

            updated.categories[item.category] = true;
            if (!updated.items[uri]) updated.items[uri] = {};
            updated.items[uri][itemQuality] = true;
         }
      });

      // Anything that is not marked as updated needs to be removed.
      radiant.each(self._itemElements, function(uri, itemQualities) {
         radiant.each(itemQualities, function(quality, el) {
            if (el != null && !(updated.items[uri] && updated.items[uri][quality])) {
               App.tooltipHelper.removeDynamicTooltip(el);
               el.remove();
               if (self._itemElements[uri]) {
                  self._itemElements[uri][quality] = null;
               }
            }
         });
      });

      radiant.each(self._categoryElements, function(category, el) {
         if (el != null && !updated.categories[category]) {
            App.tooltipHelper.removeDynamicTooltip(el);
            el.remove();
            self._categoryElements[category] = null;
         }
      });

      // ACE: added category sorting
      // now sort each category according to its ordinal
      var categories = $(self.palette).find('.category');
      categories.sort(function(a, b) {
         return +$(a).attr('ordinal') - +$(b).attr('ordinal');
      });
      if (!keep(self, categories)) { categories.appendTo(self.palette); }

      self._updateAllItemsSearchFilter();
   };

   // own _createWidget on the palette prototype: binds the new instance's cell ownership for its whole lifetime, then
   // runs the inherited jQuery UI body once with the same this/arguments and returns its result
   var CREATE_WIDGET = function () {
      try {
         if (!hasOwn(this, OWNER_KEY)) {
            Object.defineProperty(this, OWNER_KEY, { value: Object.freeze({ cell: api.cell_active === true }),
                                                     writable: false, configurable: false, enumerable: false });
            counters.owned++;
         }
      } catch (e) { fault(e); }
      return BASE_CW.apply(this, arguments);
   };

   api.wrapper = WRAP;
   api.createWidget = CREATE_WIDGET;
   api.signatureOf = signatureOf;
   api.pins = { ace_update: ACE_UPDATE, proxies: FACTORY_PROXIES.slice(), jquery: JQ_PINS, create_widget: CW_PINS.slice() };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var W = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette;
      if (typeof W !== 'function' || !W.prototype || !W._proto) { return skip('the item palette is not a jQuery UI widget class'); }
      var P = W.prototype;
      var live = P._updateItems;
      if (live === WRAP) { return skip('already applied (the prototype carries this replica)', 'installed'); }
      if (!matches(ACE_UPDATE, W._proto._updateItems)) { return skip('ACE _updateItems body signature differs: read ' + describe(W._proto._updateItems)); }
      if (!isFactoryProxy(live)) { return skip('the live _updateItems slot is not the widget factory proxy: read ' + describe(live)); }
      var d = Object.getOwnPropertyDescriptor(P, '_updateItems');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _updateItems slot is not a plain writable value'); }
      // the helpers as the page resolves them, read through descriptors: native data slots for a fresh div's
      // querySelector/contains and a native prototype getter for the document's activeElement, none of them own
      var probe = document.createElement('div');
      var oqs = nativeOwner(probe, 'querySelector', false);
      var oct = nativeOwner(probe, 'contains', false);
      var oae = nativeOwner(document, 'activeElement', true);
      if (!oqs || !oct || !oae || oqs.owner === probe || oct.owner === probe || oae.owner === document) {
         return skip('querySelector/contains/activeElement are not native prototype slots');
      }
      var cw = P._createWidget;
      if (hasOwn(P, '_createWidget') || !jQuery.Widget || cw !== jQuery.Widget.prototype._createWidget || CW_PINS.indexOf(signatureOf(cw)) < 0) {
         return skip('the palette _createWidget is not the inherited jQuery UI 1.10.3 body: read ' + describe(cw));
      }
      var jf = jQuery.fn;
      for (var k in JQ_PINS) {
         if (hasOwn(JQ_PINS, k) && !matches(JQ_PINS[k], jf[k])) { return skip('jQuery.fn.' + k + ' is not the pinned body: read ' + describe(jf[k])); }
      }
      try {
         JQ_LIVE = { appendTo: jf.appendTo, append: jf.append, domManip: jf.domManip };
         if (matches(FIND_PINS.fn, jf.find) && matches(FIND_PINS.engine, jQuery.find)) { JQ_FIND = jf.find; JQ_ENGINE = jQuery.find; }
         DIV_PROTO = GPO(probe);
         QS_OWNER = oqs.owner;
         NATIVE_QS = oqs.fn;
         CT_OWNER = oct.owner;
         NATIVE_CT = oct.fn;
         AE_OWNER = oae.owner;
         AE_GET = oae.fn;
         QS_CALL = Function.prototype.call.bind(NATIVE_QS);
         CT_CALL = Function.prototype.call.bind(NATIVE_CT);
         AE_CALL = Function.prototype.call.bind(AE_GET);
         BASE_CW = cw;
         ORIGINAL = live;
         P._createWidget = CREATE_WIDGET;
         P._updateItems = WRAP;
         if (W.prototype._updateItems !== WRAP || W.prototype._createWidget !== CREATE_WIDGET) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._updateItems === WRAP) { P._updateItems = live; } } catch (e2) {}
         try { if (hasOwn(P, '_createWidget') && P._createWidget === CREATE_WIDGET) { delete P._createWidget; } } catch (e3) {}
         ORIGINAL = null;
         BASE_CW = null;
         JQ_LIVE = null;
         JQ_FIND = null;
         JQ_ENGINE = null;
         DIV_PROTO = null;
         QS_OWNER = null;
         NATIVE_QS = null;
         CT_OWNER = null;
         NATIVE_CT = null;
         AE_OWNER = null;
         AE_GET = null;
         QS_CALL = null;
         CT_CALL = null;
         AE_CALL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (ACE _updateItems ' + ACE_UPDATE + ' -> replica with the category re-append skipped only when '
         + 'the sorted categories already are the palette\'s last children in that order, inert and unfocused; live slot '
         + signatureOf(live) + '; append chain pinned by identity; helpers certified through descriptors; cell ownership bound at '
         + 'construction; default on, kill switch mods.aoc.v680_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default ON: only false skips), fail-closed on a missing reply --------------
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
      if (window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette && window.radiant && window.App) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('item palette widget never became ready'); return; }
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
         query('mods.aoc.v680_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            // default ON since G-1131 (C-720 default-GO on B867515B): only an explicit false skips
            if (val === false) { skip('kill switch mods.aoc.v680_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file daa01f6b */
