(window._aocUiEntries = window._aocUiEntries || []).push('v1692_farmseason');
/*
   V-1692 ACE's field window works out whether the crop is in its season (farm.js _doUpdateStatuses: icon, colour and text
   for "Current Season"), but the window has no place for it (farm.html has no #currentSeason), so a field that grows slowly
   out of season says nothing about it. Default on; kill switch mods.aoc.v1692_fix=false; ACE only.

   The missing cell is put in under "Preferred Seasons", before the fertilizer, and filled with what ACE worked out. None
   of the window's own functions is replaced: one more observer on cropStatuses, which ACE sets on every change. The
   window's own closing takes the tooltip away with the others (.cropProperty). ES5 for Chromium 55.
*/
(function () {
   'use strict';
   if (window.__aocV1692) { return; }
   var api = window.__aocV1692 = { on: false, cells: 0, shown: 0, faults: 0, delivered: false, cell_active: false };
   var TIP = 'aocCurrentSeason';
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   api.show = function (view) {
      if (view.isDestroyed || view.isDestroying || !view.$ || !view.$()) { return; }
      var season = api.on && (view.get('cropStatuses') || {}).currentSeason, cell = view.$('#currentSeason');
      if (cell.length && !cell.hasClass(TIP)) { return; }   // the window has the place itself
      if (!season) { cell.closest('td').hide(); return; }
      if (!cell.length) {
         var row = view.$('#cropStatusesRow'), after = row.find('#currentFertilized').closest('td');
         if (!row.length) { return; }
         var td = $('<td><div id="currentSeason" class="cropProperty ' + TIP + '"><img class="cropPropertyImage"/></div></td>');
         if (after.length) { after.before(td); } else { row.append(td); }
         cell = td.children();
         api.cells++;
      }
      cell.closest('td').show();
      var img = cell.children('img');
      if (img.attr('src') !== season.icon) { img.attr('src', season.icon); }
      view._applyStatus(cell, season.status);
      view._setTooltipData(season, TIP);
      view._createPropertyTooltip(cell, TIP);
      api.shown++;
      if (!api.delivered && !api.cell_active) {
         api.delivered = true;
         jslog('[aoc] V1692 DELIVERED #1 a field showed whether its crop is in season (' + season.name + ', ' + season.status + ')');
      }
   };

   function install() {
      api.on = true;
      if (!api.hooked) {
         api.hooked = true;
         App.StonehearthFarmView.reopen({
            _aocCurrentSeason: function () {
               try { api.show(this); } catch (e) {
                  api.faults++;
                  if (api.faults === 1) { jslog('[aoc] V1692 fault (the window stays as ACE draws it): ' + (e && e.message || e)); }
               }
            }.observes('cropStatuses')
         });
      }
      return 'INSTALLED (the field window shows whether the crop is in season)';
   }

   function report(text) { jslog('[aoc] PATCH v1692_farmseason.js ' + text); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var reg = window._aocPageGate.register({
         name: 'v1692_farmseason', gate: 'mods.aoc.v1692_fix', default_on: true,
         preflight: function () {
            var F = window.App && App.StonehearthFarmView, p = F && typeof F.proto === 'function' && F.proto();
            if (!p) { return 'no field window'; }
            if (typeof p._applyStatus !== 'function' || typeof p._setTooltipData !== 'function' || typeof p._createPropertyTooltip !== 'function' ||
                  String(p._doUpdateStatuses).indexOf('currentSeason') < 0) { return 'the field window is not ACE\'s'; }
            return true;
         },
         install: function () { report(install()); },
         uninstall: function () { api.on = false; $('#cropStatusesRow .' + TIP).closest('td').remove(); },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1692_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4cdf0e8c */
