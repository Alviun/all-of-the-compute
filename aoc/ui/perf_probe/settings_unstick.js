(window._aocUiEntries = window._aocUiEntries || []).push('settings_unstick');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   var SLIDERS = ['#shadowResSlider', '#maxLightsSlider', '#maxShadowsSlider',
                  '#drawDistSlider', '#bgmMusicSlider', '#ambientSlider',
                  '#effectsSlider', '#maxCitizensSlider'];
   var POLL_MS = 250;
   var TIMEOUT_MS = 30000;
   var generation = 0;

   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof App !== 'undefined' && App.SettingsView && App.SettingsView.reopen) {
            var proto = App.SettingsView.proto ? App.SettingsView.proto() : null;
            if (!proto || typeof proto.applySettings !== 'function'
                  || typeof proto.didInsertElement !== 'function'
                  || typeof proto.cancel !== 'function'
                  || typeof proto.init !== 'function') {
               jslog('[aoc] PATCH v192_settings_readiness SKIPPED (SettingsView form drift)');
               return;
            }

            App.SettingsView.reopen({
               didInsertElement: function () {
                  var self = this;
                  var r = this._super.apply(this, arguments);
                  generation++;
                  var myGen = generation;
                  self._aocV192Ready = false;

                  var applyBtn = function () { return $('#applyButton'); };
                  applyBtn().prop('disabled', true).addClass('aoc-not-ready');

                  // `_mods` and `_settings` exist only in ACE's settings
                  // view (0 hits in stock settings.js) -- requiring them
                  // in vanilla left Apply permanently disabled (Bruno's
                  // report 2026-08-20). Require them only under ACE.
                  var hasAce = (typeof stonehearth_ace !== 'undefined');
                  var isReady = function () {
                     try {
                        if (!self.oldConfig) { return false; }
                        if (hasAce && !self._mods) { return false; }
                        if (hasAce && !self._settings) { return false; }
                        if (self.get('audio_options') === undefined) { return false; }
                        if (self.get('oldGameplayOptions') === undefined) { return false; }
                        if (self.get('keyBindings') === undefined) { return false; }
                        if (self.get('isHostPlayer') === undefined) { return false; }
                        if (self.get('currentLanguage') === undefined) { return false; }
                        if (self.get('force_32_bit') === undefined) { return false; }
                        for (var i = 0; i < SLIDERS.length; i++) {
                           var el = $(SLIDERS[i]);
                           if (!el.length || !el.hasClass('ui-slider')) { return false; }
                        }
                        return true;
                     } catch (e) {
                        return false;
                     }
                  };

                  var started = Date.now();
                  var poll = function () {
                     if (myGen !== generation || self.isDestroyed || self.isDestroying) {
                        return;
                     }
                     if (isReady()) {
                        self._aocV192Ready = true;
                        applyBtn().prop('disabled', false).removeClass('aoc-not-ready');
                        jslog('[aoc] v192: settings ready; Apply enabled');
                        return;
                     }
                     if (Date.now() - started > TIMEOUT_MS) {
                        // Fail-open (2026-08-20): a readiness gate must
                        // never brick Apply permanently. The guarded
                        // hazard is an apply on a half-loaded dialog in
                        // the first seconds; after 30 s the state that
                        // exists is the state there is.
                        self._aocV192Ready = true;
                        applyBtn().prop('disabled', false).removeClass('aoc-not-ready');
                        jslog('[aoc] v192: settings readiness TIMEOUT; Apply re-enabled fail-open');
                        try {
                           applyBtn().attr('title', 'Some settings may not have finished loading.');
                        } catch (e) { }
                        return;
                     }
                     setTimeout(poll, POLL_MS);
                  };
                  setTimeout(poll, POLL_MS);
                  return r;
               },

               willDestroyElement: function () {
                  generation++;   // Invalidate polling and late callbacks.
                  return this._super.apply(this, arguments);
               },

               applySettings: function () {
                  if (!this._aocV192Ready) {
                     jslog('[aoc] v192: Apply blocked before readiness (no config written)');
                     return;
                  }
                  try {
                     return this._super.apply(this, arguments);
                  } catch (e) {
                     jslog('[aoc] v192: applySettings threw; dialog stays open: ' + e);
                     try {
                        $('#applyButton').attr('title', 'Apply failed: ' + e + ' -- nothing was hidden; try again or Cancel.');
                     } catch (e2) { }
                     throw e;
                  }
               },

               cancel: function () {
                  try {
                     return this._super.apply(this, arguments);
                  } catch (e) {
                     jslog('[aoc] v192: cancel failed; closing the dialog: ' + e);
                     try { this.hide(); } catch (e2) { }
                  }
               }
            });
            jslog('[aoc] PATCH v192_settings_readiness INSTALLED (Apply gated on full readiness)');
            return;
         }
      } catch (e) {
      }
      if (tries < 60) {
         setTimeout(arm, 1000);
      }
   };
   // Do not mutate SettingsView during baseline runs.
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o['mods.aoc.patches_enabled'] === false) {
               jslog('[aoc] v192 SKIPPED (patches disabled -- baseline mode)');
               return;
            }
            arm();
         })
         .fail(function () { try { jslog('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bdaa98ff */
