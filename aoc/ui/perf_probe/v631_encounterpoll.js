(window._aocUiEntries = window._aocUiEntries || []).push('v631_encounterpoll');
// V-631 (gate mods.aoc.v631_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v631_fix=false; master mods.aoc.patches_enabled; client-local):
// ACE's debugtools object browser (stonehearth_ace/debugtools/ui/object_browser/object_browser.js:357-430) gives its
// nine encounter sub-views a 500 ms poll. StonehearthObjectBrowserBaseView.destroy (:363-369) writes `self._dead` and
// clears `self._interval` where `self` is the window, and never calls its parent: a closed encounter view keeps
// polling get_progress_cmd and publishing, and App.View's trace teardown never runs. startPolling (:377-409) also
// starts the interval after an initial synchronous poll that may already have destroyed the view.
// Fix, through the shared page gate (installed at the held readiness release, before any instance exists): the two
// stock bodies and App.View's destroy are certified by their normalised text, then BaseView is reopened with
//   destroy       this._dead = true first; clears exactly the view's own numeric interval and nulls it after a
//                 normal return; then the certified inherited App.View destroy with the same instance and arguments;
//   startPolling  the stock body (same 500 ms, response shapes, raw/no-model behaviour) refusing a dead, destroying
//                 or destroyed view on entry and again after the initial poll, so a dead view starts no interval
//                 and sends no further RPC; same .observes('model').on('init').
// One bounded `V631 DELIVERED #1` the first time a destroy clears a live poll interval stock would have left running.
// No window mutation, saved state or global timer clean-up. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v631_fix';
   var KNOWN = {
      destroy: 'function(){self._dead=trueif(self._interval){clearInterval(self._interval);self._interval=null;}}',
      startPolling: "function(){varself=this;if(!this.get('model.__self')){return;}if(self.pollRate&&!self._interval){self._poll_encounter();self._interval=setInterval(function(){self._poll_encounter();},self.pollRate);}self._call_encounter('get_out_edges_cmd').done(function(o){if(!self._dead){varedgeList=null;if((typeofo.result)==\"string\"){edgeList=[];edgeList.push(o.result);}elseif(o.out_edges&&o.type==\"trigger_one\"){edgeList=[];radiant.each(o.out_edges,function(k,v){if((typeofv)==\"string\"){edgeList.push(v);}else{edgeList.push(v.out_edge);}});}self.set('out_edges',edgeList);}});}",
      viewDestroy: "function(){this._destroyRootTrace();this._destroyRadiantTrace();if(this.modalOverlay){this.modalOverlay.destroy();}if(this.get('concreteView')){varinput=this.$('input');if(input&&input.length>0){radiant.call('radiant:set_hotkeys_enabled',true);}}varindex=App.stonehearth.modalStack.indexOf(this)if(index>-1){App.stonehearth.modalStack.splice(index,1);}this._super();if(this.childDestroyedCb){this.childDestroyedCb();}}"
   };
   var st = { phase: 'evaluating', destroys: 0, cleared: 0, refused_dead: 0, delivered: 0, cell: false, cell_cleared: 0 };
   var M = { state: st, KNOWN: KNOWN };
   window._aocV631 = M;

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

   var B = null, parentDestroy = null, origDestroy = null, origStart = null;

   function preflight() {
      B = window.App && App.StonehearthObjectBrowserBaseView;
      if (!B || typeof B.proto !== 'function' || typeof B.reopen !== 'function') { return 'debugtools object browser absent'; }
      if (!App.View || typeof App.View.proto !== 'function') { return 'App.View missing'; }
      if (typeof Function.prototype.observes !== 'function') { return 'Ember prototype extensions missing'; }
      var P = B.proto();
      var V = App.View.proto();
      if (body(P.destroy) !== KNOWN.destroy) { return 'BaseView.destroy drifted'; }
      if (body(P.startPolling) !== KNOWN.startPolling) { return 'BaseView.startPolling drifted'; }
      if (body(V.destroy) !== KNOWN.viewDestroy) { return 'App.View.destroy drifted'; }
      origDestroy = P.destroy;
      origStart = P.startPolling;
      parentDestroy = V.destroy;
      return true;
   }

   function isDead(v) { return !!(v._dead || v.isDestroying || v.isDestroyed); }

   function destroyReplacement() {
      st.destroys++;
      this._dead = true;
      var h = this._interval;
      if (typeof h === 'number') {
         clearInterval(h);
         this._interval = null;
         st.cleared++;
         if (st.cell) {
            st.cell_cleared++;
         } else if (st.delivered === 0) {
            st.delivered = 1;
            jslog('[aoc] V631 DELIVERED #1 a closed object-browser encounter view stopped its own poll (stock keeps polling)');
         }
      }
      return parentDestroy.apply(this, arguments);
   }

   function startPollingReplacement() {
      var self = this;
      if (isDead(self)) { st.refused_dead++; return; }
      if (!this.get('model.__self')) {
         return;
      }
      if (self.pollRate && !self._interval) {
         self._poll_encounter();
         // the initial answer can arrive synchronously and destroy the view
         if (isDead(self)) { st.refused_dead++; return; }
         self._interval = setInterval(function () { self._poll_encounter(); }, self.pollRate);
      }
      self._call_encounter('get_out_edges_cmd')
         .done(function (o) {
            if (!self._dead) {
               var edgeList = null;
               if ((typeof o.result) == "string") {
                  edgeList = [];
                  edgeList.push(o.result);
               }
               else if (o.out_edges && o.type == "trigger_one") {
                  edgeList = [];
                  radiant.each(o.out_edges, function (k, v) {
                     if ((typeof v) == "string") {
                        edgeList.push(v);
                     } else {
                        edgeList.push(v.out_edge);
                     }
                  });
               }
               self.set('out_edges', edgeList);
            }
         });
   }

   var publishedStart = null;
   function install() {
      publishedStart = startPollingReplacement.observes('model').on('init');
      B.reopen({ destroy: destroyReplacement, startPolling: publishedStart });
      var P = B.proto();
      if (!gate.published(P.destroy, destroyReplacement) || !gate.published(P.startPolling, publishedStart)) {
         throw new Error('reopen did not publish both replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (object-browser encounter views stop their own poll on destroy and run App.View teardown)');
   }
   function uninstall() {
      if (B && origDestroy && origStart) { B.reopen({ destroy: origDestroy, startPolling: origStart }); }
      st.phase = 'rolled_back';
   }
   M.destroyReplacement = destroyReplacement;

   var reg = gate.register({
      name: 'v631_fix',
      gate: 'mods.aoc.v631_fix',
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cb37546f */
