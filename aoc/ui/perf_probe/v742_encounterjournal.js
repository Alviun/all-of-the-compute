(window._aocUiEntries = window._aocUiEntries || []).push('v742_encounterjournal');
// V-742 (gate mods.aoc.v742_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v742_fix=false; master mods.aoc.patches_enabled; client-local):
// ACE's debugtools encounter inspector (stonehearth_ace/debugtools/ui/object_browser/object_browser.js:307-355)
// creates a journal RadiantTrace in init and destroys it only from inside its first progress callback. Closed before
// the first answer, the trace (and its tracer registration) outlives the view; and a child-creation throw inside that
// callback escapes radiant's Tracer._protectTraceList (radiant/js/radiant/object.js:54-64, no finally), leaving the
// tracer's protect flag set and its queued removals pending for good.
// Fix, through the shared page gate (installed at the held readiness release, before any instance exists): init and
// makeChild are certified by their normalised text and destroy must be the inherited container destroy; then the view
// class is reopened with
//   init     the captured App.ContainerView init first (never the stock init through _super); a private record and
//            the exact RadiantTrace exist before the progress callback is registered. The first progress marks the
//            record settled before any child work; a dead, settled or replaced generation does nothing. Child work
//            keeps ACE's type map, arguments and order, with dead checks between destroyAllChildren, createChildView
//            and pushObject. A child or transport error is caught and reported after the dispatch (never thrown
//            inside the protected list). The journal trace is released outside the dispatch by at most one owned
//            0 ms clean-up, and only confirmed released when every owned leaf has left its tracer: a stock Trace, or a
//            V-295 node and each of its descendants, which must also be dead. Leaves and tracers are read before the
//            destroy; an unknown leaf or tracer form is never confirmed.
//   destroy  invalidates first, releases a journal that never settled (same owned path), then the captured container
//            destroy with the same instance and arguments.
// An unconfirmed release keeps the record (FAILED_UNCONFIRMED), books no receipt and is retried once. One bounded
// `V742 DELIVERED #1` the first time a view closed before its first answer has its journal trace confirmed released.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v742_fix';
   var REC = '__aocV742';
   var KNOWN = {
      init: "function(){this._super();varself=this;self.radiantTraceJournals=newRadiantTrace();self.traceJournals=self.radiantTraceJournals.traceUri(this.uri,{'script':'*'});self.traceJournals.progress(function(obj){self.makeChild(obj);self.radiantTraceJournals.destroy();});}",
      makeChild: "function(obj){varknown_types={'stonehearth:game_master:encounters:generator':'StonehearthObjectBrowserGeneratorEncounterView','stonehearth:game_master:encounters:wait':'StonehearthObjectBrowserWaitEncounterView','stonehearth:game_master:encounters:wait_for_net_worth':'StonehearthObjectBrowserWaitForNetWorthEncounterView','stonehearth:game_master:encounters:wait_for_time_of_day':'StonehearthObjectBrowserWaitForTimeOfDayEncounterView','stonehearth:game_master:encounters:wait_for_requirements_met':'StonehearthObjectBrowserWaitForRequirementsMetView','stonehearth:game_master:encounters:collection_quest':'StonehearthObjectBrowserCollectionQuestEncounterView','stonehearth:game_master:encounters:delivery_quest':'StonehearthObjectBrowserDeliveryQuestEncounterView','stonehearth_ace:game_master:encounters:firstbloom:egg_hunt':'StonehearthObjectBrowserEggHuntEncounterView','stonehearth:game_master:encounters:dispatch_quest':'StonehearthObjectBrowserDispatchQuestEncounterView',}vartype=obj.script.__controller;varencounterSubViewClass=known_types[type];if(!encounterSubViewClass){encounterSubViewClass='StonehearthObjectBrowserRawEncounterView';}this.destroyAllChildren();this._childView=this.createChildView(App[encounterSubViewClass],{uri:obj.script.__self,encounter_name:obj.node_name});this.pushObject(this._childView);}"
   };
   var KNOWN_TYPES = {
      'stonehearth:game_master:encounters:generator' :            'StonehearthObjectBrowserGeneratorEncounterView',
      'stonehearth:game_master:encounters:wait' :                 'StonehearthObjectBrowserWaitEncounterView',
      'stonehearth:game_master:encounters:wait_for_net_worth' :   'StonehearthObjectBrowserWaitForNetWorthEncounterView',
      'stonehearth:game_master:encounters:wait_for_time_of_day' : 'StonehearthObjectBrowserWaitForTimeOfDayEncounterView',
      'stonehearth:game_master:encounters:wait_for_requirements_met' : 'StonehearthObjectBrowserWaitForRequirementsMetView',
      'stonehearth:game_master:encounters:collection_quest' :     'StonehearthObjectBrowserCollectionQuestEncounterView',
      'stonehearth:game_master:encounters:delivery_quest' :   'StonehearthObjectBrowserDeliveryQuestEncounterView',
      'stonehearth_ace:game_master:encounters:firstbloom:egg_hunt' :   'StonehearthObjectBrowserEggHuntEncounterView',
      'stonehearth:game_master:encounters:dispatch_quest' : 'StonehearthObjectBrowserDispatchQuestEncounterView'
   };
   var st = { phase: 'evaluating', journals: 0, settled: 0, children: 0, stale: 0, child_errors: 0, released: 0, unconfirmed: 0,
              retried: 0, early_closed: 0, delivered: 0, cell: false, cell_released: 0 };
   var M = { state: st, KNOWN: KNOWN };
   window._aocV742 = M;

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

   var E = null, parentInit = null, parentDestroy = null, origInit = null;

   function preflight() {
      E = window.App && App.StonehearthObjectBrowserEncounterView;
      if (!E || typeof E.proto !== 'function' || typeof E.reopen !== 'function') { return 'debugtools encounter inspector absent'; }
      if (!App.ContainerView || typeof App.ContainerView.proto !== 'function') { return 'App.ContainerView missing'; }
      if (typeof window.RadiantTrace !== 'function') { return 'RadiantTrace missing'; }
      var P = E.proto();
      var CV = App.ContainerView.proto();
      if (body(P.init) !== KNOWN.init) { return 'init drifted'; }
      if (body(P.makeChild) !== KNOWN.makeChild) { return 'makeChild drifted'; }
      if (P.destroy !== CV.destroy) { return 'the encounter view has its own destroy'; }
      if (typeof CV.init !== 'function' || typeof CV.destroy !== 'function') { return 'container init/destroy missing'; }
      origInit = P.init;
      parentInit = CV.init;
      parentDestroy = CV.destroy;
      return true;
   }

   function isDead(v, r) { return !!(r.dead || v.isDestroying || v.isDestroyed); }

   // The owned trace leaves of a RadiantTrace, read before the release: every leaf with its underlying Trace and that
   // Trace's tracer (Trace.destroy clears _tracer, so it is captured first). A stock leaf is a Trace (t._tracer). With
   // V-295's teardown the map holds nodes: { _t: Trace, _children: [nodes], _dead }, and a node is dead only after its
   // own and every child's native destroy succeeded; its descendants are collected too. Any other form is unknown and
   // is never confirmed released.
   function isNode(t) { return !!(t && typeof t._dead === 'boolean' && Array.isArray(t._children) && t._t); }
   function collect(t, out, seen) {
      if (seen.indexOf(t) >= 0) { return; }
      seen.push(t);
      if (isNode(t)) {
         out.push({ node: t, trace: t._t, tracer: t._t._tracer, unknown: false });
         for (var i = 0; i < t._children.length; i++) { collect(t._children[i], out, seen); }
      } else if (t && t._tracer) {
         out.push({ node: null, trace: t, tracer: t._tracer, unknown: false });
      } else {
         out.push({ node: null, trace: t, tracer: null, unknown: true });
      }
   }
   function snapshot(rt) {
      var out = [], seen = [];
      var traces = rt && rt._traces;
      if (traces && typeof traces === 'object') {
         for (var k in traces) {
            if (Object.prototype.hasOwnProperty.call(traces, k)) { collect(traces[k], out, seen); }
         }
      }
      return out;
   }
   function registered(leaf) {
      var tr = leaf.tracer;
      return tr._traces.indexOf(leaf.trace) >= 0 || (Array.isArray(tr._dead_traces) && tr._dead_traces.indexOf(leaf.trace) >= 0);
   }
   // Confirmed only for a known leaf whose tracer no longer holds its Trace, and for a node that is dead.
   function retired(leaf) {
      if (leaf.unknown || !leaf.tracer || !Array.isArray(leaf.tracer._traces)) { return false; }
      if (leaf.node && leaf.node._dead !== true) { return false; }
      return !registered(leaf);
   }

   // The first release destroys the RadiantTrace (which also clears its own trace map); a retry acts on exactly the
   // snapshot's leaves that are not retired: a node is destroyed again (V-295 keeps its failed children for this), a
   // stock Trace only while it is still registered. Unknown leaves are never touched again and stay unconfirmed.
   function releaseJournal(view, r, why) {
      if (r.released || r.releasing) { return; }
      r.releasing = true;
      var err = null;
      if (!r.leaves) {
         r.leaves = snapshot(r.trace);
         try { r.trace.destroy(); } catch (e) { err = e; }
      } else {
         for (var j = 0; j < r.leaves.length; j++) {
            var lf = r.leaves[j];
            if (retired(lf) || lf.unknown) { continue; }
            try {
               if (lf.node) {
                  lf.node.destroy();
               } else if (lf.tracer && Array.isArray(lf.tracer._traces) && lf.tracer._traces.indexOf(lf.trace) >= 0 && !lf.tracer._protect_traces) {
                  // Trace.destroy already cleared _tracer (object.js:135-139): repeat its removal on the captured tracer
                  if (lf.trace._tracer) { lf.trace.destroy(); } else { lf.tracer.removeTrace(lf.trace); }
               }
            } catch (e2) { err = e2; }
         }
      }
      var leaves = r.leaves;
      var left = 0;
      for (var i = 0; i < leaves.length; i++) { if (!retired(leaves[i])) { left++; } }
      r.releasing = false;
      if (err === null && left === 0) {
         r.released = true;
         st.released++;
         if (why === 'early') {
            if (st.cell) {
               st.cell_released++;
            } else if (st.delivered === 0) {
               st.delivered = 1;
               jslog('[aoc] V742 DELIVERED #1 an encounter inspector closed before its first answer released its journal trace (stock keeps it)');
            }
         }
         return;
      }
      st.unconfirmed++;
      r.state = 'FAILED_UNCONFIRMED';
      jslog(TAG + ' journal trace release unconfirmed (' + why + '; ' + (err ? 'threw: ' + err : left + ' leaf trace(s) not confirmed retired') + '); kept, one retry');
      if (!r.retried) {
         r.retried = true;
         setTimeout(function () { st.retried++; releaseJournal(view, r, why); }, 0);
      }
   }

   function scheduleRelease(view, r, why) {
      if (r.scheduled || r.released) { return; }
      r.scheduled = true;
      setTimeout(function () { r.scheduled = false; releaseJournal(view, r, why); }, 0);
   }

   function reportLater(e) {
      st.child_errors++;
      setTimeout(function () {
         jslog(TAG + ' encounter child creation failed (reported after the trace dispatch): ' + e);
         throw e;
      }, 0);
   }

   function initReplacement() {
      parentInit.apply(this, arguments);
      var self = this;
      var r = { gen: 1, settled: false, dead: false, released: false, trace: null };
      Object.defineProperty(self, REC, { value: r, enumerable: false, configurable: true, writable: false });
      r.trace = new RadiantTrace();
      self.radiantTraceJournals = r.trace;
      st.journals++;
      var gen = r.gen;
      self.traceJournals = r.trace.traceUri(this.uri, {
         'script' : '*'
      });
      self.traceJournals.progress(function (obj) {
         if (isDead(self, r) || r.settled || r.gen !== gen) { st.stale++; return; }
         r.settled = true;
         st.settled++;
         try {
            makeChildOwned(self, r, gen, obj);
         } catch (e) {
            reportLater(e);
         }
         scheduleRelease(self, r, 'settled');
      });
   }

   function makeChildOwned(view, r, gen, obj) {
      var type = obj.script.__controller;
      var encounterSubViewClass = KNOWN_TYPES[type];
      if (!encounterSubViewClass) {
         encounterSubViewClass = 'StonehearthObjectBrowserRawEncounterView';
      }
      if (isDead(view, r) || r.gen !== gen) { return; }
      view.destroyAllChildren();
      if (isDead(view, r) || r.gen !== gen) { return; }
      var child = view.createChildView(App[encounterSubViewClass], { uri : obj.script.__self, encounter_name : obj.node_name });
      if (isDead(view, r) || r.gen !== gen) {
         // published nowhere yet: retire exactly this child
         try { child.destroy(); } catch (e) { reportLater(e); }
         return;
      }
      view._childView = child;
      view.pushObject(child);
      st.children++;
   }

   function destroyReplacement() {
      var r = this[REC];
      if (r) {
         r.dead = true;
         r.gen++;
         if (!r.settled && !r.released) {
            st.early_closed++;
            // never inside a trace dispatch: one owned 0 ms clean-up
            scheduleRelease(this, r, 'early');
         }
      }
      return parentDestroy.apply(this, arguments);
   }
   M.initReplacement = initReplacement;
   M.destroyReplacement = destroyReplacement;

   function install() {
      E.reopen({ init: initReplacement, destroy: destroyReplacement });
      var P = E.proto();
      if (!gate.published(P.init, initReplacement) || !gate.published(P.destroy, destroyReplacement)) {
         throw new Error('reopen did not publish both replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (encounter inspector journal trace owned per view: released after the first answer or on close, outside the dispatch)');
   }
   function uninstall() {
      if (E && origInit) { E.reopen({ init: origInit, destroy: parentDestroy }); }
      st.phase = 'rolled_back';
   }

   var reg = gate.register({
      name: 'v742_fix',
      gate: 'mods.aoc.v742_fix',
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3277ce84 */
