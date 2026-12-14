(window._aocUiEntries = window._aocUiEntries || []).push('v739_tracemonitor');
// V-739 (gate mods.aoc.v739_fix, default ON since 2026-10-13 after its fix/control cells, C-720 rule 1; kill switch
// mods.aoc.v739_fix=false; master mods.aoc.patches_enabled; client-local):
// debugtools' trace monitor (references/debugtools/ui/trace_monitor/trace_monitor.js:23-98) starts a 1000 ms
// interval in didInsertElement and stores it on the view, but willDestroyElement clears `self.timer` where `self` is
// the browser's window: the view's interval keeps reading tracer stats after every close, and a foreign window.timer
// is cleared instead.
// Fix, through the shared page gate (registered while this script evaluates; installed at the held readiness release,
// before any instance exists): both stock bodies and App.View's willDestroyElement are certified by their normalised
// text, then the class is reopened with
//   didInsertElement   the stock body (same close handler, 1000 ms, sort, 30 rows, columns) whose interval is owned by
//                      a private non-enumerable record { handle, token, active } on the view; a re-insertion first
//                      releases the previous own interval (a failed clear blocks a new one); the tick checks
//                      active/token/dead before it reads any stats;
//   willDestroyElement invalidates first, clears exactly record.handle, nulls this.timer only when it is that handle,
//                      never touches window.timer or foreign fields, then calls the certified App.View
//                      willDestroyElement exactly once (finally). A clear that throws keeps the exact handle as debt
//                      with one owned retry; unresolved debt is reported, never booked as released.
// One bounded `V739 DELIVERED #1` the first time a close releases a live interval stock would have left running.
// No global setInterval/clearInterval patch. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v739_fix';
   var REC = '__aocV739';
   var RETRY_MS = 1000;
   var KNOWN = {
      didInsertElement: "function(){varself=this;this.$('.close').click(function(){self.destroy();});self.timer=window.setInterval(function(){vardata=radiant.map_to_array(radiant.get_tracer_map_stats(),function(k,v){return{uri:k,progress:v.progress,done:v.done,fail:v.fail};});data.sort(function(a,b){if(a.progress!=b.progress){if(a.progress>b.progress){return-1;}else{return1;}}if(a.done!=b.done){if(a.done>b.done){return-1;}else{return1;}}if(a.fail>b.fail){return-1;}else{return1;}return0;});data.splice(30);vartable=self.$('#traceMonitorTable');if(!table){return;}table.empty();$('<tr>').append($('<td>').text('uri')).append($('<td>').text('# progress')).append($('<td>').text('# done')).append($('<td>').text('# fail')).appendTo(table);radiant.each(data,function(k,v){$('<tr>').append($('<td>').text(v.uri)).append($('<td>').text(v.progress)).append($('<td>').text(v.fail)).append($('<td>').text(v.done)).appendTo(table);});},1000);}",
      willDestroyElement: 'function(){window.clearInterval(self.timer);}',
      parentWillDestroyElement: 'function(){this._unbindHotkeys();}'
   };
   var st = { phase: 'evaluating', opened: 0, ticks: 0, stale_ticks: 0, released: 0, debt: 0, retried: 0, unresolved: 0, delivered: 0, cell: false };
   var M = { state: st, KNOWN: KNOWN };
   window._aocV739 = M;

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

   var C = null, parentWDE = null, origDI = null, origWDE = null;
   // a plain or certified-Ember slot only; an unknown outer wrapper reads null and the preflight refuses
   function body(fn) { return gate.certifiedBody(fn); }

   function preflight() {
      C = window.App && App.StonehearthTraceMonitorView;
      if (!C || typeof C.proto !== 'function' || typeof C.reopen !== 'function') { return 'debugtools trace monitor absent'; }
      if (!App.View || typeof App.View.proto !== 'function') { return 'App.View missing'; }
      var P = C.proto();
      var V = App.View.proto();
      if (body(P.didInsertElement) !== KNOWN.didInsertElement) { return 'didInsertElement drifted'; }
      if (body(P.willDestroyElement) !== KNOWN.willDestroyElement) { return 'willDestroyElement drifted'; }
      if (body(V.willDestroyElement) !== KNOWN.parentWillDestroyElement) { return 'App.View.willDestroyElement drifted'; }
      if (P.didInsertElement === V.didInsertElement || P.willDestroyElement === V.willDestroyElement) { return 'trace monitor methods are inherited'; }
      origDI = P.didInsertElement;
      origWDE = P.willDestroyElement;
      parentWDE = V.willDestroyElement;
      return true;
   }

   function record(view) {
      var r = view[REC];
      if (!r) {
         r = { handle: null, token: null, active: false, debt: null };
         Object.defineProperty(view, REC, { value: r, enumerable: false, configurable: true, writable: false });
      }
      return r;
   }

   // Clears the record's own handle. True when nothing of ours is left running.
   function release(view, r) {
      r.active = false;
      r.token = null;
      if (r.handle === null) { return true; }
      var h = r.handle;
      try {
         window.clearInterval(h);
      } catch (e) {
         r.debt = h;
         st.debt++;
         jslog(TAG + ' clearInterval threw for an owned trace monitor interval: ' + e + ' (kept as debt, one retry)');
         scheduleRetry(view, r);
         return false;
      }
      r.handle = null;
      if (view.timer === h) { view.timer = null; }
      st.released++;
      return true;
   }

   function scheduleRetry(view, r) {
      setTimeout(function () {
         if (r.debt === null) { return; }
         st.retried++;
         try {
            window.clearInterval(r.debt);
            if (view.timer === r.debt) { view.timer = null; }
            if (r.handle === r.debt) { r.handle = null; }
            r.debt = null;
            st.released++;
         } catch (e) {
            st.unresolved++;
            jslog(TAG + ' owned trace monitor interval still not cleared after one retry: ' + e + ' (unconfirmed)');
         }
      }, RETRY_MS);
   }

   function replicaDidInsertElement() {
      var self = this;
      this.$('.close').click(function () {
         self.destroy();
      });
      var r = record(this);
      if (r.handle !== null || r.debt !== null) {
         if (!release(this, r) || r.debt !== null) { return; }
      }
      var token = {};
      r.token = token;
      r.active = true;
      st.opened++;
      var h = window.setInterval(function () {
         if (!r.active || r.token !== token || self.isDestroyed || self.isDestroying) { st.stale_ticks++; return; }
         st.ticks++;
         var data = radiant.map_to_array(radiant.get_tracer_map_stats(), function (k, v) {
            return {
               uri: k,
               progress: v.progress,
               done: v.done,
               fail: v.fail
            };
         });
         data.sort(function (a, b) {
            if (a.progress != b.progress) {
               if (a.progress > b.progress) {
                  return -1;
               } else {
                  return 1;
               }
            }
            if (a.done != b.done) {
               if (a.done > b.done) {
                  return -1;
               } else {
                  return 1;
               }
            }
            if (a.fail > b.fail) {
               return -1;
            } else {
               return 1;
            }
            return 0;
         });
         data.splice(30);
         var table = self.$('#traceMonitorTable');
         if (!table) {
            return;
         }
         table.empty();
         $('<tr>')
            .append($('<td>').text('uri'))
            .append($('<td>').text('# progress'))
            .append($('<td>').text('# done'))
            .append($('<td>').text('# fail'))
            .appendTo(table);
         radiant.each(data, function (k, v) {
            $('<tr>')
               .append($('<td>').text(v.uri))
               .append($('<td>').text(v.progress))
               .append($('<td>').text(v.fail))
               .append($('<td>').text(v.done))
               .appendTo(table);
         });
      }, 1000);
      r.handle = h;
      self.timer = h;
   }

   function replicaWillDestroyElement() {
      try {
         var r = this[REC];
         if (r) {
            var live = r.handle !== null;
            if (release(this, r) && live) {
               if (st.cell) {
                  st.cell_released = (st.cell_released || 0) + 1;
               } else if (st.delivered === 0) {
                  st.delivered = 1;
                  jslog('[aoc] V739 DELIVERED #1 a closed trace monitor released its own interval (stock leaves it running)');
               }
            }
         }
      } finally {
         parentWDE.call(this);
      }
   }
   M.replicaDidInsertElement = replicaDidInsertElement;
   M.replicaWillDestroyElement = replicaWillDestroyElement;

   function install() {
      C.reopen({ didInsertElement: replicaDidInsertElement, willDestroyElement: replicaWillDestroyElement });
      var P = C.proto();
      if (!gate.published(P.didInsertElement, replicaDidInsertElement) || !gate.published(P.willDestroyElement, replicaWillDestroyElement)) {
         throw new Error('reopen did not publish both replacements');
      }
      st.phase = 'installed';
      jslog(TAG + ' INSTALLED (trace monitor owns its interval: close clears exactly its own, never window.timer; App.View teardown runs)');
   }
   function uninstall() {
      if (C && origDI && origWDE) { C.reopen({ didInsertElement: origDI, willDestroyElement: origWDE }); }
      st.phase = 'rolled_back';
   }

   var reg = gate.register({
      name: 'v739_fix',
      gate: 'mods.aoc.v739_fix',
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
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 12d68f98 */
