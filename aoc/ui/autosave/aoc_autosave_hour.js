(window._aocUiEntries = window._aocUiEntries || []).push('aoc_autosave_hour');
// V-1291 The autosave interval can be one hour (Alviun 2026-11-23: "vi lagger till sa man kan valja 1 timme ocksa";
// gate mods.aoc.autosave_hour_option, default on, kill switch mods.aoc.autosave_hour_option=false; client page).
// ACE lets the host choose the autosave interval from a list of 5 to 30 minutes, and its root controller clamps
// whatever is chosen to _maxAutoSaveInterval = 30. AOC adds the value "60" to that list
// (data/modded_settings/modded_settings.json); this module raises the clamp to 60 and hands a saved choice above 30
// to ACE's own handler once more, since the controller may have read and clamped it before the clamp was raised.
// The timer, the save and the setting stay ACE's. Without ACE the game has no interval setting and nothing is
// changed. With the switch off the list still shows "1 hour" and ACE clamps that choice to 30 minutes.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH autosave_hour_option';
   var MOD = 'mods.aoc', KEY = 'autosave_hour_option';
   var ACE_MAX = 30, NEW_MAX = 60, CALL_WAIT_MS = 8000;
   var counters = { install_state: '', saved_min: -1, reapplied: 0, faults: 0 };
   window._aocAutosaveHour = { counters: counters };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function state(installed, why) {
      counters.install_state = installed ? 'installed' : 'skipped';
      jslog(TAG + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }

   function install() {
      if (typeof stonehearth_ace === 'undefined' || !stonehearth_ace || typeof stonehearth_ace.getModConfigSetting !== 'function') {
         state(false, 'ACE is not loaded: the game alone has no autosave interval setting');
         return;
      }
      var RC = App.RootController;
      var proto = RC.proto();
      var set = proto._setAutoSaveInterval;
      if (typeof set !== 'function' || String(set).indexOf('_maxAutoSaveInterval') < 0 || typeof proto._maxAutoSaveInterval !== 'number') {
         state(false, 'the root controller does not clamp the interval the way ACE does: the setting is left as it is');
         return;
      }
      if (proto._maxAutoSaveInterval !== ACE_MAX) {
         state(false, 'the longest interval is ' + proto._maxAutoSaveInterval + ' minutes, not the 30 of ACE: left as it is');
         return;
      }
      RC.reopen({ _maxAutoSaveInterval: NEW_MAX });
      RC.proto();   // flush the lazy reopen
      state(true, 'the autosave interval can be one hour: the longest interval ACE accepts is raised from 30 to 60 minutes');
      try {
         stonehearth_ace.getModConfigSetting('stonehearth_ace', 'auto_save_interval', function (value) {
            var n = parseInt(value, 10);
            counters.saved_min = isNaN(n) ? -1 : n;
            if (n > ACE_MAX) {
               counters.reapplied++;
               $(top).trigger('auto_save_interval_changed', { mod: 'stonehearth_ace', setting: 'auto_save_interval', value: value });
            }
         });
      } catch (e) {
         counters.faults++;
         jslog(TAG + ' FAULT (saved choice: ' + errText(e) + ')');
      }
   }

   function run() {
      var settled = false;
      function finish(ok, reply) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read: the interval setting is left as it is'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t[KEY] === false) { state(false, 'kill switch ' + MOD + '.' + KEY + '=false'); return; }
         if (t.patches_enabled === false) { state(false, 'patches disabled -- baseline mode'); return; }
         try { install(); } catch (e) { state(false, 'install fault: ' + errText(e)); }
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_config', MOD).done(function (o) { finish(true, o); }).fail(function () { finish(false); });
      } catch (e) { finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS);
   }

   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && App && App.RootController && App.stonehearthClient && radiant.call;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 500);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aea5c3ae */
