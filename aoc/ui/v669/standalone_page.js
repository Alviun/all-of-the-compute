var _debug_show_untranslated = false;
var init_i18n = function(language, resourceStore) {
   i18n.init({
      lng: language,
      fallbackLng: false,
      ns: "stonehearth",
      resStore: resourceStore,
      resGetPath: '../../../[str(ns)]/locales/[str(lng)].json',
      reusePrefix: 'i18n(',
      parseMissingKey: function(missingKey) {
         if (_debug_show_untranslated) {
            return "***"+missingKey+"***";
         }
         return missingKey;
      },
      maxRecursion: 8,
   }, function() {
      $(document).trigger('i18nInitialized');
   });

}

$.getJSON('/stonehearth/locales/supported_languages.json', function(data) {

   var supportedLanguages = data.languages;
   radiant.call('radiant:get_config', 'language')
      .done(function(o) {
         // Grab the default language from our configuration settings.
         var language = o.language;
         if (!language || !(language in supportedLanguages)) {
            language = 'en'
         }

         var languageData = supportedLanguages[language];
         if (languageData.path) {
            $.getJSON(languageData.path, function(data) {
               var tmpResStore = {};
               tmpResStore[language] = {'stonehearth': data};
               init_i18n(language, tmpResStore);
            })
         } else {
            init_i18n(language);
         }
      });
   });

window.onerror = function (message, file, line, column, error) {
   var model = {
      message: message,
      file: file,
      line: line,
      error: error,
   }

   console.error(message);
   console.error("File:" + file + " Line:" + line);
   console.error(error.stack);

   return true;
}

$(document).contextmenu(function (e) {
   e.preventDefault();
});

// ---- AOC (All Of The Compute) additions below; everything above is radiant/js/radiant/standalone_page.js unchanged ----
// V-669 (default on; kill switch mods.aoc.v669_fix=false; master mods.aoc.patches_enabled): on the multiplayer
// mod sync page (stonehearth/ui/root/mod_sync.html, which loads this file before its own script) the stock
// _canSynchronize tests `!modData.state == self.mod_state.DOWNLOADING` (:439), which is false for an INSTALLED (2) mod,
// so an installed Workshop mod whose hash differs from the host's is never refused: the page offers to subscribe,
// _subscribeToMissingMods (:579-602) lists it without any repair, _pollDownloads (:604-646) sees it INSTALLED and offers
// CONTINUE, and the player joins with a different mod version. The fix wraps the page's own function when it is assigned
// and still holds that exact text: only when stock answered true does it apply the intended branch (installed or invalid
// Workshop/Steam-uploads mod with a mismatched hash that is not downloading: stock's own note and error texts, false).
// Every other branch, the subscribe/poll path and the rest of the page are stock; until the config answers it is stock.
// Proven on the page the engine loads itself (c306, tools/cells/v669sync.ps1; the host data a labelled mock): stock
// offers Subscribe All for the installed mismatch, the fix refuses it with stock's texts, a downloading or missing
// mod is offered as in stock. No real Steam download or two-player join has been run.
// Bounded receipt: one `V669 DELIVERED #1` row (radiant:browser_log) the first time the fix refuses.
(function () {
   if (!/\/mod_sync\.html$/i.test(String((window.location && window.location.pathname) || ''))) { return; }
   var BUGGY = '!modData.state == self.mod_state.DOWNLOADING';
   var on = null;
   var stats = { wraps: 0, calls: 0, refused: 0 };
   var api = window.AOCV669 = { stats: stats, delivered: false, cell_active: false, isOn: function () { return on; } };
   try {
      radiant.call('radiant:get_config', 'mods.aoc').done(function (o) {
         var c = (o && o['mods.aoc']) || {};
         on = (c.patches_enabled !== false && c.v669_fix !== false);
         console.log('[aoc] PATCH v669_fix ' + (on ? 'INSTALLED (mod sync refuses an installed Workshop mod with a different hash)'
            : (c.patches_enabled === false ? 'SKIPPED (patches_enabled=false)' : 'SKIPPED (kill switch mods.aoc.v669_fix=false)')));
      });
   } catch (e) { on = false; }
   function wrap(stockFn) {
      return function () {
         var r = stockFn.apply(this, arguments);
         stats.calls++;
         if (on !== true || r === false) { return r; }
         var self = window;
         var stop = false;
         radiant.each(self._modList, function (i, modData) {
            if (modData.isMismatched &&
                (modData.modType == self.mod_type.WORKSHOP_MODULE || modData.modType == self.mod_type.STEAM_UPLOADS_MODULE) &&
                modData.missing == self.missing_reason.MISMATCHED_HASH && modData.state != self.mod_state.DOWNLOADING) {
               self.$('#cantSyncNote').text(i18n.t('stonehearth:ui.shell.mods_sync.mismatched_hash_workshop_cant_sync'));
               self._setErrorText(modData, i18n.t('stonehearth:ui.shell.mods_sync.mismatched_workshop_hash'));
               stop = true;
            }
         });
         if (stop) {
            stats.refused++;
            if (!api.delivered && !api.cell_active) {
               api.delivered = true;
               try {
                  radiant.call('radiant:browser_log', '[aoc] V669 DELIVERED #1 mod sync refused an installed Workshop mod whose files differ from the host\'s (stock offers to continue)');
               } catch (e) {}
            }
            return false;
         }
         return r;
      };
   }
   var current;
   try {
      Object.defineProperty(window, '_canSynchronize', {
         configurable: true,
         enumerable: true,
         get: function () { return current; },
         set: function (fn) {
            if (typeof fn === 'function' && String(fn).indexOf(BUGGY) >= 0) {
               stats.wraps++;
               current = wrap(fn);
            } else {
               current = fn;   // an unknown shape stays as the page made it
            }
         }
      });
   } catch (e) { /* a page that already owns the slot keeps it */ }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a3f71b36 */
