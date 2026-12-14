(window._aocUiEntries = window._aocUiEntries || []).push('v119_apply_diff');
// V-119 client part (G-845 offline PRE-GO, 2026-09-08). DEFAULT OFF:
// installs only when mods.aoc.v119_apply_diff is explicitly true.
//
// ACE's SettingsView._applyGameplaySettings (settings.js:625-687) walks
// every non-stonehearth setting on Apply and, for each one with a
// getValue, reads the control, writes setting.value, calls
// radiant:set_config, and runs on_change (a server call and/or a
// top-level event) -- with NO comparison against the previously loaded
// value (:640-662). A zero-change Apply therefore re-sends every ACE
// setting and wakes every on_change consumer.
//
// Form (the finding's minimal fix, bounded by G-845):
//   - only the RECOGNISED ACE part is gated: mod === 'stonehearth_ace',
//     type boolean/number/list, and a getValue whose source is one of the
//     three ACE control readers (:1262, :1303, :1343). Anything else --
//     unknown mod, type, metadata shape or a wrapped/foreign getter -- is
//     left exactly as stock;
//   - each recognised getter is read ONCE, before stock runs, and compared
//     against setting.value (the value loaded from client state at :353
//     and refreshed from config at :528, i.e. the last confirmed value);
//   - unchanged: setting.getValue is temporarily undefined, so stock's own
//     `if (setting.getValue)` skips the write, the call and the event;
//     changed: getValue temporarily returns the cached read, so stock sees
//     one read, and keeps its own order of set_config -> call -> event;
//   - EVERY getter is restored to its exact original reference in
//     `finally`, including on throw; a re-entrant call goes straight to
//     stock and never re-gates;
//   - the stock part after the ACE loop (the stonehearth writes, the ACE
//     bulk RPC at :666 and stonehearth:on_client_config_changed at :681)
//     is untouched.
// ES5. Kill switch: explicit mods.aoc.v119_apply_diff=true installs.
//
// STATUS: PARKED (G-847, 2026-09-08). Second source stop on the Apply-diff
// mechanism after one corrected retry; split from the server no-op (which
// passed offline review). Open defects at parking, both reproduced by
// Codex outside the suite:
//   - pre-reading every recognised getter BEFORE stock runs loses a change
//     that foreign code makes to another ACE control during the same
//     Apply, even without re-entry (stock writes it; this build does not);
//   - a throw during the rollback itself (restore) followed by a second
//     staging throw leaves a getter undefined with the ledger cleared;
//     and unknown metadata on the row itself still skips instead of going
//     stock.
// Resumption needs a changed ORDERING/OWNERSHIP mechanism (read at stock's
// own point in the loop, not ahead of it), not a third variant of the
// staged-getter form. Opt-in gate unchanged; default OFF.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v119_apply_diff';
   var counters = { applies: 0, recognised: 0, read_once: 0, unchanged_skipped: 0,
                    changed_kept: 0, unknown_stock: 0, restored: 0,
                    restore_mismatch: 0, reentry_stock: 0, threw: 0 };
   window._aocV119 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // The exact ACE control readers, by type. A getter whose source does not
   // carry its type's token is a wrapper or a foreign reader and goes stock.
   var READER_TOKEN = {
      'boolean': "is(':checked')",
      'number': "slider('value')",
      'list': 'getListSelectorValue'
   };

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? String(real) : null;
   }

   // G-846 #3: the recognised part is the LOCKED ACE schema, key by key --
   // not "anything that looks like ACE". Generated from
   // data/gameplay_settings/gameplay_settings.json (SHA E04B5263…46EBE in
   // the finding); tools/tests/v119_apply_diff.test.js regenerates this
   // table from the real file and fails on any drift. Entry: [type, kind,
   // on_change name] with kind 'call' | 'event' | 'none'.
   var KNOWN = {
      'stonehearth_ace': {
         'soundtrack_override': ['list', 'call', 'soundtrack_override_setting_changed'],
         'backup_i18n_language': ['list', 'event', 'backup_i18n_language_changed'],
         'load_paused': ['boolean', 'none', ''],
         'limit_network_data': ['list', 'call', 'limit_network_data_setting_changed'],
         'building_grid_size': ['number', 'none', ''],
         'auto_craft_recipe_dependencies': ['boolean', 'none', ''],
         'auto_craft_killed_items': ['boolean', 'none', ''],
         'show_legendary_craft_notification': ['boolean', 'none', ''],
         'auto_queue_medicine': ['boolean', 'none', ''],
         'use_quest_storage': ['boolean', 'none', ''],
         'auto_enable_quest_storage': ['boolean', 'none', ''],
         'update_maintain_orders': ['boolean', 'none', ''],
         'default_craft_search_checks': ['list', 'event', 'default_craft_search_checks_changed'],
         'show_unreachable_ingredients_notification': ['boolean', 'none', ''],
         'show_food_unfindable_notification': ['boolean', 'none', ''],
         'default_behavior_decorative_planter': ['list', 'none', ''],
         'default_behavior_herb_pot': ['list', 'none', ''],
         'default_behavior_tree_pot': ['list', 'none', ''],
         'default_behavior_herb_planter': ['list', 'none', ''],
         'default_behavior_fungi_planter': ['list', 'none', ''],
         'enable_auto_harvest': ['boolean', 'none', ''],
         'auto_harvest_tree_stumps': ['boolean', 'none', ''],
         'auto_remove_mining_zone_ladders': ['boolean', 'none', ''],
         'default_pasture_collect_strays': ['boolean', 'none', ''],
         'default_fertilizer': ['list', 'none', ''],
         'show_farm_water_regions': ['boolean', 'call', 'show_farm_water_regions_setting_changed'],
         'show_connector_regions': ['boolean', 'call', 'show_connector_regions_setting_changed'],
         'show_new_title_notification': ['boolean', 'none', ''],
         'new_title_notification_threshold': ['list', 'none', ''],
         'merchant_notifications': ['list', 'none', ''],
         'auto_select_new_titles': ['boolean', 'none', ''],
         'title_selection_criteria': ['list', 'call', 'title_selection_criteria_changed'],
         'issue_party_commands_when_job_disabled': ['boolean', 'call', 'issue_party_commands_when_job_disabled_setting_changed'],
         'terrain_slice_buildings': ['boolean', 'call', 'terrain_slice_buildings_setting_changed'],
         'highlight_entire_vine_on_select': ['boolean', 'none', ''],
         'disable_weather_effect_rendering': ['boolean', 'none', ''],
         'water_signal_update_frequency': ['number', 'call', 'water_signal_update_frequency_setting_changed'],
         'ignore_building_template_fixture_quality': ['boolean', 'none', ''],
         'enable_building_filter': ['boolean', 'none', ''],
         'show_processing_meter': ['boolean', 'event', 'show_processing_meter_changed'],
         'show_component_info': ['boolean', 'event', 'show_component_info_changed'],
         'show_job_toggle_button': ['boolean', 'event', 'show_job_toggle_button_changed'],
         'show_selected_workshop_crafting': ['boolean', 'event', 'show_selected_workshop_crafting_changed'],
         'show_debugtools_on_load': ['boolean', 'none', ''],
         'auto_save_unique_files': ['boolean', 'event', 'auto_save_unique_files_changed'],
         'auto_save_max_files': ['list', 'none', ''],
         'auto_save_interval': ['list', 'event', 'auto_save_interval_changed']
      }
   };
   window._aocV119Known = KNOWN;

   // Recognised = exactly one locked-schema entry, matched on mod, key,
   // type, on_change kind AND on_change target, with the exact ACE reader
   // for that type and a confirmed prior of the right scalar kind. Returns
   // the type token or null (stock).
   function recognise(mod, name, setting) {
      var known = KNOWN[mod] && KNOWN[mod][name];
      if (!known) { return null; }                         // unknown mod or new key
      if (!setting || typeof setting !== 'object') { return null; }
      var type = setting.type;
      if (type !== known[0] || !READER_TOKEN.hasOwnProperty(type)) { return null; }
      // on_change must be exactly what the locked schema says.
      var oc = setting.on_change;
      if (known[1] === 'none') {
         if (oc !== undefined && oc !== null) { return null; }
      } else {
         if (!oc || typeof oc !== 'object') { return null; }
         var target = known[1] === 'call' ? oc.call : oc.fire_event;
         if (target !== known[2]) { return null; }         // renamed/replaced target
         for (var k in oc) {
            if (k !== 'call' && k !== 'fire_event' && k !== 'args') { return null; }
         }
         if (known[1] === 'call' && oc.fire_event !== undefined) { return null; }
         if (known[1] === 'event' && oc.call !== undefined) { return null; }
      }
      var g = setting.getValue;
      if (typeof g !== 'function' || g.wrappedFunction) { return null; }
      var src = realBody(g);
      if (!src || src.indexOf(READER_TOKEN[type]) === -1) { return null; }
      var prior = setting.value;
      var pt = typeof prior;
      if (type === 'boolean' && pt !== 'boolean') { return null; }
      if (type === 'number' && pt !== 'number') { return null; }
      if (type === 'list' && pt !== 'string') { return null; }
      return type;
   }

   // Snapshot the recognised getters, read each once, and stage the
   // temporary getters. G-846 #1: the CALLER owns `ledger` and holds it
   // from before the first mutation, so a throw part-way through staging
   // leaves every already-staged slot on record for restore().
   function stage(view, ledger) {
      var settings = view._settings;
      if (!settings || typeof settings !== 'object') { return ledger; }
      for (var mod in settings) {
         if (!settings.hasOwnProperty(mod)) { continue; }
         var modSettings = settings[mod];
         if (!modSettings || typeof modSettings !== 'object') { continue; }
         for (var name in modSettings) {
            if (!modSettings.hasOwnProperty(name)) { continue; }
            var setting = modSettings[name];
            var type = recognise(mod, name, setting);
            if (!type) {
               if (mod === 'stonehearth_ace') { counters.unknown_stock++; }
               continue;
            }
            counters.recognised++;
            var original = setting.getValue;
            var cur;
            try {
               cur = original.call(setting);
               counters.read_once++;
            } catch (eRead) {
               // A throwing reader stays stock: no staging for this one.
               counters.unknown_stock++;
               continue;
            }
            var entry = { setting: setting, original: original, staged: null };
            if (cur === setting.value) {
               counters.unchanged_skipped++;
               entry.staged = undefined;          // stock skips the block
            } else {
               counters.changed_kept++;
               entry.staged = (function (v) { return function () { return v; }; })(cur);
            }
            // Record BEFORE mutating the slot, so even a throwing setter
            // leaves the original on the ledger.
            ledger.push(entry);
            setting.getValue = entry.staged;
         }
      }
      return ledger;
   }

   // Restore every getter to its exact original reference. Reports a
   // mismatch when the slot no longer holds what we staged (someone else
   // wrote it in between); the original is restored regardless.
   function restore(ledger) {
      for (var i = 0; i < ledger.length; i++) {
         var e = ledger[i];
         if (e.done) { continue; }               // already restored (reentry path)
         if (e.setting.getValue !== e.staged) { counters.restore_mismatch++; }
         e.setting.getValue = e.original;
         e.done = true;
         counters.restored++;
      }
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.SettingsView || !App.SettingsView.reopen) {
         return false;
      }
      var proto = App.SettingsView.proto ? App.SettingsView.proto() : null;
      if (App.SettingsView._aocV119) { return true; }
      // Exact-body guard on the ACE loop we depend on.
      var src = proto && realBody(proto._applyGameplaySettings);
      if (!src
         || src.indexOf('setting.getValue') === -1
         || src.indexOf("radiant.call('radiant:set_config', 'mods.'+mod+'.'+name, value)") === -1
         || src.indexOf('set_client_gameplay_settings_command') === -1) {
         jslog(TAG + ' SKIPPED (_applyGameplaySettings-kroppen driftad eller olasbar -- stock behalls)');
         App.SettingsView._aocV119 = true;
         return true;
      }
      App.SettingsView._aocV119 = true;
      App.SettingsView.reopen({
         _applyGameplaySettings: function () {
            var self = this;
            if (self._aocV119Active) {
               // G-846 #2: a re-entrant Apply (some getter or consumer
               // re-invoked us mid-run) must see STOCK getters, not the
               // outer call's staged ones. Restore the outer ledger now --
               // the outer stock loop then continues on original getters
               // for its remaining settings, i.e. the whole Apply degrades
               // to stock -- and delegate. The outer finally restores again
               // (idempotent: same original references).
               counters.reentry_stock++;
               try { restore(self._aocV119Ledger || []); } catch (eR) { counters.threw++; }
               self._aocV119Degraded = true;
               return self._super.apply(self, arguments);
            }
            self._aocV119Active = true;
            self._aocV119Degraded = false;
            counters.applies++;
            // G-846 #1: the ledger exists on the instance BEFORE the first
            // mutation; stage() appends to it as it goes.
            var ledger = [];
            self._aocV119Ledger = ledger;
            try {
               stage(self, ledger);
               if (counters.unchanged_skipped > 0 && !counters._receipt) {
                  counters._receipt = true;
                  jslog('V119 APPLY_DIFF #1 zero-change ACE settings left un-sent on Apply (skipped='
                        + counters.unchanged_skipped + ' recognised=' + counters.recognised + ')');
               }
            } catch (eStage) {
               // Staging failed part-way: every already-staged slot is on
               // the ledger; roll all of them back and go stock.
               counters.threw++;
               try { restore(ledger); } catch (e2) { counters.threw++; }
               ledger.length = 0;
            }
            try {
               return self._super.apply(self, arguments);
            } finally {
               try { restore(ledger); } catch (e3) { counters.threw++; }
               ledger.length = 0;
               self._aocV119Ledger = null;
               self._aocV119Active = false;
            }
         }
      });
      App.SettingsView.proto();   // flush lazy reopen
      jslog(TAG + ' INSTALLED (recognised ACE getters read once and diff-gated; exact getter restore in finally)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 1000);
      }
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         radiant.call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v119_apply_diff', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               // Default OFF (G-845): only an explicit true installs.
               if (val !== true) { jslog(TAG + ' SKIPPED (default off: v119_apply_diff not explicitly true)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ee716fa6 */
