(window._aocUiEntries = window._aocUiEntries || []).push('v118_settings_unsaved');
// V-118: ACE's SettingsView never includes modded gameplay settings in the
// unsaved-changes check. _getGameplayConfig reads `self._settings` without
// declaring self (settings.js:589), so `self` is window, radiant.each
// no-ops on undefined and only the nine vanilla fields are compared;
// oldGameplayOptions (:550-560) is vanilla-only too. A lone modded change
// therefore never reaches the confirm dialog and Cancel hides the
// long-lived view without restoring the control.
//
// Fix (exact minimal form): wrap _getGameplayConfig -- delegate to the
// ACE body for the vanilla fields, then complete the result from
// this._settings (key mod:name, only entries with callable getValue).
// Before _checkShouldHide, rebuild oldGameplayOptions from current setting
// values and clear previously owned dynamic keys. The original prompt body
// then runs unchanged. After Apply, setting.value is
// already updated (settings.js:640-644), so the next open gets the right
// baseline without a snapshot race. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v118_settings_unsaved';
   var tries = 0;
   var MAX_TRIES = 60;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function eachDynamic(settings, cb) {
      radiant.each(settings, function (mod, modSettings) {
         if (mod != 'stonehearth') {
            radiant.each(modSettings, function (name, setting) {
               if (setting && typeof setting.getValue === 'function') {
                  cb(mod + ':' + name, setting);
               }
            });
         }
      });
   }

   function apply() {
      if (typeof App === 'undefined' || !App.SettingsView || !App.SettingsView.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (SettingsView never appeared)');
         }
         return;
      }
      var proto = App.SettingsView.proto();
      if (typeof proto._getGameplayConfig !== 'function'
            || typeof proto._checkShouldHide !== 'function') {
         jslog(TAG + ' SKIPPED (bodyguard: SettingsView shape changed)');
         return;
      }
      if (proto.__sperfV118) { return; }

      App.SettingsView.reopen({
         __sperfV118: true,
         _getGameplayConfig: function () {
            var result = this._super();
            try {
               var settings = this._settings;
               if (result && settings) {
                  eachDynamic(settings, function (key, setting) {
                     result[key] = setting.getValue();
                  });
               }
            } catch (e) {
               jslog(TAG + ' dynamic-config error: ' + e);
            }
            return result;
         },
         _checkShouldHide: function () {
            try {
               var oldOpts = this.get('oldGameplayOptions');
               var settings = this._settings;
               if (oldOpts && settings) {
                  var owned = this._sperfV118Keys || [];
                  for (var i = 0; i < owned.length; i++) {
                     delete oldOpts[owned[i]];
                  }
                  var newKeys = [];
                  eachDynamic(settings, function (key, setting) {
                     oldOpts[key] = setting.value;
                     newKeys.push(key);
                  });
                  this._sperfV118Keys = newKeys;
               }
            } catch (e) {
               jslog(TAG + ' baseline error: ' + e);
            }
            return this._super();
         }
      });
      jslog(TAG + ' INSTALLED (modded settings join the unsaved-changes check)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               apply();
            })
            .fail(function () {
               jslog(TAG + ' SKIPPED (configuration request failed; fail-closed)');
            });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1430c267 */
