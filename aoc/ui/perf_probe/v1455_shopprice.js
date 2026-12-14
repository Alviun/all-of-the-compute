(window._aocUiEntries = window._aocUiEntries || []).push('v1455_shopprice');
// V-1455 (gate mods.aoc.v1455_fix, default on, kill switch mods.aoc.v1455_fix=false; client page only, no save state).
// ACE's shop window builds its sell palette with an updateWantedItem callback (shop_bulletin_dialog.js:376-383) that
// writes the row's price, itemEl.find('.cost').html(cost + 'g'), on every palette update of every row, also when only
// counts changed and the price shown is already that text (Codex G-1383: 1 024 writes with V-1039 and V-1055 on).
// Fix: after ACE's _buildSellPalette (pinned) has run, this window's own sell palette gets, through its public jQuery UI
// option, a callback that leaves the price alone when the row is one element with a string base cost, the factor is a
// finite number and its one .cost element holds exactly one text node equal to ACE's computed text
// (Math.max(1, Math.floor(cost * factor + 0.5)) + 'g'); a selected row still gets ACE's _updateSellButtons call. Anything
// else (missing, doubled or altered price node, another argument shape) calls ACE's callback with the same this and
// arguments. Only ACE's exact callback body (pinned) is replaced, and only on this window's palette: the palette reads the
// option on every update (item_palette.js:461-462), so a later foreign callback wins. No memo of prices. Codex G-1397
// (research/open_triage_20261130/ui_shop.cjs). Receipt: one `V1455 DELIVERED #1` the first time a price is left as shown
// outside a cell (window._aocV1455.cell_active). ES5.
(function () {
   var TAG = '[aoc] PATCH v1455_fix';
   var counters = { install_state: 'none', installed: 0, windows: 0, foreign: 0, kept: 0, passed: 0, buttons: 0, faults: 0, delivered: 0 };
   var api = window._aocV1455 = { counters: counters, cell_active: false };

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
   // stonehearth_ace shop_bulletin_dialog.js :359-394 (_buildSellPalette) and its updateWantedItem callback :376-383
   var PIN_BUILD = 'ba5a30d3/842';
   var PIN_CALLBACK = '9aee2e0c/213';
   api.pins = { build: PIN_BUILD, callback: PIN_CALLBACK };
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }

   // the callback for one window: ACE's own (orig) for anything but a price already shown as ACE's text
   function guarded(view, orig) {
      var g = function (itemEl, priceFactor) {
         try {
            if (itemEl && itemEl.jquery && itemEl.length === 1 && typeof priceFactor === 'number' && isFinite(priceFactor)) {
               var base = itemEl.attr('cost');
               if (typeof base === 'string') {
                  var c = itemEl.find('.cost');
                  var n = c.length === 1 && c[0];
                  var t = n && n.childNodes.length === 1 && n.firstChild;
                  if (t && t.nodeType === 3 && t.nodeValue === Math.max(1, Math.floor(base * priceFactor + 0.5)) + 'g') {
                     counters.kept++;
                     if (!api.cell_active && counters.delivered === 0) {
                        counters.delivered = 1;
                        jslog('[aoc] V1455 DELIVERED #1 a shop price already shown was not written again');
                     }
                     if (itemEl.hasClass('selected')) {
                        counters.buttons++;
                        view._updateSellButtons();
                     }
                     return;
                  }
               }
            }
         } catch (e) {
            if (++counters.faults === 1) { jslog(TAG + ' FAULT (price check: ' + errText(e) + '); ACE writes the price'); }
         }
         counters.passed++;
         return orig.apply(this, arguments);
      };
      g._aocV1455Orig = orig;   // the cell's same-window comparison puts ACE's callback back for a pass
      return g;
   }
   api.guarded = guarded;

   var BUILD = function () {
      var r = this._super.apply(this, arguments);
      try {
         var palette = this._sellPalette;
         var cb = palette && palette.stonehearthItemPalette('option', 'updateWantedItem');
         if (signatureOf(cb) !== PIN_CALLBACK) {
            counters.foreign++;
            return r;
         }
         palette.stonehearthItemPalette('option', 'updateWantedItem', guarded(this, cb));
         counters.windows++;
      } catch (e) {
         if (++counters.faults === 1) { jslog(TAG + ' FAULT (sell palette: ' + errText(e) + '); ACE keeps its callback'); }
      }
      return r;
   };
   api.build = BUILD;

   function install() {
      var W = App.StonehearthShopBulletinDialog;
      var sig = signatureOf(W.proto()._buildSellPalette);
      if (sig !== PIN_BUILD) { return skip('_buildSellPalette is not the pinned ACE body (' + sig + ', pinned ' + PIN_BUILD + ')', 'drift'); }
      try {
         W.reopen({ _buildSellPalette: BUILD });
         W.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = W.proto()._buildSellPalette;
      if (!(now === BUILD || (now && now.wrappedFunction === BUILD))) { return skip('reopen did not land', 'failed'); }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a shop price already shown is not written again; _buildSellPalette ' + PIN_BUILD
         + ', callback ' + PIN_CALLBACK + ' through the class reopen; default on, kill switch mods.aoc.v1455_fix=false)');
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
         query('mods.aoc.v1455_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1455_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 811a096c */
