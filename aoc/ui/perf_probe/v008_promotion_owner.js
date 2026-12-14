(window._aocUiEntries = window._aocUiEntries || []).push('v008_promotion_owner');
// V-008 (P10, blue contract G1001): ACE's PromotionTree tracker projection gets one owner per view, installed under a
// readiness token so no ACE PromotionTree can exist before the owner does.
//
// Readiness: exactly one App.deferReadiness() while this manifest script evaluates (the loader's Promise.all still
// waits for this script's onload; the bridge already served the manifest RPC). Config answers and the loader drain are
// awaited with deadlines; on the pinned loader (app.js _loadModules) a count of 1 means only this token is left, so every
// manifest script, ACE promotion_tree.js included, has evaluated. Installation precedes the single advanceReadiness.
// Kill switch, master off, config failure, deadline, vanilla/unknown class, drift or an existing instance: nothing is
// installed and the token is released once; late callbacks are inert. Late injection (already ready), live root views
// or Ember/loader drift at evaluation: no token is taken. Gate mods.aoc.v008_fix (default on since its fix/control
// cells (C720); kill switch mods.aoc.v008_fix=false) under the master mods.aoc.patches_enabled; client-local, no save
// state, no multiplayer claim.
//
// Owner (ACE promotion_tree.js 2B87E927..., :22-90, :945-965): didInsertElement becomes a replica of ACE's body with ONE
// contiguous change -- the initial tracker RPC (:36-53) is the owned request that show() also uses. show, dismiss and
// destroy wrap ACE's own functions. Per view: display epoch, request id, active trace, visible/dead, one watchdog.
//   * dismiss/destroy invalidate first (epoch, pending request, watchdog) and retire the active trace, then run ACE's
//     body; every dismiss reaches ACE. ACE's show dismisses its own exclusive element (view.js:99-110): that internal
//     dismiss belongs to the show and keeps the projection.
//   * A stale, hidden or dead response is refused before any trace allocation. A current one allocates the DataTrace with
//     Object.create (pinned SimpleClass constructor), publishes it as the owner's trace and _playerInventoryTrace, then
//     runs the pinned init and registers progress, which may replay synchronously.
//   * progress writes inventory_data only for the same epoch, owner trace and a visible live view. The projection
//     tracking_data:{'*':{}} and the cached inventory_data are ACE's. Updates refused while hidden by hide() resync at show.
//   * The watchdog re-requests while no trace exists, at most 3 requests per epoch; a newer request makes the older answer
//     stale, so two retries never run concurrently.
//   * A trace whose destroy throws is reported and kept strongly as owned debt with a bounded retry schedule; it is never
//     recorded as released. ACE's teardown still owns the jobs/citizen traces and the modal stack.
// Vanilla (no ACE dismiss/show) is never touched. Errors raised by stock code propagate unchanged.
// Bounded receipt: one `V008 DELIVERED #1` row the first time a tracker answer for a dismissed or destroyed view is
// refused before allocation, or a dismiss < 250 ms after opening reaches ACE (the s4 patch suppressed it). Cell mode
// (window._aocV008.cell_active) never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v008_fix';
   var MARK = '_aocV008Owner';
   var CONFIG_DEADLINE_MS = 8000;
   var READY_DEADLINE_MS = 60000;
   var POLL_MS = 20;
   var WATCHDOG_MS = 3000;
   var MAX_REQUESTS = 3;
   var DEBT_RETRY_MS = [1000, 5000, 30000];
   var EARLY_MS = 250;
   var MAX_FAULT_ROWS = 5;
   var counters = { install_state: 'evaluating', installed: 0, token_taken: 0, token_released: 0, deferrals_at_eval: null,
                    deferrals_at_install: null, polls: 0, admitted: 0, refused: 0, inserts: 0, inserts_hidden: 0, shows: 0,
                    internal_dismisses: 0, dismisses: 0, early_dismisses: 0, closes: 0, requests: 0, responses: 0,
                    denied_stale: 0, denied_hidden: 0, denied_dead: 0, rpc_failures: 0, traces_created: 0,
                    traces_retired: 0, trace_failures: 0, construct_faults: 0, progress_faults: 0, progress_writes: 0,
                    progress_denied: 0, resyncs: 0, watchdog_arms: 0, watchdog_retries: 0, release_faults: 0, debts: 0,
                    debts_retired: 0, debts_exhausted: 0, delivered: 0, cell_delivered: 0 };
   var DEBTS = [];
   var api = window._aocV008 = { counters: counters, debts: DEBTS, cell_active: false, phase: 'evaluating' };
   var armed = false;
   var faultRows = 0;
   var debtTimer = null;
   var ACE_FN = null;   // ACE's own show/dismiss/destroy, captured at install
   var DT = null;       // the pinned StonehearthDataTrace constructor

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }
   function visibleNow(view) { return view.get('isVisible') !== false; }
   function now() { return Date.now(); }
   function receipt(kind, detail) {
      if (api.cell_active) { counters.cell_delivered++; return; }
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V008 DELIVERED #1 ' + kind + ' (' + detail + ')');
   }

   // ---- body guard (the v683 form: normalized text, FNV-1a 32 + length; Ember superWrapper outer AND inner body) ------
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
   // Ember 1.8.1 superWrapper: ember-1.8.1.min.js (the game) and ember-1.8.1.js. wrappedFunction alone is never admission.
   var EMBER_SUPERWRAPPERS = [{ fnv: '67af46d8', len: 196 }, { fnv: 'ee49ae14', len: 308 }];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         if (outer.length === EMBER_SUPERWRAPPERS[i].len && fnv1a(outer) === EMBER_SUPERWRAPPERS[i].fnv) { return true; }
      }
      return false;
   }
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
   }
   function signatureOf(fn) { var b = normBody(fn); return b === null ? null : fnv1a(b) + '/' + b.length; }
   function matches(pin, fn) { var b = normBody(fn); return b !== null && b.length === pin.len && fnv1a(b) === pin.fnv; }
   function matchesAny(pins, fn) { for (var i = 0; i < pins.length; i++) { if (matches(pins[i], fn)) { return true; } } return false; }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length;
      }
      var b = normBody(fn);
      return b === null ? 'unreadable' : fnv1a(b) + '/' + b.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)');
   }

   // ACE promotion_tree.js 2B87E927908A560A2F51D6AEAC678419B9355839B866408D5E99176E9AD1FC36
   var PIN_ACE = { didInsertElement: { fnv: 'f2cc603e', len: 717 },   // :22-56
                   dismiss: { fnv: '5b53f738', len: 319 },          // :64-80
                   show: { fnv: '6d913fcc', len: 194 },             // :82-90
                   destroy: { fnv: '42f9d289', len: 350 } };        // :945-965
   // ACE view.js 8BC9590A78003E3B... (App.View base methods)
   var PIN_VIEW = { destroy: { fnv: '61a33e1d', len: 644 },         // :17-46
                    didInsertElement: { fnv: '9603ddf0', len: 147 }, // :52-62
                    show: { fnv: 'fbf96bcc', len: 133 },            // :64-70
                    hide: { fnv: 'fef105ff', len: 99 } };           // :72-77
   // simple_class.js C9FF26F6... :50-54 (constructor), data_trace.js 37033E7D... :3-37, trace.js 3E574FDE... :43-46, :79-85
   var PIN_TRACE = { ctor: { fnv: 'd95ffc38', len: 148 }, init: { fnv: 'a99a93f5', len: 226 },
                     progress: { fnv: 'c735f43e', len: 58 }, fail: { fnv: '1664c7b1', len: 54 },
                     destroy: { fnv: '3ed9db53', len: 112 }, rt_destroy: { fnv: 'a8156dd0', len: 64 },
                     rt_destroy_all: { fnv: '86e1a2c0', len: 123 } };
   // Ember 1.8.1 readiness bodies (min, readable) and app.js 2BEFC530... _loadModules :43-71
   var PIN_READY = { deferReadiness: [{ fnv: 'bca1f9b2', len: 250 }, { fnv: '5891e4bf', len: 277 }],
                     advanceReadiness: [{ fnv: '360f421f', len: 199 }, { fnv: 'ed93d343', len: 232 }],
                     loadModules: [{ fnv: 'b57fe691', len: 790 }] };
   // Frozen pins of this module's replica and verbatim stock block (recomputed by the offline suite).
   var CANDIDATE = { fnv: '2128ba59', len: 371 };
   var STOCK_BLOCK = { fnv: 'f03cd0f9', len: 507 };

   // ---- owner records -----------------------------------------------------------------------------------------------
   function ownedRecord(view) {
      if (!view || !hasOwn(view, MARK)) { return null; }
      var rec = view[MARK];
      if (!rec || rec.aocV008 !== true) { return null; }
      return (rec.view === view || (rec.dead && rec.view === null)) ? rec : null;
   }
   // First insert of a view created after install. A view whose public trace field already carries a value or an
   // accessor keeps ACE's verbatim request.
   function admit(view) {
      if (!armed || dead(view) || !Object.isExtensible(view) || hasOwn(view, MARK)) { return null; }
      if (view._playerInventoryTrace) { return null; }
      var d = Object.getOwnPropertyDescriptor(view, '_playerInventoryTrace');
      if (d && !(hasOwn(d, 'value') && d.writable === true)) { return null; }
      var rec = { aocV008: true, view: view, epoch: 0, visible: false, dead: false, reqSeq: 0, pendingReq: 0, initialReq: 0,
                  attempts: 0, trace: null, traceEpoch: 0, missed: false, watchdog: null, inShow: 0, openedAt: 0 };
      view[MARK] = rec;
      counters.admitted++;
      return rec;
   }
   function bumpEpoch(rec) { rec.epoch++; rec.attempts = 0; }
   function clearWatchdog(rec) {
      if (rec.watchdog !== null) { clearTimeout(rec.watchdog); rec.watchdog = null; }
   }
   function armWatchdog(rec) {
      if (rec.watchdog !== null || rec.attempts >= MAX_REQUESTS) { return; }
      var epoch = rec.epoch;
      var h = null;
      h = setTimeout(function () { onWatchdog(rec, epoch, h); }, WATCHDOG_MS);
      rec.watchdog = h;
      counters.watchdog_arms++;
   }
   function onWatchdog(rec, epoch, h) {
      if (rec.watchdog !== h) { return; }
      rec.watchdog = null;
      if (rec.dead || rec.epoch !== epoch || !rec.visible || dead(rec.view) || !visibleNow(rec.view) || rec.trace !== null) { return; }
      counters.watchdog_retries++;
      requestTrace(rec, 'watchdog');
   }

   // ---- debts: a trace whose destroy threw stays referenced until a retry releases it ----------------------------------
   function faultRow(msg) {
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' ' + msg); }
   }
   function addDebt(t, where, e) {
      counters.release_faults++;
      DEBTS.push({ trace: t, where: where, attempts: 1, exhausted: false });
      counters.debts++;
      faultRow('release fault at ' + where + ' (trace kept as owned debt, bounded retry): ' + errText(e));
      scheduleDebtRetry();
   }
   function scheduleDebtRetry() {
      if (debtTimer !== null) { return; }
      var least = -1;
      for (var i = 0; i < DEBTS.length; i++) {
         if (!DEBTS[i].exhausted && (least < 0 || DEBTS[i].attempts < least)) { least = DEBTS[i].attempts; }
      }
      if (least < 0) { return; }
      debtTimer = setTimeout(retryDebts, DEBT_RETRY_MS[Math.min(least - 1, DEBT_RETRY_MS.length - 1)]);
   }
   function retryDebts() {
      debtTimer = null;
      for (var i = DEBTS.length - 1; i >= 0; i--) {
         var d = DEBTS[i];
         if (d.exhausted) { continue; }
         d.attempts++;
         try {
            d.trace.destroy();
            DEBTS.splice(i, 1);
            counters.debts_retired++;
            counters.traces_retired++;
         } catch (e) {
            if (d.attempts > DEBT_RETRY_MS.length) {
               d.exhausted = true;
               counters.debts_exhausted++;
               faultRow('release retries exhausted at ' + d.where + ' (trace stays referenced as unreleased debt): ' + errText(e));
            }
         }
      }
      scheduleDebtRetry();
   }

   // ---- the projection ------------------------------------------------------------------------------------------------
   function retireTrace(rec, t, where) {
      if (rec.trace === t) { rec.trace = null; }
      if (rec.view && rec.view._playerInventoryTrace === t) { rec.view._playerInventoryTrace = null; }
      try { t.destroy(); }
      catch (e) { addDebt(t, where, e); return false; }
      counters.traces_retired++;
      return true;
   }
   function requestTrace(rec, why) {
      var id = ++rec.reqSeq;
      var epoch = rec.epoch;
      rec.pendingReq = id;
      rec.attempts++;
      if (why === 'insert') { rec.initialReq = id; }
      counters.requests++;
      clearWatchdog(rec);
      armWatchdog(rec);
      radiant.call_obj('stonehearth.inventory', 'get_item_tracker_command', 'stonehearth:basic_inventory_tracker')
         .done(function (response) { onResponse(rec, id, epoch, response); })
         .fail(function (response) { onRpcFail(rec, id, epoch, response); });
   }
   function onRpcFail(rec, id, epoch, response) {
      counters.rpc_failures++;
      if (!rec.dead && id === rec.pendingReq && epoch === rec.epoch) { rec.pendingReq = 0; }
      console.error(response);
   }
   function onResponse(rec, id, epoch, response) {
      counters.responses++;
      var view = rec.view;
      var why = null;
      if (rec.dead || dead(view)) { why = 'dead'; }
      else if (id !== rec.pendingReq || epoch !== rec.epoch) { why = 'stale'; }
      else if (!rec.visible || !visibleNow(view)) { why = 'hidden'; rec.pendingReq = 0; }
      if (why !== null) {
         counters['denied_' + why]++;
         if (why === 'dead' || !rec.visible || !visibleNow(view)) {
            receipt('hidden_trace_prevented', 'a tracker answer for a ' + (why === 'dead' ? 'destroyed' : 'hidden') +
               ' PromotionTree was refused before allocation; ACE :45 would construct that trace');
         }
         return;
      }
      rec.pendingReq = 0;
      if (rec.trace !== null) { counters.denied_stale++; return; }
      createTrace(rec, epoch, response);
   }
   function publish(rec, t, epoch) {
      rec.trace = t;
      rec.traceEpoch = epoch;
      rec.missed = false;
      rec.view._playerInventoryTrace = t;
      counters.traces_created++;
   }
   function createTrace(rec, epoch, response) {
      var components = { tracking_data: { '*': {} } };
      var Ctor = window.StonehearthDataTrace;
      var t;
      if (Ctor === DT) {
         t = Object.create(DT.prototype);
         publish(rec, t, epoch);
         try { t.init(response.tracker, components); }
         catch (e) {
            counters.construct_faults++;
            retireTrace(rec, t, 'construct fault');
            armWatchdog(rec);
            throw e;
         }
      } else {
         // The global was replaced after install: construct as ACE does, still published before progress.
         t = new Ctor(response.tracker, components);
         publish(rec, t, epoch);
      }
      try { t.progress(function (r) { onProgress(rec, t, r); }); }
      catch (e2) { counters.progress_faults++; throw e2; }   // the trace stays owned and reachable for teardown
      if (rec.trace === t) { t.fail(function () { onTraceFail(rec, t); }); }
   }
   function onProgress(rec, t, r) {
      var view = rec.view;
      if (rec.dead || dead(view) || rec.trace !== t || rec.traceEpoch !== rec.epoch) { counters.progress_denied++; return; }
      if (!rec.visible || !visibleNow(view)) { counters.progress_denied++; rec.missed = true; return; }
      counters.progress_writes++;
      view.set('inventory_data', r.tracking_data);
   }
   function onTraceFail(rec, t) {
      if (rec.dead || rec.trace !== t) { return; }
      counters.trace_failures++;
      retireTrace(rec, t, 'trace failure');
      if (rec.visible && !dead(rec.view)) { armWatchdog(rec); }
   }

   // ---- lifecycle -------------------------------------------------------------------------------------------------------
   function ownerHide(rec, why) {
      bumpEpoch(rec);
      rec.visible = false;
      rec.pendingReq = 0;
      clearWatchdog(rec);
      if (rec.trace !== null) { retireTrace(rec, rec.trace, why); }
   }
   function closeOwner(rec) {
      ownerHide(rec, 'destroy');
      rec.dead = true;
      rec.view = null;
      counters.closes++;
   }
   function ownerShow(rec) {
      var view = rec.view;
      if (rec.dead || dead(view) || !visibleNow(view)) { return; }
      counters.shows++;
      if (!rec.visible) { rec.visible = true; bumpEpoch(rec); }
      rec.openedAt = now();
      if (rec.trace !== null && rec.missed) { counters.resyncs++; retireTrace(rec, rec.trace, 'resync'); }
      if (rec.trace === null && rec.pendingReq === 0) { requestTrace(rec, 'show'); }
   }
   // Called by the replica at the position of ACE's initial tracker RPC (:36-53).
   function ownerInsert(view) {
      var rec = ownedRecord(view);
      if (!rec) {
         rec = admit(view);
         if (!rec) { counters.refused++; return stockInitialRequest(view); }
      }
      counters.inserts++;
      if (rec.dead) { return; }
      if (!visibleNow(view)) {
         counters.inserts_hidden++;
         if (rec.visible) { ownerHide(rec, 'hidden insert'); }
         return;
      }
      if (!rec.visible) { rec.visible = true; bumpEpoch(rec); }
      rec.openedAt = now();
      if (rec.trace === null && rec.pendingReq === 0) { requestTrace(rec, 'insert'); }
   }

   // ACE promotion_tree.js:36-53, verbatim: the initial request of a view this module does not own.
   function stockInitialRequest(self) {
      radiant.call_obj('stonehearth.inventory', 'get_item_tracker_command', 'stonehearth:basic_inventory_tracker')
         .done(function(response) {
            var itemTraces = {
               "tracking_data": {
                  "*": {
                  }
               }
            };

            self._playerInventoryTrace = new StonehearthDataTrace(response.tracker, itemTraces)
               .progress(function (response) {
                  if (self.isDestroyed || self.isDestroying) return;
                  self.set('inventory_data', response.tracking_data);
               });
         })
         .fail(function(response) {
            console.error(response);
         });
   }

   // Replica of ACE didInsertElement (:22-56). ONE change: :36-53 -> ownerInsert(self). Installed through Ember.wrap with
   // App.View's didInsertElement as its _super, the method ACE's own superWrapper delegates to.
   var INSERT = function() {
      var self = this;

      this.$().draggable({ handle: '.title' });

      radiant.call('radiant:play_sound', {
         'track': 'stonehearth:sounds:ui:promotion_menu:scroll_open'
      });
      this._super();

      var self = this;

      self._addHandlers();

      // V-008: ACE's initial tracker RPC (:36-53) is the owned request shared with show (ownerInsert above).
      ownerInsert(self);

      self._getJobIndex();
   };

   var SHOW = function (citizen, job_index) {
      var rec = ownedRecord(this);
      if (!rec || rec.dead) { return ACE_FN.show.apply(this, arguments); }
      rec.inShow++;
      try { return ACE_FN.show.apply(this, arguments); }
      finally {
         rec.inShow--;
         if (rec.inShow === 0) { ownerShow(rec); }
      }
   };
   var DISMISS = function () {
      var rec = ownedRecord(this);
      if (rec && !rec.dead) {
         if (rec.inShow > 0) {
            counters.internal_dismisses++;
         } else {
            counters.dismisses++;
            if (rec.visible && visibleNow(this)) {
               var since = now() - rec.openedAt;
               if (since >= 0 && since < EARLY_MS) {
                  counters.early_dismisses++;
                  receipt('early_dismiss', 'a dismiss ' + since + ' ms after opening reached ACE dismiss; the s4 patch suppressed every dismiss under 250 ms');
               }
            }
            ownerHide(rec, 'dismiss');
         }
      }
      return ACE_FN.dismiss.apply(this, arguments);
   };
   var DESTROY = function () {
      var rec = ownedRecord(this);
      if (rec && !rec.dead) { closeOwner(rec); }
      return ACE_FN.destroy.apply(this, arguments);
   };

   api.signatureOf = signatureOf;
   api.replica = INSERT;
   api.stockBlock = stockInitialRequest;
   api.pins = { ace: PIN_ACE, view: PIN_VIEW, trace: PIN_TRACE, ready: PIN_READY, wrappers: EMBER_SUPERWRAPPERS,
                candidate: CANDIDATE, stock: STOCK_BLOCK };
   api.recordOf = function (view) { return ownedRecord(view); };
   api.isOwned = function (view) { var r = ownedRecord(view); return !!(r && !r.dead); };

   // ---- install (synchronous, at the boundary) ---------------------------------------------------------------------------
   function protoMethod(obj, name) {
      var o = Object.getPrototypeOf(obj);
      while (o && !hasOwn(o, name)) { o = Object.getPrototypeOf(o); }
      return o ? o[name] : undefined;
   }
   function instanceExists(C) {
      var reg = window.Ember && Ember.View && Ember.View.views;
      if (!reg) { return false; }
      for (var k in reg) { if (hasOwn(reg, k) && reg[k] instanceof C) { return true; } }
      return false;
   }
   function plainSlot(obj, name) {
      var d = Object.getOwnPropertyDescriptor(obj, name);
      return !!(d && hasOwn(d, 'value') && d.writable === true && typeof d.value === 'function');
   }
   // No mutation. Returns null or the reason; `state` names a vanilla class.
   function preflight(out) {
      var A = window.App;
      var C = A && A.StonehearthPromotionTree;
      if (!C) { return 'App.StonehearthPromotionTree absent at the boundary'; }
      if (typeof C.proto !== 'function') { return 'App.StonehearthPromotionTree is not an Ember class'; }
      if ((A.stonehearth && A.stonehearth.promotionTreeView) || instanceExists(C)) { return 'a PromotionTree instance exists (no retroactive ownership)'; }
      var P = C.proto();
      if (typeof P.dismiss !== 'function' || typeof P.show !== 'function') { out.state = 'vanilla'; return 'no ACE dismiss/show on the class -- vanilla lifecycle left untouched'; }
      var names = ['didInsertElement', 'dismiss', 'show', 'destroy'];
      for (var i = 0; i < names.length; i++) {
         if (!matches(PIN_ACE[names[i]], P[names[i]])) { return 'ACE ' + names[i] + ' body signature differs: read ' + describeBody(P[names[i]]); }
         if (!plainSlot(P, names[i])) { return 'the prototype slot ' + names[i] + ' is not a plain writable function'; }
      }
      if (!A.View || typeof A.View.proto !== 'function') { return 'App.View missing'; }
      var V = A.View.proto();
      var base = ['destroy', 'didInsertElement', 'show', 'hide'];
      for (var j = 0; j < base.length; j++) {
         if (!matches(PIN_VIEW[base[j]], V[base[j]])) { return 'App.View ' + base[j] + ' body signature differs: read ' + describeBody(V[base[j]]); }
      }
      var D = window.StonehearthDataTrace;
      if (typeof D !== 'function' || !D.prototype || D.prototype.constructor !== D) { return 'StonehearthDataTrace constructor/prototype unknown'; }
      if (!matches(PIN_TRACE.ctor, D) || !matches(PIN_TRACE.init, D.prototype.init) || !matches(PIN_TRACE.progress, D.prototype.progress) ||
          !matches(PIN_TRACE.fail, D.prototype.fail) || !matches(PIN_TRACE.destroy, D.prototype.destroy)) {
         return 'StonehearthDataTrace body signature differs: ctor ' + describeBody(D) + ' init ' + describeBody(D.prototype.init);
      }
      var R = window.RadiantTrace;
      if (typeof R !== 'function' || !matches(PIN_TRACE.rt_destroy, R.prototype.destroy) || !matches(PIN_TRACE.rt_destroy_all, R.prototype._destroyAllTraces)) {
         return 'RadiantTrace destroy bodies differ';
      }
      if (!window.Ember || typeof Ember.wrap !== 'function') { return 'Ember.wrap missing'; }
      var probe = Ember.wrap(function () { return this._super(); }, function () { return 1; });
      if (!isEmberSuperWrapper(probe) || typeof probe.wrappedFunction !== 'function') { return 'Ember.wrap produces an unknown wrapper'; }
      if (typeof radiant === 'undefined' || typeof radiant.call_obj !== 'function') { return 'radiant.call_obj missing'; }
      if (!matches(CANDIDATE, INSERT) || !matches(STOCK_BLOCK, stockInitialRequest)) {
         return 'own replica pin differs: read ' + signatureOf(INSERT) + ' / ' + signatureOf(stockInitialRequest);
      }
      out.C = C; out.P = P; out.base = V.didInsertElement; out.D = D;
      return null;
   }
   function installNow(pre) {
      var C = pre.C, P = pre.P;
      var keys = ['didInsertElement', 'show', 'dismiss', 'destroy'];
      var prev = { didInsertElement: P.didInsertElement, show: P.show, dismiss: P.dismiss, destroy: P.destroy };
      var next = { didInsertElement: Ember.wrap(INSERT, pre.base), show: SHOW, dismiss: DISMISS, destroy: DESTROY };
      ACE_FN = prev;
      DT = pre.D;
      try {
         for (var i = 0; i < keys.length; i++) { P[keys[i]] = next[keys[i]]; }
         var P2 = C.proto();
         for (var j = 0; j < keys.length; j++) { if (P2[keys[j]] !== next[keys[j]]) { throw new Error(keys[j] + ' assignment did not land'); } }
      } catch (e) {
         for (var k = 0; k < keys.length; k++) { try { if (P[keys[k]] === next[keys[k]]) { P[keys[k]] = prev[keys[k]]; } } catch (e2) {} }
         ACE_FN = null;
         DT = null;
         return 'install fault, prototype restored: ' + errText(e);
      }
      armed = true;
      return true;
   }

   // ---- readiness token, config and the boundary -----------------------------------------------------------------------
   var token = { held: false };
   var cfg = { state: 'pending', why: '', outstanding: 0, master: undefined, fix: undefined };
   var timers = { poll: null, config: null, ready: null };
   function setPhase(p, state) { api.phase = p; counters.install_state = state || p; }
   function clearTimers() {
      if (timers.poll !== null) { clearTimeout(timers.poll); timers.poll = null; }
      if (timers.config !== null) { clearTimeout(timers.config); timers.config = null; }
      if (timers.ready !== null) { clearTimeout(timers.ready); timers.ready = null; }
   }
   function releaseToken() {
      if (!token.held) { return; }
      token.held = false;
      counters.token_released = 1;
      try { window.App.advanceReadiness(); }
      catch (e) { jslog(TAG + ' readiness release threw: ' + errText(e)); }
   }
   function finish(state, row) {
      clearTimers();
      setPhase(state === 'installed' ? 'installed' : 'skipped', state);
      jslog(TAG + ' ' + row);
      releaseToken();
   }
   function skipNoToken(reason) {
      setPhase('skipped', 'missed');
      jslog(TAG + ' SKIPPED (' + reason + ')');
   }
   function step() {
      if (api.phase !== 'waiting') { return; }
      if (cfg.state === 'failed') { finish('skipped', 'SKIPPED (' + cfg.why + ' -- fail-closed)'); return; }
      if (cfg.state === 'answered') {
         if (cfg.master === false) { finish('skipped', 'SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         if (cfg.fix === false) { finish('skipped', 'SKIPPED (kill switch mods.aoc.v008_fix=false)'); return; }
      }
      var n = window.App._readinessDeferrals;
      if (!(n >= 1)) {
         // Our token was consumed by someone else: advancing again would drive the count below zero.
         token.held = false;
         clearTimers();
         setPhase('skipped', 'token_lost');
         jslog(TAG + ' SKIPPED (readiness count fell to ' + n + ' while the token was held; nothing installed, nothing advanced)');
         return;
      }
      if (cfg.state !== 'answered' || n !== 1) { return; }
      counters.deferrals_at_install = n;
      var pre = {};
      var why = preflight(pre);
      if (why !== null) { finish(pre.state || 'skipped', 'SKIPPED (' + why + ')'); return; }
      var res = installNow(pre);
      if (res !== true) { finish('rolled_back', 'SKIPPED (' + res + ')'); return; }
      counters.installed = 1;
      finish('installed', 'INSTALLED (readiness token taken at evaluation, deferrals ' + counters.deferrals_at_eval +
         ', installed with only the token left; ACE didInsertElement ' + PIN_ACE.didInsertElement.fnv + '/' + PIN_ACE.didInsertElement.len +
         ' -> replica ' + CANDIDATE.fnv + '/' + CANDIDATE.len + ' with the initial tracker RPC owned per view, show/dismiss/destroy owned;' +
         ' default on since its fix/control cells (C720); kill switch mods.aoc.v008_fix=false)');
   }
   function pollTick() {
      timers.poll = null;
      if (api.phase !== 'waiting') { return; }
      counters.polls++;
      step();
      if (api.phase === 'waiting') { timers.poll = setTimeout(pollTick, POLL_MS); }
   }
   function cfgFail(why) {
      if (cfg.state !== 'pending') { return; }
      cfg.state = 'failed';
      cfg.why = why;
      step();
   }
   function ask(key, slot) {
      var d;
      try { d = (window._aocConfig || radiant).call('radiant:get_config', key); } catch (e) { cfgFail('get_config threw: ' + errText(e)); return; }
      if (!d || typeof d.done !== 'function' || typeof d.fail !== 'function') { cfgFail('get_config returned no deferred'); return; }
      d.done(function (o) {
         if (api.phase !== 'waiting' || cfg.state !== 'pending') { return; }
         cfg[slot] = o ? o[key] : undefined;
         cfg.outstanding--;
         if (cfg.outstanding === 0) {
            cfg.state = 'answered';
            if (timers.config !== null) { clearTimeout(timers.config); timers.config = null; }
         }
         step();
      }).fail(function () {
         if (api.phase !== 'waiting') { return; }
         cfgFail('get_config rejected for ' + key);
      });
   }
   function evaluate() {
      var A = window.App;
      if (!A || typeof A.deferReadiness !== 'function' || typeof A.advanceReadiness !== 'function') {
         skipNoToken('MISSED_BOUNDARY: App readiness API missing at evaluation');
         return;
      }
      var n = A._readinessDeferrals;
      counters.deferrals_at_eval = n;
      if (typeof n !== 'number' || !(n > 0)) { skipNoToken('MISSED_BOUNDARY: late script injection, the app is already ready (deferrals=' + n + ')'); return; }
      if (A.gameView || A.shellView) { skipNoToken('MISSED_BOUNDARY: live root views exist at evaluation'); return; }
      if (A.stonehearth && A.stonehearth.promotionTreeView) { skipNoToken('MISSED_BOUNDARY: a PromotionTree instance exists at evaluation'); return; }
      if (hasOwn(A, 'deferReadiness') || !matchesAny(PIN_READY.deferReadiness, A.deferReadiness) ||
          !matchesAny(PIN_READY.advanceReadiness, protoMethod(A, 'advanceReadiness')) || !matchesAny(PIN_READY.loadModules, A._loadModules)) {
         skipNoToken('Ember readiness or app.js _loadModules body differs; no token taken');
         return;
      }
      try { A.deferReadiness(); }
      catch (e) { skipNoToken('deferReadiness threw: ' + errText(e)); return; }
      if (A._readinessDeferrals !== n + 1) {
         skipNoToken('deferReadiness did not add exactly one deferral (' + n + ' -> ' + A._readinessDeferrals + '); nothing advanced');
         return;
      }
      token.held = true;
      counters.token_taken = 1;
      setPhase('waiting');
      timers.ready = setTimeout(function () {
         timers.ready = null;
         if (api.phase !== 'waiting') { return; }
         finish('timeout', 'SKIPPED (loader deferrals did not drain within ' + READY_DEADLINE_MS + ' ms, deferrals=' +
            window.App._readinessDeferrals + ', config ' + cfg.state + ' -- stock)');
      }, READY_DEADLINE_MS);
      timers.config = setTimeout(function () {
         timers.config = null;
         if (api.phase === 'waiting' && cfg.state === 'pending') { cfgFail('no config answer within ' + CONFIG_DEADLINE_MS + ' ms'); }
      }, CONFIG_DEADLINE_MS);
      // both answers are outstanding before the first RPC, so a synchronous reply cannot settle the pair early
      cfg.outstanding = 2;
      ask('mods.aoc.patches_enabled', 'master');
      if (api.phase === 'waiting' && cfg.state === 'pending') { ask('mods.aoc.v008_fix', 'fix'); }
      if (api.phase === 'waiting') { timers.poll = setTimeout(pollTick, POLL_MS); }
   }
   evaluate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dbc7db73 */
