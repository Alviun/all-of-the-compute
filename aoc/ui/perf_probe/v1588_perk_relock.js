(window._aocUiEntries = window._aocUiEntries || []).push('v1588_perk_relock');
// V-1588 (UI; kill switch mods.aoc.v1588_fix=false, default on; client UI only). The character sheet and the promotion
// tree keep one perk row per job and reuse it for every hearthling they show. Their _unlockPerksToLevel (ACE
// citizen_character_sheet.js:540, promotion_tree.js:859; stock has the same body) adds the Locked classes to the whole
// row and then, for each level up to the shown one, removes Locked, adds Unlocked and sets locked="false". It never
// takes Unlocked away or sets locked="true" again, so after a carpenter at level 6 a carpenter at level 2 shows the
// perks of levels 3-6 as unlocked (no grey filter, no "Locked" in the tooltip).
// Fix: both views' _unlockPerksToLevel (Ember reopen, _super keeps ACE's body) first put the row back as the template
// draws it (no Unlocked on its images and level labels, locked="true" on its perk entries), then ACE's body unlocks up
// to the level as before. Install only where the effective body uses those classes and that attribute; otherwise that
// view is left as shipped. Bounded receipt: one `V1588 DELIVERED #1` row the first time a row held an unlocked perk
// above the level it was redrawn for, outside a cell. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1588_fix';
   var MAX_FAULT_ROWS = 3;
   var VIEWS = ['StonehearthCitizenCharacterSheetView', 'StonehearthPromotionTree'];
   var TOKENS = ['perkImgUnlocked', 'lvLabelUnlocked', "'locked'"];
   var counters = { install_state: 'none', installed: 0, views: '', calls: 0, relocked: 0, faults: 0, delivered: 0 };
   var api = window._aocV1588 = { counters: counters, cell_active: false };
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog('[aoc] V1588 relock fault (the row is drawn as shipped): ' + errText(e)); }
   }

   // the row as the template draws it; returns how many images were unlocked above the level about to be drawn
   function relock(targetDiv, targetLevel) {
      var $d = $(targetDiv);
      var level = Number(targetLevel);
      var stale = 0;
      $d.find('img.perkImgUnlocked').each(function () {
         if (!(Number($(this).attr('imgLevel')) <= level)) { stale++; }
      });
      $d.find('img').removeClass('perkImgUnlocked');
      $d.find('.levelLabel').removeClass('lvLabelUnlocked');
      $d.find('[divLevel]').attr('locked', 'true');
      return stale;
   }
   api.relock = relock;

   function wrapper() {
      return function (targetDiv, targetLevel) {
         try {
            counters.calls++;
            var stale = relock(targetDiv, targetLevel);
            if (stale > 0) {
               counters.relocked += stale;
               if (counters.delivered === 0 && !api.cell_active) {
                  counters.delivered = 1;
                  jslog('[aoc] V1588 DELIVERED #1 perks above the shown level were locked again (' + stale + ')');
               }
            }
         } catch (e) { fault(e); }
         return this._super.apply(this, arguments);
      };
   }

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function shapeOk(fn) {
      if (typeof fn !== 'function') { return false; }
      var src = String(fn);
      for (var i = 0; i < TOKENS.length; i++) { if (src.indexOf(TOKENS[i]) < 0) { return false; } }
      return true;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var done = [], missed = [];
      for (var i = 0; i < VIEWS.length; i++) {
         var name = VIEWS[i];
         var C = window.App && App[name];
         try {
            if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { missed.push(name + ' missing'); continue; }
            var before = C.proto()._unlockPerksToLevel;
            if (!shapeOk(before)) { missed.push(name + ' _unlockPerksToLevel differs'); continue; }
            C.reopen({ _unlockPerksToLevel: wrapper() });
            // proto() applies the reopened mixin to the class prototype, which views made before this already inherit
            if (C.proto()._unlockPerksToLevel === before) { missed.push(name + ' the reopened method did not land'); continue; }
            done.push(name);
         } catch (e) {
            missed.push(name + ' fault: ' + errText(e));
         }
      }
      if (done.length === 0) { return skip(missed.join('; ')); }
      counters.installed = done.length;
      counters.views = done.join(',');
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (' + done.length + ' of ' + VIEWS.length + ' views: perk rows are locked again before they are '
         + 'unlocked to the shown level' + (missed.length ? '; left as shipped: ' + missed.join('; ') : '')
         + '; default on, kill switch mods.aoc.v1588_fix=false)');
      return true;
   }
   api.install = install;

   // ---- gate: master, then the fix flag (default ON: only false skips), fail-closed on a missing reply -------------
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
      if (window.App && App.StonehearthCitizenCharacterSheetView && App.StonehearthPromotionTree && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) {
         if (window.App && (App.StonehearthCitizenCharacterSheetView || App.StonehearthPromotionTree)) {
            try { install(); } catch (e2) { skip('install fault: ' + errText(e2)); }
            return;
         }
         skip('the character sheet and promotion tree view classes never became ready');
         return;
      }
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
         query('mods.aoc.v1588_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1588_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file add162cb */
