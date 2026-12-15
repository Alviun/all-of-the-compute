(window._aocUiEntries = window._aocUiEntries || []).push('v1055_shopsell');
// V-1055 (gate mods.aoc.v1055_fix, default on, kill switch mods.aoc.v1055_fix=false; client page only, no save state).
// ACE's shop window (shop_bulletin_dialog.js) reads the selected item's price for the sell buttons with find('cost'),
// an element selector that matches nothing: the price sits in div.cost (:370-373, :378). The price is never known, so
// the "shopkeeper cannot afford this" branch (:511-514) never runs and Sell 1 / Sell 10 / Sell all stay enabled when the
// shopkeeper's gold is below the price; a click then plays the sale sound and sells nothing (ace_shop.lua:324 stops
// before the first item). Nothing recomputes the buttons when only the shopkeeper's gold changes.
// Fix through the class reopen, each wrapped method on its own pinned ACE body (normalized FNV-1a 32 + length):
//   _updateSellButtons  runs ACE's body, then takes ACE's own "cannot afford" branch when the price shown in the selected
//                       item's div.cost is above the shopkeeper's gold. Nothing selected, an unreadable price and an
//                       affordable price keep ACE's result.
//   _doSell             (the palette's right click calls it without looking at the buttons, :387-390) plays the shop's
//                       refusal sound and sends nothing when the shopkeeper cannot afford one of the selected item.
//   a new observer on model.data.shop.shopkeeper_gold recomputes the sell buttons (a sale that used up the gold).
// The price shown and the price the server charges for the first item use the same formula (resale x wanted/unwanted
// factor, rounded the same way: :377 and ace_shop.lua:316-322). ES5.
(function () {
   var TAG = '[aoc] PATCH v1055_fix';
   var counters = { install_state: 'none', installed: 0, updates: 0, disabled: 0, refused: 0, gold_changes: 0, faults: 0 };
   var api = window._aocV1055 = { counters: counters };
   var SELL_BUTTONS = ['#sell1Button', '#sell10Button', '#sellAllButton'];
   var TIP = 'stonehearth:ui.game.bulletin.shop.shopkeeper_not_enough_gold_tooltip';
   var REFUSAL = 'stonehearth:sounds:ui:start_menu:shop_negative';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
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
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   // stonehearth_ace shop_bulletin_dialog.js :498-521 and :452-469
   var PIN_UPDATE = 'd8fdf53d/909';
   var PIN_DOSELL = 'cacea1d2/552';
   // ACE 0.9.6.23b reads div.cost itself and updates the sell buttons after a sale, but no longer after reading the
   // shopkeeper's gold (:69 commented out): the right-click refusal and the gold observer still matter there
   var PIN_UPDATE_23B = '5d4c1c99/910', PIN_DOSELL_23B = '5477d7e5/601';
   api.pins = { update: PIN_UPDATE, dosell: PIN_DOSELL };
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }

   // ACE's own condition (:503, :510-511) with the price read from the element that holds it
   function cannotAfford(view) {
      var item = view.$('#sellList .selected');
      if (!item || item.length === 0) { return false; }
      var costStr = item.find('.cost').html();
      var cost = costStr && parseInt(costStr.substr(0, costStr.length - 1), 10);   // '<price>g'
      var gold = view.get('model.data.shop.shopkeeper_gold');
      return !!(cost && (cost > gold));
   }
   api.cannotAfford = cannotAfford;

   var UPDATE = function () {
      var r = this._super.apply(this, arguments);
      counters.updates++;
      if (cannotAfford(this)) {
         for (var i = 0; i < SELL_BUTTONS.length; i++) { this._disableButton(SELL_BUTTONS[i], TIP); }
         counters.disabled++;
      }
      return r;
   };
   var DOSELL = function () {
      if (cannotAfford(this)) {
         counters.refused++;
         radiant.call('radiant:play_sound', { 'track': REFUSAL });
         return;
      }
      return this._super.apply(this, arguments);
   };
   var GOLD = function () {
      if (this.isDestroying || this.isDestroyed || !this.$()) { return; }
      counters.gold_changes++;
      try { this._updateSellButtons(); } catch (e) {
         if (++counters.faults === 1) { jslog(TAG + ' FAULT (sell buttons after a gold change: ' + errText(e) + ')'); }
      }
   };
   api.update = UPDATE;
   api.dosell = DOSELL;

   function landed(W, name, fn) {
      var now = W.proto()[name];
      return now === fn || !!(now && now.wrappedFunction === fn);
   }

   function install() {
      var W = App.StonehearthShopBulletinDialog;
      var sigU = signatureOf(W.proto()._updateSellButtons);
      if (sigU !== PIN_UPDATE && sigU !== PIN_UPDATE_23B) { return skip('_updateSellButtons is not the pinned ACE body (' + sigU + ', pinned ' + PIN_UPDATE + ')', 'drift'); }
      var sigD = signatureOf(W.proto()._doSell);
      var withSell = (sigD === PIN_DOSELL || sigD === PIN_DOSELL_23B);
      var props = { _updateSellButtons: UPDATE, _aocV1055Gold: Ember.observer('model.data.shop.shopkeeper_gold', GOLD) };
      if (withSell) { props._doSell = DOSELL; }
      try {
         W.reopen(props);
         W.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      if (!landed(W, '_updateSellButtons', UPDATE) || (withSell && !landed(W, '_doSell', DOSELL))) { return skip('reopen did not land', 'failed'); }
      counters.installed = 1;
      counters.install_state = withSell ? 'installed' : 'installed_buttons_only';
      jslog(TAG + ' INSTALLED (the shop window disables its sell buttons when the shopkeeper cannot afford the selected item; '
         + '_updateSellButtons ' + PIN_UPDATE + (withSell ? ', _doSell ' + PIN_DOSELL : ', _doSell left alone (' + sigD + ', pinned ' + PIN_DOSELL + ')')
         + ' through the class reopen; default on, kill switch mods.aoc.v1055_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthShopBulletinDialog && typeof App.StonehearthShopBulletinDialog.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('shop window class never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1055_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1055_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 94c0439b */
