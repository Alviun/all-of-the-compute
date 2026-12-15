(window._aocUiEntries = window._aocUiEntries || []).push('citizens_mood_broker');
// Serve citizen mood data from the parent population projection instead of a
// permanent trace per row. Cutover waits for fresh, expanded data and migrates
// completed row traces atomically. Rows with pending or failed requests remain
// on the stock path, so each row always has a single owner. ES5 for the embedded
// browser; defer bridge work until document.ready.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH z24_citizens_mood_broker';

   var effectiveMode = null;        // null -> 'off' | 'shadow' | 'broker'
   var moodRpcDelayMs = 0;          // Test-only mood RPC delay.
   // Test-only fault injection, disabled by default.
   var testFaultDestroy = false;    // Force trace destruction to throw.
   var testFaultPush = false;       // Force one row push to throw.
   var testMoodRpcReject = false;   // Permanently reject the mood RPC.
   var testViewHideMs = 0;          // Hide the Citizens view temporarily.
   var testViewHideArmed = 0;
   var testShapeMismatch = false;   // Force preflight failure.
   var cfgPatches = null;
   var cfgBroker = null;
   var cfgShadow = null;
   var domReady = false;
   var pendingLogs = [];
   var mismatchLogged = 0;
   var brokerCutover = false;       // First expanded payload has arrived.
   var lateTimer = null;            // Owned late-migration timer.
   var attachTimer = null;          // Owned slow attach timer.
   var moodSweepTimer = null;       // Owned deep-mutation mood sweep.

   var C = {
      view_found: 0,
      pop_responses: 0,
      hook_fired: 0,
      predecision_rpc: 0,
      migrated_trace: 0,
      pending_fallback: 0,
      late_migrated: 0,
      direct_broker: 0,
      broker_fed_new: 0,
      fallback_new: 0,
      push_set: 0,
      push_skipped: 0,
      post_cutover_rpc: 0,      // Must remain zero.
      shadow_checks: 0,
      shadow_match: 0,
      shadow_mismatch: 0,
      rev_checks: 0,
      rev_skew: 0,
      rev_match: 0,
      rev_mismatch: 0,          // Must remain zero.
      migrate_err: 0,
      hook_err: 0,
      push_err: 0,
      late_deadline_rows: 0
   };
   var lastLogged = '';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      if (!domReady) { pendingLogs.push(msg); return; }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function getCitizensView() {
      // Exercise the slow attach path by hiding the view temporarily.
      if (testViewHideMs > 0 && (Date.now() - testViewHideArmed) < testViewHideMs) {
         return null;
      }
      // ACE stores the view in _citizensManager (stonehearth_client.js:985-990).
      try {
         var tv = App.stonehearthClient && App.stonehearthClient._citizensManager;
         if (tv && !tv.isDestroying && !tv.isDestroyed) { return tv; }
      } catch (e) {}
      return null;
   }

   function freshCitizens(tv) {
      var model = tv._model || (tv.get && tv.get('model'));
      return model && model.citizens;
   }

   function buffExpanded(buff) {
      return !!(buff && (buff.icon !== undefined || buff.display_name !== undefined));
   }

   function sameMood(a, b) {
      if (!a || !b) { return false; }
      if (a.mood !== b.mood) { return false; }
      var pb = a.current_mood_buff;
      var mb = b.current_mood_buff;
      if (!pb && !mb) { return true; }
      if (!pb || !mb) { return false; }
      return pb.icon === mb.icon &&
             pb.display_name === mb.display_name &&
             pb.description === mb.description;
   }

   function parentHappinessFor(tv, row) {
      var citizens = freshCitizens(tv);
      if (!citizens) { return null; }
      var entry = citizens[row.get('citizenId')];
      return (entry && entry['stonehearth:happiness']) || null;
   }

   function mutateProjection() {
      var proto = App.StonehearthCitizensView.proto();
      var comps = proto.components;
      var star = comps && comps.citizens && comps.citizens['*'];
      var happ = star && star['stonehearth:happiness'];
      if (!happ || typeof happ !== 'object' || Object.keys(happ).length !== 0) {
      jslog(TAG + ' PROJECTION SKIPPED (unsupported citizens.js shape)');
         return false;
      }
      star['stonehearth:happiness'] = { 'current_mood_buff': {} };
      return true;
   }

   // Row migration.
   function migrateRow(tv, row, parentH) {
      if (row._spOwner) { return; }   // Ownership is already settled.
      var uri = null;
      try {
         var m = row.get('model');
         uri = m && m.__self;
      } catch (e) {}
      if (row._moodTrace) {
         // Commit broker ownership only after the stock trace is destroyed;
         // otherwise both pipelines could remain active.
         var destroyed = false;
         try {
            if (testFaultDestroy) { throw new Error('TEST fault_destroy'); }
            row._moodTrace.destroy();
            destroyed = true;
         } catch (e2) { C.migrate_err++; }
         if (!destroyed) {
            row._spOwner = 'fallback';
            C.pending_fallback++;
            return;
         }
         row._moodTrace = null;
         row._spOwner = 'broker';
         if (uri) { row._uri = uri; }
         if (parentH) { row.set('moodData', parentH); }
         C.migrated_trace++;
      } else if (row._uri) {
         // Let an in-flight request create its single stock pipeline.
         row._spOwner = 'fallback';
         C.pending_fallback++;
      } else {
         row._spOwner = 'broker';
         if (uri) { row._uri = uri; }
         if (parentH) { row.set('moodData', parentH); }
         C.direct_broker++;
      }
   }

   // Reclaim fallback rows after their stock trace appears. The queue owns one
   // timer and has a deadline; unanswered requests remain stock-owned.
   function startLateMigration(tv) {
      var ticks = 0;
      var MAX_TICKS = 60;   // Two-minute upper bound for a normally fast RPC.
      if (lateTimer) { clearInterval(lateTimer); }
      lateTimer = setInterval(function () {
         ticks++;
         var tv2 = getCitizensView();
         if (!tv2 || !tv2._containerView) {
            if (ticks >= MAX_TICKS) { clearInterval(lateTimer); lateTimer = null; }
            return;
         }
         var remaining = 0;
         tv2._containerView.forEach(function (row) {
            if (!row || row.isDestroying || row.isDestroyed) { return; }
            if (row._spOwner !== 'fallback') { return; }
            // A fail-open row remains permanently stock-owned.
            if (row._spFailOpen) { return; }
            if (row._moodTrace) {
               // Destroy, transfer ownership, and feed data in the same turn.
               var destroyed = false;
               try {
                  if (testFaultDestroy) { throw new Error('TEST fault_destroy'); }
                  row._moodTrace.destroy();
                  destroyed = true;
               } catch (e) { C.migrate_err++; }
               if (!destroyed) {
                  remaining++;
                  return;
               }
               row._moodTrace = null;
               row._spOwner = 'broker';
               var parentH = parentHappinessFor(tv2, row);
               if (parentH && buffExpanded(parentH.current_mood_buff)) {
                  row.set('moodData', parentH);
               }
               C.late_migrated++;
            } else {
               remaining++;   // Never infer success before the trace appears.
            }
         });
         if (remaining === 0) {
            clearInterval(lateTimer);
            lateTimer = null;
            return;
         }
         if (ticks >= MAX_TICKS) {
            C.late_deadline_rows = remaining;
            jslog(TAG + ' LATE-MIGRATION DEADLINE: rows_remaining=' + remaining + '; using stock pipeline');
            clearInterval(lateTimer);
            lateTimer = null;
         }
      }, 2000);
   }

   // Push sweep over broker-owned rows: compare each row's moodData with
   // the parent projection and set only on a real difference. Shared by
   // the model observer AND the owned mood-sweep poll below.
   function pushSweep(tv) {
      var citizens = freshCitizens(tv);
      if (!citizens || !tv._containerView) { return; }
      if (!brokerCutover) { return; }   // The cutover poll owns cutover.
      // Isolate row failures so one bad consumer cannot stop the sweep.
      tv._containerView.forEach(function (row) {
               try {
                  if (!row || !row.get || row.isDestroying || row.isDestroyed) { return; }
                  if (row._spOwner !== 'broker') { return; }
                  if (testFaultPush && !row._spTestFaulted) {
                     row._spTestFaulted = true;   // Once per row.
                     throw new Error('TEST fault_push');
                  }
                  var parentH = parentHappinessFor(tv, row);
                  if (parentH && buffExpanded(parentH.current_mood_buff)) {
                     if (sameMood(row.get('moodData'), parentH)) {
                        C.push_skipped++;
                     } else {
                        C.push_set++;
                        row.set('moodData', parentH);
                     }
                  }
               } catch (eRow) {
                  C.push_err++;
                  try {
                     // A migrated row has no stock trace. Clear its URI and
                     // actively rerun ACE update so the stock pipeline reopens.
                     // The fail-open flag prevents future broker reclamation.
                     row._spOwner = 'fallback';
                     row._spFailOpen = true;
                     row._uri = null;
                     // Mood changes do not rerun existing row updates, so
                     // rearm explicitly on the next turn after state commits.
                     setTimeout(function () {
                        try {
                           if (row && !row.isDestroying && !row.isDestroyed &&
                               row._spFailOpen && typeof row._update === 'function') {
                              row._update();
                           }
                        } catch (eU) {}
                     }, 0);
                  } catch (eO) {}
                  if (C.push_err <= 3) {
                     jslog(TAG + ' PUSH ERROR (row will return to stock on its next update): ' + (eRow && eRow.message ? eRow.message : eRow));
                  }
               }
            });
   }

   // Use an instance observer because Ember binds declared observers at creation.
   function installBrokerParentHook(tv) {
      var handler = function () {
         try {
            C.hook_fired++;
            if (C.hook_fired <= 3) {
               var citizens0 = freshCitizens(tv);
               var exp = 'no-data';
               if (citizens0) {
                  exp = 'unexpanded';
                  for (var id in citizens0) {
                     if (citizens0.hasOwnProperty(id) && id !== 'size') {
                        var h0 = citizens0[id] && citizens0[id]['stonehearth:happiness'];
                        if (h0 && buffExpanded(h0.current_mood_buff)) { exp = 'expanded'; break; }
                     }
                  }
               }
               jslog(TAG + ' HOOK FIRED #' + C.hook_fired + ' data=' + exp + ' container=' + (tv._containerView ? 'yes' : 'no'));
            }
            pushSweep(tv);
         } catch (e) {
            // Surface hook failures without breaking the view.
            C.hook_err++;
            if (C.hook_err <= 3) {
               jslog(TAG + ' PARENT-HOOK ERROR: ' + (e && e.message ? e.message : e));
            }
         }
      };
      tv.addObserver('model.citizens', tv, handler);
      // Expose one synthetic sweep only for fault tests in static worlds.
      if (testFaultPush) { tv._spTestHook = handler; }

      // Field regression 2026-08-24 (Alviun): a single citizen's mood
      // change mutates the shared projection DEEPLY without replacing
      // model.citizens, so the observer never fires and broker rows
      // freeze on their cutover mood (list said Merry, sheet said
      // Content, reopening did not fix it). Stock's per-row traces
      // caught those updates -- the broker must sweep on its own clock:
      // an owned 5 s poll running the same sameMood-guarded pushSweep
      // (diff-only sets keep it near-free for a normal town). Stops on
      // root teardown together with the view.
      if (moodSweepTimer) { clearInterval(moodSweepTimer); }
      moodSweepTimer = setInterval(function () {
         try {
            if (typeof App === 'undefined' || !App.stonehearthClient) {
               clearInterval(moodSweepTimer);
               moodSweepTimer = null;
               return;
            }
            var tv2 = getCitizensView();
            if (tv2) { pushSweep(tv2); }
         } catch (eS) {
            C.hook_err++;
         }
      }, 5000);
   }

   // Do not trigger cutover from the visibility-gated `model` property. The
   // first empty trace push can consume that gate while `_model` still receives
   // the fresh expanded payload. Poll `_model` for cutover; use the observer
   // only for later visibility-aware pushes.
   function startCutoverPoll(tv) {
      var pollTries = 0;
      var timer = setInterval(function () {
         try {
            pollTries++;
            if (brokerCutover || pollTries > 120) {   // About one minute.
               clearInterval(timer);
               if (!brokerCutover) {
                  jslog(TAG + ' BROKER: expanded parent data did not arrive; rows remain on stock');
               }
               return;
            }
            var citizens = freshCitizens(tv);
            if (!citizens || !tv._containerView) { return; }
            var expanded = false;
            for (var id in citizens) {
               if (citizens.hasOwnProperty(id) && id !== 'size') {
                  var h = citizens[id] && citizens[id]['stonehearth:happiness'];
                  if (h && buffExpanded(h.current_mood_buff)) { expanded = true; break; }
               }
            }
            if (!expanded) { return; }
            brokerCutover = true;
            clearInterval(timer);
            tv._containerView.forEach(function (row) {
               if (!row || row.isDestroying || row.isDestroyed) { return; }
               var parentH = parentHappinessFor(tv, row);
               migrateRow(tv, row, (parentH && buffExpanded(parentH.current_mood_buff)) ? parentH : null);
            });
            C.predecision_rpc = C.migrated_trace + C.pending_fallback;
            jslog(TAG + ' BROKER CUTOVER: migrated=' + C.migrated_trace +
               ' fallback=' + C.pending_fallback + ' direct=' + C.direct_broker);
            startLateMigration(tv);
            // Fault tests may request one synthetic post-cutover sweep.
            if (testFaultPush && tv._spTestHook) {
               jslog(TAG + ' TEST: synthetic hook sweep armed (2 s)');
               setTimeout(function () {
                  try { tv._spTestHook(); } catch (eT) {}
               }, 2000);
            }
         } catch (e) {
            C.migrate_err++;
            jslog(TAG + ' CUTOVER POLL ERROR: ' + (e && e.message ? e.message : e));
         }
      }, 500);
   }

   // The reopened method affects rows created after the config decision.
   function installBrokerRowWrapper() {
      var rowProto = App.StonehearthCitizenTasksRowView.proto();
      if (typeof rowProto._update !== 'function' ||
          rowProto._update.toString().indexOf('get_mood_datastore') < 0) {
         jslog(TAG + ' ROW WRAPPER SKIPPED (signature mismatch)');
         return false;
      }
      App.StonehearthCitizenTasksRowView.reopen({
         _update: function () {
            var self = this;
            if (effectiveMode === 'broker') {
               // A failed broker row is permanently returned to stock.
               if (self._spFailOpen) {
                  if (!self._spRearmLogged) {
                     self._spRearmLogged = true;
                     C.post_cutover_rpc++;   // Record the stock RPC that follows.
                     jslog(TAG + ' FAIL-OPEN REARM: row returned to the stock pipeline');
                  }
                  return this._super();
               }
               var citizenData = self.get('model');
               if (self.$() && citizenData) {
                  var uri = citizenData.__self;
                  if (uri && uri !== self._uri) {
                     var tv = getCitizensView();
                     var parentH = tv && parentHappinessFor(tv, self);
                     if (parentH && buffExpanded(parentH.current_mood_buff)) {
                        // Pre-seed before super so only the mood RPC is skipped.
                        self._uri = uri;
                        self._spOwner = 'broker';
                        self.set('moodData', parentH);
                        C.broker_fed_new++;
                     } else {
                        // Mark fallback before super so later pushes skip it.
                        self._spOwner = 'fallback';
                        C.fallback_new++;
                        if (brokerCutover) { C.post_cutover_rpc++; }
                     }
                  }
               }
            }
            return this._super();
         }.observes('model')
      });
      App.StonehearthCitizenTasksRowView.proto();
      return true;
   }

   // Optional shadow diagnostics for rows created after installation.
   function installShadow() {
      if (!mutateProjection()) { return; }
      App.StonehearthCitizenTasksRowView.reopen({
         _spMoodShadow: function () {
            var self = this;
            var md = self.get('moodData');
            if (!md) { return; }
            C.shadow_checks++;
            var tv = getCitizensView();
            var parentH = tv && parentHappinessFor(tv, self);
            if (!parentH || parentH.mood === undefined) { return; }
            if (typeof md.sperf_mood_rev === 'number' && typeof parentH.sperf_mood_rev === 'number') {
               C.rev_checks++;
               if (md.sperf_mood_rev !== parentH.sperf_mood_rev) {
                  C.rev_skew++;
               } else if (sameMood(parentH, md)) {
                  C.rev_match++;
               } else {
                  C.rev_mismatch++;
                  if (mismatchLogged < 5) {
                     mismatchLogged++;
                     jslog(TAG + ' REV MISMATCH rev=' + md.sperf_mood_rev + ' mood=' + md.mood + ' parent_mood=' + parentH.mood);
                  }
               }
            }
            if (sameMood(parentH, md)) { C.shadow_match++; } else { C.shadow_mismatch++; }
         }.observes('moodData')
      });
      App.StonehearthCitizenTasksRowView.proto();
      jslog(TAG + ' SHADOW DIAGNOSTICS INSTALLED (new rows only)');
   }

   // Validate the row method before mutating the parent projection so a failed
   // install leaves stock behavior untouched.
   function rowWrapperShapeOk() {
      if (testShapeMismatch) {
         jslog(TAG + ' TEST: forced shape mismatch (fixture 5)');
         return false;
      }
      try {
         var rowProto = App.StonehearthCitizenTasksRowView.proto();
         return typeof rowProto._update === 'function' &&
            rowProto._update.toString().indexOf('get_mood_datastore') >= 0;
      } catch (e) { return false; }
   }

   var findTries = 0;
   function activateBroker() {
      if (!rowWrapperShapeOk()) {
         effectiveMode = 'off';
         // V-063 replaces the row's _update and fills the projection on purpose (v063_full_row.js install); when it owns
         // the rows this broker is its reserve, not a failed install (Codex G-1477: two false warnings per session)
         var v063 = window._aocV063, owned = false;
         try { owned = !!(v063 && typeof v063.ownsRows === 'function' && v063.ownsRows()); } catch (eo) { owned = false; }
         if (owned) {
            jslog(TAG + ' STANDBY (V-063 owns the Citizens rows and their mood; this broker is its reserve)');
            return;
         }
         jslog(TAG + ' BROKER DISABLED (row-wrapper preflight failed; projection unchanged)');
         // Verify that preflight failure left the projection untouched.
         try {
            var proto5 = App.StonehearthCitizensView.proto();
            var happ5 = proto5.components && proto5.components.citizens &&
               proto5.components.citizens['*'] &&
               proto5.components.citizens['*']['stonehearth:happiness'];
            var untouched = happ5 && typeof happ5 === 'object' && Object.keys(happ5).length === 0;
            jslog(TAG + ' PREFLIGHT CHECK: stock projection ' + (untouched ? 'unchanged' : 'modified unexpectedly'));
         } catch (e5) {}
         return;
      }
      if (!mutateProjection()) {
         effectiveMode = 'off';
         jslog(TAG + ' BROKER DISABLED (projection unavailable)');
         return;
      }
      if (!installBrokerRowWrapper()) {
         effectiveMode = 'off';
         return;
      }
      (function findView() {
         var tv = getCitizensView();
         if (!tv) {
            findTries++;
            if (findTries < 300) { setTimeout(findView, 200); }
            else if (!attachTimer) {
               // The row wrapper alone cannot deliver later mood changes. Keep
               // a bounded slow poll until the parent view can be attached.
               jslog(TAG + ' BROKER: Citizens view unavailable after 60 s; switching to 5 s polling');
               var attachPolls = 0;
               attachTimer = setInterval(function () {
                  attachPolls++;
                  // Stop polling after root teardown or one hour without a view.
                  if (typeof App === 'undefined' || !App.stonehearthClient || attachPolls > 720) {
                     clearInterval(attachTimer);
                     attachTimer = null;
                     jslog(TAG + ' BROKER: attach polling stopped (' + (attachPolls > 720 ? 'view unavailable for 1 h' : 'root teardown') + ')');
                     return;
                  }
                  var tvLate = getCitizensView();
                  if (tvLate) {
                     clearInterval(attachTimer);
                     attachTimer = null;
                     jslog(TAG + ' BROKER: Citizens view appeared; resuming attachment');
                     findView();
                  }
               }, 5000);
            }
            return;
         }
         if (attachTimer) { clearInterval(attachTimer); attachTimer = null; }
         C.view_found++;
         // Log each asynchronous activation stage; failures here are otherwise silent.
         try {
            jslog(TAG + ' BROKER: view found, uri=' + JSON.stringify(tv.get('uri')) +
               ' containerView=' + (tv._containerView ? 'yes' : 'no') +
               ' addObserver=' + (typeof tv.addObserver));
            installBrokerParentHook(tv);
            startCutoverPoll(tv);
            jslog(TAG + ' BROKER: parent hook and cutover poll installed');
            var u = tv.get('uri');
            if (u) {
               tv._spHadFirstModelUpdate = false;   // New trace, new initial payload.
               tv.set('uri', null);
               tv.set('uri', u);
               C.pop_responses++;
               jslog(TAG + ' BROKER: URI refresh complete');
               // Distinguish missing trace data from a silent observer.
               setTimeout(function () {
                  if (!window._sperfTelemetryOn) { return; }
                  try {
                     var m = tv._model;
                     var cz = m && m.citizens;
                     var state = 'no-model';
                     if (cz) {
                        state = 'unexpanded';
                        for (var id in cz) {
                           if (cz.hasOwnProperty(id) && id !== 'size') {
                              var h = cz[id] && cz[id]['stonehearth:happiness'];
                              if (h && buffExpanded(h.current_mood_buff)) { state = 'expanded'; break; }
                           }
                        }
                     }
                     jslog(TAG + ' 15s-PROBE: _model=' + state + ' hook_fired=' + C.hook_fired +
                         ' modelProp=' + (tv.get('model') ? 'set' : 'null'));
                  } catch (e) {
                     jslog(TAG + ' 15s-PROBE ERROR: ' + (e && e.message ? e.message : e));
                  }
               }, 15000);
            } else {
               jslog(TAG + ' BROKER: URI unavailable; waiting for the population response');
            }
         } catch (e) {
            C.migrate_err++;
            jslog(TAG + ' BROKER ACTIVATION ERROR: ' + (e && e.message ? e.message : e));
         }
      })();
   }

   function decideMode() {
      if (effectiveMode !== null) { return; }
      if (cfgPatches === null || cfgBroker === null || cfgShadow === null) { return; }
      effectiveMode = (cfgPatches === false) ? 'off'
         : (cfgBroker ? 'broker' : (cfgShadow ? 'shadow' : 'off'));
      // Timestamp the mode decision for join-order tests.
      jslog(TAG + ' MODE=' + effectiveMode + ' @' + Date.now());
      if (effectiveMode === 'broker') {
         activateBroker();
      } else if (effectiveMode === 'shadow') {
         installShadow();
      }
      // Off mode installs nothing and remains a true pass-through.
   }

   function wrapMoodRpc() {
      if (typeof radiant === 'undefined' || typeof radiant.call !== 'function' || radiant._sperf_z24_rpc) {
         setTimeout(wrapMoodRpc, 100);
         return;
      }
      var oldCall = radiant.call;
      radiant._sperf_z24_rpc = true;
      radiant.call = function () {
         var ret = oldCall.apply(this, arguments);
         // Permanent rejection verifies that fallback polling reaches its deadline.
         if (testMoodRpcReject && arguments[0] === 'stonehearth:get_mood_datastore' &&
             ret && typeof ret.done === 'function' && typeof $ !== 'undefined' && $.Deferred) {
            var rejProxy = $.Deferred();
            setTimeout(function () {
               jslog(TAG + ' TEST: mood RPC rejected (fixture 3)');
               rejProxy.rejectWith(this, [{ error: 'TEST moodrpc_reject' }]);
            }, 50);
            return rejProxy;
         }
         if (moodRpcDelayMs > 0 && arguments[0] === 'stonehearth:get_mood_datastore' &&
             ret && typeof ret.done === 'function' && typeof $ !== 'undefined' && $.Deferred) {
            var proxy = $.Deferred();
            ret.done(function () {
               var args = arguments;
               jslog(TAG + ' TEST: mood RPC response delayed by ' + moodRpcDelayMs + ' ms');
               setTimeout(function () { proxy.resolveWith(this, args); }, moodRpcDelayMs);
            });
            if (typeof ret.fail === 'function') {
               ret.fail(function () { proxy.rejectWith(this, arguments); });
            }
            return proxy.promise();
         }
         return ret;
      };
   }

   $(document).ready(function () {
      domReady = true;
      var logs = pendingLogs;
      pendingLogs = [];
      for (var i = 0; i < logs.length; i++) {
         try { radiant.call('radiant:browser_log', logs[i]); } catch (e) {}
      }
      function issueRealConfigCalls() {
          // A failed configuration request leaves the broker on the stock path.
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) { cfgPatches = (o['mods.aoc.patches_enabled'] !== false); decideMode(); })
            .fail(function () { cfgPatches = false; decideMode(); });
         // Enabled by default; an explicit false disables the broker.
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v36_mood_broker')
            .done(function (o) { cfgBroker = (o['mods.aoc.v36_mood_broker'] !== false); decideMode(); })
            .fail(function () { cfgBroker = false; decideMode(); });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_shadow_diag')
            .done(function (o) { cfgShadow = (o['mods.aoc.z24_shadow_diag'] === true); decideMode(); })
            .fail(function () { cfgShadow = false; decideMode(); });
      }
      (function configGate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(configGate, 500);
            return;
         }
         // Read test-only delay and fault-injection settings first.
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_moodrpc_delay_ms')
            .done(function (o) {
               var d2 = o['mods.aoc.z24_test_moodrpc_delay_ms'];
               if (typeof d2 === 'number' && d2 > 0) {
                  moodRpcDelayMs = d2;
                  wrapMoodRpc();
                  jslog(TAG + ' TEST: mood RPC delay armed (' + d2 + ' ms)');
               }
            });
         // Remaining test-only fault switches.
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_fault_destroy')
            .done(function (o) {
               if (o['mods.aoc.z24_test_fault_destroy'] === true) {
                  testFaultDestroy = true;
                   jslog(TAG + ' TEST: fault_destroy armed (trace destruction throws)');
               }
            });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_fault_push')
            .done(function (o) {
               if (o['mods.aoc.z24_test_fault_push'] === true) {
                  testFaultPush = true;
                   jslog(TAG + ' TEST: fault_push armed (one push per row throws)');
               }
            });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_moodrpc_reject')
            .done(function (o) {
               if (o['mods.aoc.z24_test_moodrpc_reject'] === true) {
                  testMoodRpcReject = true;
                  wrapMoodRpc();
                   jslog(TAG + ' TEST: moodrpc_reject armed (permanent rejection)');
               }
            });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_view_hide_ms')
            .done(function (o) {
               var vh = o['mods.aoc.z24_test_view_hide_ms'];
               if (typeof vh === 'number' && vh > 0) {
                  testViewHideMs = vh;
                  testViewHideArmed = Date.now();
                   jslog(TAG + ' TEST: view_hide armed for ' + vh + ' ms');
               }
            });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_shape_mismatch')
            .done(function (o) {
               if (o['mods.aoc.z24_test_shape_mismatch'] === true) {
                  testShapeMismatch = true;
                   jslog(TAG + ' TEST: shape_mismatch armed (preflight must fail atomically)');
               }
            });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.z24_test_config_delay_ms')
            .done(function (o) {
               var d = o['mods.aoc.z24_test_config_delay_ms'];
               var delay = (typeof d === 'number' && d > 0) ? d : 0;
               if (delay > 0) { jslog(TAG + ' TEST: configuration delay injected (' + delay + ' ms)'); }
               setTimeout(issueRealConfigCalls, delay);
            })
            .fail(function () { issueRealConfigCalls(); });
      })();
      // Configuration timeout fails closed to stock behavior.
      setTimeout(function () {
         if (effectiveMode === null) {
            jslog(TAG + ' CONFIG TIMEOUT (broker disabled; fail-closed)');
            if (cfgPatches === null) { cfgPatches = false; }
            if (cfgBroker === null) { cfgBroker = false; }
            if (cfgShadow === null) { cfgShadow = false; }
            decideMode();
         }
      }, 20000);

      // Only the summary reporter is telemetry-gated. Broker recovery remains active.
      var ticks = 0;
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (ot) {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
               .done(function (ob) {
                  if (ot['mods.aoc.telemetry_enabled'] !== true
                        && ob['mods.aoc.benchmark'] !== true) { return; }
      setInterval(function () {
         ticks++;
         var line = 'SPMOODCOUNTERS SUMMARY mode=' + (effectiveMode === null ? 'PENDING' : effectiveMode) +
            ' view_found=' + C.view_found +
            ' predecision_rpc=' + C.predecision_rpc +
            ' migrated_trace=' + C.migrated_trace +
            ' pending_fallback=' + C.pending_fallback +
            ' late_migrated=' + C.late_migrated +
            ' direct_broker=' + C.direct_broker +
            ' broker_fed_new=' + C.broker_fed_new +
            ' fallback_new=' + C.fallback_new +
            ' post_cutover_rpc=' + C.post_cutover_rpc +
            ' push_set=' + C.push_set +
            ' push_skipped=' + C.push_skipped +
            ' shadow_checks=' + C.shadow_checks +
            ' shadow_match=' + C.shadow_match +
            ' shadow_mismatch=' + C.shadow_mismatch +
            ' rev_checks=' + C.rev_checks +
            ' rev_skew=' + C.rev_skew +
            ' rev_match=' + C.rev_match +
            ' rev_mismatch=' + C.rev_mismatch +
            ' migrate_err=' + C.migrate_err +
            ' hook_err=' + C.hook_err +
            ' push_err=' + C.push_err +
            ' late_deadline_rows=' + C.late_deadline_rows;
         if (line !== lastLogged || ticks <= 3) {
            lastLogged = line;
            jslog(TAG + ' ' + line);
         }
      }, 60000);
               });
         });
      jslog(TAG + ' INSTALLED v3 (deferred until configuration is resolved)');
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37ebb3c5 */
