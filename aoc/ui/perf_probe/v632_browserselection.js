(window._aocUiEntries = window._aocUiEntries || []).push('v632_browserselection');
// V-632 (gate mods.aoc.v632_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v632_fix=false; master mods.aoc.patches_enabled; client-local):
// ACE's debugtools object browser (stonehearth_ace/debugtools/ui/object_browser/object_browser.js:31-96) registers one
// selection callback per window on topElement under the namespace .object_browser, but destroy does
// topElement.off('radiant_selection_changed.object_browser') without the handler: closing window A also removes
// window B's callback (several windows exist through the dock icon and shift-click).
// Fix, through the shared page gate (installed at the held readiness release, before any instance exists): the stock
// didInsertElement / destroy and App.View's destroy are certified by their normalised text, then the class is
// reopened with
//   didInsertElement  the stock body; the selection callback is created and stored on the view (private record)
//                     before it is registered, ignores a dead or destroyed owner, and a second insertion first removes
//                     the view's previous callback with off(event, exactFn);
//   destroy           marks the view dead, removes exactly its own callback (the record field is cleared only after
//                     off returned), then the certified App.View destroy with the same instance and arguments --
//                     never the stock broad off.
// Other windows' callbacks and foreign owners of the namespace stay registered. One bounded `V632 DELIVERED #1` the
// first time a close leaves another window's selection callback registered that stock would have removed.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v632_fix';
   var EVENT = 'radiant_selection_changed.object_browser';
   var REC = '__aocV632';
   var KNOWN = {
      didInsertElement: "function(){varself=this;topElement.on(\"radiant_selection_changed.object_browser\",function(_,data){if(self.trackSelected){varuri=App.stonehearthClient.getSubSelectedEntity();if(!uri){uri=App.stonehearthClient.getSelectedEntity();}if(uri){self.navigateTo(uri);}}});this.$().draggable();if(self.relativeTo){vartop=self.relativeTo.top+64;varleft=self.relativeTo.left+64;this.$().css({'top':top,'left':left})}this.$('.button').tooltipster({theme:'tooltipster-shdt',arrow:true,});this.$('#body').on(\"click\",\".navlink\",function(event){varuri=$(this).attr('href');event.preventDefault();self.trackSelected=false;self._updateTrackSelectedControl();if(event.shiftKey){App.debugView.addView(App.StonehearthObjectBrowserView,{uri:uri,relativeTo:self.$().offset(),})}else{self.navigateTo(uri);}});$('#uriInput').keypress(function(e){if(self.isDestroying||self.isDestroyed){return;}if(e.which==13){$(this).blur();self.navigateTo($(this).val());}});self._updateTrackSelectedControl();self._updateCollapsedControl();}",
      destroy: "function(){topElement.off(\"radiant_selection_changed.object_browser\");this._super();}",
      viewDestroy: "function(){this._destroyRootTrace();this._destroyRadiantTrace();if(this.modalOverlay){this.modalOverlay.destroy();}if(this.get('concreteView')){varinput=this.$('input');if(input&&input.length>0){radiant.call('radiant:set_hotkeys_enabled',true);}}varindex=App.stonehearth.modalStack.indexOf(this)if(index>-1){App.stonehearth.modalStack.splice(index,1);}this._super();if(this.childDestroyedCb){this.childDestroyedCb();}}"
   };
   var st = { phase: 'evaluating', registered: 0, removed: 0, dead_events: 0, closes: 0, delivered: 0, cell: false, cell_kept: 0 };
   var M = { state: st, KNOWN: KNOWN, live: 0 };
   window._aocV632 = M;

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

   var C = null, parentDestroy = null, origDI = null, origDestroy = null;

   function preflight() {
      C = window.App && App.StonehearthObjectBrowserView;
      if (!C || typeof C.proto !== 'function' || typeof C.reopen !== 'function') { return 'debugtools object browser absent'; }
      if (!App.View || typeof App.View.proto !== 'function') { return 'App.View missing'; }
      var P = C.proto();
      var V = App.View.proto();
      if (body(P.didInsertElement) !== KNOWN.didInsertElement) { return 'didInsertElement drifted'; }
      if (body(P.destroy) !== KNOWN.destroy) { return 'destroy drifted'; }
      if (body(V.destroy) !== KNOWN.viewDestroy) { return 'App.View.destroy drifted'; }
      origDI = P.didInsertElement;
      origDestroy = P.destroy;
      parentDestroy = V.destroy;
      return true;
   }

   function record(view) {
      var r = view[REC];
      if (!r) {
         r = { fn: null, dead: false };
         Object.defineProperty(view, REC, { value: r, enumerable: false, configurable: true, writable: false });
      }
      return r;
   }
   function removeOwn(r) {
      if (r.fn === null) { return; }
      topElement.off(EVENT, r.fn);
      r.fn = null;
      M.live--;
      st.removed++;
   }

   function didInsertReplacement() {
      var self = this;
      var r = record(this);
      removeOwn(r);
      var fn = function (_, data) {
         if (r.dead || self.isDestroying || self.isDestroyed || r.fn !== fn) { st.dead_events++; return; }
         if (self.trackSelected) {
            var uri = App.stonehearthClient.getSubSelectedEntity();
            if (!uri) {
               uri = App.stonehearthClient.getSelectedEntity();
            }
            if (uri) {
               self.navigateTo(uri);
            }
         }
      };
      r.fn = fn;
      topElement.on(EVENT, fn);
      M.live++;
      st.registered++;

      this.$().draggable();

      if (self.relativeTo) {
         var top = self.relativeTo.top + 64;
         var left = self.relativeTo.left + 64;
         this.$().css({'top': top, 'left' : left})
      }
      this.$('.button').tooltipster({
         theme: 'tooltipster-shdt',
         arrow: true,
      });

      this.$('#body').on("click", ".navlink", function (event) {
         var uri = $(this).attr('href');

         event.preventDefault();

         self.trackSelected = false;
         self._updateTrackSelectedControl();

         if (event.shiftKey) {
            App.debugView.addView(App.StonehearthObjectBrowserView, {
                  uri: uri,
                  relativeTo: self.$().offset(),
               })
         } else {
            self.navigateTo(uri);
         }
      });

      $('#uriInput').keypress(function (e) {
         if (self.isDestroying || self.isDestroyed) {
            return;
         }
         if (e.which == 13) {
            $(this).blur();
            self.navigateTo($(this).val());
         }
      });

      self._updateTrackSelectedControl();
      self._updateCollapsedControl();
   }

   function destroyReplacement() {
      var r = record(this);
      r.dead = true;
      var had = r.fn !== null;
      removeOwn(r);
      if (had) {
         st.closes++;
         if (M.live > 0) {
            if (st.cell) {
               st.cell_kept++;
            } else if (st.delivered === 0) {
               st.delivered = 1;
               jslog('[aoc] V632 DELIVERED #1 closing one object browser kept another window\'s selection tracking (stock removes all)');
            }
         }
      }
      return parentDestroy.apply(this, arguments);
   }
   M.didInsertReplacement = didInsertReplacement;
   M.destroyReplacement = destroyReplacement;

   function install() {
      C.reopen({ didInsertElement: didInsertReplacement, destroy: destroyReplacement });
      var P = C.proto();
      if (!gate.published(P.didInsertElement, didInsertReplacement) || !gate.published(P.destroy, destroyReplacement)) {
         throw new Error('reopen did not publish both replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (each object browser removes only its own selection callback; App.View teardown runs)');
   }
   function uninstall() {
      if (C && origDI && origDestroy) { C.reopen({ didInsertElement: origDI, destroy: origDestroy }); }
      st.phase = 'rolled_back';
   }

   var reg = gate.register({
      name: 'v632_fix',
      gate: 'mods.aoc.v632_fix',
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b296d3cb */
