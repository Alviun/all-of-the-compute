(window._aocUiEntries = window._aocUiEntries || []).push('v136_rootonly');
// V-136 (blue B): four ACE views call App.population.getTrace(), which
// expands EVERY citizen with unit_info/commands/AI-status/job/crafter+
// workshop (population.js:5-21) -- a recursive trace/Deferred/Ember
// tree per citizen -- when three of them (PeoplePicker, DispatchQuest,
// Reembarkation) only need the raw citizen URI map and MaterialList
// only needs the root kingdom field. Binding form (C-254 blue):
// root-only StonehearthDataTrace(uri, {}); radiant.map_to_array keeps
// the raw URI value when the filter returns undefined; a missing root
// field, deviating shape or unknown reopen falls back to the ORIGINAL body.
//
// Picker form (v2): the class's own init runs WHOLE -- App.View's init
// (exclusive-window close, the Esc modal stack) or the bulletin base's --
// and only App.population.getTrace() answers with a root-only trace for
// the duration of that synchronous call. Each view's filter returns
// v.__self for an expanded row and undefined for a raw URI, so the
// citizen list holds the same URIs (people_picker.js:81-88,
// dispatch_quest_dialog.js:10-17, reembarkation_dialog.js:22-29). The v1
// form replayed Ember.View's init instead of the class chain and so left
// the PeoplePicker off App.stonehearth.modalStack (Esc did not close it).
// MaterialList's trace is created in a later callback and its teardown is
// owned by V-045; it is left to that owner.
// ES5. Kill switch: mods.aoc.v136_fix=false (fail-closed master+perfix).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v136_rootonly';
   var counters = { rootonly_traces: 0, fallbacks: 0, ml_guarded_destroys: 0, swap_anomalies: 0, cell_rootonly_traces: 0, delivered: 0 };
   var api = { counters: counters, cell_active: false };
   window._aocV136 = counters;
   window._aocV136api = api;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? Function.prototype.toString.call(real) : null;
   }
   function squash(s) { return String(s).replace(/\s+/g, ''); }

   function popUri() {
      return App.population && App.population._populationUri;
   }

   // The filter every supported init feeds radiant.map_to_array: skip 'size',
   // return v.__self for an expanded row, undefined otherwise.
   var FILTER_CORE = "if(k==='size'){returnfalse;";
   var FILTER_SELF = 'if(v.__self){returnv.__self;';
   function filterShapeOk(proto, initSrc) {
      var s = squash(initSrc);
      if (s.indexOf('radiant.map_to_array(pop.citizens,self._citizensMapFilter)') !== -1) {
         var f = squash(realBody(proto._citizensMapFilter) || '');
         return f.indexOf(FILTER_CORE) !== -1 && f.indexOf(FILTER_SELF) !== -1;
      }
      return s.indexOf('radiant.map_to_array(pop.citizens,function(k,v){') !== -1
         && s.indexOf(FILTER_CORE) !== -1 && s.indexOf(FILTER_SELF) !== -1;
   }

   function reopenPicker(name, klass) {
      var proto = klass.proto();
      if (proto._aocV136) { return; }
      var src = realBody(proto.init);
      if (!src || src.indexOf('App.population.getTrace()') === -1 || !filterShapeOk(proto, src)) {
         jslog(TAG + ' ' + name + ' SKIPPED (init/filter shape drifted -- original behalls)');
         counters.fallbacks++;
         return;
      }
      klass.reopen({
         _aocV136: true,
         init: function () {
            var pop = App.population;
            var uri = popUri();
            if (!uri || !pop || typeof pop.getTrace !== 'function') {
               counters.fallbacks++;
               jslog(TAG + ' ' + name + ' fallback (population uri missing at init)');
               return this._super.apply(this, arguments);
            }
            var hadOwn = Object.prototype.hasOwnProperty.call(pop, 'getTrace');
            var stockGetTrace = pop.getTrace;
            var swapped = 0, built = 0, returned = false;
            pop.getTrace = function () {
               swapped++;
               var t = new StonehearthDataTrace(uri, {});
               built++;
               if (api.cell_active) { counters.cell_rootonly_traces++; } else { counters.rootonly_traces++; }
               return t;
            };
            try {
               var r = this._super.apply(this, arguments);
               returned = true;
               return r;
            } finally {
               if (hadOwn) { pop.getTrace = stockGetTrace; } else { delete pop.getTrace; }
               if (swapped !== 1) {
                  counters.swap_anomalies++;
                  jslog(TAG + ' ' + name + ' init requested ' + swapped + ' population traces (expected 1)');
               } else if (!returned || built !== 1) {
                  // G-1002: no receipt unless the root-only trace was built and the class init returned normally.
                  counters.swap_anomalies++;
               } else if (!api.cell_active && counters.delivered === 0) {
                  counters.delivered = 1;
                  jslog(TAG + ' V136 DELIVERED #1 ' + name + ' built its citizen list from a root-only population trace (no per-citizen expansion)');
               }
            }
         }
      });
      klass.proto();
      jslog(TAG + ' ' + name + ' INSTALLED (root-only citizens-trace; class init intact)');
   }

   function reopenMaterialList(klass) {
      var proto = klass.proto();
      if (proto._aocV136) { return; }
      // building_designer_teardown_fix.js (V-045) already owns this teardown:
      // its destroy kills _traceBrushes/_tracePopulation (batch126 live body).
      // Two owners on one seam is the collision class G-846 named; V-136 adds
      // nothing there and leaves it to the earlier owner.
      var liveDestroy = realBody(proto.destroy) || '';
      if (liveDestroy.indexOf('killTrace') !== -1) {
         jslog(TAG + ' MaterialList SKIPPED (teardown already owned by building_designer_teardown_fix, V-045)');
         return;
      }
      // The population trace is created inside init's brush-trace callback
      // (material_list.js:72); the class also has a didInsertElement, so both
      // bodies are searched (batch125: the first-non-empty form skipped falsely).
      var initSrc = (realBody(proto.didInsertElement) || '') + (realBody(proto.init) || '');
      var desSrc = realBody(proto.destroy) || '';
      if (initSrc.indexOf('_tracePopulation') === -1
         || desSrc.indexOf('_populationTrace') === -1) {
         jslog(TAG + ' MaterialList SKIPPED (field/body shape drifted -- original kept)');
         counters.fallbacks++;
         return;
      }
      klass.reopen({
         _aocV136: true,
         destroy: function () {
            // ONE consistent field + guard: destroy whichever trace
            // field is live, never throw on the stock mismatch.
            counters.ml_guarded_destroys++;
            try {
               if (this._populationTrace) {
                  this._populationTrace.destroy();
                  this._populationTrace = null;
               }
               if (this._tracePopulation) {
                  this._tracePopulation.destroy();
                  this._tracePopulation = null;
               }
            } catch (e) {}
            return this._super && this._super();
         }
      });
      klass.proto();
      jslog(TAG + ' MaterialList INSTALLED (kingdom-falt + teardown-guard pa ett konsekvent tracefalt)');
   }

   // MaterialList init (ACE material_list.js:38-97) opens the full citizen-expanding population trace inside its
   // brushes-trace callback only as a ready signal: the callback reads App.population.getPopulationData() (the
   // global {kingdom:{}} getter trace, population.js) and destroys the trace in its first progress. While this
   // view's init runs, the brushes trace it creates gets its progress callback wrapped; while that callback runs,
   // App.population.getTrace answers with a {kingdom:{}} trace. The callback body, its read of getPopulationData and
   // the teardown (owned by V-045) are unchanged. Any other trace, any drifted body, or a missing population uri
   // keeps the stock path.
   var BRUSHES_URI = 'stonehearth:build:brushes';
   var mlCounters = { narrow_traces: 0, getter_not_ready: 0, ml_fallbacks: 0, ml_anomalies: 0, ml_delivered: 0 };
   window._aocV136ml = mlCounters;
   api.ml_counters = mlCounters;

   // G-1072: the consumer reads the GLOBAL getter (population.js _createGetterTrace) at the trace's first progress and
   // falls back to 'wood resource' when it is not filled yet. The narrow trace can answer earlier than the full one, so
   // it is used only when the global getter already holds the kingdom's default_material; otherwise the exact original
   // full trace is built.
   function getterReady() {
      try {
         var d = App.population.getPopulationData();
         return !!(d && d.kingdom && d.kingdom.default_material);
      } catch (e) { return false; }
   }

   // The receipt follows the meaningful outcome: the consumer's population callback ran on the narrow trace and left
   // the view's _firstMaterial equal to the getter's default material.
   function watchOutcome(t, view, expected) {
      var progress = t.progress;
      t.progress = function (cb) {
         t.progress = progress;
         if (typeof cb !== 'function') { return progress.call(this, cb); }
         return progress.call(this, function () {
            var r = cb.apply(this, arguments);
            if (!api.cell_active && mlCounters.ml_delivered === 0 && view && view._firstMaterial === expected) {
               mlCounters.ml_delivered = 1;
               jslog(TAG + ' V136ML DELIVERED #1 MaterialList took its default material (' + expected + ') from a {kingdom:{}} ready-trace instead of the full citizen expansion');
            }
            return r;
         });
      };
   }

   function narrowCallback(fn, view) {
      return function () {
         var pop = App.population;
         var uri = popUri();
         if (!uri || !pop || typeof pop.getTrace !== 'function') {
            mlCounters.ml_fallbacks++;
            return fn.apply(this, arguments);
         }
         var hadOwn = Object.prototype.hasOwnProperty.call(pop, 'getTrace');
         var stockGetTrace = pop.getTrace;
         var swapped = 0;
         pop.getTrace = function () {
            swapped++;
            if (!getterReady()) {
               mlCounters.getter_not_ready++;
               return stockGetTrace.apply(pop, arguments);
            }
            var expected = App.population.getPopulationData().kingdom.default_material;
            var t = new StonehearthDataTrace(uri, { kingdom: {} });
            mlCounters.narrow_traces++;
            watchOutcome(t, view, expected);
            return t;
         };
         try {
            return fn.apply(this, arguments);
         } finally {
            if (hadOwn) { pop.getTrace = stockGetTrace; } else { delete pop.getTrace; }
            if (swapped > 1) {
               mlCounters.ml_anomalies++;
               jslog(TAG + ' MaterialList brushes callback requested ' + swapped + ' population traces (expected at most 1)');
            }
         }
      };
   }

   function narrowMaterialList(klass) {
      var proto = klass.proto();
      if (proto._aocV136ml) { return; }
      if (api.ml_on !== true) {
         if (!api.ml_skip_logged) {
            api.ml_skip_logged = true;
            jslog(TAG + ' MaterialList-init SKIPPED (kill switch mods.aoc.v136_ml=false, or the config went unanswered)');
         }
         return;
      }
      var s = squash(realBody(proto.init) || '');
      if (s.indexOf("newStonehearthDataTrace('" + BRUSHES_URI + "')") === -1
         || s.indexOf('App.population.getTrace()') === -1
         || s.indexOf('App.population.getPopulationData()') === -1
         || s.indexOf('self._tracePopulation.destroy()') === -1
         || typeof StonehearthDataTrace !== 'function') {
         jslog(TAG + ' MaterialList-init SKIPPED (init shape drifted -- original kept)');
         mlCounters.ml_fallbacks++;
         return;
      }
      klass.reopen({
         _aocV136ml: true,
         init: function () {
            var Real = window.StonehearthDataTrace;
            var view = this;
            var wrappedOne = false;
            var Shim = function (u, comps) {
               var t = new Real(u, comps);
               if (u === BRUSHES_URI && !wrappedOne && t && typeof t.progress === 'function') {
                  wrappedOne = true;
                  var progress = t.progress;
                  t.progress = function (fn) {
                     t.progress = progress;   // one registration only; later callers see the stock method
                     return progress.call(this, typeof fn === 'function' ? narrowCallback(fn, view) : fn);
                  };
               }
               return t;
            };
            Shim.prototype = Real.prototype;
            window.StonehearthDataTrace = Shim;
            try {
               return this._super.apply(this, arguments);
            } finally {
               window.StonehearthDataTrace = Real;
               if (!wrappedOne) { mlCounters.ml_fallbacks++; }
            }
         }
      });
      klass.proto();
      jslog(TAG + ' MaterialList-init INSTALLED ({kingdom:{}} ready-trace in the brushes callback; read path and V-045 teardown unchanged)');
   }

   function tryInstall() {
      if (typeof App === 'undefined' || typeof StonehearthDataTrace === 'undefined') {
         return false;
      }
      var any = false;
      if (App.StonehearthPeoplePickerView) {
         reopenPicker('PeoplePicker', App.StonehearthPeoplePickerView);
         any = true;
      }
      // ACE's real class names (dispatch_quest_dialog.js:1, reembarkation_dialog.js:3).
      if (App.StonehearthDispatchQuestBulletinDialog) {
         reopenPicker('DispatchQuest', App.StonehearthDispatchQuestBulletinDialog);
      }
      if (App.StonehearthReembarkationBulletinDialog) {
         reopenPicker('Reembarkation', App.StonehearthReembarkationBulletinDialog);
      }
      if (App.StonehearthBuildingMaterialListView) {
         reopenMaterialList(App.StonehearthBuildingMaterialListView);
         narrowMaterialList(App.StonehearthBuildingMaterialListView);
      }
      return any;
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
         (window._aocConfig || radiant).call('radiant:get_config', key)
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
            query('mods.aoc.v136_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch)'); return; }
               // the MaterialList-init narrowing has its own gate, default on since its fix/control cells (kill switch v136_ml=false)
               query('mods.aoc.v136_ml', function (ok3, ml) {
                  // default on since its fix/control CEF cells (C-720); false is the kill switch, an unanswered
                  // query stays off (fail-closed)
                  api.ml_on = ok3 && ml !== false;
                  arm();
               });
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 801e884e */
