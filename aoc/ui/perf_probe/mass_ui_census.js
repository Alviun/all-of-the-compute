(window._aocUiEntries = window._aocUiEntries || []).push('mass_ui_census');
// Mass UI seam census (gate mods.aoc.mass_ui_census, default OFF; the
// play-session mass-test lane). A table of (open ID -> Ember view class,
// method) seams named by dossiers that have no instrumentation of their
// own. Each seam is reopened with a counter + wall-clock wrapper that calls
// _super with the same arguments and returns its value; errors propagate.
// Counters live on window._aocMassUi and are logged as one MASSUI row every
// five minutes and on demand (window._aocMassUiReport()). A missing class
// or method is skipped per seam; nothing else is touched.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] MASSUI';
   var SEAMS = [
      { id: 'v161', cls: 'StonehearthCitizenCharacterSheetView', method: 'didInsertElement' },
      { id: 'v162', cls: 'StonehearthStockpileView', method: 'didInsertElement' },
      { id: 'v224', cls: 'StonehearthStockpileView', method: '_resumeLastTab' },
      { id: 'v216', cls: 'SaveView', method: 'init' },
      { id: 'v273', cls: 'StonehearthCitizensView', method: 'setSelectedCitizen' },
      { id: 'v479', cls: 'StonehearthPromoteBulletinDialog', method: 'didInsertElement' },
      { id: 'v214', cls: 'StonehearthBuildingDesignerTools3', method: 'didInsertElement' },
      { id: 'v136', cls: 'StonehearthPeoplePickerView', method: 'didInsertElement' },
      { id: 'v045', cls: 'StonehearthBuildingMaterialListView', method: 'destroy' },
      { id: 'v396', cls: 'ContainerView', method: 'addView', raw: true },
      // --- player-interaction wave (Alviun 2026-09-03): every seam below fires
      // when the player does the thing, so the receipt follows the action.
      { id: 'v119b', cls: 'SettingsView', method: 'applyConfig' },
      { id: 'v178c', cls: 'StonehearthAceMerchantileView', method: 'didInsertElement' },
      { id: 'v210', cls: 'StonehearthTeamCrafterView', method: 'didInsertElement' },
      { id: 'v468', cls: 'StonehearthAceQuestStorageZoneView', method: 'didInsertElement' },
      { id: 'v355b', cls: 'StonehearthShopBulletinDialog', method: 'didInsertElement' },
      { id: 'v008b', cls: 'StonehearthPromotionTree', method: 'show' },
      { id: 'v436b', cls: 'StonehearthPartyEditorView', method: 'didInsertElement' },
      { id: 'ui_trade', cls: 'StonehearthTradeMenuView', method: 'didInsertElement' },
      { id: 'ui_town', cls: 'StonehearthTownView', method: 'didInsertElement' },
      { id: 'ui_tasks', cls: 'StonehearthTaskManagerView', method: 'didInsertElement' },
      { id: 'ui_zones', cls: 'StonehearthZonesModeView', method: 'didInsertElement' },
      { id: 'ui_farm', cls: 'StonehearthFarmView', method: 'didInsertElement' },
      { id: 'ui_pasture', cls: 'StonehearthPastureView', method: 'didInsertElement' },
      { id: 'ui_trapping', cls: 'StonehearthTrappingGroundsView', method: 'didInsertElement' },
      { id: 'ui_planter', cls: 'AceHerbalistPlanterView', method: 'didInsertElement' },
      { id: 'ui_place_item', cls: 'StonehearthPlaceItemView', method: 'didInsertElement' },
      { id: 'ui_military', cls: 'AceMilitaryModeView', method: 'didInsertElement' },
      { id: 'ui_fence', cls: 'AceBuildFenceModeView', method: 'didInsertElement' },
      { id: 'ui_bulletin', cls: 'StonehearthBaseBulletinDialog', method: 'didInsertElement' },
      { id: 'ui_prompt', cls: 'StonehearthInputPromptView', method: 'didInsertElement' },
      { id: 'ui_unitframe', cls: 'StonehearthUnitFrameView', method: 'didInsertElement' },
      { id: 'ui_fixtures', cls: 'StonehearthBuildingFixtureListView', method: 'didInsertElement' },
      { id: 'ui_costs', cls: 'StonehearthBuildingCostListView', method: 'didInsertElement' },
      { id: 'ui_terrainvision', cls: 'StonehearthTerrainVisionWidget', method: 'didInsertElement' },
      // Views created once at startup (or on first open) and then toggled:
      // the player's later opens are show() calls, not inserts (R304).
      { id: 'v210b', cls: 'StonehearthTeamCrafterView', method: 'show' },
      { id: 'v178d', cls: 'StonehearthAceMerchantileView', method: 'show' },
      { id: 'v216b', cls: 'SaveView', method: 'show' },
      { id: 'v008c', cls: 'StonehearthPromotionTree', method: 'didInsertElement' },
      // V-809 (Codex G-1185): where the character sheet's and promotion tree's opening time goes. Both build every
      // job's perk rows; their _updateJobTooltips use document-wide selectors.
      { id: 'v809_cs_show', cls: 'StonehearthCitizenCharacterSheetView', method: 'show' },
      { id: 'v809_cs_jobs', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateJobsAndPerks' },
      { id: 'v809_cs_unlock', cls: 'StonehearthCitizenCharacterSheetView', method: '_unlockPerksToLevel' },
      { id: 'v809_cs_tips', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateJobTooltips' },
      { id: 'v809_cs_attr', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateAttributes' },
      { id: 'v809_cs_equip', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateEquipmentTooltips' },
      { id: 'v809_cs_thought', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateThoughtTooltips' },
      { id: 'v809_cs_mood', cls: 'StonehearthCitizenCharacterSheetView', method: '_updateMoodBarTooltips' },
      { id: 'v809_pt_tree', cls: 'StonehearthPromotionTree', method: '_buildTree' },
      { id: 'v809_pt_ui', cls: 'StonehearthPromotionTree', method: '_updateUi' },
      { id: 'v809_pt_perks', cls: 'StonehearthPromotionTree', method: '_updateJobPerks' },
      { id: 'v809_pt_tips', cls: 'StonehearthPromotionTree', method: '_updateJobTooltips' },
      { id: 'v809_pt_cit', cls: 'StonehearthPromotionTree', method: '_getCitizenData' },
      { id: 'v809_pt_jobidx', cls: 'StonehearthPromotionTree', method: '_getJobIndex' },
      // a plain object, not a class: the method is wrapped as an own property of the instance
      { id: 'v809_tooltip', cls: 'tooltipHelper', method: 'createDynamicTooltip', obj: true }
   ];
   var counters = {};
   window._aocMassUi = counters;
   var installed = {};

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function now() { try { return (window.performance && performance.now) ? performance.now() : Date.now(); } catch (e) { return Date.now(); } }

   function wrap(seam) {
      var cls = App[seam.cls];
      if (!cls) { return false; }
      var proto = seam.obj ? cls : ((typeof cls.proto === 'function') ? cls.proto() : cls.prototype);
      if (!proto || typeof proto[seam.method] !== 'function') { return false; }
      if (installed[seam.id]) { return true; }
      counters[seam.id + '_calls'] = 0;
      counters[seam.id + '_ms'] = 0;
      var kc = seam.id + '_calls', km = seam.id + '_ms';
      if (seam.raw || seam.obj || typeof cls.reopen !== 'function') {
         var orig = proto[seam.method];
         proto[seam.method] = function () {
            counters[kc]++;
            var t0 = now();
            try { return orig.apply(this, arguments); }
            finally { counters[km] += (now() - t0); }
         };
      } else {
         var def = {};
         def[seam.method] = function () {
            counters[kc]++;
            var t0 = now();
            try { return this._super.apply(this, arguments); }
            finally { counters[km] += (now() - t0); }
         };
         cls.reopen(def);
         if (typeof cls.proto === 'function') { cls.proto(); }
      }
      installed[seam.id] = true;
      return true;
   }

   function report(tag) {
      var parts = [];
      var ids = Object.keys(installed).sort();
      for (var i = 0; i < ids.length; i++) {
         parts.push(ids[i] + '=' + counters[ids[i] + '_calls'] + '/' + Math.round(counters[ids[i] + '_ms']) + 'ms');
      }
      jslog(TAG + ' ' + tag + ' seams=' + ids.length + ' ' + parts.join(' '));
   }
   window._aocMassUiReport = function () { report('demand'); };

   function tryAll() {
      var pending = 0;
      for (var i = 0; i < SEAMS.length; i++) {
         if (!installed[SEAMS[i].id]) {
            try { if (!wrap(SEAMS[i])) { pending++; } } catch (e) { jslog(TAG + ' ' + SEAMS[i].id + ' wrap error: ' + e); installed[SEAMS[i].id] = 'err'; }
         }
      }
      return pending;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false || cfg.mass_ui_census !== true) { return; }
               var polls = 0;
               var t = setInterval(function () {
                  polls++;
                  var pending = tryAll();
                  if (pending === 0 || polls >= 60) {
                     clearInterval(t);
                     jslog(TAG + ' INSTALLED seams=' + Object.keys(installed).length + ' missing=' + pending);
                     report('first');
                     setInterval(function () { report('periodic'); }, 300000);
                  }
               }, 2000);
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c416a8a9 */
