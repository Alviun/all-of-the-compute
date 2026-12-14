(window._aocUiEntries = window._aocUiEntries || []).push('v1038_palette_rows');
// V-1038 / V-1039 (CPU/UI #6, #7): two per-row writes in ACE's item palette update (item_palette.js
// 163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394). Each fix is a replica of one ACE method that
// differs from ACE's body only in the statements marked V-1038 / V-1039.
// V-1038 (mods.aoc.v1038_fix): _updateItemTooltip (:692-758) runs App.tooltipHelper.createDynamicTooltip on every update
//   of every row not hovered yet; the helper (tooltip_helper.js :114-147) unbinds the row's pending
//   mouseover.createDynamicTooltip handler and binds a new one() closure over this update's item. The replica binds the
//   pending handler through the same helper with a generator that reads an owned record; a later update only writes the
//   latest item into that record, and only while all of this holds:
//     * the row is a single element that is not tooltipstered (stock returns there too);
//     * the record was made by this palette and its handleObj is still the row's last mouseover handler and the only
//       handler of any type in the createDynamicTooltip namespace, so stock's off + one would leave the same list;
//     * App.tooltipHelper.createDynamicTooltip and the jQuery functions the helper and this check use are the
//       identities captured at install, as they were when the record was made (a later hook on any of them goes stock).
//   The hover consumes the one() handler, after which the record is never written again: the tooltip shows the item
//   stock's last closure would have captured. Anything else (first update, consumed or removed handler, another palette,
//   any doubt or fault) calls the helper exactly as ACE does, with a new record.
// V-1039 (mods.aoc.v1039_fix): _updateItemElement (:561-586) writes the row's count with .num html(num) on every update;
//   for a number jQuery 2.1.4 empties the cell and appends a new text node even when the count is unchanged. The replica
//   leaves the cell when it is the row's one .num element holding exactly one text node whose value is String(num) for a
//   finite number, and html/empty/append/domManip are the identities captured at install; anything else runs html(num).
//   ACE's free `self` in the zero branch is kept as shipped (_updateItems never reaches that branch).
// Install, each fix on its own gate (default on, kill switch =false): ACE's raw body (constructor._proto) matches its
// pin, the live slot is the jQuery UI 1.10.3 factory proxy, jQuery's functions match their 2.1.4 pins and, for V-1038,
// the tooltip helper's prototype method matches stock's; otherwise SKIPPED and ACE's method stays. V-680 owns
// _updateItems and reaches both methods through the prototype.
// Receipts: one `V1038 DELIVERED #1` / `V1039 DELIVERED #1` row the first time a natural update of a palette in the
// document refreshes a pending record / keeps a count; none while window._aocV1038.cell_active is set. ES5.
(function () {
   var TAG_TIP = '[aoc] PATCH v1038_fix';
   var TAG_NUM = '[aoc] PATCH v1039_fix';
   var NS = 'createDynamicTooltip';
   var MAX_FAULT_ROWS = 3;
   var counters = { tip_state: 'none', tip_installed: 0, tip_calls: 0, registered: 0, refreshed: 0, tip_hook: 0,
                    tip_delivered: 0, num_state: 'none', num_installed: 0, num_calls: 0, kept: 0, written: 0, num_hook: 0,
                    num_delivered: 0, faults: 0 };
   var api = window._aocV1038 = { counters: counters, cell_active: false, tip: null, elem: null, original_tip: null,
                                  original_elem: null, pins: null, signatureOf: null };
   var OWN = typeof WeakMap === 'function' ? new WeakMap() : null;
   var HELPER = null;
   var JQ = null;
   var faultRows = 0;
   var HAS_OWN = Function.prototype.call.bind(Object.prototype.hasOwnProperty);

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog('[aoc] V1038 check fault (the row is written as shipped): ' + errText(e)); }
   }

   // ---- full-body guard (normalized text, FNV-1a 32 + length), as V-680 ----------------------------------------------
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
   // LostEms' item_palette.js replaces the prototype's _updateItemTooltip with a wrapper that marks skin-changer rows
   // and then, with ACE's page object present, calls the method it found at load through the top-level variable
   // _oldUpdateItemTooltip of its script (a property of window: page scripts load as <script src>). V-1038 seats its
   // replica on that variable; the wrapper and what it adds stay as they are. Players' diagnostics 2026-11-22: the
   // fix was off on 37 of 37 installs with LostEms and on none of the 37 without.
   var LOSTEMS_TIP = '70a8b057/3694';   // lostems/ui/game/item_palette/item_palette.js :5-103
   var LOSTEMS_SEAT = '_oldUpdateItemTooltip';
   // null: the live method is not LostEms' wrapper; a string: it is, and why the replica cannot sit under it;
   // otherwise { kept: the factory proxy the wrapper calls }
   function lostemsSeat(live) {
      if (signatureOf(live) !== LOSTEMS_TIP) { return null; }
      if (typeof window.stonehearth_ace === 'undefined') { return 'LostEms\' wrapper is live without ACE\'s page object: it runs its own tooltip body'; }
      var d = Object.getOwnPropertyDescriptor(window, LOSTEMS_SEAT);
      if (!d || !HAS_OWN(d, 'value')) { return 'LostEms\' wrapper is live but its kept original is not a variable of the page'; }
      if (!isFactoryProxy(d.value)) { return 'LostEms\' kept original is not the widget factory proxy: read ' + describe(d.value); }
      return { kept: d.value };
   }
   var ACE_TIP = '2b8ba020/2286';      // _updateItemTooltip :692-758
   var ACE_ELEM = '83752fd3/559';      // _updateItemElement :561-586
   var HELPER_PIN = '12f5b4cd/934';    // StonehearthTooltipHelper createDynamicTooltip, tooltip_helper.js :114-147
   // jQuery 2.1.4 as the page loads it: the helper's calls (each, off, one -> on -> event.add, event.remove), the check's
   // _data, and html's chain for a number (html -> empty, append -> domManip)
   var JQ_PINS = { _data: '3d508a1f/39', each: '97367692/38', off: '1b688bc4/364', one: '5bf3ecb1/44', on: '53d2d72a/428',
                   add: '87c202d3/888', remove: '3797d60f/763', html: 'e854247d/384', empty: 'c5111f36/116',
                   append: '5aa52c67/152', domManip: '3d08f323/721' };
   function jqNow() {
      var jq = window.jQuery;
      if (!jq || !jq.fn || !jq.event) { return null; }
      return { _data: jq._data, each: jq.fn.each, off: jq.fn.off, one: jq.fn.one, on: jq.fn.on, add: jq.event.add,
               remove: jq.event.remove, html: jq.fn.html, empty: jq.fn.empty, append: jq.fn.append, domManip: jq.fn.domManip };
   }

   // ---- V-1038: the owned pending handler --------------------------------------------------------------------------
   function tipIntact() {
      var jq = window.jQuery;
      var app = window.App;
      return !!(JQ && HELPER && jq && jq.fn && jq.event && jq._data === JQ._data && jq.fn.each === JQ.each
         && jq.fn.off === JQ.off && jq.fn.one === JQ.one && jq.fn.on === JQ.on && jq.event.add === JQ.add
         && jq.event.remove === JQ.remove && app && app.tooltipHelper && app.tooltipHelper.createDynamicTooltip === HELPER);
   }
   function intactNow() {
      try { return tipIntact(); } catch (e) { fault(e); return false; }
   }
   // handlers of any type in the createDynamicTooltip namespace, as off('.createDynamicTooltip') would match them
   function nsCount(events) {
      var n = 0;
      for (var type in events) {
         if (!HAS_OWN(events, type)) { continue; }
         var list = events[type];
         if (!list || typeof list.length !== 'number') { return -1; }
         for (var i = 0; i < list.length; i++) {
            var h = list[i];
            if (h && typeof h.namespace === 'string' && ('.' + h.namespace + '.').indexOf('.' + NS + '.') >= 0) { n++; }
         }
      }
      return n;
   }
   function lastHandler(el) {
      var events = JQ._data(el, 'events');
      var list = events && events.mouseover;
      if (!list || !list.length) { return null; }
      return nsCount(events) === 1 ? list[list.length - 1] : null;
   }
   function delivered(which, el) {
      try {
         if (api.cell_active === true || counters[which + '_delivered'] > 0) { return; }
         var doc = el && el.ownerDocument;
         if (!doc || !doc.body || !doc.body.contains(el)) { return; }
         counters[which + '_delivered'] = 1;
         if (which === 'tip') {
            jslog('[aoc] V1038 DELIVERED #1 an item palette update refreshed a row\'s pending tooltip item in place (stock '
               + 'unbinds and binds a new tooltip handler on every update)');
         } else {
            jslog('[aoc] V1039 DELIVERED #1 an item palette update kept an unchanged count in place (stock empties the cell '
               + 'and writes the same number again)');
         }
      } catch (e) { fault(e); }
   }
   // the row's record when the update may only refresh it, else null
   function pending(palette, itemEl) {
      counters.tip_calls++;
      try {
         if (!OWN || itemEl.length !== 1) { return null; }
         var el = itemEl[0];
         var entry = el && el.nodeType === 1 ? OWN.get(el) : null;
         if (!entry || entry.palette !== palette) { return null; }
         if (!tipIntact()) { counters.tip_hook++; return null; }
         if (lastHandler(el) !== entry.handleObj) { return null; }
         counters.refreshed++;
         delivered('tip', el);
         return entry.rec;
      } catch (e) { fault(e); return null; }
   }
   // after the helper bound the row's new handler: own it when the chain was and is intact
   function own(palette, itemEl, rec) {
      counters.registered++;
      try {
         if (!OWN || itemEl.length !== 1) { return; }
         var el = itemEl[0];
         if (!el || el.nodeType !== 1) { return; }
         var h = (rec.pre === true && tipIntact()) ? lastHandler(el) : null;
         if (h && h.namespace === NS) { OWN.set(el, { palette: palette, rec: rec, handleObj: h }); }
         else { OWN['delete'](el); }
      } catch (e) { fault(e); }
   }

   // ACE _updateItemTooltip (:692-758) verbatim except the V-1038 statements
   var TIP = function(itemEl, item) {
      if (itemEl.hasClass('tooltipstered')) {
         return;
      }

      // V-1038: an update refreshes the item the row's still pending handler reads at hover
      var rec = pending(this, itemEl);
      if (rec) {
         rec.item = item;
         return;
      }
      rec = { item: item, pre: intactNow() };

      var self = this;
      App.tooltipHelper.createDynamicTooltip(itemEl, function() {
         var item = rec.item;
         var cost = itemEl.find('.cost').html();
         cost = cost && parseInt(cost.slice(-1) == 'g' ? cost.substring(0, cost.length - 1) : cost) || null;
         var options = self._getTooltipOptions(item, cost);
         var tooltip = App.guiHelper.createUriTooltip(item.root_uri, options);

         // strip off the last "</div>" so we can add more content to the tooltip
         tooltip = tooltip.substring(0, tooltip.length - 6);

         var description = '';
         if (debug_itemPaletteShowItemIds) {
            description += '<p>' + self._debugTooltip(item) + '</p>'
         }

         if (item.additionalTip) {
            description += '<div class="itemAdditionalTip">' + item.additionalTip + "</div>";
         }

         if (item.unlocks_crop && self._isCropUnlocked(item.unlocks_crop)) {
            description += '<div class="itemAdditionalTip">' + i18n.t('stonehearth_ace:ui.game.entities.tooltip_crop_unlocked') + "</div>";
         }

         var wantedItem = self._getBestWantedItem(item.root_uri);
         if (wantedItem && wantedItem.price_factor != 1) {
            var quantity = wantedItem.max_quantity != null ? (wantedItem.max_quantity - wantedItem.quantity) : null;
            var hasQuantity = quantity != null;
            // show the percentage modification to the price
            var priceMod = Math.floor((wantedItem.price_factor - 1) * 100 + 0.5);
            if (priceMod > 0) {
               // price is increased
               description += '<div class="wantedItem">' +
                     i18n.t('stonehearth_ace:ui.game.entities.tooltip_wanted_item_higher' + (hasQuantity ? '_quantity' : ''),
                        {
                           factor: priceMod,
                           quantity: quantity
                        }) + '</div>';
            }
            else if (priceMod < 0) {
               // price is decreased!
               description += '<div class="wantedItem">' +
                     i18n.t('stonehearth_ace:ui.game.entities.tooltip_wanted_item_lower' + (hasQuantity ? '_quantity' : ''),
                        {
                           factor: Math.abs(priceMod),
                           quantity: quantity
                        }) + '</div>';
            }
         }
         else {
            // if it's not wanted and it has a lower price factor, it's an unwanted item the merchant sells
            var priceFactor = self._getBestPriceFactorForItem(item.root_uri, true);
            if (priceFactor < 1) {
               description += '<div class="wantedItem">' +
                     i18n.t('stonehearth_ace:ui.game.entities.tooltip_unwanted_item', {factor: Math.abs(Math.floor((priceFactor - 1) * 100 + 0.5))}) + '</div>';
            }
         }

         tooltip += description + '</div>';
         return $(tooltip);
      });
      own(this, itemEl, rec);
   };

   // ---- V-1039: the unchanged count --------------------------------------------------------------------------------
   // true: the cell already shows num as its only text; false: write it as shipped
   function sameCount(numEl, num) {
      counters.num_calls++;
      try {
         var jq = window.jQuery;
         if (!JQ || !jq || !jq.fn || jq.fn.html !== JQ.html || jq.fn.empty !== JQ.empty || jq.fn.append !== JQ.append
               || jq.fn.domManip !== JQ.domManip || numEl.html !== JQ.html) {
            counters.num_hook++;
            counters.written++;
            return false;
         }
         var cell = (typeof num === 'number' && isFinite(num) && numEl.length === 1) ? numEl[0] : null;
         var t = (cell && cell.nodeType === 1 && cell.childNodes.length === 1) ? cell.firstChild : null;
         if (!t || t.nodeType !== 3 || t.nodeValue !== String(num)) { counters.written++; return false; }
         counters.kept++;
         delivered('num', cell);
         return true;
      } catch (e) { fault(e); counters.written++; return false; }
   }

   // ACE _updateItemElement (:561-586) verbatim except the V-1039 statements
   var ELEM = function(itemEl, item, uri) {
      if (!this.options.hideCount) {
         var num = this._getCount(item);

         if (num == 0 && !this.options.showZeroes) {
            App.tooltipHelper.removeDynamicTooltip(itemEl);

            // Remove from item elements map
            if (self._itemElements[uri]) {
               delete self._itemElements[uri][item.quality];
            }
         } else {
            if (!num && !this.options.showZeroes) {
               itemEl.find('.num').html('');
            } else {
               // V-1039: the row's count already shown as its only text is not written again
               var numEl = itemEl.find('.num');
               if (!sameCount(numEl, num)) {
                  numEl.html(num);
               }
            }
         }

         if (this.options.wantedItems || this.options.soldItems) {
            this._updateWantedItem(itemEl, uri);
         }
      }

      this._updateItemTooltip(itemEl, item);
   };

   api.tip = TIP;
   api.elem = ELEM;
   api.signatureOf = signatureOf;
   api.pins = { ace_tip: ACE_TIP, ace_elem: ACE_ELEM, helper: HELPER_PIN, proxies: FACTORY_PROXIES.slice(), jquery: JQ_PINS,
                lostems_tip: LOSTEMS_TIP };

   // ---- install ------------------------------------------------------------------------------------------------------
   var FIX = {
      tip: { tag: TAG_TIP, key: '_updateItemTooltip', pin: ACE_TIP, repl: TIP, orig: 'original_tip', flag: 'mods.aoc.v1038_fix' },
      num: { tag: TAG_NUM, key: '_updateItemElement', pin: ACE_ELEM, repl: ELEM, orig: 'original_elem', flag: 'mods.aoc.v1039_fix' }
   };
   function skip(which, reason, state) {
      counters[which + '_state'] = state || 'skipped';
      jslog(FIX[which].tag + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install(which) {
      var f = FIX[which];
      if (counters[which + '_state'] === 'installed') { return skip(which, 'already applied on this page', 'installed'); }
      var W = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette;
      if (typeof W !== 'function' || !W.prototype || !W._proto) { return skip(which, 'the item palette is not a jQuery UI widget class'); }
      var P = W.prototype;
      var live = P[f.key];
      if (live === f.repl) { return skip(which, 'already applied (the prototype carries this replica)', 'installed'); }
      if (which === 'tip' && window[LOSTEMS_SEAT] === f.repl) { return skip(which, 'already applied (LostEms\' kept original carries this replica)', 'installed'); }
      if (!matches(f.pin, W._proto[f.key])) { return skip(which, 'ACE ' + f.key + ' body signature differs: read ' + describe(W._proto[f.key])); }
      // where the replica goes: the prototype slot, or the variable a known wrapper calls its original through
      var owner = P, slot = f.key, under = '';
      if (!isFactoryProxy(live)) {
         var seat = which === 'tip' ? lostemsSeat(live) : null;
         if (seat === null) { return skip(which, 'the live ' + f.key + ' slot is not the widget factory proxy: read ' + describe(live)); }
         if (typeof seat === 'string') { return skip(which, seat); }
         owner = window; slot = LOSTEMS_SEAT; live = seat.kept; under = 'lostems';
      }
      var d = Object.getOwnPropertyDescriptor(owner, slot);
      if (!d || !HAS_OWN(d, 'value') || d.writable !== true) { return skip(which, 'the ' + (under ? 'kept original' : 'prototype ' + f.key + ' slot') + ' is not a plain writable value'); }
      var jq = jqNow();
      if (!jq) { return skip(which, 'jQuery is not loaded'); }
      for (var k in JQ_PINS) {
         if (HAS_OWN(JQ_PINS, k) && !matches(JQ_PINS[k], jq[k])) { return skip(which, 'jQuery ' + k + ' is not the pinned 2.1.4 body: read ' + describe(jq[k])); }
      }
      if (JQ) {
         for (var j in JQ) {
            if (HAS_OWN(JQ, j) && JQ[j] !== jq[j]) { return skip(which, 'jQuery ' + j + ' was replaced after the other fix installed'); }
         }
      }
      if (which === 'tip') {
         var SH = window.StonehearthTooltipHelper;
         var h = SH && SH.prototype && SH.prototype.createDynamicTooltip;
         if (!matches(HELPER_PIN, h)) { return skip(which, 'the tooltip helper createDynamicTooltip differs: read ' + describe(h)); }
         if (!OWN) { return skip(which, 'WeakMap is not available'); }
         if (HELPER && HELPER !== h) { return skip(which, 'the tooltip helper changed since it was captured'); }
         HELPER = h;
      }
      try {
         JQ = JQ || jq;
         owner[slot] = f.repl;
         if (owner[slot] !== f.repl) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (owner[slot] === f.repl) { owner[slot] = live; } } catch (e2) {}
         return skip(which, 'install fault, ' + (under ? 'kept original' : 'prototype') + ' restored: ' + errText(e), 'rolled_back');
      }
      api[f.orig] = live;
      counters[which + '_installed'] = 1;
      counters[which + '_state'] = 'installed';
      if (which === 'tip') {
         api.tip_under = under;
         jslog(TAG_TIP + ' INSTALLED (ACE _updateItemTooltip ' + ACE_TIP + ' -> replica: a row\'s pending tooltip handler is bound '
            + 'once and an update refreshes the item it reads while that handler is still pending; helper ' + HELPER_PIN
            + ' and jQuery pinned; ' + (under ? 'seated under LostEms\' wrapper ' + LOSTEMS_TIP + ', which calls it as its original; ' : '')
            + 'default on, kill switch mods.aoc.v1038_fix=false)');
      } else {
         jslog(TAG_NUM + ' INSTALLED (ACE _updateItemElement ' + ACE_ELEM + ' -> replica: a count already shown as the cell\'s '
            + 'only text is not written again; jQuery html chain pinned; default on, kill switch mods.aoc.v1039_fix=false)');
      }
      return true;
   }
   api.install = install;   // the offline suite reads it; one install per fix per page

   // ---- gate: master, then each fix flag (default ON: only false skips), fail-closed on a missing reply -------------
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(which, tries) {
      if (window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette && window.radiant && window.App
            && (which !== 'tip' || window.StonehearthTooltipHelper)) {
         try { install(which); } catch (e) { skip(which, 'install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip(which, 'item palette widget never became ready'); return; }
      setTimeout(function () { waitReady(which, tries + 1); }, 1000);
   }
   function gate(which, attempts, bridgeWaits) {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (bridgeWaits >= 30) { skip(which, 'radiant bridge never became ready'); return; }
         setTimeout(function () { gate(which, attempts, bridgeWaits + 1); }, 1000);
         return;
      }
      attempts++;
      function retry(reason) {
         if (attempts < 3) { setTimeout(function () { gate(which, attempts, bridgeWaits); }, 1000); return; }
         skip(which, reason);
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { retry('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip(which, 'patches_enabled=false -- disabled via config'); return; }
         query(FIX[which].flag, function (ok2, val) {
            if (!ok2) { retry('config reply missing -- fail-closed'); return; }
            if (val === false) { skip(which, 'kill switch ' + FIX[which].flag + '=false'); return; }
            waitReady(which, 0);
         });
      });
   }
   function start() { gate('tip', 0, 0); gate('num', 0, 0); }
   if (window.document && typeof $ === 'function') { $(document).ready(start); } else { start(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3224bfd */
