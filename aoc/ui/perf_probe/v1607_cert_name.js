(window._aocUiEntries = window._aocUiEntries || []).push('v1607_cert_name');
// V-1607 (UI/data; kill switch mods.aoc.v1607_fix=false, default on; client UI only). The promotion certificate writes
// the hearthling's name in #citizenName (promotion_tree.html:22, ACE's :23) on one line in a 40 px script font, shifted
// 40 px left and cut where it overflows (promotion_tree.less:95-105: .nobr, margin-left -40px, overflow hidden). A long
// name and title ("Edwyne Belltower, Scorer", Codex G-1490) ran out past the parchment's left edge and was cut on the
// right. Stock and ACE share the element and the style.
//
// Fix: after the tree's _updateUi (which shows the certificate; Ember reopen, _super keeps the class chain) and whenever
// the name text changes while the tree is drawn, a name that does not fit loses the 40 px shift and its font shrinks
// until it fits the parchment's text width, on one line; its box keeps the height it had, so the date and the stamps
// stay where they were. A name that fits keeps the stylesheet's look untouched. Hidden: nothing is measured.
// Bounded receipt: one `V1607 DELIVERED #1` the first time a long name is fitted (outside a cell). ES5 for Chromium 55.
(function () {
   var TAG = '[aoc] PATCH v1607_fix';
   var MIN_PX = 16;
   var counters = { install_state: 'none', installed: 0, fitted: 0, kept: 0, hidden: 0, font_waits: 0, faults: 0, delivered: 0 };
   var api = window._aocV1607 = { counters: counters, cell_active: false, min_px: MIN_PX, fit: null, fitView: null, install: null, wrapper: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   // fits one name element; answers 'hidden', 'fits' or the font size it was given ('NNpx')
   function fit(el) {
      var s = el.style;
      s.fontSize = ''; s.marginLeft = ''; s.height = ''; s.lineHeight = '';
      if (!el.offsetParent || !(el.clientWidth > 0)) { counters.hidden++; return 'hidden'; }
      if (!(el.scrollWidth > el.clientWidth)) { counters.kept++; return 'fits'; }
      var h = el.offsetHeight;
      var base = parseFloat(window.getComputedStyle(el).fontSize) || 40;
      s.marginLeft = '0px';
      s.height = h + 'px';
      s.lineHeight = h + 'px';
      var size = Math.floor(base * el.clientWidth / el.scrollWidth);
      if (size >= base) { size = base - 1; }
      if (size < MIN_PX) { size = MIN_PX; }
      s.fontSize = size + 'px';
      while (el.scrollWidth > el.clientWidth && size > MIN_PX) {
         size--;
         s.fontSize = size + 'px';
      }
      counters.fitted++;
      if (counters.delivered === 0 && api.cell_active !== true) {
         counters.delivered = 1;
         jslog('[aoc] V1607 DELIVERED #1 a long name on the promotion certificate was fitted to the parchment instead of being cut');
      }
      return size + 'px';
   }
   api.fit = fit;

   // the view's name element: fitted now, and again whenever its text changes (the bound name re-renders in place)
   function fitView(view) {
      var el = null;
      try { el = view && typeof view.$ === 'function' ? view.$('#citizenName')[0] : null; } catch (e) { el = null; }
      if (!el) { return null; }
      if (!el._aocV1607Watch && typeof window.MutationObserver === 'function') {
         el._aocV1607Watch = new window.MutationObserver(function () {
            try { fit(el); } catch (e) { counters.faults++; }
         });
         el._aocV1607Watch.observe(el, { childList: true, characterData: true, subtree: true });
      }
      var got = fit(el);
      // the script font is used almost only here: on the first certificate it is still loading when the name is measured
      // (a fallback face, wider and with lower lines: 27 px and 33 px less height in cells_fix_20261215_161748), so the
      // name is measured again once the page's fonts have loaded
      var fonts = window.document && window.document.fonts;
      if (fonts && fonts.status === 'loading' && fonts.ready && typeof fonts.ready.then === 'function') {
         counters.font_waits++;
         fonts.ready.then(function () { try { fit(el); } catch (e) { counters.faults++; } });
      }
      return got;
   }
   api.fitView = fitView;

   var WRAP = function () {
      var r = this._super.apply(this, arguments);
      try { fitView(this); } catch (e) { counters.faults++; }
      return r;
   };
   api.wrapper = WRAP;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthPromotionTree;
      if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { return skip('the promotion tree class is missing'); }
      var cur = null;
      try { cur = C.proto()._updateUi; } catch (e) { cur = null; }
      if (typeof cur !== 'function') { return skip('the promotion tree has no _updateUi'); }
      try {
         C.reopen({ _updateUi: WRAP });
         var live = C.proto()._updateUi;
         if (live !== WRAP && (live && live.wrappedFunction) !== WRAP && String(live).indexOf('fitView') < 0) {
            throw new Error('the reopened method did not land');
         }
      } catch (e) {
         return skip('install fault: ' + errText(e), 'faulted');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (promotion certificate: a name that does not fit is shrunk to the parchment on one line, '
         + 'a name that fits keeps its look; default on, kill switch mods.aoc.v1607_fix=false)');
      return true;
   }
   api.install = install;

   // gate: master, then the fix flag (default ON: only false skips), fail-closed on a missing reply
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
      if (window.App && App.StonehearthPromotionTree && window.radiant && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('the promotion tree class never became ready'); return; }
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
         query('mods.aoc.v1607_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1607_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e43e41eb */
