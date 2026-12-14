(window._aocUiEntries = window._aocUiEntries || []).push('v759_appeal_click');
// V-759 (G-1133 contract; default ON since 0.88.0, kill switch mods.aoc.v759_fix=false; master patches_enabled).
// The citizen character sheet (ACE citizen_character_sheet.js:1224-1246, the same text as stock :1040-1062) runs
// _initializeAppealTooltips as an observer of 'model' and binds a NEW anonymous click handler on the appeal tab at
// every run. ACE keeps one cached sheet and swaps its model per citizen, so the live tab collects one handler per
// model change; one click then sends the same mark-seen RPC once per stale handler.
//
// Fix, installed only at the fresh-page readiness boundary (ui_page_gate.js) before any sheet exists: the observer is
// replaced by reopen with the same .observes('model'). Its three tooltip calls run unchanged and in order; only the
// click bind becomes owned: one handler per sheet and actual tab node collection, under a per-sheet namespace. The
// same nodes keep their handler; new nodes first retire the exact previous (namespace, handler) pair, then bind. The
// handler reads the CURRENT model and makes the same RPC. A generation taken before the tooltip calls fences stale or
// reentrant runs; a nil model reconciles old nodes but never binds. The record is journalled before on(); a partial
// bind rolls back only its own handler; an off() that throws deactivates the record and keeps it for an exact retry.
// willDestroyElement and destroy retire first, then chain to the current body; hide/dismiss is not an owner destroy.
// Foreign listeners, tooltips and R147's dismiss lifecycle are untouched. No retrofit of live observers, no global
// click off. Client-local; no multiplayer parity or performance claim. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v759_fix';
   var GATE = 'mods.aoc.v759_fix';

   var active = false;
   var C = { runs: 0, bound: 0, kept: 0, retired: 0, stale_runs: 0, nil_model: 0, empty_nodes: 0, partial_bind: 0,
             off_faults: 0, retried: 0, clicks: 0, rpcs: 0, destroyed: 0, delivered: 0, cell_kept: 0, err: 0 };
   var M = { counters: C, inCell: false };
   window._aocV759 = M;
   var STOCK = {};

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   // ---- pins: normalised function text (ui_page_gate.normalise) -> djb2 hash:length, computed by
   // tools/tests/v759_appeal_click.test.js from the loaded ACE source
   var PINS = { appeal: '91d2891d:916', destroy: 'ba20a664:215', willDestroyElement: '8bac448:296', v147Destroy: '1514d9b5:95',
                v1359Destroy: 'f84e1ca2:144' };
   M.PINS = PINS;
   function h32(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) { h = ((h << 5) + h + s.charCodeAt(i)) | 0; }
      return (h >>> 0).toString(16) + ':' + s.length;
   }
   function pinOf(fn) { return typeof fn === 'function' ? h32(window._aocPageGate.normalise(fn)) : null; }
   M.pinOf = pinOf;
   // the class's own extend() hash and every mixin layer that defines `key` (an earlier reopen is its own layer)
   function mixinsOf(Class) {
      var pm = Class && Class.PrototypeMixin, out = [], base = [];
      // every layer of the superclass chain is excluded, also the ones a later superclass reopen wrapped
      // (Ember 1.8.1 willReopen: PrototypeMixin = Mixin.create(old)) that this class still points at
      (function mark(m) {
         if (!m || base.indexOf(m) >= 0) { return; }
         base.push(m);
         var l = m.mixins || [];
         for (var i = 0; i < l.length; i++) { mark(l[i]); }
      })(Class && Class.superclass && Class.superclass.PrototypeMixin);
      (function walk(m) {
         if (!m || base.indexOf(m) >= 0) { return; }
         base.push(m);
         if (m.properties) { out.push(m.properties); }
         var l = m.mixins || [];
         for (var i = 0; i < l.length; i++) { walk(l[i]); }
      })(pm);
      return out;
   }
   function ownHash(Class) {
      var list = mixinsOf(Class);
      for (var i = 0; i < list.length; i++) { if (typeof list[i]._initializeAppealTooltips === 'function' && list[i].templateName !== undefined) { return list[i]; } }
      for (var j = 0; j < list.length; j++) { if (typeof list[j]._initializeAppealTooltips === 'function') { return list[j]; } }
      return null;
   }
   function holders(Class, key) {
      var list = mixinsOf(Class), n = [];
      for (var i = 0; i < list.length; i++) { if (Object.prototype.hasOwnProperty.call(list[i], key)) { n.push(list[i][key]); } }
      return n;
   }
   function observesModelOnly(fn) {
      var paths = fn && fn.__ember_observes__;
      return !!paths && paths.length === 1 && paths[0] === 'model';
   }

   // ---- the owned click ---------------------------------------------------------------------------------------
   function nodesOf($c) {
      var out = [];
      if (!$c) { return out; }
      for (var i = 0; i < $c.length; i++) { out.push($c[i]); }
      return out;
   }
   function sameNodes(a, b) {
      if (a.length !== b.length) { return false; }
      for (var i = 0; i < a.length; i++) { if (a[i] !== b[i]) { return false; } }
      return true;
   }
   function nsOf(view) {
      if (!view._aocV759Ns) { view._aocV759Ns = '.aocV759_' + (Ember.guidFor ? Ember.guidFor(view) : String(Math.random()).slice(2)); }
      return view._aocV759Ns;
   }
   // Retires one record's exact (namespace, handler) pair on its own nodes. False: off() threw; the record is
   // inactive (its handler does nothing) and stays in the sheet's debt list for an exact retry.
   function retireRecord(view, rec) {
      rec.active = false;
      try {
         $(rec.nodes).off('click' + rec.ns, rec.fn);
      } catch (e) {
         C.off_faults++;
         if (!rec.debt) {
            rec.debt = true;
            (view._aocV759Debt = view._aocV759Debt || []).push(rec);
            jslog(TAG + ' ERROR off() of an owned appeal click threw (' + (e && e.message ? e.message : e) + '); kept inactive for retry');
         }
         return false;
      }
      if (rec.debt) {
         rec.debt = false;
         C.retried++;
         var d = view._aocV759Debt || [];
         for (var i = d.length - 1; i >= 0; i--) { if (d[i] === rec) { d.splice(i, 1); } }
         if (d.length === 0) { view._aocV759Debt = null; }
      }
      C.retired++;
      return true;
   }
   function retryDebt(view) {
      var d = view._aocV759Debt;
      if (!d) { return; }
      var copy = d.slice();
      for (var i = 0; i < copy.length; i++) { retireRecord(view, copy[i]); }
   }
   // The current record and every debt; true when nothing owned is left on any node.
   function retireAll(view) {
      retryDebt(view);
      var rec = view._aocV759;
      if (rec) {
         view._aocV759 = null;
         retireRecord(view, rec);
      }
      return !view._aocV759Debt;
   }
   function makeHandler(view, rec) {
      return function () {
         if (!rec.active || view.isDestroyed || view.isDestroying) { return; }
         C.clicks++;
         if (view.get('model.stonehearth:appeal.item_discovery_unseen_flag')) {
            C.rpcs++;
            radiant.call_obj(view.get('model.stonehearth:appeal'), 'mark_item_preferences_seen_command');
         }
      };
   }
   function receiptKept() {
      if (M.inCell) { C.cell_kept++; return; }
      C.kept++;
      if (C.delivered === 0) {
         C.delivered = 1;
         jslog(TAG + ' DELIVERED #1 the appeal tab kept one click handler across a character sheet model change (stock adds one per change)');
      }
   }
   // Reconciles the owned handler with the current tab nodes. Binds only with a model and a non-empty collection.
   function reconcile(view, $tab, hasModel) {
      retryDebt(view);
      var nodes = nodesOf($tab);
      var rec = view._aocV759;
      if (rec && rec.active && sameNodes(rec.nodes, nodes)) {
         if (hasModel) { receiptKept(); }
         return;
      }
      if (rec) {
         view._aocV759 = null;
         retireRecord(view, rec);   // a throwing off() leaves it inactive in the debt list
      }
      if (!hasModel) { C.nil_model++; return; }
      if (nodes.length === 0) { C.empty_nodes++; return; }
      var next = { nodes: nodes, ns: nsOf(view), fn: null, active: false, debt: false };
      next.fn = makeHandler(view, next);
      view._aocV759 = next;   // journalled before on()
      try {
         $(nodes).on('click' + next.ns, next.fn);
      } catch (e) {
         C.partial_bind++;
         // roll back only our own handler on every node; a rollback that throws leaves it as inactive debt
         view._aocV759 = null;
         retireRecord(view, next);
         throw e;
      }
      next.active = true;
      C.bound++;
   }

   // The replaced observer: the stock body's guard and tooltip calls verbatim, the click bind owned.
   function appealInit() {
      var self = this;
      if (!active) { return STOCK.appeal.apply(this, arguments); }
      C.runs++;
      var gen = self._aocV759Gen = (self._aocV759Gen || 0) + 1;
      if (!self.get('model') || !self.$('[tabPage="appealTab"]')) {
         reconcile(self, self.$ ? self.$('[tabPage="appealTab"]') : null, false);
         return;
      }

      App.tooltipHelper.createDynamicTooltip(self.$('.appeal-bar-title'), function () {
         return i18n.t('stonehearth:ui.game.citizen_character_sheet.appeal_headings.current_and_target_bar_tooltip', { self: self.get('model') });
      });
      App.tooltipHelper.createDynamicTooltip(self.$('.arrow.target'), function () {
         return i18n.t('stonehearth:ui.game.citizen_character_sheet.appeal_headings.target_arrow_tooltip', { self: self.get('model') });
      });
      App.tooltipHelper.createDynamicTooltip(self.$('.arrow.current'), function () {
         return i18n.t('stonehearth:ui.game.citizen_character_sheet.appeal_headings.current_arrow_tooltip', { self: self.get('model') });
      });

      // a newer (reentrant) run or a destroyed sheet owns the binding now
      if (gen !== self._aocV759Gen || self.isDestroying || self.isDestroyed) { C.stale_runs++; return; }
      reconcile(self, self.$('[tabPage="appealTab"]'), !!self.get('model'));
   }
   // Owner retirement first (a failure stays as debt and never blocks the destroy), then the current body.
   function retireThen(view, args) {
      if (view._aocV759 || view._aocV759Debt) {
         if (retireAll(view)) { C.destroyed++; }
      }
      return view._super.apply(view, args);
   }

   // ---- preflight / install -----------------------------------------------------------------------------------
   function preflight() {
      if (!window._aocPageGate || typeof window._aocPageGate.normalise !== 'function') { return 'page gate normaliser missing'; }
      if (typeof Ember === 'undefined' || typeof Ember.guidFor !== 'function') { return 'Ember missing'; }
      var A = window.App;
      var V = A && A.StonehearthCitizenCharacterSheetView;
      if (!V || typeof V.reopen !== 'function') { return 'character sheet class missing'; }
      // stock keeps its sheet in App.stonehearth, ACE in stonehearthClient._characterSheet (stonehearth_client.js:345).
      // App.tooltipHelper is not checked here: it is created after this boundary and stock reads it only when the
      // observer runs, as the replacement does.
      if (A.stonehearth && A.stonehearth.citizenCharacterSheetView) { return 'a character sheet already exists'; }
      if (A.stonehearthClient && A.stonehearthClient._characterSheet) { return 'a character sheet already exists'; }
      var own = ownHash(V);
      if (!own) { return 'character sheet hash not found'; }
      if (pinOf(own._initializeAppealTooltips) !== PINS.appeal) { return '_initializeAppealTooltips drifted (' + pinOf(own._initializeAppealTooltips) + ')'; }
      if (!observesModelOnly(own._initializeAppealTooltips)) { return 'observer annotation drifted'; }
      if (pinOf(own.destroy) !== PINS.destroy) { return 'destroy drifted (' + pinOf(own.destroy) + ')'; }
      if (pinOf(own.willDestroyElement) !== PINS.willDestroyElement) { return 'willDestroyElement drifted (' + pinOf(own.willDestroyElement) + ')'; }
      if (holders(V, '_initializeAppealTooltips').length !== 1) { return 'foreign layer on _initializeAppealTooltips'; }
      // AOC's V-147 (popin_lifecycle_fixes.js) and V-1359 (v1359_sheet_stack.js) may each add one pass-through destroy
      // layer, each accepted only by its pin and at most once. V-1359 arms after its config replies, so it is below or
      // above this fix by timing (CR-793: it was refused when below, in about one boot in four)
      var dl = holders(V, 'destroy'), seen = {};
      for (var i = 0; i < dl.length; i++) {
         if (dl[i] === own.destroy) { continue; }
         var pin = pinOf(dl[i]);
         if ((pin !== PINS.v147Destroy && pin !== PINS.v1359Destroy) || seen[pin]) { return 'foreign layer on destroy (' + pin + ')'; }
         seen[pin] = true;
      }
      if (holders(V, 'willDestroyElement').length !== 1) { return 'foreign layer on destroy/willDestroyElement'; }
      return true;
   }
   M.preflight = preflight;

   function install() {
      var V = window.App.StonehearthCitizenCharacterSheetView;
      STOCK.appeal = ownHash(V)._initializeAppealTooltips;
      V.reopen({
         _initializeAppealTooltips: function () { return appealInit.apply(this, arguments); }.observes('model'),
         willDestroyElement: function () { return active ? retireThen(this, arguments) : this._super.apply(this, arguments); },
         destroy: function () { return active ? retireThen(this, arguments) : this._super.apply(this, arguments); }
      });
      V.proto();
      active = true;
      jslog(TAG + ' INSTALLED (one owned appeal-tab click handler per character sheet and tab node; tooltips unchanged; kill switch ' + GATE + '=false)');
   }
   function uninstall() {
      // the reopened members stay but delegate to stock while inactive
      active = false;
   }
   M._internals = { install: install, uninstall: uninstall, reconcile: reconcile, retireRecord: retireRecord, retireAll: retireAll, appealInit: appealInit,
      setActive: function (v) { active = v; }, isActive: function () { return active; }, STOCK: STOCK };

   if (!window._aocPageGate || typeof window._aocPageGate.register !== 'function') {
      jslog(TAG + ' SKIPPED (page gate unavailable; stock untouched)');
      return;
   }
   var reg = window._aocPageGate.register({
      name: 'v759_fix', gate: GATE, default_on: true,
      preflight: preflight, install: install, uninstall: uninstall,
      skipped: function (why) { jslog(TAG + ' SKIPPED (' + why + '; stock untouched)'); }
   });
   if (!reg.accepted) { jslog(TAG + ' SKIPPED (' + reg.why + '; stock untouched)'); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e98fa596 */
