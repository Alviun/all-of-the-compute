(window._aocUiEntries = window._aocUiEntries || []).push('v075_saveview_lazy');
// V-075 (gate mods.aoc.v075_fix, default ON per G-473 -- explicit false
// is the kill switch, unreadable config stays fail-closed after the
// master gate; cell mods.aoc.v075_cell):
// the hidden SaveView (ACE's game.js precreates it with showSaveMenu(true))
// rebuilds the whole save browser on boot and every autosave. The exact
// contracted form: a hidden view KEEPS fetching the raw save list and KEEPS
// pruning old autosaves (_deleteOldAutoSaves must never be lazy-gated --
// auto_save_max_files depends on it); only the formatting/Ember/DOM step
// (_setSaves) is deferred while hidden. A request generation rejects late
// responses, and a dirty-bit forces EXACTLY ONE final refresh when a
// mutation arrives during an in-flight RPC (fixes the two behavior bugs
// that kept the old save_view_gate.js prototype unloadable).
//
// V-216 (default on since 0.89.0, kill switch mods.aoc.v216_fix=false; cell
// mods.aoc.v216_cell): the delayed gate below (DOM-ready + 3 s + a config RPC)
// installs after the precreated view has already formatted both boot-time
// replies (game.js:119-126; batch 41). With v216_fix the same install runs at
// the shared page-generation boundary
// (ui_page_gate.js, G-914), before any game or shell view exists. Two
// registrations, in this order: the first only records that R-075's own
// kill switch is open, the second installs when it is. Without the page
// gate, at MISSED_BOUNDARY (F5) or with v216_fix off the delayed path below
// is unchanged. A rollback makes the reopened methods inert (they delegate
// to the original).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v075_saveview_lazy';
   var TAG216 = '[aoc] PATCH v216_early_saveview';
   var tries = 0;
   var MAX_TRIES = 30;
