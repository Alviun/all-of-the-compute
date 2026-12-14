(window._aocUiEntries = window._aocUiEntries || []).push('v1241_city_tier_jingle');
// V-1241 (Gameplay/other, sound; kill switch mods.aoc.v1241_fix=false, default on; client UI only). Stock
// city_tier_success_dialog.js:50-56 _playConclusionJingle reads and sets `self.hasPlayedConclusionJingle` without
// declaring `self`, so it is window's: the first city-tier dialog of a page lifetime plays the fanfare (after 3.5 s or on
// OK) and every later one is silent. The dialog's own init sets this.hasPlayedConclusionJingle = false, and
// immigration_report_dialog.js:77-88 writes the same guard with `var self = this`. ACE does not replace the file.
//
// Fix: the class's method becomes the same body with `self` bound to the dialog (Ember reopen). The stock body must match
// its pin, otherwise SKIPPED. Bounded receipt: one `V1241 DELIVERED #1` the first time a dialog plays a fanfare that the
// guard on window would have silenced (outside a cell). ES5 for Chromium 55.
(function () {
   var TAG = '[aoc] PATCH v1241_fix';
   // stock city_tier_success_dialog.js _playConclusionJingle :50-56 (normalized text, FNV-1a 32 + length)
   var PIN = 'df2c3777/216';
   var TRACK = 'stonehearth:sounds:ui:city_tier_menu:city_tier_level_2_success';
   var counters = { install_state: 'none', installed: 0, played: 0, rescued: 0, delivered: 0 };
   var api = window._aocV1241 = { counters: counters, cell_active: false, pin: PIN, signatureOf: null, install: null, wrapper: null };
   var stockPlayed = false;   // what the stock guard on window would hold by now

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

   // the stock body with the guard on the dialog
   var WRAP = function () {
      var self = this;
      if (self.hasPlayedConclusionJingle) {
         return;
      }
      self.hasPlayedConclusionJingle = true;
      counters.played++;
      if (stockPlayed) {
         counters.rescued++;
         if (counters.delivered === 0 && api.cell_active !== true) {
            counters.delivered = 1;
            jslog('[aoc] V1241 DELIVERED #1 a city-tier dialog played its fanfare that the guard on window would have silenced');
         }
      }
      stockPlayed = true;
      radiant.call('radiant:play_sound', { 'track': TRACK });
   };
   api.wrapper = WRAP;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function stockRaw(C) {
      var mixins = (C.PrototypeMixin && C.PrototypeMixin.mixins) || [];
      for (var i = 0; i < mixins.length; i++) {
         var p = mixins[i] && mixins[i].properties;
         if (p && typeof p._playConclusionJingle === 'function' && p._playConclusionJingle !== WRAP) { return p._playConclusionJingle; }
      }
      return null;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthCityTierAchievedBulletin;
      if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { return skip('the city tier dialog class is missing'); }
      var raw = stockRaw(C);
      if (signatureOf(raw) !== PIN) { return skip('stock _playConclusionJingle body signature differs: read ' + signatureOf(raw)); }
      try {
         C.reopen({ _playConclusionJingle: WRAP });
         var live = C.proto()._playConclusionJingle;
         if (live !== WRAP && (live && live.wrappedFunction) !== WRAP) { throw new Error('the reopened method did not land'); }
      } catch (e) {
         return skip('install fault: ' + errText(e), 'faulted');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (stock _playConclusionJingle ' + PIN + ' reopened with its guard on the dialog: every city tier dialog plays '
         + 'its fanfare once; default on, kill switch mods.aoc.v1241_fix=false)');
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
      if (window.App && App.StonehearthCityTierAchievedBulletin && window.radiant && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('the city tier dialog class never became ready'); return; }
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
         query('mods.aoc.v1241_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1241_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5fddd81e */
