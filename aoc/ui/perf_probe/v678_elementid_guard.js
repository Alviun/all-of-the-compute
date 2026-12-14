(window._aocUiEntries = window._aocUiEntries || []).push('v678_elementid_guard');
// V-678 (P11, blue contract 2026-09-11): Ember 1.8.1's in_dom state (ember-1.8.1.min.js AMD
// ember-views/views/states/in_dom) registers a NEW anonymous elementId before-observer on every enter. A view that
// survives a rerender, a removal/reinsert or a bound-block refresh therefore gains one more 'elementId:before'
// listener and one more watching.elementId count per cycle (ACE dispatch_quest_dialog.js:78-96 rerenders the same
// dialog on every select/deselect). Ember's own destroy clears that metadata; nothing outlives the view.
//
// Fix (gate mods.aoc.v678_fix, default on since its fix/control cells (C720), kill switch mods.aoc.v678_fix=false;
// client-local, no server body, no save state):
//   * enter becomes a literal replica: the non-virtual View.views registration and its assertion are stock; only the
//     guard registration is owned. Each view instance gets ONE exact owned callback, recorded as registered only
//     after addBeforeObserver returns. A re-enter never calls addBeforeObserver again, so the listener and the real
//     watch count stay 1. exit is untouched: the guard must outlive renders (elementId never changes after creation).
//   * The owned callback throws the original EmberError text. Ownership is one own non-enumerable record on the view;
//     there is no global registry and nothing is ever removed.
//   * Pre-existing before-observers (views that entered before the install, foreign observers) are never attributed
//     or deleted: such a view keeps its old debt plus at most one owned guard.
//   * A view whose effective addBeforeObserver is not Ember's own Observable method (instance or class override,
//     accessor; checked on every enter, also after registration), a non-extensible view or a foreign record slot
//     takes the captured stock enter unchanged.
//   * A throw from addBeforeObserver propagates once and stays on the record (fault); that instance is then blocked:
//     no blind re-add on later enters and no false release (one bounded row per fault kind).
// Seam: Ember's cloneStates merges enter into each class's own state set at module load (CoreView/View, ContainerView,
// _HandlebarsBoundView), so the in_dom default alone is not what views call. The replica is written into the in_dom
// default AND every cloned inDOM whose own enter/exit are identical to it; any other shape is SKIPPED (stock kept).
// Bounded receipt: one `V678 DELIVERED #1` row the first time a natural re-enter keeps a registered view at its single
// owned guard (listener and watch confirmed in Ember's metadata). Cell traffic (window._aocV678.cell_active, or an
// own _aocV678Cell === true on the view or an ancestor) is booked as cell_prevented and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v678_fix';
   var KEY = '__aocV678';
   var MAX_FAULT_ROWS = 3;
   var MAX_RECEIPT_CHECKS = 5;
   var MAX_ANCESTORS = 64;
   var counters = { install_state: 'none', installed: 0, sets: 0, enters: 0, registered: 0, preexisting: 0,
                    prevented: 0, natural_prevented: 0, cell_prevented: 0, stock_path: 0, add_faults: 0, blocked: 0,
                    receipt_checks: 0, delivered: 0 };
   var api = window._aocV678 = { counters: counters, cell_active: false, pins: null, replica: null, stock_enter: null };
   var EMBER = null;
   var VIEW = null;
   var EMBER_ERROR = null;
   var STOCK_ENTER = null;
   var ABO = null;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   // a view's template or class, for the duplicate-id assertion (V-1566: which view registers without an id)
   function viewName(v) {
      try {
         var t = v.get ? v.get('templateName') : v.templateName;
         var c = String(v.constructor);
         return String(t ? ('template ' + t + ', ' + c) : c).substring(0, 120);
      } catch (e) { return '?'; }
   }

   // ---- full-body guard (the v684_craftable_bench form: normalized text, FNV-1a 32 + length) -----------------------
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   // Ember 1.8.1's superWrapper in both shipped forms (ember-1.8.1.min.js as loaded: 67af46d8/196; ember-1.8.1.js:
   // ee49ae14/308). None of the pinned functions is ever wrapped; a wrapper is reported, never admitted.
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196 },
      { fnv: 'ee49ae14', len: 308 }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length === w.len && fnv1a(outer) === w.fnv) { return true; }
      }
      return false;
   }
   function matchesAny(pins, fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return false; }
      var body = normText(fn);
      for (var i = 0; i < pins.length; i++) {
         if (body.length === pins[i].len && fnv1a(body) === pins[i].fnv) { return true; }
      }
      return false;
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable (' + typeof fn + ')'; }
      var body = normText(fn);
      var kind = fn.wrappedFunction ? (isEmberSuperWrapper(fn) ? ' (ember-wrapped)' : ' (UNKNOWN OUTER WRAPPER)') : ' (plain)';
      return fnv1a(body) + '/' + body.length + kind + ' head="' + body.substring(0, 80) + '"';
   }
   // ember-1.8.1.min.js C6944C7FA66DDDBC0890A6FD0FD819435A8228233CA03D577AD96AFB14B147FF (the build the page loads)
   // and ember-1.8.1.js C16260DDBD1ED883F35F61CB80EFC59C0AFFE1FF9B38F41094237E3D1337C031 (debug build), in that order.
   var PIN = {
      enter: [{ fnv: '47a7022e', len: 317 }, { fnv: 'b34d1746', len: 570 }],         // in_dom enter (replicated)
      exit: [{ fnv: 'd349db35', len: 102 }, { fnv: 'e3184c3b', len: 196 }],          // in_dom exit (kept)
      observable: [{ fnv: 'b799260a', len: 30 }, { fnv: '5668cf3a', len: 79 }],      // Observable addBeforeObserver
      metal: [{ fnv: 'dbbdf332', len: 53 }, { fnv: 'a33d7492', len: 144 }]           // metal addBeforeObserver
   };
   function pinText(list) { var o = []; for (var i = 0; i < list.length; i++) { o.push(list[i].fnv + '/' + list[i].len); } return o.join(','); }
   api.pins = { enter: pinText(PIN.enter), exit: pinText(PIN.exit), observable: pinText(PIN.observable), metal: pinText(PIN.metal) };
   api.signatureOf = function (fn) { if (typeof fn !== 'function') { return null; } var b = normText(fn); return fnv1a(b) + '/' + b.length; };

   // ---- data-only reads: no getter is ever invoked --------------------------------------------------------------------
   function dataSlot(o, k) {
      var d = (o !== null && (typeof o === 'object' || typeof o === 'function')) ? Object.getOwnPropertyDescriptor(o, k) : null;
      return (d && hasOwn(d, 'value')) ? d : null;
   }
   // The first descriptor on the prototype chain; undefined when the key is nowhere, null for an accessor.
   function chainValue(o, k) {
      for (var p = o; p !== null && p !== undefined; p = Object.getPrototypeOf(p)) {
         var d = Object.getOwnPropertyDescriptor(p, k);
         if (d) { return hasOwn(d, 'value') ? d.value : null; }
      }
      return undefined;
   }

   // ---- per-view owner record ---------------------------------------------------------------------------------------
   function Rec(owner) {
      this.owner = owner;
      this.fn = null;
      this.state = 'new';          // new -> adding -> registered | fault
      this.error = null;
      this.enters = 0;
      this.preexisting = -1;
   }
   function recordOf(view) {
      var d = Object.getOwnPropertyDescriptor(view, KEY);
      if (!d) { return (KEY in view) ? null : undefined; }
      return (hasOwn(d, 'value') && d.value instanceof Rec && d.value.owner === view) ? d.value : null;
   }
   // Returns the view's own record (created on first admission) or null for the captured stock path.
   function admit(view) {
      if (view === null || typeof view !== 'object') { return null; }
      var rec = recordOf(view);
      if (rec === null) { return null; }
      // Certified on every enter before an existing record is used: a foreign override installed after registration
      // takes the stock path (the record is kept); a fault owner on Ember's own method stays blocked in guard().
      if (chainValue(view, 'addBeforeObserver') !== ABO) { return null; }
      if (rec) { return rec; }
      if (!Object.isExtensible(view)) { return null; }
      rec = new Rec(view);
      try {
         Object.defineProperty(view, KEY, { value: rec, enumerable: false, configurable: true, writable: false });
      } catch (e) { return null; }
      return rec;
   }
   function makeGuard() {
      return function () {
         throw new EMBER_ERROR("Changing a view's elementId after creation is not allowed");
      };
   }
   function countBefore(view) {
      try { return EMBER.listenersFor(view, 'elementId:before').length; } catch (e) { return -1; }
   }
   function faultRow(kind, view, e) {
      if (faultRows >= MAX_FAULT_ROWS) { return; }
      faultRows++;
      var id = '?';
      try { id = String(view.elementId); } catch (e2) {}
      jslog(TAG + ' ' + kind + ' fault on view ' + id + ' (record kept, no re-add): ' + errText(e));
   }
   // Only on a skipped re-enter. _parentView is watched on every view (View's _parentViewDidChange observer), so in the
   // debug build it is Ember's own mandatory-setter accessor; it is read the way Ember itself reads it.
   function isCell(view) {
      var v = view;
      for (var i = 0; i < MAX_ANCESTORS && v && typeof v === 'object'; i++) {
         var d = dataSlot(v, '_aocV678Cell');
         if (d && d.value === true) { return true; }
         v = v._parentView;
      }
      return false;
   }
   function receipt(view, rec) {
      if (counters.receipt_checks >= MAX_RECEIPT_CHECKS) { return; }
      counters.receipt_checks++;
      var ls = EMBER.listenersFor(view, 'elementId:before');
      var own = 0;
      for (var i = 0; i < ls.length; i++) { if (ls[i][1] === rec.fn) { own++; } }
      var m = view.__ember_meta__;
      var w = (m && m.watching) ? m.watching.elementId : undefined;
      if (own !== 1 || typeof w !== 'number' || w < 1) { return; }
      counters.delivered = 1;
      var id = '?', guid = '?', kind = '-', tpl = '-';
      try { id = String(view.elementId); } catch (e) {}
      try { var gd = dataSlot(view, EMBER.GUID_KEY); if (gd) { guid = String(gd.value); } } catch (e1) {}
      try { if (typeof view.instrumentName === 'string') { kind = view.instrumentName; } } catch (e2) {}
      try { if (typeof view.templateName === 'string') { tpl = view.templateName; } } catch (e3) {}
      jslog('[aoc] V678 DELIVERED #1 duplicate elementId guard not registered on re-enter #' + rec.enters + ' of view '
         + guid + ' (elementId ' + id + ', ' + kind + ', virtual ' + (view.isVirtual ? 1 : 0) + ', template ' + tpl
         + '): owned before-listener 1 of ' + ls.length + ', watching.elementId ' + w + ' unchanged; stock would make them '
         + (ls.length + 1) + ' and ' + (w + 1));
   }
   function prevented(view, rec) {
      counters.prevented++;
      if (api.cell_active === true || isCell(view)) { counters.cell_prevented++; return; }
      counters.natural_prevented++;
      if (counters.delivered === 0) {
         try { receipt(view, rec); } catch (e) {}
      }
   }
   function guard(view, rec) {
      rec.enters++;
      if (rec.state === 'registered') { prevented(view, rec); return; }
      if (rec.state !== 'new') { counters.blocked++; if (rec.state === 'fault') { faultRow('blocked', view, rec.error); } return; }
      rec.preexisting = countBefore(view);
      if (rec.preexisting > 0) { counters.preexisting++; }
      rec.fn = makeGuard();
      rec.state = 'adding';
      try {
         ABO.call(view, 'elementId', rec.fn);
      } catch (e) {
         rec.state = 'fault';
         rec.error = e;
         counters.add_faults++;
         faultRow('registration', view, e);
         throw e;
      }
      rec.state = 'registered';
      counters.registered++;
   }

   // The replica of in_dom.enter. Ember calls it as state.enter(view).
   var REPLICA = function (view) {
      var rec = admit(view);
      if (rec === null) {
         counters.stock_path++;
         return STOCK_ENTER.call(this, view);
      }
      counters.enters++;
      // stock prefix: register a non-virtual view for event dispatch
      if (!view.isVirtual) {
         // addendum 2026-12-11 (V-1566): the stock assertion, its text followed by the two views it is about
         var held = VIEW.views[view.elementId];
         EMBER.assert("Attempted to register a view with an id already in use: " + view.elementId + (held ? ' (' + viewName(view) + ' over ' + viewName(held) + ')' : ''), !held);
         VIEW.views[view.elementId] = view;
      }
      guard(view, rec);
   };
   api.replica = REPLICA;
   // Read-only view of a view's record for the offline suite and the CEF cell (the owned callback is never exposed).
   api.inspect = function (view) {
      var rec = (view && typeof view === 'object') ? recordOf(view) : undefined;
      if (!rec) { return { state: rec === null ? 'foreign' : 'none' }; }
      var own = 0;
      try {
         var ls = EMBER.listenersFor(view, 'elementId:before');
         for (var i = 0; i < ls.length; i++) { if (ls[i][1] === rec.fn) { own++; } }
      } catch (e) { own = -1; }
      return { state: rec.state, enters: rec.enters, preexisting: rec.preexisting, own_listeners: own,
               error: rec.error ? errText(rec.error) : '' };
   };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function load(req, name) {
      try { return req(name); } catch (e) { return null; }
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var E = window.Ember;
      if (!E || !E.__loader || typeof E.__loader.require !== 'function') { return skip('Ember loader missing'); }
      var req = E.__loader.require;
      var mod = load(req, 'ember-views/views/states/in_dom');
      var S = mod && mod['default'];
      if (!S || typeof S !== 'object') { return skip('in_dom module default is not a state object'); }
      var en = dataSlot(S, 'enter');
      var ex = dataSlot(S, 'exit');
      if (!en || !ex) { return skip('in_dom enter/exit are not own data slots'); }
      if (en.value === REPLICA) { return skip('already applied (in_dom carries this replica)', 'installed'); }
      if (!matchesAny(PIN.enter, en.value)) { return skip('in_dom enter body differs: read ' + describeBody(en.value)); }
      if (!matchesAny(PIN.exit, ex.value)) { return skip('in_dom exit body differs: read ' + describeBody(ex.value)); }
      var vm = load(req, 'ember-views/views/view');
      var View = vm && vm['default'];
      var reg = View ? dataSlot(View, 'views') : null;
      if (!View || View !== E.View || !reg || !reg.value || typeof reg.value !== 'object') { return skip('Ember.View or its views registry missing'); }
      var em = load(req, 'ember-metal/error');
      var EErr = em && em['default'];
      if (typeof EErr !== 'function' || EErr !== E.Error) { return skip('EmberError missing'); }
      if (typeof E.assert !== 'function' || typeof E.listenersFor !== 'function') { return skip('Ember.assert/listenersFor missing'); }
      var om = load(req, 'ember-runtime/mixins/observable');
      var Obs = om && om['default'];
      var mixins = Obs ? dataSlot(Obs, 'mixins') : null;
      var props = (mixins && mixins.value && mixins.value.length === 1) ? dataSlot(mixins.value[0], 'properties') : null;
      var abo = (props && props.value) ? dataSlot(props.value, 'addBeforeObserver') : null;
      if (!abo || !matchesAny(PIN.observable, abo.value)) {
         return skip('Observable addBeforeObserver differs: read ' + describeBody(abo ? abo.value : undefined));
      }
      var mo = load(req, 'ember-metal/observer');
      if (!mo || !matchesAny(PIN.metal, mo.addBeforeObserver) || mo.addBeforeObserver !== E.addBeforeObserver) {
         return skip('metal addBeforeObserver differs: read ' + describeBody(mo ? mo.addBeforeObserver : undefined));
      }
      // the cloned state sets every view class calls (cloneStates merged enter/exit into each at module load)
      var owners = [['CoreView', E.CoreView], ['ContainerView', E.ContainerView], ['_HandlebarsBoundView', E._HandlebarsBoundView]];
      var targets = [S];
      var coreStates = null;
      for (var i = 0; i < owners.length; i++) {
         var C = owners[i][1];
         if (typeof C !== 'function' || typeof C.proto !== 'function') { return skip(owners[i][0] + ' class missing'); }
         var P = C.proto();
         if (chainValue(P, 'addBeforeObserver') !== abo.value) { return skip(owners[i][0] + ' does not inherit the Observable addBeforeObserver'); }
         var states = chainValue(P, '_states');
         var dom = (states && typeof states === 'object') ? dataSlot(states, 'inDOM') : null;
         var ie = (dom && dom.value) ? dataSlot(dom.value, 'enter') : null;
         var ix = (dom && dom.value) ? dataSlot(dom.value, 'exit') : null;
         if (!ie || !ix || ie.value !== en.value || ix.value !== ex.value || ie.writable !== true) {
            return skip(owners[i][0] + ' inDOM state is not the cloned in_dom enter/exit (enter ' + describeBody(ie ? ie.value : undefined) + ')');
         }
         if (i === 0) { coreStates = states; }
         if (targets.indexOf(dom.value) < 0) { targets.push(dom.value); }
      }
      if (typeof E.View.proto !== 'function' || chainValue(E.View.proto(), '_states') !== coreStates) { return skip('Ember.View does not use the CoreView state set'); }
      if (en.writable !== true) { return skip('in_dom enter slot is not writable'); }
      var done = [];
      EMBER = E; VIEW = View; EMBER_ERROR = EErr; STOCK_ENTER = en.value; ABO = abo.value;
      try {
         for (var t = 0; t < targets.length; t++) {
            targets[t].enter = REPLICA;
            if (targets[t].enter !== REPLICA) { throw new Error('assignment did not land on state set ' + t); }
            done.push(targets[t]);
         }
      } catch (e) {
         for (var r = 0; r < done.length; r++) { try { if (done[r].enter === REPLICA) { done[r].enter = en.value; } } catch (e2) {} }
         return skip('install fault, every state set restored: ' + errText(e), 'rolled_back');
      }
      api.stock_enter = en.value;
      counters.sets = targets.length;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (in_dom enter ' + api.signatureOf(en.value) + ' replaced by the owned-guard replica in '
         + targets.length + ' state sets: in_dom default, CoreView/View, ContainerView, _HandlebarsBoundView; exit '
         + api.signatureOf(ex.value) + ' kept; Observable addBeforeObserver ' + api.signatureOf(abo.value) + '; views that '
         + 'entered before this row keep their guards; default on since its fix/control cells (C720); kill switch '
         + 'mods.aoc.v678_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply --------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      var E = window.Ember;
      if (E && E.__loader && E.View && E.CoreView && E.ContainerView && E._HandlebarsBoundView) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('Ember views never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v678_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v678_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c1bb2009 */