var CONFIG_WAIT_MS = 10000;   // the longest the save list waits for ACE's auto_save_max_files answer (G-1333)
   var C = { refreshes: 0, coalesced_dirty: 0, final_refreshes: 0,
             deferred_formats: 0, formats: 0, dropped_stale: 0, rpcFail: 0 };
   window._aocV075 = C;   // evidence surface for the U8 matrix driver
                          // (C.installed marks an ACTIVE fix -- the
                          // object itself exists even when gated off;
                          // C.boundary names the install path)
   var early = { v075_open: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function isHidden(view) {
      // Only an INSERTED but not visible element counts as hidden; during
      // init (no element yet) formatting is cheap JS and must run so the
      // first render has data.
      var el = null;
      try { el = view.$(); } catch (e) {}
      return !!(el && el.length && !el.is(':visible'));
   }

   // V-331 (R286, vanilla round): the body below replicates ACE's
   // refreshSavesList (auto_save_max_files pruning through
   // stonehearth_ace.getModConfigSetting and ACE's _deleteOldAutoSaves).
   // Without ACE the stock SaveView has neither, is never precreated
   // hidden, and the replica threw `stonehearth_ace is not defined` on
   // the first save. Unsupported shape => stock behavior untouched.
   function aceShape(View) {
      var proto = null;
      try { proto = View.proto(); } catch (e) {}
      return (typeof stonehearth_ace !== 'undefined') &&
             stonehearth_ace && typeof stonehearth_ace.getModConfigSetting === 'function' &&
             proto && typeof proto._deleteOldAutoSaves === 'function';
   }

   // V-810 (v810_savelist_delta.js) changes only the rows that differ when a list is already shown; otherwise, or with
   // its kill switch, the new array is published as before
   function publish(view, vals) {
      var d = window._aocV810;
      if (d && typeof d.publish === 'function' && d.publish(view, vals) === true) { return; }
      view.set('saves', vals);
   }

   function install(View, boundary) {
      View.reopen({
         // V-1440: ACE prunes one autosave over the cap and lists the saves again when the deletion answers; when the
         // deletion did not take (the file is still listed), the next prune asked for the same file again, without
         // end. Here a prune that would ask again for the autosave the previous prune of this chain asked for shows
         // the list instead and ends the chain; the next independent refresh (the next autosave, the next opening)
         // tries again. Which file and in which order are ACE's.
         _deleteOldAutoSaves: function (saves_json, maxNum) {
            var self = this;
            if (C.inert) { return this._super.apply(this, arguments); }
            var tried = self._aocPruneTried;
            self._aocPruneTried = null;
            if (tried && saves_json && Object.prototype.hasOwnProperty.call(saves_json, tried)) {
               C.prune_stuck = (C.prune_stuck || 0) + 1;
               self._setSaves(saves_json);
               return;
            }
            var picked = null;
            var own = Object.prototype.hasOwnProperty.call(self, '_deleteSaveGame'), keep = self._deleteSaveGame;
            self._deleteSaveGame = function (key) { picked = key; return keep.apply(this, arguments); };
            try {
               return this._super.apply(this, arguments);
            } finally {
               if (own) { self._deleteSaveGame = keep; } else { delete self._deleteSaveGame; }
               self._aocPruneTried = picked;
            }
         },

         // Deferred formatting: while hidden, remember the latest raw
         // json instead of building Ember/DOM state. cachedSaves is only
         // updated inside _formatSaves, so the next visible refresh still
         // sees the change and formats exactly once.
         _setSaves: function (json) {
            var self = this;
            if (C.inert) { return this._super.apply(this, arguments); }
            if (isHidden(self)) {
               C.deferred_formats++;
               self._sperfPendingJson = json;
               return;
            }
            C.formats++;
            self._sperfPendingJson = null;
            var formattedSaves = self._formatSaves(json);
            publish(self, formattedSaves);
         },

         show: function () {
            // Flush a deferred format first so the view never opens on a
            // stale list even if the show-refresh finds no delta.
            // G-417: _formatSaves errors PROPAGATE exactly like stock --
            // no swallowing.
            var self = this;
            if (C.inert) { return this._super.apply(this, arguments); }
            var pending = self._sperfPendingJson;
            if (pending) {
               self._sperfPendingJson = null;
               C.formats++;
               publish(self, self._formatSaves(pending));
            }
            return this._super();
         },

         // Single-flight refresh with generation guard and dirty-bit.
         // Raw enumeration and autosave pruning ALWAYS run -- hidden or
         // not -- exactly like stock; only _setSaves above is lazy.
         refreshSavesList: function (changed) {
            var self = this;
            if (C.inert) { return this._super.apply(this, arguments); }
            if (changed) { self._sperfChangedAcc = true; }
            if (self._sperfInFlight) {
               // A mutation/request during an in-flight RPC: the active
               // response may already be a stale snapshot, so remember to
               // run exactly one MORE refresh when it completes.
               C.coalesced_dirty++;
               self._sperfDirty = true;
               return;
            }
            self._sperfInFlight = true;
            self._sperfGen = (self._sperfGen || 0) + 1;
            var gen = self._sperfGen;
            C.refreshes++;
            // G-417 tokenization: the in-flight token is held through
            // the WHOLE chain -- including the nested config callback --
            // and only `finish` releases it (plus the one dirty-driven
            // final refresh). The nested callback carries its own
            // generation/destroy guard.
            var finish = function () {
               self._sperfInFlight = false;
               if (self._sperfDirty) {
                  self._sperfDirty = false;
                  C.final_refreshes++;
                  self.refreshSavesList(true);
               }
            };
            radiant.call('radiant:client:get_save_games')
               .done(function (json) {
                  if (self.isDestroyed || self.isDestroying) { self._sperfInFlight = false; return; }
                  if (gen !== self._sperfGen) { C.dropped_stale++; finish(); return; }
                  var ch = self._sperfChangedAcc === true;
                  self._sperfChangedAcc = false;
                  if (!ch) {
                     if (self.cachedSaves) {
                        radiant.each(json, function (k, v) {
                           if (!self.cachedSaves[k]) { ch = true; }
                        });
                        radiant.each(self.cachedSaves, function (k, v) {
                           if (!json[k]) { ch = true; }
                        });
                     }
                  }
                  if (ch || !self.cachedSaves) {
                     // G-1333: ACE's helper calls back only when the config call
                     // succeeds; a rejected or unanswered call released no token
                     // and every later refresh only set the dirty bit. After
                     // CONFIG_WAIT_MS the token is released (nothing is pruned or
                     // published without the value, as stock); an answer after
                     // that still acts like stock's late callback.
                     var settled = false;
                     var settle = function () { if (!settled) { settled = true; finish(); } };
                     setTimeout(function () {
                        if (!settled) { C.config_timeouts = (C.config_timeouts || 0) + 1; settle(); }
                     }, CONFIG_WAIT_MS);
                     stonehearth_ace.getModConfigSetting('stonehearth_ace', 'auto_save_max_files', function (value) {
                        // Generation/destroy guard on the nested leg: a
                        // destroyed view or superseded generation must
                        // never write or prune.
                        if (self.isDestroyed || self.isDestroying) { settled = true; self._sperfInFlight = false; return; }
                        if (gen !== self._sperfGen) { C.dropped_stale++; settle(); return; }
                        try {
                           var maxNum = parseInt(value);
                           if (maxNum && maxNum > 0) {
                              // Pruning stays live while hidden (its inner
                              // _setSaves call is the only deferred part).
                              self._deleteOldAutoSaves(json, maxNum);
                           } else {
                              self._setSaves(json);
                           }
                        } finally {
                           // Errors propagate (stock semantics) but the
                           // token always releases -- no wedged view.
                           settle();
                        }
                     });
                  } else {
                     finish();
                  }
               })
               .fail(function () {
                  C.rpcFail++;
                  finish();
               });
         }
      });

      // Ember applies reopen LAZILY at next proto()/create (M12 family
      // trap: the precreated hidden SaveView otherwise keeps the stock
      // methods forever). Force the prototype flush now so the already
      // existing instance sees the reopened methods.
      try { View.proto(); } catch (e) {}

      C.installed = true;
      C.boundary = boundary;
      jslog(TAG + ' INSTALLED (hidden = enumeration+pruning live, formatting deferred; gen-guard + dirty-final; proto flushad)');
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.SaveView;
      if (!View || !View.reopen) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (App.SaveView did not become available)'); }
         return;
      }
      if (!aceShape(View)) {
         jslog(TAG + ' SKIPPED (ACE SaveView body absent -- stock SaveView untouched, V-331)');
         return;
      }
      install(View, 'delayed');
   }

   function findSaveView() {
      // ACE's game.js precreates the SaveView hidden shortly after boot.
      try {
         var found = null;
         $('.flex.fullScreen').each(function () {
            var v = Ember.View.views[$(this).attr('id')];
            if (v && v.get && v.get('templateName') === 'save') { found = v; }
         });
         return found;
      } catch (e) { return null; }
   }

   function runCell() {
      var view = findSaveView();
      var fails = [];
      function check(cond, name) { if (!cond) { fails.push(name); } }
      if (!view) {
         jslog(TAG.replace('PATCH', 'V075CELL') + ' SKIPPED (ingen precreatad SaveView hittad)');
         return;
      }
      var hiddenNow = isHidden(view);
      var r0 = C.refreshes, d0 = C.deferred_formats, f0 = C.final_refreshes;
      // Arm 1: a hidden refresh still enumerates (RPC issued).
      view.refreshSavesList(true);
      check(C.refreshes === r0 + 1, 'arm1: dold refresh enumererar');
      // Arm 2: a second call during flight marks dirty, no second RPC yet.
      view.refreshSavesList(true);
      check(C.refreshes === r0 + 1 && C.coalesced_dirty >= 1, 'arm2: inflight-mutation koalesceras');
      // Arm 3 (async): after completion exactly one final refresh fires.
      setTimeout(function () {
         var okFinal = C.final_refreshes === f0 + 1;
         var okDefer = !hiddenNow || C.deferred_formats > d0;
         jslog('[aoc] V075CELL ' + ((fails.length === 0 && okFinal && okDefer) ? 'PASS' : 'FAIL')
            + ' arms=4 hidden=' + hiddenNow + ' ' + JSON.stringify(C)
            + (okFinal ? '' : ' [arm3: exakt en slutrefresh FAIL]')
            + (okDefer ? '' : ' [arm4: dold formatering deferrad FAIL]')
            + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
      }, 8000);
   }

   // V-216 cell (mods.aoc.v216_cell): the boot state of the precreated view, then one show/hide with list parity.
   // The expected order is computed independently (timestamp descending, as _formatSaves sorts), from the pending raw
   // json on the fix path or the formatted list on the control path. No save is written.
   function runCell216(leg, attempt) {
      var view = findSaveView();
      if (!view) {
         if ((attempt || 0) < 12) { setTimeout(function () { runCell216(leg, (attempt || 0) + 1); }, 5000); }
         else { jslog('[aoc] V216CELL SKIPPED (no precreated SaveView)'); }
         return;
      }
      var hidden = isHidden(view);
      var f0 = C.formats, d0 = C.deferred_formats;
      var pending = view._sperfPendingJson;
      var expect = [];
      if (pending) {
         for (var k in pending) { if (Object.prototype.hasOwnProperty.call(pending, k)) { expect.push({ key: k, ts: (pending[k].gameinfo && pending[k].gameinfo.timestamp) || 0 }); } }
         expect.sort(function (a, b) { return b.ts - a.ts; });
         expect = expect.map(function (e) { return e.key; });
      }
      var boot = 'boundary=' + String(C.boundary) + ' hidden=' + hidden + ' formats=' + f0 + ' deferred=' + d0 + ' pending=' + (pending ? expect.length : 0);
      var ok = true, why = [];
      view.show();
      var saves = view.get('saves') || [];
      var keys = saves.map(function (s) { return s.key; });
      var incompat = false;
      for (var i = 0; i < saves.length; i++) { if (saves[i].differentVersions) { incompat = true; } }
      if (leg === 'fix') {
         if (C.boundary !== 'page_gate') { ok = false; why.push('not installed at the page boundary'); }
         if (f0 !== 0 || d0 < 1 || !pending) { ok = false; why.push('boot formats not deferred'); }
         if (C.formats !== f0 + 1) { ok = false; why.push('show formatted ' + (C.formats - f0) + ' times'); }
         if (keys.join('|') !== expect.join('|')) { ok = false; why.push('list order/keys differ from the raw json'); }
      } else {
         if (C.boundary === 'page_gate') { ok = false; why.push('control installed at the page boundary'); }
         if (f0 < 1) { ok = false; why.push('control: no boot format'); }
      }
      if (view.get('selectedSave') !== saves[0]) { ok = false; why.push('selectedSave is not the first save'); }
      if (Boolean(view.get('hasIncompatibleSave')) !== incompat) { ok = false; why.push('hasIncompatibleSave differs'); }
      view.hide();
      jslog('[aoc] V216CELL ' + (ok ? 'PASS' : 'FAIL') + ' leg=' + leg + ' ' + boot + ' shown=' + saves.length + ' show_formats=' + (C.formats - f0)
         + (why.length ? ' why=[' + why.join('; ') + ']' : ''));
   }

   // V-216 page-boundary install (see header). Registration happens while this script evaluates.
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var preflight = function () {
         var View = typeof App !== 'undefined' && App.SaveView;
         if (!View || typeof View.reopen !== 'function') { return 'App.SaveView missing'; }
         return aceShape(View) ? true : 'ACE SaveView body absent (V-331)';
      };
      window._aocPageGate.register({
         name: 'v075_saveview_lazy', gate: 'mods.aoc.v075_fix', default_on: true,
         preflight: preflight,
         install: function () { early.v075_open = true; },
         uninstall: function () { early.v075_open = false; }
      });
      var reg216 = window._aocPageGate.register({
         name: 'v216_early_saveview', gate: 'mods.aoc.v216_fix', default_on: true,
         preflight: preflight,
         install: function () {
            if (!early.v075_open) { jslog(TAG216 + ' SKIPPED (R-075 not open at the boundary; delayed path decides)'); return; }
            install(App.SaveView, 'page_gate');
            jslog(TAG216 + ' INSTALLED (R-075 installed at the page-generation boundary, before the hidden SaveView exists)');
         },
         uninstall: function () { if (C.boundary === 'page_gate') { C.inert = true; C.installed = false; } },
         skipped: function (why) {
            jslog(TAG216 + ' SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v216_fix=false' : why) + '; delayed path decides)');
         }
      });
      if (!reg216.accepted) { jslog(TAG216 + ' SKIPPED (' + reg216.why + '; delayed path decides)'); }
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = o['mods.aoc'] || {};
               if (C.installed) {
                  // installed at the page boundary: never reopen twice
               } else if (cfg.patches_enabled === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               } else if (cfg.v075_fix === false) {
                  jslog(TAG + ' SKIPPED (kill switch)');
                  return;
               } else if (C.inert) {
                  // rolled back at the boundary: the methods are already reopened, so the delayed path reactivates them
                  C.inert = false;
                  C.installed = true;
                  C.boundary = 'delayed';
                  jslog(TAG + ' INSTALLED (hidden = enumeration+pruning live, formatting deferred; gen-guard + dirty-final; proto flushad)');
               } else {
                  apply();
               }
               if (cfg.v075_cell === true) {
                  setTimeout(runCell, 20000);
               }
               if (cfg.v216_cell === true) {
                  setTimeout(function () { runCell216(cfg.v216_fix !== false ? 'fix' : 'control'); }, 30000);
               }
            })
            .fail(function () { jslog(TAG + ' SKIPPED (config unreadable -- fail-closed)'); });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eb71e9c3 */
