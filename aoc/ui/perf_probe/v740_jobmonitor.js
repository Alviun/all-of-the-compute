(window._aocUiEntries = window._aocUiEntries || []).push('v740_jobmonitor');
// V-740 (gate mods.aoc.v740_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v740_fix=false; master mods.aoc.patches_enabled; client-local):
// debugtools' job monitor panel (references/debugtools/ui/job_monitor/job_monitor.js:306-456) binds a selection
// callback on topElement (namespace .object_browser, never removed) and, per entity it draws, an entity trace that
// turns into an AI trace; the panel has no teardown of its own, so after close the callback, the pending entity
// lookups and the AI traces keep the closed panel (canvas, snapshots) reachable.
// Fix, through the shared page gate (installed at the held readiness release, before any instance exists): the stock
// didInsertElement and _getAiForEntity and App.View's destroy are certified by their normalised text; the class is
// reopened with
//   didInsertElement  the stock body; the selection callback is created and stored on the panel (private record)
//                     before registration and ignores a dead panel;
//   _getAiForEntity   the stock lookup with a ledger: the pending entity trace and the AI trace are both recorded;
//                     a panel that is dead (or a lookup of a retired generation) creates no AI trace;
//   destroy           marks the panel dead, removes exactly its own selection callback, destroys every recorded
//                     trace (a throwing one stays recorded and is retried once), then the certified App.View destroy.
// The get_job_metrics stream is left as it is (its own lifetime, not owned here). One bounded `V740 DELIVERED #1`
// the first time a closed panel releases traces stock would have left alive. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v740_fix';
   var EVENT = 'radiant_selection_changed.object_browser';
   var REC = '__aocV740';
   var KNOWN = {
      didInsertElement: "function(){varself=this;this.$().draggable();this._entityTraces={};this._entityAi={}this._createCanvas();varfirst=true;this.$('#jobMonitor').position({my:'right top',at:'right bottom',of:$('#jobMonitorIcon').closest('.debugDock')});topElement.on(\"radiant_selection_changed.object_browser\",function(_,data){self._selectedEntity=data.selected_entity;});radiant.call('radiant:get_job_metrics').progress(function(obj){self._now=obj.now;if(first){first=false;}self._clear();self._drawRoundRobinTasks(obj.metrics.tasks);});}",
      _getAiForEntity: "function(uri){varself=this;if(this._entityAi[uri]){returnthis._entityAi[uri];}if(!this._entityTraces[uri]){this._entityTraces[uri]=true;varentityTrace=radiant.trace(uri);entityTrace.progress(function(o){entityTrace.destroy();self._entityTraces[uri]=radiant.trace(o['stonehearth:ai']).progress(function(ai){self._entityAi[uri]=ai;});});}returnundefined;}",
      viewDestroy: "function(){this._destroyRootTrace();this._destroyRadiantTrace();if(this.modalOverlay){this.modalOverlay.destroy();}if(this.get('concreteView')){varinput=this.$('input');if(input&&input.length>0){radiant.call('radiant:set_hotkeys_enabled',true);}}varindex=App.stonehearth.modalStack.indexOf(this)if(index>-1){App.stonehearth.modalStack.splice(index,1);}this._super();if(this.childDestroyedCb){this.childDestroyedCb();}}"
   };
   var st = { phase: 'evaluating', panels: 0, entity_traces: 0, ai_traces: 0, late_refused: 0, released: 0, failed: 0, retried: 0,
              delivered: 0, cell: false, cell_released: 0 };
   var M = { state: st, KNOWN: KNOWN };
   window._aocV740 = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   var gate = window._aocPageGate;
   if (!gate || typeof gate.register !== 'function' || typeof gate.normalise !== 'function' || typeof gate.published !== 'function' || typeof gate.certifiedBody !== 'function') {
      st.phase = 'no_gate';
      jslog(TAG + ' SKIPPED (page gate unavailable; stock untouched)');
      return;
   }
   // a plain or certified-Ember slot only; an unknown outer wrapper reads null and the preflight refuses
   function body(fn) { return gate.certifiedBody(fn); }

   var C = null, parentDestroy = null, origDI = null, origGet = null, origDestroy = null;

   function preflight() {
      C = window.App && App.StonehearthJobMonitorView;
      if (!C || typeof C.proto !== 'function' || typeof C.reopen !== 'function') { return 'debugtools job monitor absent'; }
      if (!App.View || typeof App.View.proto !== 'function') { return 'App.View missing'; }
      var P = C.proto();
      var V = App.View.proto();
      if (body(P.didInsertElement) !== KNOWN.didInsertElement) { return 'didInsertElement drifted'; }
      if (body(P._getAiForEntity) !== KNOWN._getAiForEntity) { return '_getAiForEntity drifted'; }
      if (body(V.destroy) !== KNOWN.viewDestroy) { return 'App.View.destroy drifted'; }
      if (P.destroy !== V.destroy) { return 'the job monitor has its own destroy'; }
      origDI = P.didInsertElement;
      origGet = P._getAiForEntity;
      origDestroy = P.destroy;
      parentDestroy = V.destroy;
      return true;
   }

   function record(view) {
      var r = view[REC];
      if (!r) {
         r = { fn: null, dead: false, handles: [], failed: [] };
         Object.defineProperty(view, REC, { value: r, enumerable: false, configurable: true, writable: false });
      }
      return r;
   }
   function own(r, h) { if (h) { r.handles.push(h); } return h; }
   function drop(r, h) { var i = r.handles.indexOf(h); if (i >= 0) { r.handles.splice(i, 1); } }

   function didInsertReplacement() {
      var self = this;
      var r = record(this);
      st.panels++;

      this.$().draggable();

      this._entityTraces = {};
      this._entityAi = {}

      this._createCanvas();

      var first = true;

      this.$('#jobMonitor').position({
         my: 'right top',
         at: 'right bottom',
         of: $('#jobMonitorIcon').closest('.debugDock')
      });

      if (r.fn !== null) { topElement.off(EVENT, r.fn); r.fn = null; }
      var fn = function (_, data) {
         if (r.dead || r.fn !== fn) { return; }
         self._selectedEntity = data.selected_entity;
      };
      r.fn = fn;
      topElement.on(EVENT, fn);

      radiant.call('radiant:get_job_metrics')
               .progress(function (obj) {
                  self._now = obj.now;

                  if (first) {
                     first = false;
                  }
                  self._clear();
                  self._drawRoundRobinTasks(obj.metrics.tasks);
               });
   }

   function getAiReplacement(uri) {
      var self = this;
      var r = record(this);

      if (this._entityAi[uri]) {
         return this._entityAi[uri];
      }

      if (!this._entityTraces[uri] && !r.dead) {
         this._entityTraces[uri] = true;
         var entityTrace = own(r, radiant.trace(uri));
         st.entity_traces++;
         entityTrace.progress(function (o) {
            entityTrace.destroy();
            drop(r, entityTrace);
            if (r.dead) { st.late_refused++; return; }
            var aiTrace = own(r, radiant.trace(o['stonehearth:ai']));
            st.ai_traces++;
            self._entityTraces[uri] = aiTrace.progress(function (ai) {
               if (r.dead) { return; }
               self._entityAi[uri] = ai;
            });
         });
      }
      return undefined;
   }

   function releaseAll(r) {
      var hs = r.handles.splice(0);
      var released = 0;
      for (var i = 0; i < hs.length; i++) {
         try {
            hs[i].destroy();
            released++;
         } catch (e) {
            r.failed.push(hs[i]);
            st.failed++;
         }
      }
      st.released += released;
      return released;
   }

   function destroyReplacement() {
      var r = record(this);
      if (!r.dead) {
         r.dead = true;
         var hadFn = r.fn !== null;
         if (hadFn) { topElement.off(EVENT, r.fn); r.fn = null; }
         var n = releaseAll(r);
         if (r.failed.length) {
            jslog(TAG + ' ' + r.failed.length + ' job monitor trace(s) did not destroy; kept, one retry');
            setTimeout(function () {
               var again = r.failed.splice(0);
               st.retried++;
               for (var i = 0; i < again.length; i++) {
                  try { again[i].destroy(); st.released++; } catch (e) { r.failed.push(again[i]); }
               }
               if (r.failed.length) { jslog(TAG + ' ' + r.failed.length + ' job monitor trace(s) still not destroyed (unconfirmed)'); }
            }, 0);
         }
         if (hadFn || n > 0) {
            if (st.cell) {
               st.cell_released++;
            } else if (st.delivered === 0) {
               st.delivered = 1;
               jslog('[aoc] V740 DELIVERED #1 a closed job monitor removed its selection callback and released ' + n + ' entity/AI trace(s) (stock keeps them)');
            }
         }
      }
      return parentDestroy.apply(this, arguments);
   }
   M.didInsertReplacement = didInsertReplacement;
   M.getAiReplacement = getAiReplacement;
   M.destroyReplacement = destroyReplacement;

   function install() {
      C.reopen({ didInsertElement: didInsertReplacement, _getAiForEntity: getAiReplacement, destroy: destroyReplacement });
      var P = C.proto();
      if (!gate.published(P.didInsertElement, didInsertReplacement) || !gate.published(P._getAiForEntity, getAiReplacement) || !gate.published(P.destroy, destroyReplacement)) {
         throw new Error('reopen did not publish the replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (job monitor owns its selection callback and entity/AI traces; close releases them)');
   }
   function uninstall() {
      if (C && origDI && origGet) { C.reopen({ didInsertElement: origDI, _getAiForEntity: origGet, destroy: origDestroy }); }
      st.phase = 'rolled_back';
   }

   var reg = gate.register({
      name: 'v740_fix',
      gate: 'mods.aoc.v740_fix',
      default_on: true,
      preflight: preflight,
      install: install,
      uninstall: uninstall,
      skipped: function (why) { st.phase = 'skipped'; jslog(TAG + ' SKIPPED (' + why + '; stock untouched)'); }
   });
   if (!reg || !reg.accepted) {
      st.phase = 'not_registered';
      jslog(TAG + ' SKIPPED (' + (reg && reg.why) + '; stock untouched)');
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df695b20 */
