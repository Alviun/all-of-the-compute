(window._aocUiEntries = window._aocUiEntries || []).push('zh_locale_tokens');
// V-672 / V-673 (kill switches mods.aoc.v672_fix and mods.aoc.v673_fix, default on since
// 2026-09-11 after the batch130 cells; G-897 build/test pre-GO): ACE's zh-CN locale carries a fullwidth comma inside
// the num_days token of the Frostfeast trade text (zh-CN.json:2802, V-672) and prints
// [str(value)] where the English wounded tooltip prints [str(max_health)] (:26957, V-673).
// The engine serves the raw JSON to i18next; nothing else rewrites it.
//
// Fix: once i18next has loaded the stonehearth_ace namespace for zh-CN, the two pinned keys
// are corrected in the live resource store through i18next's own bundle API, only when the
// current text is the whole shipped text, and each write is read back before it counts. Any
// other language, a missing key or any other text leaves the store untouched and logs a
// SKIPPED row or a skipped_text count. applyTo(namespace, enabled) is exposed for the cell and the offline
// test and never touches the live store itself; rearm() re-evaluates the live store once for
// the harness cell under cell provenance.
(function () {
   var TAG = 'PATCH zh_locale_tokens';
   var NS = 'stonehearth_ace';
   var LNG = 'zh-CN';
   // console.log too: the fix-status tap (fix_status_tap.js) reads the rows and receipts there, for the settings page
   // and the voluntary diagnostics
   function jslog(s) {
      var msg = '[aoc] ' + s;
      try { console.log(msg); } catch (e0) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }

   // Each fix is pinned to the EXACT shipped original (the whole text of ACE 0.9.6.22 zh-CN.json, with its djb2 over
   // UTF-16 code units and length as a check on this file's own literal) and to the exact corrected result, which is
   // derived from that text; any other text is left alone.
   var FIXES = [
      { id: 'v672', key: 'data.gm.campaigns.frostfeast_ace.quest_timed_items.quest_2.trade_details', wrong: '[str(i18n_data.num\uFF0C_days)]', right: '[str(i18n_data.num_days)]',
        original: { hash: 681959906, len: 293, text: '\'\u5728\u8FD9\u513F, \u51B0\u971C\u8001\u4EBA! \u4ECA\u5E74\u7684\u60C5\u51B5\u5F88\u4E00\u822C.\u6211\u5E0C\u671B\u8FD9\u5C01\u4FE1\u80FD\u591F\u5BC4\u5230\u60A8\u90A3\u513F! \u6211\u77E5\u9053\u53BB\u5E74\u6211\u4EEC\u8981\u6C42\u4E86\u5F88\u591A, \u4F46\u662F\u5982\u679C\u4ECA\u5E74\u80FD\u6709<strong>[str(i18n_data.want_number)] [str(i18n_data.want_item)]</strong> \u7684\u8BDD\u6211\u4EEC\u5C06\u4F1A\u5F88\u611F\u6FC0\u60A8\u7684! \u51B0\u971C\u796D\u5FEB\u4E50!\'<br><br>\u5982\u679C\u6211\u4EEC\u63A5\u53D7,\u5510\u6155\u5A9E\u5C06\u4F1A\u5728[str(i18n_data.num\uFF0C_days)] \u5929\u5185\u56DE\u6765\u6536\u96C6\u793C\u7269! \u5979\u4F1A\u9001\u7ED9\u6211\u4EEC <strong>[str(i18n_data.reward_number)] [str(i18n_data.reward_item)]</strong>!' },
        corrected: { hash: 57120630, len: 292 } },
      { id: 'v673', key: 'ui.game.citizens.health_tooltips.wounded_description', wrong: '[str(value)]', right: '[str(max_health)]',
        original: { hash: 2367942624, len: 38, text: '\u6211\u7684\u4F24\u53E3\u9700\u8981\u6CBB\u7597\uFF01<br>\u6700\u5927\u751F\u547D\u503C\u4EC5\u4E3A\u6B63\u5E38\u503C\u7684[str(value)]% ' },
        corrected: { hash: 3049215006, len: 43 } }
   ];
   function djb2(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) { h = (Math.imul(h, 33) + s.charCodeAt(i)) >>> 0; }
      return h;
   }
   function matches(s, pin) { return typeof s === 'string' && s.length === pin.len && djb2(s) === pin.hash && s === pin.text; }
   // A fix whose own literals do not agree with their pins never matches anything (text stays undefined).
   FIXES.forEach(function (f) {
      var fixed = f.original.text.split(f.wrong).join(f.right);
      if (fixed.length === f.corrected.len && djb2(fixed) === f.corrected.hash) { f.corrected.text = fixed; }
      if (f.original.text.length !== f.original.len || djb2(f.original.text) !== f.original.hash) { f.original.text = undefined; }
   });

   function getPath(obj, key) {
      var parts = key.split('.');
      var cur = obj;
      for (var i = 0; i < parts.length; i++) {
         if (!cur || typeof cur !== 'object') { return undefined; }
         cur = cur[parts[i]];
      }
      return cur;
   }
   function setPath(obj, key, value) {
      var parts = key.split('.');
      var cur = obj;
      for (var i = 0; i < parts.length - 1; i++) {
         if (!cur[parts[i]] || typeof cur[parts[i]] !== 'object') { return false; }
         cur = cur[parts[i]];
      }
      cur[parts[parts.length - 1]] = value;
      return true;
   }

   // Applies the enabled fixes to one namespace object (nested JSON); returns the counts.
   // The text must be the exact shipped original and the result the exact corrected form;
   // an already corrected text counts as skipped, anything else is left untouched.
   // `write(key, value)` stores a corrected text (default: into the given object).
   function applyTo(ns, enabled, write) {
      var out = { corrected: 0, skipped_text: 0, missing: 0, failed: 0, keys: [] };
      var put = write || function (k, v) { return setPath(ns, k, v); };
      FIXES.forEach(function (f) {
         if (!enabled || !enabled[f.id]) { return; }
         var v = getPath(ns, f.key);
         if (typeof v !== 'string') { out.missing++; return; }
         if (!matches(v, f.original)) { out.skipped_text++; return; }
         var fixed = v.split(f.wrong).join(f.right);
         if (!matches(fixed, f.corrected)) { out.failed++; return; }
         if (put(f.key, fixed)) { out.corrected++; out.keys.push(f.id); }
      });
      return out;
   }

   var state = { installed: false, language: null, enabled: null, corrected: 0, verified: 0, skipped_text: 0, missing: 0, cell_corrected: 0, rearms: 0, delivered: 0 };
   window._aocZhTokens = { applyTo: applyTo, FIXES: FIXES, state: state, rearm: rearm };

   // i18next 1.10.1 keeps its resource store in a closure: i18n.options.resStore is set only
   // when init() received a store (a language mod's path branch in index.html), so the store
   // is reached through the public bundle API in both branches. getResourceBundle returns a
   // shallow copy whose nested nodes are the live ones (read only here), addResource writes
   // one key into the live store, hasResourceBundle tells whether the namespace has loaded.
   function bundleApi() {
      return typeof i18n !== 'undefined' && !!i18n && typeof i18n.lng === 'function' && typeof i18n.hasResourceBundle === 'function'
         && typeof i18n.getResourceBundle === 'function' && typeof i18n.addResource === 'function';
   }
   function live() {
      if (!bundleApi()) { return { ready: false }; }
      var lng = i18n.lng();
      return { ready: !!lng, lng: lng, has_ns: !!lng && !!i18n.hasResourceBundle(lng, NS) };
   }

   // Applies the enabled fixes to the live store of `lng` and reads every write back; only a
   // read-back that equals the corrected pin counts as verified.
   function applyLive(enabled, lng) {
      var r = applyTo(i18n.getResourceBundle(lng, NS), enabled, function (key, value) { i18n.addResource(lng, NS, key, value); return true; });
      r.verified = 0;
      var after = i18n.getResourceBundle(lng, NS);
      FIXES.forEach(function (f) { if (r.keys.indexOf(f.id) >= 0 && matches(getPath(after, f.key), f.corrected)) { r.verified++; } });
      return r;
   }

   function apply(enabled) {
      var tries = 0;
      function tick() {
         tries++;
         var l = live();
         if (!l.ready) {
            if (tries < 120) { setTimeout(tick, 1000); return; }
            jslog(TAG + ' SKIPPED (i18next never became ready)');
            return;
         }
         state.language = l.lng;
         if (l.lng !== LNG) {
            jslog(TAG + ' SKIPPED (not applicable in this session: language ' + l.lng + '; the pinned keys are ' + LNG + ' only)');
            return;
         }
         if (!l.has_ns) {
            if (tries < 120) { setTimeout(tick, 1000); return; }
            jslog(TAG + ' SKIPPED (' + NS + ' ' + LNG + ' namespace never loaded)');
            return;
         }
         var r = applyLive(enabled, l.lng);
         state.installed = true;
         state.corrected = r.corrected;
         state.verified = r.verified;
         state.skipped_text = r.skipped_text;
         state.missing = r.missing;
         jslog(TAG + ' INSTALLED (' + LNG + ': corrected=' + r.corrected + ' verified=' + r.verified + ' [' + r.keys.join(',') + '] skipped_text=' + r.skipped_text + ' missing=' + r.missing + ' failed=' + r.failed + ')');
         if (r.verified > 0 && state.delivered === 0) {
            state.delivered = 1;
            jslog('V672/V673 DELIVERED #1 (' + r.verified + ' ' + LNG + ' token(s) corrected in the live i18n store: ' + r.keys.join(',') + ')');
         }
      }
      tick();
   }

   // Harness cell entry: one synchronous evaluation of the live store for the language that is
   // current NOW, with the gate's switches. Counted under cell provenance (state.cell_corrected),
   // never as the product receipt; returns only numbers and ASCII strings.
   function rearm() {
      state.rearms++;
      if (!state.enabled) { return { ready: 0, reason: 'gate pending' }; }
      var l = live();
      if (!l.ready) { return { ready: 0, reason: 'i18next not ready' }; }
      if (!state.enabled.v672 && !state.enabled.v673) { return { ready: 1, lng: l.lng, skipped: 'kill switch' }; }
      if (l.lng !== LNG) { return { ready: 1, lng: l.lng, skipped: 'language ' + l.lng }; }
      if (!l.has_ns) { return { ready: 1, lng: l.lng, skipped: NS + ' namespace not loaded' }; }
      var r = applyLive(state.enabled, l.lng);
      r.ready = 1;
      r.lng = l.lng;
      state.cell_corrected += r.verified;
      jslog(TAG + ' CELL rearm (' + LNG + ': corrected=' + r.corrected + ' verified=' + r.verified + ' skipped_text=' + r.skipped_text + ' missing=' + r.missing + ')');
      return r;
   }

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (o) {
         if (o['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v672_fix').done(function (a) {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v673_fix').done(function (b) {
               // Default on since 2026-09-11 (batch130 cells); each id has its own kill switch.
               var enabled = { v672: a['mods.aoc.v672_fix'] !== false, v673: b['mods.aoc.v673_fix'] !== false };
               state.enabled = enabled;
               if (!enabled.v672 && !enabled.v673) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v672_fix=false and mods.aoc.v673_fix=false)'); return; }
               apply(enabled);
            }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
         }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
      }).fail(function () { jslog(TAG + ' SKIPPED (config request failed -- fail-closed)'); });
   }
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9a90e4cc */
