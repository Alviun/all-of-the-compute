(window._aocUiEntries = window._aocUiEntries || []).push('v893_stall_portrait');
// V-893 (gate mods.aoc.v893_fix, default on, kill switch mods.aoc.v893_fix=false; client page only, no save state; Codex
// G-1231 SP10-H1, Alviun 2026-10-30 "allt som går att göra ifrån codex"). The mercantile window is created hidden and
// keeps a trace per active merchant; when a merchant's stall changes, the callback (ACE mercantile.js:397-419, R-538's
// replica in mercantile_guard.js:263-269) calls _updateStallPortrait (:497-519), which queues an afterRender pass that
// writes a new cache-busted 256px portrait URL and registers a tooltip, also while the window is hidden. The view's own
// hidden-update gate (skipInvisibleUpdates, view.js:157) covers the root model only, not these direct callbacks.
//
// Fix (body pinned, normalized FNV-1a 32 + length): the same method through the class's reopen. While the view is
// known hidden (isVisible === false), at the call or when its afterRender pass runs, the merchant's exact active record
// is kept as debt instead of painted; when the view becomes visible, each debt is painted once after render with the
// record's current stall, if that record is still the active one and has a stall. A row not rendered yet keeps its
// debt for a bounded number of render passes and otherwise until the next reveal. A visible call paints as stock and
// replaces the debt. Unknown visibility, a destroyed view and every other method stay stock. Installs only after
// R-538's coordinator has decided (R-538 certifies this method's original body). One bounded `V893 DELIVERED #1` the
// first time a natural hidden update was deferred; cell traffic (window._aocV893.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v893_fix';
   var MAX_ROW_TRIES = 3;
   var counters = { install_state: 'none', installed: 0, painted: 0, deferred: 0, cell_deferred: 0, flushed: 0, dropped: 0,
                    row_missing: 0, replaced: 0, delivered: 0 };
   var api = window._aocV893 = { counters: counters, cell_active: false, pins: null };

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
   // ACE 0.9.6.22 mercantile.js :497-519
   var PIN = '03681422/1085';
   api.pins = { updateStallPortrait: PIN };
   api.signatureOf = signatureOf;

   function dead(view) { return !view || view.isDestroyed || view.isDestroying; }
   function hidden(view) { try { return view.get('isVisible') === false; } catch (e) { return false; } }
   function debtOf(view) { return view._aocV893Debt || (view._aocV893Debt = {}); }

   // the body of mercantile.js:504-517 (stock assigns the undeclared globals portrait and img_url)
   function paint(self, merchantData) {
      var el = self.$('#merchants').find("[merchant-id='" + merchantData.id + "']");
      if (el) {
         // apply portraits and tooltips
         window.portrait = el.find('.stallPortrait');
         window.img_url = 'url(/r/get_portrait/?type=headshot&animation=idle.json&size=256&entity=' + merchantData.stall_entity + '&cache_buster=' + Math.random() + ')';
         window.portrait.css('background-image', window.img_url);

         App.tooltipHelper.createDynamicTooltip(window.portrait, function() {
            var title = merchantData.display_name + '<div class="tier">' + i18n.t('stonehearth_ace:ui.game.mercantile.active.tier', {tier: merchantData.tier}) + '</div>';
            return $(App.tooltipHelper.createTooltip(title, i18n.t('stonehearth_ace:ui.game.mercantile.active.merchant.working_at_stall', merchantData)));
         });
      }
      counters.painted++;
      return el;
   }
   function defer(self, merchantData) {
      debtOf(self)[merchantData.id] = merchantData;
      if (api.cell_active === true) { counters.cell_deferred++; return; }
      counters.deferred++;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V893 DELIVERED #1 a stall portrait update of the hidden mercantile window waits until the window is shown');
      }
   }

   var REPLICA = function(merchantData) {
      var self = this;
      if (hidden(self) && merchantData && merchantData.id != null) { defer(self, merchantData); return; }
      if (merchantData && merchantData.id != null && self._aocV893Debt && self._aocV893Debt[merchantData.id]) {
         delete self._aocV893Debt[merchantData.id];
         counters.replaced++;
      }
      Ember.run.scheduleOnce('afterRender', function() {
         if (!self.$()) {
            return;
         }
         if (hidden(self) && merchantData && merchantData.id != null) { defer(self, merchantData); return; }
         paint(self, merchantData);
      });
   };

   // after a reveal: every debt whose record is still the active one is painted once with its current stall
   function flush(self, tries) {
      if (dead(self) || !self.$() || hidden(self)) { return; }
      var debt = self._aocV893Debt;
      if (!debt) { return; }
      var again = false;
      for (var id in debt) {
         if (!Object.prototype.hasOwnProperty.call(debt, id)) { continue; }
         var rec = debt[id];
         var active = self._activeMerchants && Object.prototype.hasOwnProperty.call(self._activeMerchants, id) ? self._activeMerchants[id] : null;
         if (active !== rec || !rec.stall_entity) { delete debt[id]; counters.dropped++; continue; }
         var row = self.$('#merchants').find("[merchant-id='" + rec.id + "']");
         if (!row || !row.length) { counters.row_missing++; again = true; continue; }
         delete debt[id];
         paint(self, rec);
         counters.flushed++;
      }
      if (again && tries < MAX_ROW_TRIES) {
         Ember.run.next(function () { Ember.run.scheduleOnce('afterRender', null, flush, self, tries + 1); });
      }
   }
   api.replica = REPLICA;
   api.flush = flush;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthAceMerchantileView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('mercantile view is not an Ember class'); }
      if (!window.Ember || typeof Ember.observer !== 'function' || !Ember.run || typeof Ember.run.next !== 'function') { return skip('Ember API missing'); }
      var P = V.proto();
      var live = P._updateStallPortrait;
      if (live === REPLICA || (live && live.wrappedFunction === REPLICA)) { return skip('already applied', 'installed'); }
      if (signatureOf(live) !== PIN) { return skip('_updateStallPortrait differs: read ' + signatureOf(live)); }
      if (P._aocV893Reveal !== undefined) { return skip('reveal slot taken'); }
      try {
         // the reveal: show() (stonehearth_client.js:1224) is looked up per call, so a view created before this reopen
         // sees it too; the isVisible observer covers other reveals. One flush per run loop either way.
         V.reopen({
            _updateStallPortrait: REPLICA,
            show: function () {
               var r = this._super.apply(this, arguments);
               if (this._aocV893Debt) { Ember.run.scheduleOnce('afterRender', null, flush, this, 0); }
               return r;
            },
            _aocV893Reveal: Ember.observer('isVisible', function () {
               if (this.get('isVisible') === true && this._aocV893Debt) { Ember.run.scheduleOnce('afterRender', null, flush, this, 0); }
            })
         });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._updateStallPortrait;
      if (now !== REPLICA && !(now && now.wrappedFunction === REPLICA)) { return skip('reopen did not land', 'failed'); }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the hidden mercantile window keeps stall portrait updates as debt and paints them once when shown; _updateStallPortrait '
         + PIN + ' through the class reopen; default on, kill switch mods.aoc.v893_fix=false)');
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
   // R-538 certifies the original body at its own boundary: install only once it has installed or skipped
   function guardDecided() {
      var g = window._aocMercantileGuard;
      return !g || g.installed > 0 || (g.skipped !== null && g.skipped !== undefined);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthAceMerchantileView && typeof App.StonehearthAceMerchantileView.proto === 'function' && window.Ember && guardDecided()) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip(guardDecided() ? 'mercantile view class never became available' : 'R-538 never decided'); return; }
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
         query('mods.aoc.v893_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v893_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5aa8de64 */
