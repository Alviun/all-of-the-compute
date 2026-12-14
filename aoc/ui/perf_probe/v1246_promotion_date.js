(window._aocUiEntries = window._aocUiEntries || []).push('v1246_promotion_date');
// V-1246 (Gameplay/other, stability; kill switch mods.aoc.v1246_fix=false, default on; client UI only). The promotion
// tree's template reads `date=dateString` (promotion_tree.html:23-24); the i18n helper hands the function to i18next,
// which calls it as a replacement with `this` = window, and dateString reads App.gameView.getDateTime().day. The date
// arrives only when the clock trace first delivers (game.js _traceCalendar), so a tree drawn before that throws, and the
// half-built view then fails on every redraw (player diagnostics: thousands of 'contextualElement' asserts per session).
// Stock and ACE have the same body (ACE's file replaces stock's).
//
// Fix: the class's dateString answers an empty date line while the date is unknown and otherwise runs the pinned body
// unchanged, with the caller's `this`.
// Unknown body: SKIPPED. Bounded receipt: one `V1246 DELIVERED #1` the first time a missing date is met (outside a cell).
// ES5 for Chromium 55.
(function () {
   var TAG = '[aoc] PATCH v1246_fix';
   // stock and ACE promotion_tree.js dateString (normalized text, FNV-1a 32 + length)
   var PIN = '1d455405/245';
   var counters = { install_state: 'none', installed: 0, guarded: 0, passed: 0, delivered: 0 };
   var api = window._aocV1246 = { counters: counters, cell_active: false, pin: PIN, signatureOf: null, install: null, wrapper: null, raw: null };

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
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }
   api.signatureOf = signatureOf;

   // the date the body reads, or null while the clock trace has not delivered
   function dateKnown() {
      try {
         var gv = window.App && App.gameView;
         var d = gv && typeof gv.getDateTime === 'function' ? gv.getDateTime() : null;
         return !!(d && d.day != null);
      } catch (e) { return false; }
   }
   api.dateKnown = dateKnown;

   var WRAP = function () {
      if (!dateKnown()) {
         counters.guarded++;
         if (counters.delivered === 0 && api.cell_active !== true) {
            counters.delivered = 1;
            jslog('[aoc] V1246 DELIVERED #1 the promotion tree was drawn before the game date was known; its date line stayed empty instead of breaking the tree');
         }
         return '';
      }
      counters.passed++;
      return api.raw.apply(this, arguments);
   };
   api.wrapper = WRAP;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   // the function the template reads: the class's effective dateString. Other AOC modules reopen this class after it
   // was applied (V-1240 reads proto()), and Ember then nests the earlier mixins one level deeper on every reopen, so
   // the prototype is read rather than the first mixin level.
   function stockRaw(C) {
      var fn = null;
      try { fn = C.proto().dateString; } catch (e) { return null; }
      if (typeof fn !== 'function' || fn === WRAP || fn.wrappedFunction === WRAP) { return null; }
      return fn.wrappedFunction || fn;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthPromotionTree;
      if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { return skip('the promotion tree class is missing'); }
      var raw = stockRaw(C);
      if (signatureOf(raw) !== PIN) { return skip('dateString body signature differs: read ' + signatureOf(raw)); }
      try {
         api.raw = raw;
         C.reopen({ dateString: WRAP });
         var live = C.proto().dateString;
         if (live !== WRAP && (live && live.wrappedFunction) !== WRAP) { throw new Error('the reopened method did not land'); }
      } catch (e) {
         return skip('install fault: ' + errText(e), 'faulted');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (promotion tree dateString ' + PIN + ': an empty date line while the game date is unknown, the same text '
         + 'otherwise; default on, kill switch mods.aoc.v1246_fix=false)');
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
         query('mods.aoc.v1246_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1246_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6264c80 */
