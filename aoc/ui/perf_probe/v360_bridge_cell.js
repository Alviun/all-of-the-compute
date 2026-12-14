(window._aocUiEntries = window._aocUiEntries || []).push('v360_bridge_cell');
(function () {
   'use strict';

   /*
      V-360 deterministic bridge cell (gate mods.aoc.v360_bridge_cell,
      default OFF).

      G-540 requires the mechanism to be proven before the fix may go
      default-on: event-before-registration must be shown to hang in
      stock control, to be resolved exactly once by the fix, and to
      produce ZERO replay in normal order.

      This cell needs no server and no degraded boot. jQuery's global
      ajax events are ordinary document events, so the exact sequence
      the race depends on can be driven by hand:

         ajaxSend(reg)  ->  event(call_id)  ->  ajaxComplete(reg)   race
         ajaxSend(reg)  ->  ajaxComplete(reg)  ->  event(call_id)   normal

      The response bodies are stock's own two shapes: a single deferred
      ({type:'radiant_call_deferred', call_id}) from object.js:210 and
      the trace batch's url -> call_id map from :241.

      WHAT IS MEASURED, not assumed: the cell counts how many times the
      event actually reaches $(top) for its own synthetic call_id, and
      compares that with the fix's own replay counter. A leg passes only
      when BOTH agree -- a replay the fix booked but never delivered, or
      delivered but never booked, fails.

      Synthetic call_ids are taken from a high, private range so they
      can never collide with a live engine id, and the cell never
      touches a real deferred.
   */

   var TAG = '[aoc] v360_bridge_cell';
   var BASE_ID = 900000000;   // far above any live call_id
   var nextId = BASE_ID;

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   function B() { return window._aocV360Bridge; }

   // The mutating surface is claimed once, by name, and only after this
   // cell's own gate answered true (G-542 p8). Held here so every leg
   // uses the same handle instead of re-claiming.
   var _t = null;
   function T() { return _t; }

   // Counts deliveries of one synthetic id on the stock event surface.
   function makeCounter(id) {
      var n = 0;
      var h = function (e, o) { if (o && o.call_id === id) { n++; } };
      var types = 'radiant_call_progress radiant_call_done radiant_call_fail';
      $(top).on(types, h);
      return {
         count: function () { return n; },
         stop: function () { $(top).off(types, h); }
      };
   }

   function fireSend(settings) {
      $(document).trigger('ajaxSend', [{}, settings]);
   }

   function fireComplete(settings, body, status) {
      var xhr = { status: status == null ? 200 : status, responseJSON: body };
      $(document).trigger('ajaxComplete', [xhr, settings]);
   }

   function fireEvent(type, id, data) {
      $(top).trigger(type, { call_id: id, data: data == null ? {} : data });
   }

   function singleBody(id) {
      return { type: 'radiant_call_deferred', call_id: id };
   }

   function regSettings(url) {
      return { url: url || '/r/call/?fn=aoc:v360_cell_probe' };
   }

   /*
      SOURCE-FAITHFUL STOCK REPLICA (G-542 p5).

      Counting deliveries on $(top) proves only that an event was
      re-triggered. It does NOT prove the thing that matters: that
      stock's pending call was missing at the time, that the consumer's
      Deferred was therefore left hanging, and that the fix makes it
      settle exactly once with the original payload.

      This is object.js:150-169 transcribed -- the same ledger lookup,
      the same silent miss when the id is unknown, the same
      notify/resolve/reject mapping, the same delete on a terminal. It
      runs on its own namespace beside the real handler; stock ignores
      our synthetic ids and we ignore stock's, so the two ledgers never
      interfere.

      Registration is done in the caller at exactly the point
      object.js:209-211 does it -- inside the request's local .done,
      which jQuery runs BEFORE the global ajaxComplete the fix listens
      on. That ordering is the whole race, so the cell must reproduce
      it rather than approximate it.
   */
   function makeStockBridge() {
      var pendingCalls = {};
      var NS = '.aocV360CellStock';
      var forward = function (e, o) {
         var d = pendingCalls[o.call_id];
         if (d) {
            var f = {
               'radiant_call_progress': d.notify,
               'radiant_call_done': d.resolve,
               'radiant_call_fail': d.reject
            }[e.type];
            if (f) { f(o.data); }
         }
      };
      var finish = function (e, o) {
         forward(e, o);
         delete pendingCalls[o.call_id];
      };
      $(top).on('radiant_call_progress' + NS, forward);
      $(top).on('radiant_call_done' + NS, finish);
      $(top).on('radiant_call_fail' + NS, finish);
      return {
         register: function (id, deferred) { pendingCalls[id] = deferred; },
         has: function (id) { return pendingCalls[id] !== undefined; },
         stop: function () { $(top).off(NS); }
      };
   }

   // One consumer: a real jQuery Deferred with counted callbacks, so
   // "settled exactly once" is measured rather than assumed.
   function makeConsumer(deferred) {
      var c = { progress: 0, done: 0, fail: 0, payloads: [] };
      deferred.progress(function (d) { c.progress++; c.payloads.push(d); })
              .done(function (d) { c.done++; c.payloads.push(d); })
              .fail(function (d) { c.fail++; c.payloads.push(d); });
      c.state = function () { return deferred.state(); };
      c.terminals = function () { return c.done + c.fail; };
      return c;
   }

   var results = [];

   // Runs one leg and books it. `expect` is the number of REPLAYS the
   // leg must produce; deliveries are checked against it too.
   /*
      Every leg starts from a known-live fix.

      Legs are now allowed to end in a fail-closed detach -- that is the
      correct behaviour for a binding cap. But a detached fix silently
      turns every later leg into "replay=0", which makes real failures
      look like passes for legs that expect zero. That actually happened
      on 2026-08-27: the overflow leg detached and four following legs
      ran dead, one of which PASSED for the wrong reason.

      Re-arming here removes the whole class instead of patching each
      leg, and armEach records whether a re-arm was needed so a leg that
      leaves the fix detached is visible rather than silent.
   */
   var reArms = 0;
   function armFix() {
      var t = T();
      if (B().state().detached) { reArms++; t.reattach(); }
      t.setEnabled(true);
      return t;
   }

   function leg(name, expect, body) {
      var t = armFix();
      t.resetStats();
      var before = B().state().stats.replayed;
      var out;
      try {
         out = body();
      } catch (e) {
         results.push({ name: name, ok: false, why: 'kastade: ' + e });
         return;
      }
      var replayed = B().state().stats.replayed - before;
      var delivered = out && out.delivered;
      // The original delivery is not a replay, so deliveries must equal
      // the leg's own baseline plus the replays the fix booked.
      var expectDelivered = (out && out.expectDelivered != null)
         ? out.expectDelivered : expect;
      var ok = (replayed === expect) && (delivered === expectDelivered);
      results.push({
         name: name, ok: ok,
         why: 'replay=' + replayed + '/' + expect
            + ' levererat=' + delivered + '/' + expectDelivered
      });
   }

   function runAll() {
      var t = T();
      var wasEnabled = t.setEnabled(true);
      if (B().state().detached) { t.reattach(); }
      // Baseline for POSTSTATE CLEAN, taken before any leg runs.
      var listenersAtStart = (function () {
         try {
            var ev = $._data(top, 'events') || {};
            var n = 0;
            for (var k in ev) {
               if (!ev.hasOwnProperty(k)) { continue; }
               for (var i = 0; i < ev[k].length; i++) {
                  if (ev[k][i].namespace === 'aocV360Bridge') { n++; }
               }
            }
            return n;
         } catch (e) { return -1; }
      })();

      // 1-3. The race, once per terminal type plus progress.
      var kinds = ['radiant_call_done', 'radiant_call_fail', 'radiant_call_progress'];
      for (var i = 0; i < kinds.length; i++) {
         (function (kind) {
            leg('race:' + kind, 1, function () {
               var id = nextId++;
               var c = makeCounter(id);
               var s = regSettings();
               fireSend(s);
               fireEvent(kind, id);          // arrives before registration
               fireComplete(s, singleBody(id));
               var d = c.count(); c.stop();
               // One original delivery (dropped by stock, since the id
               // was unknown) plus one replay.
               return { delivered: d, expectDelivered: 2 };
            });
         })(kinds[i]);
      }

      // 4. Normal order: the registration completes first, so nothing
      // may ever be buffered or replayed.
      leg('normal-ordning', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireComplete(s, singleBody(id));
         fireEvent('radiant_call_done', id);
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      // 5. progress then terminal, both early: both must replay, in
      // arrival order, exactly once each.
      leg('progress-sen-terminal', 2, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireEvent('radiant_call_progress', id);
         fireEvent('radiant_call_done', id);
         fireComplete(s, singleBody(id));
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 4 };
      });

      // 6. An unrelated id in the same window must not be replayed.
      leg('orelaterat-event', 0, function () {
         var id = nextId++;
         var other = nextId++;
         var c = makeCounter(other);
         var s = regSettings();
         fireSend(s);
         fireEvent('radiant_call_done', other);
         fireComplete(s, singleBody(id));   // registers a DIFFERENT id
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      // 7. A terminal that arrives after the window closed is stock's
      // problem, not ours -- no buffer, no replay.
      leg('sen-terminal', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireComplete(s, singleBody(id));
         fireEvent('radiant_call_fail', id);
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      // 8. Call-id reuse: the same id registered by a LATER request must
      // not resurrect an event that belonged to the earlier one.
      leg('id-aterbruk', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s1 = regSettings();
         fireSend(s1);
         fireEvent('radiant_call_done', id);
         fireComplete(s1, singleBody(id));      // legitimate replay: 1

         var s2 = regSettings();
         fireSend(s2);
         fireComplete(s2, singleBody(id));      // same id again, no event
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 2 };
      });

      // 9. The trace batch shape (object.js:241). call_id 0 is stock's
      // "failed to install" marker and must never be a replay target.
      leg('trace-batch', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var cz = makeCounter(0);
         var s = regSettings('/r/call/?fn=radiant:install_traces');
         fireSend(s);
         fireEvent('radiant_call_progress', id);
         fireEvent('radiant_call_progress', 0);   // malformed target
         fireComplete(s, { 'uri://a': id, 'uri://b': 0 });
         var d = c.count(); c.stop();
         var dz = cz.count(); cz.stop();
         return { delivered: d + (dz > 1 ? 99 : 0), expectDelivered: 2 };
      });

      // 10. The event poll must never be treated as a registration --
      // otherwise the fix would buffer against its own source.
      leg('get_events-undantag', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings('/r/call/?fn=radiant:get_events');
         fireSend(s);
         fireEvent('radiant_call_done', id);
         fireComplete(s, singleBody(id));
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      // 11. A failed registration registers nothing, so its bucket must
      // be discarded rather than replayed.
      leg('misslyckad-registrering', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireEvent('radiant_call_done', id);
         fireComplete(s, null, 500);
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      /*
         12. Per-id overflow is FAIL-CLOSED (G-543 p3), not a silent
         drop. An unknown id producing more events than the cap inside
         one round trip is a shape this fix does not model, so it stops
         rather than replaying a partial sequence.

         What must hold: the fix detaches, the overflow is booked in the
         BUFFER counter (not the request counter), and nothing is
         replayed from the partial buffer.
      */
      (function () {
         armFix();
         var bounds = T().bounds();
         var cap = bounds.per_id;
         var id = nextId++;
         var c = makeCounter(id);
         T().resetStats();
         var s = regSettings();
         fireSend(s);
         for (var j = 0; j < cap + 1; j++) {
            fireEvent('radiant_call_progress', id);
         }
         var st = B().state();
         // The response arrives after the detach: it must change nothing.
         fireComplete(s, singleBody(id));
         var afterResponse = B().state();
         var d = c.count(); c.stop();
         results.push({
            name: 'overflow-fail-closed',
            ok: st.detached === true
               && st.stats.dropped_buf === 1
               && st.stats.dropped_req === 0
               && afterResponse.stats.replayed === 0
               && d === cap + 1,
            why: 'detached=' + st.detached + ' buf=' + st.stats.dropped_buf
               + ' req=' + st.stats.dropped_req
               + ' replay_efter=' + afterResponse.stats.replayed
               + ' levererat=' + d + '/' + (cap + 1)
         });
      })();

      // 12b. ID REUSE, the interleaving that a sequence number alone
      // cannot settle (G-542 p4). An id is registered and thus live;
      // it then emits progress WHILE an unrelated registration request
      // is outstanding. If that progress were buffered, a later request
      // reusing the same number would resurrect it into the wrong call.
      // The known-id mirror is what prevents it: a live id is never
      // buffered, and its terminal drops it so a reused number starts
      // clean.
      leg('id-aterbruk-interleaved', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);

         // Phase 1: the id becomes live through a normal registration.
         var s1 = regSettings();
         fireSend(s1);
         fireComplete(s1, singleBody(id));

         // Phase 2: live progress while an UNRELATED request is open.
         var other = nextId++;
         var s2 = regSettings();
         fireSend(s2);
         fireEvent('radiant_call_progress', id);   // live id, must not buffer
         fireComplete(s2, singleBody(other));      // registers something else

         // Phase 3: the number is reused by a later call. Nothing from
         // phase 2 may reappear.
         var s3 = regSettings();
         fireSend(s3);
         fireComplete(s3, singleBody(id));
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 1 };
      });

      // 12c. The mirror must FORGET on a terminal, otherwise a reused
      // id would stay permanently unbufferable and a genuine later race
      // on that number would go unfixed. Registered, terminated, then
      // raced again -- the second race must still be repaired.
      leg('spegel-glommer-vid-terminal', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);

         var s1 = regSettings();
         fireSend(s1);
         fireComplete(s1, singleBody(id));
         fireEvent('radiant_call_done', id);      // terminal -> forget

         var s2 = regSettings();
         fireSend(s2);
         fireEvent('radiant_call_done', id);      // early again
         fireComplete(s2, singleBody(id));
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 3 };
      });

      // 12d. Positive control for the mirror itself. A count of zero
      // buffered events in a healthy boot is only meaningful if the
      // mirror is demonstrably the thing doing the suppressing.
      leg('spegel-raknar', 0, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var before = B().state().stats.known_skipped;
         var s = regSettings();
         fireSend(s);
         fireComplete(s, singleBody(id));         // id is now live
         var s2 = regSettings();
         fireSend(s2);
         fireEvent('radiant_call_progress', id);  // must be skipped BY the mirror
         fireComplete(s2, singleBody(nextId++));
         var moved = B().state().stats.known_skipped - before;
         var d = c.count(); c.stop();
         return { delivered: d + (moved >= 1 ? 0 : 99), expectDelivered: 1 };
      });

      /*
         12e. THE REGRESSION G-543 p1 NAMED. A replayed TERMINAL must
         leave its id unknown again. The replay runs with replaying=true
         so observe() never sees it, and if ajaxComplete then entered
         the id into the mirror it would stay known forever -- the next
         call reusing that number would have its genuine early terminal
         classified as "already known", skipped, and dropped by stock.
         That is the original bug, reintroduced through the fix's own
         bookkeeping.

         Both Deferreds must settle exactly once.
      */
      (function () {
         armFix();
         var id = nextId++;
         var stockA = makeStockBridge();
         var dA = $.Deferred();
         var cA = makeConsumer(dA);
         t.setEnabled(true);

         // Race 1: early terminal, replayed.
         var s1 = regSettings();
         fireSend(s1);
         fireEvent('radiant_call_done', id, { round: 1 });
         stockA.register(id, dA);
         fireComplete(s1, singleBody(id));
         stockA.stop();

         // The number is reused by a brand new call, and races again.
         var stockB = makeStockBridge();
         var dB = $.Deferred();
         var cB = makeConsumer(dB);
         var s2 = regSettings();
         fireSend(s2);
         fireEvent('radiant_call_done', id, { round: 2 });
         stockB.register(id, dB);
         fireComplete(s2, singleBody(id));
         stockB.stop();

         var okA = cA.state() === 'resolved' && cA.terminals() === 1;
         var okB = cB.state() === 'resolved' && cB.terminals() === 1;
         results.push({
            name: 'aterbrukad-terminal-efter-replay',
            ok: okA && okB,
            why: 'runda1=' + cA.state() + '/' + cA.terminals()
               + ' runda2=' + cB.state() + '/' + cB.terminals()
         });
      })();

      // 12f. An unparseable response must fail closed, not throw and
      // strand the request (G-543 p2). The bookkeeping lives in
      // `finally`, so outstanding must return to zero either way.
      (function () {
         armFix();
         var s = regSettings();
         fireSend(s);
         // responseJSON null AND responseText unparseable -> null ids.
         var xhr = { status: 200, responseJSON: null, responseText: '{ trasig' };
         $(document).trigger('ajaxComplete', [xhr, s]);
         var st = B().state();
         results.push({
            name: 'oparsbar-response-fail-closed',
            ok: st.detached === true && st.outstanding === 0
               && st.stats.malformed >= 1,
            why: 'detached=' + st.detached + ' outstanding=' + st.outstanding
               + ' malformed=' + st.stats.malformed
         });
         t.reattach();
      })();

      /*
         12g. POSITIVE CONTROL FOR bootstrap_replays.

         Every boot so far has reported bootstrap=0, and that zero has
         never been shown to be a MEASURED zero: if the bootstrap path
         were broken it would read exactly the same. The gate is the one
         request allowed to replay while `enabled` is undecided, so the
         leg drives that state directly.
      */
      (function () {
         armFix();
         var id = nextId++;
         var c = makeCounter(id);
         var before = B().state().stats.bootstrap_replays;
         // Undecided gate, as during real early boot.
         T().setEnabled(null);
         var s = regSettings('/r/call/?fn=radiant:get_config');
         s._aocV360Bootstrap = true;   // as ajaxSend tags our own gate call
         fireSend(s);
         fireEvent('radiant_call_done', id);
         fireComplete(s, singleBody(id));
         var moved = B().state().stats.bootstrap_replays - before;
         var d = c.count(); c.stop();
         T().setEnabled(true);
         results.push({
            name: 'bootstrap-replay-positiv-kontroll',
            ok: moved === 1 && d === 2,
            why: 'bootstrap=' + moved + '/1 levererat=' + d + '/2'
         });
      })();

      /*
         12h. PER-ID CAP IS FAIL-CLOSED (G-544 p2 form). The historical
         evict-oldest-progress trade was removed: a terminal arriving on
         a full per-id buffer must book dropped_buf and DETACH the whole
         fix -- never rewrite the sequence -- while stock's own delivery
         path stays untouched (the counter still sees every event).
      */
      (function () {
         armFix();
         var bounds = T().bounds();
         var id = nextId++;
         var c = makeCounter(id);
         T().resetStats();
         var s = regSettings();
         fireSend(s);
         for (var j = 0; j < bounds.per_id; j++) {
            fireEvent('radiant_call_progress', id);   // fills exactly the cap
         }
         fireEvent('radiant_call_done', id);          // cap hit: fail-closed detach
         fireComplete(s, singleBody(id));
         var st = B().state();
         var d = c.count(); c.stop();
         results.push({
            name: 'per-id-tak-fail-closed',
            ok: st.stats.evicted_progress === 0
               && st.stats.dropped_buf === 1
               && st.stats.replayed === 0
               && st.detached === true
               && d === bounds.per_id + 1,
            why: 'evict=' + st.stats.evicted_progress + '/0 dropped_buf='
               + st.stats.dropped_buf + '/1 replay=' + st.stats.replayed
               + '/0 detached=' + st.detached + ' levererat=' + d
               + '/' + (bounds.per_id + 1)
         });
      })();

      // 13. A batch of ONE. _enqueueTrace has no separate single path
      // (object.js:219-253) -- one trace is a batch with one key -- so
      // this is the single-trace case as stock actually issues it.
      leg('trace-enskild', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings('/r/call/?fn=radiant:install_traces');
         fireSend(s);
         fireEvent('radiant_call_progress', id);
         fireComplete(s, { 'uri://only': id });
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 2 };
      });

      // 14. Shared URI: two entries resolving to the SAME call_id must
      // replay that id's buffer once, not once per entry.
      leg('trace-delad-uri', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings('/r/call/?fn=radiant:install_traces');
         fireSend(s);
         fireEvent('radiant_call_progress', id);
         fireComplete(s, { 'uri://a': id, 'uri://b': id });
         var d = c.count(); c.stop();
         return { delivered: d, expectDelivered: 2 };
      });

      // 15. Remove before replay: the consumer is gone by the time the
      // replay fires. Stock's handler then finds no pending entry and
      // does nothing -- the replay must still be counted once and must
      // not throw. This is the case where a resurrected event could
      // otherwise reach a destroyed view.
      leg('remove-fore-replay', 1, function () {
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireEvent('radiant_call_done', id);
         // A handler that tears itself down mid-flight, standing in for
         // a view destroyed between the event and the replay.
         var boom = function (e, o) { if (o && o.call_id === id) { $(top).off('radiant_call_done', boom); } };
         $(top).on('radiant_call_done', boom);
         fireComplete(s, singleBody(id));
         $(top).off('radiant_call_done', boom);
         var d = c.count(); c.stop();
         var clean = B().state().stats.malformed === 0;
         return { delivered: d + (clean ? 0 : 99), expectDelivered: 2 };
      });

      /*
         16. HANDLE BALANCE, with a REAL detach (G-542 p6).

         The earlier version fired three events with no registration
         outstanding, so the replay cap could never be reached and no
         detach ever happened: it proved only that ordinary traffic
         does not grow the listener count. That is not the claim.

         This forces a genuine fail-closed detach by overflowing the
         global buffer, then requires everything to be at zero
         afterwards -- listeners counted from jQuery's own store,
         buffers and outstanding from the fix's public state -- and
         then proves the inverse works by re-attaching.
      */
      (function handleBalance() {
         armFix();
         function nsCount() {
            var n = 0;
            try {
               var ev = $._data(top, 'events') || {};
               for (var k in ev) {
                  if (!ev.hasOwnProperty(k)) { continue; }
                  for (var i = 0; i < ev[k].length; i++) {
                     if (ev[k][i].namespace === 'aocV360Bridge') { n++; }
                  }
               }
            } catch (e) { return -1; }
            return n;
         }

         var before = nsCount();

         // Overflow the GLOBAL buffer: distinct unknown ids, each
         // within its per-id cap, while a registration is open.
         var bounds = T().bounds();
         var s = regSettings();
         fireSend(s);
         for (var j = 0; j < bounds.max_pending + 16; j++) {
            fireEvent('radiant_call_progress', nextId++);
         }

         var st = B().state();
         var after = nsCount();
         var clean = (st.detached === true)
            && (after === 0)
            && (st.outstanding === 0)
            && (before > 0);

         results.push({
            name: 'handlebalans-efter-overflow-detach',
            ok: clean,
            why: 'detached=' + st.detached + ' lyssnare ' + before + '->' + after
               + ' outstanding=' + st.outstanding
         });

         // The inverse must work, or every later leg would run against
         // a dead fix and pass for the wrong reason.
         var back = T().reattach();
         var restored = nsCount();
         results.push({
            name: 'handlebalans-reattach',
            ok: back === true && restored === before && B().state().detached === false,
            why: 'reattach=' + back + ' lyssnare=' + restored + '/' + before
         });
      })();

      /*
         DEFERRED LEGS (G-542 p5). These are the ones that decide the
         claim. Each runs the race against a real Deferred behind a
         source-faithful ledger, once with the fix off (control) and
         once with it on.

         Control MUST hang: pending, zero terminals. That is the bug.
         Fix MUST settle exactly once with the identical payload. That
         is the repair. Neither is inferrable from a $(top) event count.

         `leg()` is not used here -- its contract is replay counts, and
         what matters here is Deferred state.
      */
      (function deferredLegs() {
         armFix();
         var PAYLOAD_SHAPES = [
            { name: 'done', kind: 'radiant_call_done', payload: { ok: 1, tag: 'v360' } },
            { name: 'fail', kind: 'radiant_call_fail', payload: { err: 'nope' } }
         ];

         function race(kind, payload, fixOn, id) {
            armFix();
            var stock = makeStockBridge();
            var deferred = $.Deferred();
            var consumer = makeConsumer(deferred);
            t.setEnabled(fixOn);

            var s = regSettings();
            fireSend(s);
            // The event arrives while the registration is still open --
            // stock's ledger does not know this id yet, so its handler
            // finds nothing and the payload is dropped.
            fireEvent(kind, id, payload);
            var droppedByStock = (consumer.terminals() === 0 && consumer.progress === 0);
            // Now the response lands: object.js registers in the local
            // .done first, then jQuery fires the global ajaxComplete
            // that the fix listens on.
            stock.register(id, deferred);
            fireComplete(s, singleBody(id));

            var out = {
               dropped: droppedByStock,
               state: consumer.state(),
               terminals: consumer.terminals(),
               progress: consumer.progress,
               payload: consumer.payloads.length ? consumer.payloads[0] : null
            };
            stock.stop();
            return out;
         }

         for (var i = 0; i < PAYLOAD_SHAPES.length; i++) {
            var shape = PAYLOAD_SHAPES[i];

            var ctl = race(shape.kind, shape.payload, false, nextId++);
            results.push({
               name: 'deferred-kontroll:' + shape.name,
               ok: ctl.dropped && ctl.state === 'pending' && ctl.terminals === 0,
               why: 'stock tappade=' + ctl.dropped + ' state=' + ctl.state
                  + ' terminaler=' + ctl.terminals
            });

            var fx = race(shape.kind, shape.payload, true, nextId++);
            var settledRight = (shape.name === 'done')
               ? (fx.state === 'resolved') : (fx.state === 'rejected');
            var samePayload = false;
            try {
               samePayload = JSON.stringify(fx.payload) === JSON.stringify(shape.payload);
            } catch (e) {}
            results.push({
               name: 'deferred-fix:' + shape.name,
               ok: fx.dropped && settledRight && fx.terminals === 1 && samePayload,
               why: 'stock tappade=' + fx.dropped + ' state=' + fx.state
                  + ' terminaler=' + fx.terminals + ' payload_lika=' + samePayload
            });
         }

         // progress -> progress -> done, all early: every notify must
         // arrive, in order, and the terminal exactly once.
         (function () {
            var id = nextId++;
            var stock = makeStockBridge();
            var deferred = $.Deferred();
            var consumer = makeConsumer(deferred);
            t.setEnabled(true);
            var s = regSettings();
            fireSend(s);
            fireEvent('radiant_call_progress', id, { n: 1 });
            fireEvent('radiant_call_progress', id, { n: 2 });
            fireEvent('radiant_call_done', id, { n: 3 });
            stock.register(id, deferred);
            fireComplete(s, singleBody(id));
            var order = [];
            for (var p = 0; p < consumer.payloads.length; p++) { order.push(consumer.payloads[p].n); }
            results.push({
               name: 'deferred-fix:progress-progress-done',
               ok: consumer.progress === 2 && consumer.terminals() === 1
                  && order.join(',') === '1,2,3',
               why: 'progress=' + consumer.progress + ' terminaler=' + consumer.terminals()
                  + ' ordning=' + order.join(',')
            });
            stock.stop();
         })();

         /*
            Never answered. The earlier version fired the send and then
            simply walked away, leaving a synthetic registration
            outstanding for the rest of the session -- which is why the
            all-eight run showed buffered=5 buf_cap=15 req=527 where a
            clean run had 0/0 (G-543 p5). The leg now closes its own
            request with a NON-registering response, so the state it
            leaves behind is the state it found.

            What is under test: an event whose registration never named
            its id must not settle anything, ever.
         */
         (function () {
            var id = nextId++;
            var stock = makeStockBridge();
            var deferred = $.Deferred();
            var consumer = makeConsumer(deferred);
            t.setEnabled(true);
            var s = regSettings();
            fireSend(s);
            fireEvent('radiant_call_done', id, { late: true });
            // Close the request WITHOUT registering this id: nothing may
            // replay, and no synthetic request is left outstanding.
            fireComplete(s, singleBody(nextId++));
            stock.register(id, deferred);   // registered too late, as stock would
            results.push({
               name: 'deferred-inget-svar',
               ok: consumer.state() === 'pending' && consumer.terminals() === 0
                  && B().state().outstanding === 0,
               why: 'state=' + consumer.state() + ' terminaler=' + consumer.terminals()
                  + ' outstanding=' + B().state().outstanding
            });
            stock.stop();
         })();
      })();

      // 17. Gate off: the fix must be completely inert.
      leg('gate-av', 0, function () {
         t.setEnabled(false);
         var id = nextId++;
         var c = makeCounter(id);
         var s = regSettings();
         fireSend(s);
         fireEvent('radiant_call_done', id);
         fireComplete(s, singleBody(id));
         var d = c.count(); c.stop();
         t.setEnabled(true);
         return { delivered: d, expectDelivered: 1 };
      });

      /*
         POSTSTATE CLEAN (G-543 p5). A cell that leaves residue behind
         poisons every measurement taken after it in the same session --
         which is exactly what happened: an abandoned synthetic request
         turned a clean 0/0 boot into buffered=5 buf_cap=15.

         This is checked BEFORE the gate is restored, so the numbers
         describe what the legs actually left.
      */
      (function postState() {
         function nsCount() {
            try {
               var ev = $._data(top, 'events') || {};
               var n = 0;
               for (var k in ev) {
                  if (!ev.hasOwnProperty(k)) { continue; }
                  for (var i = 0; i < ev[k].length; i++) {
                     if (ev[k][i].namespace === 'aocV360Bridge') { n++; }
                  }
               }
               return n;
            } catch (e) { return -1; }
         }
         // Any leg that ended fail-closed must be undone, or the check
         // would measure a detached fix and call it clean.
         if (B().state().detached) { t.reattach(); }
         var st = B().state();
         var listeners = nsCount();
         var ok = st.outstanding === 0 && st.detached === false && listeners === listenersAtStart;
         results.push({
            name: 'POSTSTATE-CLEAN',
            ok: ok,
            why: 'outstanding=' + st.outstanding + ' detached=' + st.detached
               + ' lyssnare=' + listeners + '/' + listenersAtStart
         });
      })();

      t.setEnabled(wasEnabled);
      t.resetStats();

      var pass = 0;
      for (var r = 0; r < results.length; r++) {
         if (results[r].ok) { pass++; }
         else { log('LEG FAIL ' + results[r].name + ' -- ' + results[r].why); }
      }
      log('V360CELL ' + (pass === results.length ? 'PASS' : 'FAIL')
         + ' schema=2 legs=' + results.length + ' pass=' + pass
         + ' omarmeringar=' + reArms
         + ' aterstalld_gate=' + wasEnabled);
      window._aocV360CellResults = results;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.v360_bridge_cell !== true) { return; }
               // R178 lesson: mod ui.js files are injected as async
               // script elements and evaluate in COMPLETION order --
               // this cell's config answer can arrive before the fix
               // script has even evaluated. Retry the surface for a
               // bounded window instead of failing on first look.
               var surfTries = 0;
               (function waitSurface() {
                  // Retry BOTH stages: the fix script may not have
                  // evaluated yet (async completion order), and even
                  // then its own config answer (which sets
                  // testAllowed) may still be in flight, in which
                  // case claim returns null. Keep trying for the
                  // bounded window.
                  var surf = null;
                  if (B() && typeof B().claimTestSurface === 'function') {
                     surf = B().claimTestSurface('v360_bridge_cell');
                  }
                  if (!surf) {
                     surfTries++;
                     if (surfTries < 60) { setTimeout(waitSurface, 500); return; }
                     log('V360CELL FAIL testytan kunde inte hamtas efter 30 s (fix ej laddad, gate ej avgjord eller redan claimad)');
                     return;
                  }
                  _t = surf;
                  // Late enough that stock's own handlers are installed;
                  // the cell drives its own ids and never waits on a world.
                  setTimeout(function () {
                     try { runAll(); }
                     catch (e) { log('V360CELL FAIL korfel: ' + e); }
                  }, 4000);
               })();
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd0615db */
