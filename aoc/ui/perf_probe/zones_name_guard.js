(window._aocUiEntries = window._aocUiEntries || []).push('zones_name_guard');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };

   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof App !== 'undefined' && App.StonehearthBaseZonesModeView
               && App.StonehearthBaseZonesModeView.reopen) {
            App.StonehearthBaseZonesModeView.reopen({
               _onNameChanged: function () {
                  var alias = this.get('model.uri');
                  if (alias === undefined || alias === null) {
                     return;
                  }
                  if (typeof alias !== 'string') {
                     alias = alias.__self; // get alias string if uri is an object
                  }
                  var display_name = this.get('model.stonehearth:unit_info.display_name');
                  if (!display_name && alias) {
                     var catalogData = App.catalog.getCatalogData(alias);
                     if (catalogData) {
                        display_name = catalogData.display_name;
                     }
                  }
                  if (display_name) {
                     var translated_name = i18n.t(display_name, { self: this.get('model') });
                     this.set('unit_name', translated_name);
                  }
               }.observes('model.uri')
            });
            jslog('[aoc] PATCH zones_name_guard INSTALLED (undefined model.uri no longer throws in _onNameChanged)');
            return;
         }
      } catch (e) {
         jslog('[aoc] zones_name_guard SKIPPED err=' + e);
         return;
      }
      if (tries < 60) {
         setTimeout(arm, 1000);
      }
   };

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o['mods.aoc.patches_enabled'] === false) {
               jslog('[aoc] zones_name_guard SKIPPED (patches disabled -- baseline mode)');
               return;
            }
            arm();
         })
         .fail(function () { try { jslog('[aoc] zones_name_guard config request failed (fail-closed)'); } catch (e) {} });
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 42654719 */
