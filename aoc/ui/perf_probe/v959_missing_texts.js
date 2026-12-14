(window._aocUiEntries = window._aocUiEntries || []).push('v959_missing_texts');
// V-959 (kill switch mods.aoc.v959_fix, default on): nine i18n keys that shipped data asks for are in no locale file,
// so the UI shows the raw key (i18next runs with fallbackLng false, so in every language): the three recipe unlock
// bulletins of the trader herald (stonehearth herald_dialog.json:213-224 -> unlock_*_recipe.json, posted by ACE's
// job_lib.unlock_recipes), the 29th titanstorm title (titanstorm.lua:85-115 picks 1..29, en.json has 1-28), and ACE's
// Mountain Folk grower: its rose seeds recipe (jobs/mf_grower/recipes/rose_seeds_2_recipe.json) and its outfit.
//
// Fix: once i18next has loaded both namespaces for the current language, each key that is still absent there is added
// to the live store through the bundle API and read back. The rose seeds texts are copied from the herbalist's
// rose_seeds_recipe in the same language; the others are AOC's English texts. A key that exists (a later game or ACE
// version, a language mod) is left alone, and so is a path whose parent is not an object. applyTo(bundles, enabled,
// write) is the pure step for the offline test; rearm() re-evaluates the live store once for the harness cell under
// cell provenance.
// V-1242 (own kill switch mods.aoc.v1242_fix, default on) uses the same step for the Titan trance alert's title
// (titan_gary alert_trance.json: data.gm.campaigns.titan.alert_trance.title, in no locale file; its siblings
// alert_wave, alert_spawn_camp, alert_destroy_crops are), with its own INSTALLED row and receipt.
(function () {
   var TAG = 'PATCH v959_fix';
   var TAG_1242 = 'PATCH v1242_fix';
   var NAMESPACES = ['stonehearth', 'stonehearth_ace'];
   var ROSE = 'jobs.herbalist.recipes.rose_seeds_recipe.';
   var ROSE2 = 'jobs.herbalist.recipes.rose_seeds_2_recipe.';
   var ENTRIES = [
      { ns: 'stonehearth', key: 'data.gm.campaigns.trader.unlock_valor_statue_recipe.bulletin_title', text: 'Mason Recipe Unlocked: The Valor of Cid' },
      { ns: 'stonehearth', key: 'data.gm.campaigns.trader.unlock_craftsman_statue_recipe.bulletin_title', text: 'Mason Recipe Unlocked: The Guildmaster\'s Skill' },
      { ns: 'stonehearth', key: 'data.gm.campaigns.trader.unlock_roadside_shrine_recipe.bulletin_title', text: 'Mason Recipe Unlocked: Fountain of Plenty' },
      { ns: 'stonehearth', key: 'data.weather.titanstorm.titan_titles.29', text: '[str(self.stonehearth:unit_info.custom_name)], Devourer of Hearths' },
      { ns: 'stonehearth', key: 'jobs.worker.grower_outfit.display_name', text: 'Grower Outfit' },
      { ns: 'stonehearth', key: 'jobs.worker.grower_outfit.description', text: 'Standard dress for Mountain Folk growers' },
      { ns: 'stonehearth_ace', key: ROSE2 + 'recipe_name', from: ROSE + 'recipe_name' },
      { ns: 'stonehearth_ace', key: ROSE2 + 'description', from: ROSE + 'description' },
      { ns: 'stonehearth_ace', key: ROSE2 + 'flavor', from: ROSE + 'flavor' }
   ];
   // the trance buff is named Malefic Visions (stonehearth en.json data.buffs.titan_trance.titan_trance_debuff)
   var ENTRIES_1242 = [
      { ns: 'stonehearth', key: 'data.gm.campaigns.titan.alert_trance.title', text: 'A citizen is lost in Malefic Visions!' }
   ];
   // console.log too: the fix-status tap (fix_status_tap.js) reads the rows and receipts there, for the settings page
   // and the voluntary diagnostics
   function jslog(s) {
      var msg = '[aoc] ' + s;
      try { console.log(msg); } catch (e0) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }

   function getPath(obj, key) {
      var parts = key.split('.');
      var cur = obj;
      for (var i = 0; i < parts.length; i++) {
         if (!cur || typeof cur !== 'object') { return undefined; }
         cur = cur[parts[i]];
      }
      return cur;
   }
   // The key is absent and every existing node above it is an object (addResource creates the missing ones).
   function writable(obj, key) {
      var parts = key.split('.');
      var cur = obj;
      for (var i = 0; i < parts.length - 1; i++) {
         var next = cur[parts[i]];
         if (next === undefined || next === null) { return true; }
         if (typeof next !== 'object') { return false; }
         cur = next;
      }
      return cur[parts[parts.length - 1]] === undefined;
   }
   function setPath(obj, key, value) {
      var parts = key.split('.');
      var cur = obj;
      for (var i = 0; i < parts.length - 1; i++) {
         if (cur[parts[i]] === undefined || cur[parts[i]] === null) { cur[parts[i]] = {}; }
         cur = cur[parts[i]];
      }
      cur[parts[parts.length - 1]] = value;
      return true;
   }

   // bundles: { stonehearth: nested JSON, stonehearth_ace: nested JSON } of one language. Adds each absent key;
   // `write(ns, key, value)` stores it (default: into the given objects). Returns the counts and the added keys.
   function applyTo(bundles, enabled, write, list) {
      var out = { added: 0, present: 0, blocked: 0, no_source: 0, no_ns: 0, keys: [] };
      if (!enabled) { return out; }
      var put = write || function (ns, k, v) { return setPath(bundles[ns], k, v); };
      (list || ENTRIES).forEach(function (e) {
         var b = bundles[e.ns];
         if (!b || typeof b !== 'object') { out.no_ns++; return; }
         if (typeof getPath(b, e.key) === 'string') { out.present++; return; }
         if (!writable(b, e.key)) { out.blocked++; return; }
         var text = e.text;
         if (e.from) {
            text = getPath(b, e.from);
            if (typeof text !== 'string') { out.no_source++; return; }
         }
         if (put(e.ns, e.key, text)) { out.added++; out.keys.push(e.key); }
      });
      return out;
   }

   var state = { installed: false, language: null, enabled: null, added: 0, verified: 0, present: 0, cell_added: 0, rearms: 0, delivered: 0,
                 v1242: { installed: false, added: 0, verified: 0, present: 0, cell_added: 0, delivered: 0 } };
   window._aocV959 = { applyTo: applyTo, ENTRIES: ENTRIES, ENTRIES_1242: ENTRIES_1242, state: state, rearm: rearm };

   // i18next 1.10.1 keeps its store in a closure; getResourceBundle returns a shallow copy whose nested nodes are live
   // (read only here) and addResource writes one key path into the live store, creating the missing nodes.
   function bundleApi() {
      return typeof i18n !== 'undefined' && !!i18n && typeof i18n.lng === 'function' && typeof i18n.hasResourceBundle === 'function'
         && typeof i18n.getResourceBundle === 'function' && typeof i18n.addResource === 'function';
   }
   function live() {
      if (!bundleApi()) { return { ready: false }; }
      var lng = i18n.lng();
      var loaded = {}, all = !!lng;
      NAMESPACES.forEach(function (ns) { loaded[ns] = !!lng && !!i18n.hasResourceBundle(lng, ns); all = all && loaded[ns]; });
      return { ready: !!lng, lng: lng, has_ns: all, loaded: loaded };
   }

   // Adds the absent keys to the live store of `lng` for the loaded namespaces; only a read-back equal to the written
   // text counts as verified.
   function applyLive(lng, loaded, list) {
      var bundles = {};
      NAMESPACES.forEach(function (ns) { if (loaded[ns]) { bundles[ns] = i18n.getResourceBundle(lng, ns); } });
      var written = {};
      var r = applyTo(bundles, true, function (ns, key, value) { i18n.addResource(lng, ns, key, value); written[ns + ':' + key] = value; return true; }, list);
      r.verified = 0;
      var after = {};
      NAMESPACES.forEach(function (ns) { if (loaded[ns]) { after[ns] = i18n.getResourceBundle(lng, ns); } });
      (list || ENTRIES).forEach(function (e) {
         var w = written[e.ns + ':' + e.key];
         if (w !== undefined && getPath(after[e.ns], e.key) === w) { r.verified++; }
      });
      return r;
   }

   // Waits for both namespaces; without ACE the stonehearth_ace one never loads, so after a minute the stonehearth
   // keys are added alone (the ACE keys then count as no_ns).
   function apply() {
      var tries = 0;
      function tick() {
         tries++;
         var l = live();
         var base = l.ready && l.loaded.stonehearth;
         if (!l.has_ns && !(base && tries >= 60)) {
            if (tries < 120) { setTimeout(tick, 1000); return; }
            var why = ' SKIPPED (' + (l.ready ? 'the stonehearth namespace never loaded for ' + l.lng : 'i18next never became ready') + ')';
            if (state.enabled.v959) { jslog(TAG + why); }
            if (state.enabled.v1242) { jslog(TAG_1242 + why); }
            return;
         }
         state.language = l.lng;
         if (state.enabled.v959) {
            var r = applyLive(l.lng, l.loaded);
            state.installed = true;
            state.added = r.added;
            state.verified = r.verified;
            state.present = r.present;
            jslog(TAG + ' INSTALLED (' + l.lng + ': added=' + r.added + ' verified=' + r.verified + ' present=' + r.present + ' blocked=' + r.blocked + ' no_source=' + r.no_source + ' no_ns=' + r.no_ns + ')');
            if (r.verified > 0 && state.delivered === 0) {
               state.delivered = 1;
               jslog('V959 DELIVERED #1 (' + r.verified + ' missing text(s) added to the live i18n store for ' + l.lng + ')');
            }
         }
         if (state.enabled.v1242) {
            var r2 = applyLive(l.lng, l.loaded, ENTRIES_1242);
            var s = state.v1242;
            s.installed = true;
            s.added = r2.added;
            s.verified = r2.verified;
            s.present = r2.present;
            jslog(TAG_1242 + ' INSTALLED (' + l.lng + ': added=' + r2.added + ' verified=' + r2.verified + ' present=' + r2.present + ' blocked=' + r2.blocked + ' no_ns=' + r2.no_ns + ')');
            if (r2.verified > 0 && s.delivered === 0) {
               s.delivered = 1;
               jslog('V1242 DELIVERED #1 (the Titan trance alert title added to the live i18n store for ' + l.lng + ')');
            }
         }
      }
      tick();
   }

   // Harness cell entry: one evaluation of the live store for the current language with the gate's switch, counted
   // under cell provenance (state.cell_added), never as the product receipt; returns only numbers and strings.
   // V-1242's result rides along as r.v1242 when its switch is on.
   function rearm() {
      state.rearms++;
      if (!state.enabled) { return { ready: 0, reason: 'gate pending' }; }
      var l = live();
      if (!l.ready) { return { ready: 0, reason: 'i18next not ready' }; }
      if (!l.loaded.stonehearth) { return { ready: 1, lng: l.lng, skipped: 'namespaces not loaded' }; }
      var r;
      if (!state.enabled.v959) {
         r = { ready: 1, lng: l.lng, skipped: 'kill switch' };
      } else {
         r = applyLive(l.lng, l.loaded);
         r.ready = 1;
         r.lng = l.lng;
         state.cell_added += r.verified;
         jslog(TAG + ' CELL rearm (' + l.lng + ': added=' + r.added + ' verified=' + r.verified + ' present=' + r.present + ')');
      }
      if (state.enabled.v1242) {
         var r2 = applyLive(l.lng, l.loaded, ENTRIES_1242);
         state.v1242.cell_added += r2.verified;
         r.v1242 = { added: r2.added, verified: r2.verified, present: r2.present };
         jslog(TAG_1242 + ' CELL rearm (' + l.lng + ': added=' + r2.added + ' verified=' + r2.verified + ' present=' + r2.present + ')');
      }
      return r;
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      function failed() {
         jslog(TAG + ' SKIPPED (config request failed -- fail-closed)');
         jslog(TAG_1242 + ' SKIPPED (config request failed -- fail-closed)');
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (o) {
         if (o['mods.aoc.patches_enabled'] === false) {
            jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
            jslog(TAG_1242 + ' SKIPPED (patches disabled -- baseline mode)');
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v959_fix').done(function (a) {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1242_fix').done(function (b) {
               var enabled = { v959: a['mods.aoc.v959_fix'] !== false, v1242: b['mods.aoc.v1242_fix'] !== false };
               state.enabled = enabled;
               if (!enabled.v959) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v959_fix=false)'); }
               if (!enabled.v1242) { jslog(TAG_1242 + ' SKIPPED (kill switch mods.aoc.v1242_fix=false)'); }
               if (enabled.v959 || enabled.v1242) { apply(); }
            }).fail(failed);
         }).fail(failed);
      }).fail(failed);
   }
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bf7b7921 */
