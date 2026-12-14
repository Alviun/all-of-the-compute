(window._aocUiEntries = window._aocUiEntries || []).push('v681_palette_has_local');
// V-681 (CPU #33, G916 source green): ACE item_palette.js's shared, throttled category filter (:400-431) asks
// `self.palette.find('.category').has('.item:not(.notInSearchFilter)')` (:419). jQuery 2.1.4's .has first collects every
// matching item under ALL categories into one target list (one selector run per category plus a document-order sort of
// the merged list) and then tests each category against that whole list with jQuery.contains until a hit, so the work is
// categories x visible items for a question each category can answer locally.
//
// Fix (gate mods.aoc.v681_fix, default ON since G-1131, kill
// switch mods.aoc.v681_fix=false; client page only, no server body, no
// save state): the same existence question asked locally, without touching the shared throttle or any global:
//   * a postfilter on the widget's _create gives each NEW palette's own jQuery object (inst.palette) an own `find` that
//     delegates to the live jQuery.fn.find and, only for the exact selector '.category', gives that one result object an
//     own `has`;
//   * that `has` answers only the exact target '.item:not(.notInSearchFilter)', only while jQuery.fn.has is still the
//     pinned jQuery 2.1.4 body and only for a collection of elements: this.filter(element.querySelector(target) !== null),
//     i.e. the same elements in the same order, the same pushStack shape and prevObject. Anything else delegates to the
//     live jQuery.fn.has with the same this/arguments, once;
//   * the local branch also needs jQuery.fn.find/filter to be the identities pinned at install and every category to
//     resolve querySelector/querySelectorAll to the native functions captured at install: stock .has reaches the DOM
//     through find and Sizzle's qSA, so a hook there must see stock traffic (G-1077/G-1129). G-1130: that resolution is
//     read through property descriptors only (no getter runs): no own slot on the element, its prototype exactly the
//     div prototype captured at install, no slot (data, accessor or custom) between it and the captured owner, and the
//     owner's slot still the captured native data value. The local query then calls the captured native through a
//     bound call, never a property read. Any other chain delegates to the live .has once;
//   * provenance: a palette records at creation whether a cell owned it; a receipt also needs it in the document.
//   * jQuery.fn.has, jQuery.fn.find, the throttle wrapper (its shared clock, context and pending tail call), the callback
//     body, add/removeClass, the searchBox state and every earlier filter step are untouched. Palettes created before
//     the install keep stock.
// Install: ACE's raw _create, _updateItemSearchFilter and the throttle wrapper on _updateAllItemsSearchFilter
// (constructor._proto) and jQuery's has (min and debug builds) must match their pins, and the live _create slot must be
// the jQuery UI 1.10.3 factory proxy; otherwise SKIPPED and the page keeps stock. V-680 owns _updateItems and V-694
// owns _cacheSearchTags; this module never reads or writes those slots.
// Bounded receipt: one `V681 DELIVERED #1` row the first time a natural filter run answers its categories locally.
// Cell traffic (window._aocV681.cell_active, or an own _aocV681Cell === true on the palette element) is booked as
// local_cell and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v681_fix';
   var MAX_FAULT_ROWS = 3;
   var SEL = '.item:not(.notInSearchFilter)';
   var counters = { install_state: 'none', installed: 0, created: 0, hooked: 0, hook_refused: 0, preexisting: 0,
                    local: 0, local_cell: 0, categories: 0, delegated_selector: 0, delegated_has: 0, delegated_shape: 0,
                    delegated_chain: 0, delegated_live: 0, detached: 0, hook_faults: 0, delivered: 0 };
   var api = window._aocV681 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null, has: null, find: null };
   var ORIGINAL = null;
   var FN_HAS = null;
   // G-1077/G-1129: the local branch runs only on the identities captured at install -- jQuery's find and filter (stock
   // .has reaches find through jQuery(target, this)) and the native Element querySelector/querySelectorAll the stock
   // Sizzle path ends in. An own or prototype hook on any of them, or a non-native body, delegates to the live .has.
   var FN_FIND = null;
   var FN_FILTER = null;
   var NATIVE_QS = null;
   var NATIVE_QSA = null;
   // G-1130: the objects that own those native data slots, the div prototype the categories carry, and a bound call of
   // the native querySelector (later changes to Function.prototype.call cannot reach it)
   var QS_OWNER = null;
   var QSA_OWNER = null;
   var DIV_PROTO = null;
   var QS_CALL = null;
   var GOPD = Object.getOwnPropertyDescriptor;
   var GPO = Object.getPrototypeOf;
   var HAS_OWN = Function.prototype.call.bind(Object.prototype.hasOwnProperty);
   var OWNER_KEY = '_aocV681Owner';
   var faultRows = 0;
   // native as Sizzle itself tests it (its rnative test on the function's text)
   function isNative(fn) {
      try { return typeof fn === 'function' && /^[^{]+\{\s*\[native \w/.test(String(fn)); }
      catch (e) { return false; }
   }

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return HAS_OWN(o, k); }
   // a plain data descriptor (no getter or setter)
   function dataSlot(d) { return !!d && HAS_OWN(d, 'value') && !HAS_OWN(d, 'get') && !HAS_OWN(d, 'set'); }
   // The first object on o's chain that has an own `name` slot and its native data value, or null (install only).
   function nativeOwner(o, name) {
      for (var depth = 0; o && depth < 16; depth++) {
         var d = GOPD(o, name);
         if (d) { return (dataSlot(d) && isNative(d.value)) ? { owner: o, fn: d.value } : null; }
         o = GPO(o);
      }
      return null;
   }
   // From proto up to owner no object has a `name` slot of any kind, and owner still holds fn as plain data. Read through
   // descriptors only, so no getter runs; a chain that never reaches owner is unknown.
   function chainHolds(proto, name, owner, fn) {
      var o = proto;
      for (var depth = 0; o && depth < 16; depth++) {
         var d = GOPD(o, name);
         if (o === owner) { return dataSlot(d) && d.value === fn; }
         if (d) { return false; }
         o = GPO(o);
      }
      return false;
   }
   function divChainCertified() {
      return chainHolds(DIV_PROTO, 'querySelector', QS_OWNER, NATIVE_QS) && chainHolds(DIV_PROTO, 'querySelectorAll', QSA_OWNER, NATIVE_QSA);
   }
   // one category element: an object with no own query slot whose prototype is the certified div prototype
   function elementCertified(el) {
      return !!el && typeof el === 'object' && GPO(el) === DIV_PROTO && !GOPD(el, 'querySelector') && !GOPD(el, 'querySelectorAll');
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
   function describe(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length + ' head="' + t.substring(0, 80) + '"';
   }
   // jQuery UI 1.10.3's per-method _super proxy: jquery-ui-1.10.3.min.js as loaded, and jquery-ui-1.10.3.js
   var FACTORY_PROXIES = ['152efe48/151', '25076c8a/263'];
   // ACE 0.9.6.23 item_palette.js 1B1009CA3F9697349C3F81B837480975E97C2F407E3D86F36823034BD24EF1D2
   var ACE_CREATE = '7d98dcfe/1062';       // _create :24-63 (self.palette inside the scroll container, beside the search container)
   var ACE_ITEM_FILTER = 'f7521651/419';   // _updateItemSearchFilter :433-455
   // the jquery.ba-throttle-debounce 1.1 wrapper ACE's $.throttle(500, ...) leaves on _updateAllItemsSearchFilter :400
   var THROTTLE_WRAPPER = '42e0a631/213';
   // jQuery 2.1.4 .has / .find / .filter: jquery-2.1.4.min.js as loaded, and jquery-2.1.4.js
   var JQ_HAS = ['55859af8/125', '62681716/212'];
   var JQ_FIND = ['b5fbb480/289', '516fdfce/572'];
   var JQ_FILTER = ['cdc7bb26/52', 'bbfa0b2a/86'];

   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function fault(e) {
      counters.hook_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault (stock kept): ' + errText(e)); }
   }
   // Provenance is bound at palette creation (the owner record) and at the answer: a palette built while a cell was
   // active, or marked by the cell, books local_cell; a receipt also needs the palette element in the document.
   function booked(pal, n) {
      var el = pal && pal[0];
      var owner = pal && hasOwn(pal, OWNER_KEY) ? pal[OWNER_KEY] : null;
      if (!owner || owner.cell === true || api.cell_active === true || ownTrue(el, '_aocV681Cell')) { counters.local_cell++; return; }
      counters.local++;
      counters.categories += n;
      if (counters.delivered > 0 || n < 1) { return; }
      var doc = el && el.ownerDocument;
      if (!doc || !doc.body || !doc.body.contains(el)) { counters.detached++; return; }
      counters.delivered = 1;
      jslog('[aoc] V681 DELIVERED #1 an item palette category filter answered ' + n + ' categories with one local query each '
         + '(stock gathers every visible item under all categories, sorts them and runs containment tests per category)');
   }

   // own `has` of one '.category' result of a hooked palette's find
   var LOCAL_HAS = function (target) {
      var fnHas = jQuery.fn.has;
      if (arguments.length !== 1 || target !== SEL) { counters.delegated_selector++; return fnHas.apply(this, arguments); }
      if (fnHas !== FN_HAS) { counters.delegated_has++; return fnHas.apply(this, arguments); }
      if (jQuery.fn.find !== FN_FIND || jQuery.fn.filter !== FN_FILTER || hasOwn(this, 'filter')) {
         counters.delegated_live++;
         return fnHas.apply(this, arguments);
      }
      if (!divChainCertified()) { counters.delegated_chain++; return fnHas.apply(this, arguments); }
      for (var i = 0; i < this.length; i++) {
         if (!elementCertified(this[i])) {
            counters.delegated_shape++;
            return fnHas.apply(this, arguments);
         }
      }
      var out = this.filter(function () { return QS_CALL(this, SEL) !== null; });
      try { booked(this.prevObject, this.length); } catch (e) { fault(e); }
      return out;
   };
   // own `find` of a hooked palette object
   var PALETTE_FIND = function (selector) {
      var r = jQuery.fn.find.apply(this, arguments);
      if (selector === '.category' && arguments.length === 1 && r && typeof r === 'object' && !hasOwn(r, 'has')) {
         try { Object.defineProperty(r, 'has', { value: LOCAL_HAS, writable: true, configurable: true, enumerable: false }); }
         catch (e) { fault(e); }
      }
      return r;
   };
   function hook(inst) {
      var pal = inst && inst.palette;
      if (!pal || !(pal instanceof jQuery) || pal.length !== 1 || !pal[0] || pal[0].nodeType !== 1 || hasOwn(pal, 'find')) {
         counters.hook_refused++;
         return;
      }
      Object.defineProperty(pal, 'find', { value: PALETTE_FIND, writable: true, configurable: true, enumerable: false });
      Object.defineProperty(pal, OWNER_KEY, { value: { cell: api.cell_active === true }, writable: false, configurable: true, enumerable: false });
      counters.hooked++;
   }
   // postfilter on _create: ACE's body runs once with the same this/arguments; its result is returned as is
   var WRAP = function () {
      var r = ORIGINAL.apply(this, arguments);
      counters.created++;
      try { hook(this); } catch (e) { fault(e); }
      return r;
   };

   api.wrapper = WRAP;
   api.has = LOCAL_HAS;
   api.find = PALETTE_FIND;
   api.signatureOf = signatureOf;
   api.pins = { create: ACE_CREATE, item_filter: ACE_ITEM_FILTER, throttle: THROTTLE_WRAPPER, jq_has: JQ_HAS.slice(), proxies: FACTORY_PROXIES.slice(),
                jq_find: JQ_FIND.slice(), jq_filter: JQ_FILTER.slice() };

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
      var live = P._create;
      if (live === WRAP) { return skip('already applied (the prototype carries this postfilter)', 'installed'); }
      if (signatureOf(W._proto._create) !== ACE_CREATE) { return skip('ACE _create body signature differs: read ' + describe(W._proto._create)); }
      if (signatureOf(W._proto._updateItemSearchFilter) !== ACE_ITEM_FILTER) { return skip('ACE _updateItemSearchFilter body signature differs: read ' + describe(W._proto._updateItemSearchFilter)); }
      if (signatureOf(W._proto._updateAllItemsSearchFilter) !== THROTTLE_WRAPPER) { return skip('_updateAllItemsSearchFilter is not the pinned throttle wrapper: read ' + describe(W._proto._updateAllItemsSearchFilter)); }
      if (JQ_HAS.indexOf(signatureOf(jQuery.fn.has)) < 0 || jQuery.fn.jquery !== '2.1.4') { return skip('jQuery.fn.has is not the pinned jQuery 2.1.4 body: read ' + describe(jQuery.fn.has)); }
      if (FACTORY_PROXIES.indexOf(signatureOf(live)) < 0) { return skip('the live _create slot is not the widget factory proxy: read ' + describe(live)); }
      var d = Object.getOwnPropertyDescriptor(P, '_create');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _create slot is not a plain writable value'); }
      if (JQ_FIND.indexOf(signatureOf(jQuery.fn.find)) < 0) { return skip('jQuery.fn.find is not the pinned jQuery 2.1.4 body: read ' + describe(jQuery.fn.find)); }
      if (JQ_FILTER.indexOf(signatureOf(jQuery.fn.filter)) < 0) { return skip('jQuery.fn.filter is not the pinned jQuery 2.1.4 body: read ' + describe(jQuery.fn.filter)); }
      // the element query functions as the page resolves them for a fresh div, read through descriptors: no own slot,
      // the first slot on the chain a native plain-data value
      var probe = document.createElement('div');
      var oqs = nativeOwner(probe, 'querySelector');
      var oqsa = nativeOwner(probe, 'querySelectorAll');
      if (!oqs || !oqsa || oqs.owner === probe || oqsa.owner === probe) {
         return skip('Element querySelector/querySelectorAll are not native data slots on the element prototype chain');
      }
      try {
         ORIGINAL = live;
         FN_HAS = jQuery.fn.has;
         FN_FIND = jQuery.fn.find;
         FN_FILTER = jQuery.fn.filter;
         NATIVE_QS = oqs.fn;
         NATIVE_QSA = oqsa.fn;
         QS_OWNER = oqs.owner;
         QSA_OWNER = oqsa.owner;
         DIV_PROTO = GPO(probe);
         QS_CALL = Function.prototype.call.bind(NATIVE_QS);
         P._create = WRAP;
         if (W.prototype._create !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._create === WRAP) { P._create = live; } } catch (e2) {}
         ORIGINAL = null;
         FN_HAS = null;
         FN_FIND = null;
         FN_FILTER = null;
         NATIVE_QS = null;
         NATIVE_QSA = null;
         QS_OWNER = null;
         QSA_OWNER = null;
         DIV_PROTO = null;
         QS_CALL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      try { counters.preexisting = document.querySelectorAll('.itemPalette').length; } catch (e3) { counters.preexisting = -1; }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (postfilter on ACE _create ' + ACE_CREATE + ': each new palette answers the category filter\'s '
         + '.has(\'' + SEL + '\') with one local query per category; throttle ' + THROTTLE_WRAPPER + ', jQuery.fn.has '
         + signatureOf(jQuery.fn.has) + ' and every global untouched; palettes already built ' + counters.preexisting
         + ' keep stock; find/filter certified by identity, the native element queries through descriptors; default on, kill switch mods.aoc.v681_fix=false)');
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
      if (window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette && window.radiant) {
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
         query('mods.aoc.v681_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            // default ON since G-1131 (C-720 default-GO on 11577FFA): only an explicit false skips
            if (val === false) { skip('kill switch mods.aoc.v681_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0b5be2c7 */
