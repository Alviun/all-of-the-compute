(window._aocUiEntries = window._aocUiEntries || []).push('v633_itemdropper');
// V-633 (gate mods.aoc.v633_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v633_fix=false; master mods.aoc.patches_enabled; client-local):
// debugtools' item-dropper dock icon (references/debugtools/ui/item_dropper/item_dropper.js:15-51) starts a new
// StonehearthDataTrace on the selected entity at every click and overwrites self.selectedEntityTrace without
// destroying the previous one: every earlier selection keeps its trace subscription and keeps writing the dropper's
// input field.
// Fix, through the shared page gate (installed at the held readiness release, before the icon is created at
// stonehearthReady): the icon's didInsertElement, App.View's willDestroyElement and StonehearthDataTrace's
// init/destroy are certified by their normalised text; the icon class is reopened with
//   didInsertElement   the stock body with the click as a named handler owned by the icon (the same view toggle /
//                      create / focus and the same selected-URI computation). Every click first advances the icon's
//                      selection generation and retires the previous owner (deselect included). A new trace is
//                      allocated with Object.create(StonehearthDataTrace.prototype) and recorded as the owner before
//                      its init runs, and published (selectedEntityTrace) before its progress is registered; the
//                      callback writes only for the current generation, exact owner and a live icon and view;
//   willDestroyElement invalidates the generation, removes exactly its click handler, retires the current owner, then
//                      App.View's willDestroyElement exactly once.
// Retirement captures the trace's RadiantTrace nodes before destroy; with R295's node shape every node must be
// confirmed _dead, unconfirmed nodes stay owned (module-level, across the icon's death) with a bounded page-owned
// retry and are reported if still alive; an unknown node shape is destroyed with stock semantics and claims nothing.
// One bounded `V633 DELIVERED #1` the first time a re-selection retires a live earlier selection trace confirmed dead.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v633_fix';
   var REC = '__aocV633';
   var RETRY_MS = [250, 1000, 4000];
   var KNOWN = {
      // stonehearth_ace/debugtools/ui/item_dropper/item_dropper.js (ACE's override, the file the game loads with ACE)
      // and debugtools' own; they differ only by the ';' after the click registration.
      didInsertElement: [
         "function(){varself=this;$('#itemDropperIcon').tooltipster();self.$().click(function(){varview=App.debugView.getView(App.StonehearthItemDropperView);if(view){view.$().toggle();view.$('#uriInput').focus();}else{view=App.debugView.addView(App.StonehearthItemDropperView);}varselected=App.stonehearthClient.getSelectedEntity();if(selected){varcomponents={'stonehearth:iconic_form':{'root_entity':{}}};self.selectedEntityTrace=newStonehearthDataTrace(selected,components).progress(function(result){varroot_uri=result.get('stonehearth:iconic_form.root_entity.uri');varuri=root_uri!=null?root_uri:result.uri;if(uri.indexOf(':')>0){view.setInputValue(uri);}else{}}).fail(function(e){console.log(e);});}});}",
         "function(){varself=this;$('#itemDropperIcon').tooltipster();self.$().click(function(){varview=App.debugView.getView(App.StonehearthItemDropperView);if(view){view.$().toggle();view.$('#uriInput').focus();}else{view=App.debugView.addView(App.StonehearthItemDropperView);}varselected=App.stonehearthClient.getSelectedEntity();if(selected){varcomponents={'stonehearth:iconic_form':{'root_entity':{}}};self.selectedEntityTrace=newStonehearthDataTrace(selected,components).progress(function(result){varroot_uri=result.get('stonehearth:iconic_form.root_entity.uri');varuri=root_uri!=null?root_uri:result.uri;if(uri.indexOf(':')>0){view.setInputValue(uri);}else{}}).fail(function(e){console.log(e);});}})}"
      ],
      parentWillDestroyElement: 'function(){this._unbindHotkeys();}',
      dtInit: 'function(uri,components){if(uri){this._uri=uri;}if(components){this._components=components;}this._radiantTrace=newRadiantTrace();this._deferred=this._radiantTrace.traceUri(this._uri,this._components);}',
      dtDestroy: 'function(){if(this._radiantTrace){this._radiantTrace.destroy();this._radiantTrace=null;}returnthis;}'
   };
   var st = { phase: 'evaluating', clicks: 0, traces: 0, retired: 0, confirmed: 0, stock_shape: 0, debt: 0, failed: 0, stale: 0,
              delivered: 0, cell: false, cell_retired: 0 };
   var debt = [];   // retired owners whose nodes are not yet confirmed dead (outlive the icon)
   var M = { state: st, KNOWN: KNOWN, debt: debt };
   window._aocV633 = M;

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

   var I = null, parentWDE = null, origDI = null, origWDE = null, DT = null;

   function preflight() {
      I = window.App && App.StonehearthItemDropperIcon;
      if (!I || typeof I.proto !== 'function' || typeof I.reopen !== 'function') { return 'debugtools item dropper absent'; }
      if (!App.View || typeof App.View.proto !== 'function') { return 'App.View missing'; }
      DT = window.StonehearthDataTrace;
      if (typeof DT !== 'function' || !DT.prototype) { return 'StonehearthDataTrace missing'; }
      var P = I.proto();
      var V = App.View.proto();
      if (KNOWN.didInsertElement.indexOf(body(P.didInsertElement)) < 0) { return 'icon didInsertElement drifted'; }
      if (P.willDestroyElement !== V.willDestroyElement) { return 'the icon has its own willDestroyElement'; }
      if (body(V.willDestroyElement) !== KNOWN.parentWillDestroyElement) { return 'App.View.willDestroyElement drifted'; }
      if (body(DT.prototype.init) !== KNOWN.dtInit) { return 'StonehearthDataTrace.init drifted'; }
      if (body(DT.prototype.destroy) !== KNOWN.dtDestroy) { return 'StonehearthDataTrace.destroy drifted'; }
      origDI = P.didInsertElement;
      origWDE = P.willDestroyElement;
      parentWDE = V.willDestroyElement;
      return true;
   }

   function valuesOf(map) {
      var out = [];
      var keys = Object.keys(map || {});
      for (var i = 0; i < keys.length; i++) { out.push(map[keys[i]]); }
      return out;
   }
   function r295Shape(nodes) {
      for (var i = 0; i < nodes.length; i++) {
         var n = nodes[i];
         if (!n || typeof n.destroy !== 'function' || typeof n._dead !== 'boolean' || !Array.isArray(n._children) || !n._t) { return false; }
      }
      return true;
   }

   // Confirms a retired record; returns true when every captured node is dead.
   function confirm(rec) {
      var left = [];
      for (var i = 0; i < rec.nodes.length; i++) {
         var n = rec.nodes[i];
         if (n._dead !== true) {
            try { n.destroy(); } catch (e) { }
            if (n._dead !== true) { left.push(n); }
         }
      }
      rec.nodes = left;
      var k = debt.indexOf(rec);
      if (left.length === 0) {
         if (k >= 0) { debt.splice(k, 1); }
         st.confirmed++;
         st.debt = debt.length;
         return true;
      }
      if (k < 0) { debt.push(rec); }
      st.debt = debt.length;
      if (rec.tries >= RETRY_MS.length) {
         st.failed++;
         jslog(TAG + ' RETIREMENT FAILED (' + left.length + ' node(s) of a retired item-dropper selection trace not confirmed dead after ' + rec.tries + ' retries; kept)');
         return false;
      }
      setTimeout(function () { rec.tries++; confirm(rec); }, RETRY_MS[rec.tries]);
      return false;
   }

   // Retires one selection owner. Returns 'confirmed' | 'debt' | 'stock' | 'none'.
   function retire(owner) {
      if (!owner) { return 'none'; }
      owner.retired = true;
      st.retired++;
      var dt = owner.dt;
      var rt = dt && dt._radiantTrace;
      var nodes = valuesOf(rt && rt._traces);
      var shaped = rt && r295Shape(nodes);
      var threw = null;
      try { if (dt && typeof dt.destroy === 'function') { dt.destroy(); } } catch (e) { threw = e; }
      if (!shaped) {
         st.stock_shape++;
         if (threw) { jslog(TAG + ' selection trace destroy threw (unknown node shape): ' + threw); }
         return 'stock';
      }
      var done = confirm({ nodes: nodes, tries: 0 });
      if (threw) { jslog(TAG + ' selection trace destroy threw: ' + threw); }
      return done ? 'confirmed' : 'debt';
   }

   function record(icon) {
      var r = icon[REC];
      if (!r) {
         r = { gen: 0, owner: null, dead: false, click: null };
         Object.defineProperty(icon, REC, { value: r, enumerable: false, configurable: true, writable: false });
      }
      return r;
   }

   function didInsertReplacement() {
      var self = this;
      var r = record(this);
      $('#itemDropperIcon').tooltipster();
      if (r.click !== null) { self.$().off('click', r.click); }
      var click = function () {
         if (r.dead || r.click !== click) { return; }
         st.clicks++;
         // Add item dropper view when icon clicked
         var view = App.debugView.getView(App.StonehearthItemDropperView);
         if (view) {
            view.$().toggle();
            view.$('#uriInput').focus();
         } else {
            view = App.debugView.addView(App.StonehearthItemDropperView);
         }

         r.gen++;
         var previous = r.owner;
         r.owner = null;
         if (previous && self.selectedEntityTrace === previous.dt) { self.selectedEntityTrace = null; }
         var how = retire(previous);
         if (how === 'confirmed') {
            if (st.cell) {
               st.cell_retired++;
            } else if (st.delivered === 0) {
               st.delivered = 1;
               jslog('[aoc] V633 DELIVERED #1 a new item-dropper selection retired the previous selection trace (stock keeps it subscribed)');
            }
         }

         // Set input field text if we are currently selecting an entity
         var selected = App.stonehearthClient.getSelectedEntity();
         if (selected) {
            var components = { 'stonehearth:iconic_form': { 'root_entity': {} }};
            var gen = r.gen;
            var dt = Object.create(DT.prototype);
            var owner = { dt: dt, gen: gen, retired: false };
            r.owner = owner;                 // reachable before init, so a partial init can be retired
            dt.init(selected, components);
            st.traces++;
            if (r.owner !== owner) { return; }   // retired during init
            self.selectedEntityTrace = dt;   // published before progress can run synchronously
            dt.progress(function (result) {
                  if (owner.retired || r.owner !== owner || r.gen !== gen || r.dead || self.isDestroyed || self.isDestroying
                        || !view || view.isDestroyed || view.isDestroying) { st.stale++; return; }
                  var root_uri = result.get('stonehearth:iconic_form.root_entity.uri');
                  var uri = root_uri != null ? root_uri : result.uri;
                  if (uri.indexOf(':') > 0) {
                     view.setInputValue(uri);
                  } else {

                  }
               })
               .fail(function (e) {
                  console.log(e);
               });
         }
      };
      r.click = click;
      self.$().click(click);
   }

   function willDestroyReplacement() {
      try {
         var r = this[REC];
         if (r) {
            r.dead = true;
            r.gen++;
            if (r.click !== null) {
               try { this.$().off('click', r.click); } catch (e) { }
               r.click = null;
            }
            var owner = r.owner;
            r.owner = null;
            if (owner && this.selectedEntityTrace === owner.dt) { this.selectedEntityTrace = null; }
            retire(owner);
         }
      } finally {
         parentWDE.apply(this, arguments);
      }
   }
   M.didInsertReplacement = didInsertReplacement;
   M.willDestroyReplacement = willDestroyReplacement;

   function install() {
      I.reopen({ didInsertElement: didInsertReplacement, willDestroyElement: willDestroyReplacement });
      var P = I.proto();
      if (!gate.published(P.didInsertElement, didInsertReplacement) || !gate.published(P.willDestroyElement, willDestroyReplacement)) {
         throw new Error('reopen did not publish both replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (item-dropper icon retires its previous selection trace on every click and on teardown)');
   }
   function uninstall() {
      if (I && origDI) { I.reopen({ didInsertElement: origDI, willDestroyElement: origWDE }); }
      st.phase = 'rolled_back';
   }

   var reg = gate.register({
      name: 'v633_fix',
      gate: 'mods.aoc.v633_fix',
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f7a259ea */
