(window._aocUiEntries = window._aocUiEntries || []).push('v360_bridge_fix');
(function () {
   'use strict';

   /*
      V-360 early-event replay (gate mods.aoc.v360_bridge_fix, default OFF).

      THE RACE, read out of radiant/js/radiant/object.js:

        :176-186  _start_poll fetches radiant:get_events and, on .done,
                  SYNCHRONOUSLY does $(top).trigger(o.type, o.data) for
                  every event in the batch.
        :150-162  the top-level handler looks up
                  self._pendingCalls[o.call_id] and, when the id is not
                  there, silently does nothing -- there is no else.
        :209-211  _docall registers _pendingCalls[call_id] only inside
                  the ORIGINAL XHR's .done.
        :240-248  the trace batch registers its call_ids only inside the
                  install_traces XHR's .done.

      So an event that arrives between a registration request being SENT
      and its response landing is dropped permanently: the deferred never
      resolves and never rejects. That matches the observed signature --
      server ENTRY->EXIT with no client .done, old traces alive, new
      calls dead, and sensitivity to boot timing.

      App._loadGameServices gates gameLoad behind eight such legs, so one
      dropped first response can stop the clock, the date, the weather,
      Citizens and the farm UI together. That is why this is a bridge fix
      and not another widget healer.

      WHAT THIS DOES.

      * Listens passively at SCRIPT EVALUATION time, before any config
        answer can arrive -- the race happens during early boot, so an
        installer that waits for async config would arrive too late.
      * Follows /r/call and install_traces through ajaxSend/ajaxSuccess,
        and explicitly NOT radiant:get_events: the poll is the event
        SOURCE, and treating it as a registration would buffer against
        itself.
      * Buffers events BY call_id, and only while at least one
        registration request is outstanding. An event is replayed only
        for the request whose SEND preceded its arrival and whose
        response registered that exact id -- compared by sequence
        number. An id registered by some earlier request can therefore
        never be replayed, which is what keeps normal ordering at zero
        replays and makes call-id reuse safe.
      * Replays by re-triggering the stock event on $(top), so stock's
        own handler does the delivery. The private _pendingCalls ledger
        is never read and never written.
      * jQuery runs a request's local .done BEFORE the global
        ajaxSuccess, so by the time we replay, the id is registered.

      FAIL-CLOSED. Malformed ids, TTL expiry, per-request or global
      overflow, an unparseable response, master or own switch off, or a
      config error all end the same way: drop the buffer, detach the
      namespaced listeners, replay nothing further.

      Logging is local only. radiant:browser_log is itself a bridge call,
      so calling it from inside a bridge handler would add traffic to the
      very window under test.
   */

   var TAG = '[aoc] v360_bridge_fix';
   var NS = '.aocV360Bridge';

   // Bounds. Small on purpose: the race window is one HTTP round trip,
   // so anything long-lived here is a bug, not a slow boot.
   // The race window is ONE http round trip. Measured on a healthy
   // boot, per_id=16 spent 767 buffered plus 569 capped over 427
   // registrations -- almost all of it repeated progress on live traces
   // that were never at risk. A stranded id can realistically carry
   // only the handful of events that landed inside that one round trip,
   // so the per-id cap is small on purpose and a drop past it is the
   // expected outcome, not a loss.
   var TTL_MS = 5000;          // an event older than this is never replayed
   var MAX_PER_ID = 4;         // events buffered for one call_id
   var MAX_PENDING = 512;      // buffered events in total
   // Raised from 32 after a gate-off boot showed ten requests skipped
   // for exceeding it, then measured: the real high-water mark of
   // concurrent registrations during early boot is in the hundreds --
   // more than an order of magnitude above the original guess, and it
   // occurs in exactly the window the race lives in. A cap that binds
   // there blinds the fix precisely when it matters. This is now a
   // runaway bound only; stats.peak_outstanding reports the truth, and
   // stats.dropped_req must stay at 0 in any run used as evidence.
   var MAX_OUTSTANDING = 4096; // concurrent registration requests tracked
   var MAX_REPLAYS = 256;      // total, per page

   var EVENTS = ['radiant_call_progress', 'radiant_call_done', 'radiant_call_fail'];

   var enabled = null;         // null = undecided, observing passively
   var detached = false;
   var replaying = false;
   var seq = 0;
   // Gate bootstrap state (G-542 p1).
   var GATE_TIMEOUT_MS = 20000;
   var gateTimer = null;
   var bootstrapArming = false;
   // The mutating test surface may be handed out at most once, and
   // only after THIS script's own config read has seen the cell gate
   // true (G-543 p4). A public claim function that trusted its caller's
   // token was bypassable: anything in the page could re-arm the fix
   // after a master or kill switch.
   var testSurfaceClaimed = false;
   var testAllowed = false;

   // token -> { t: sent_ms, seq: seq_at_send }
   var outstanding = {};
   var outstandingCount = 0;
   var nextToken = 1;

   // call_id -> [ {type, payload, seq, t} ].
   //
   // Keyed by call_id, NOT per outstanding request. The first version
   // pushed every event into every outstanding bucket, which measured
   // 7311 buffered and 8126 capped in one healthy boot -- quadratic in
   // the hottest UI path, for zero replays. One entry per event, looked
   // up by the id a response actually registered, is the same precision
   // at O(1). The "arrived after this request was sent" condition is
   // preserved by comparing sequence numbers instead of by bucketing.
   var pending = {};
   var pendingCount = 0;

   // KNOWN-ID MIRROR (G-542 p2/p4). call_id -> generation.
   //
   // An id we have already watched a response register is, by
   // definition, in stock's ledger: an event for it cannot be an early
   // event, so it is never a replay candidate and is never buffered.
   // That removes almost all of the buffer traffic AND settles id
   // reuse, which a sequence number alone could not: a terminal drops
   // the id from the mirror, so a later call reusing that number starts
   // as unknown again instead of inheriting the old call's history.
   //
   // This mirrors only what we observed on the wire. It is not stock's
   // ledger and is never treated as authoritative -- an id absent here
   // just means "not seen registered by us".
   var knownIds = {};
   var knownCount = 0;
   var idGen = 0;
   var MAX_KNOWN = 8192;

   var TERMINALS = { radiant_call_done: true, radiant_call_fail: true };

   // Injectable clock (G-544 p3). TTL expiry cannot be tested by
   // waiting -- the cell would have to sleep past the limit inside a
   // boot. The clock is a single indirection used by every time read,
   // and only the test surface can replace it.
   var clockOffset = 0;
   function nowMs() { return new Date().getTime() + clockOffset; }

   function noteRegistered(id) {
      if (knownIds[id] === undefined) {
         // Fail-closed (G-543 p3): silently ignoring new ids would
         // leave the mirror partial, and a partial mirror buffers
         // live traffic as if it were early.
         if (knownCount >= MAX_KNOWN) {
            detach('spegeltak (' + MAX_KNOWN + ') -- fail-closed');
            return;
         }
         knownCount++;
      }
      knownIds[id] = ++idGen;
   }

   function forgetId(id) {
      if (knownIds[id] !== undefined) {
         delete knownIds[id];
         knownCount--;
      }
   }

   // dropped_buf and dropped_req are DIFFERENT failures and must not
   // share a counter: a gate-off boot reported "buffered=0 cap=10",
   // which reads as a buffer overflow but was actually ten registration
   // requests skipped because more than MAX_OUTSTANDING were already in
   // flight. One number could not tell them apart.
   // peak_outstanding is recorded so the cap is set from measured
   // traffic instead of a guess.
   var stats = { buffered: 0, replayed: 0, dropped_ttl: 0,
                 dropped_buf: 0, dropped_req: 0, peak_outstanding: 0,
                 known_skipped: 0, evicted_progress: 0, bootstrap_replays: 0,
                 traces_forgotten: 0, sync_host_ignored: 0,
                 malformed: 0, requests: 0, matched_requests: 0 };
   window._aocV360Bridge = { stats: stats };

   function log(msg) {
      // Local only -- see the note above about browser_log.
      try { console.log(TAG + ' ' + msg); } catch (e) {}
   }

   // Lifecycle only, and never from inside a bridge handler: these fire
   // from the config callback, which is an ordinary continuation well
   // outside the ajax/event path. Without this the whole fix would be
   // invisible in the game log, and a run could not be judged at all.
   // Handler-path lines stay on console and are read back through
   // window._aocV360Bridge.state() over the devtools port.
   function lifecycle(msg) {
      log(msg);
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e) {}
   }

   function isRegistrationUrl(url) {
      if (typeof url !== 'string') { return false; }
      if (url.indexOf('/r/call') !== 0) { return false; }
      // The event poll is the source of the events, never a registration.
      if (url.indexOf('fn=radiant:get_events') !== -1) { return false; }
      return true;
   }

   // TRACE REMOVAL (G-544 p1). Stock drops a trace's call_id when the
   // trace is removed, but the mirror only learned to forget on RPC
   // terminals -- a removed trace's id stayed "known" forever, so a
   // later call reusing that number would have its genuine early event
   // skipped. Trace removal is therefore a forget event too.
   function forgetRemovedTraces(url, settings) {
      if (typeof url !== 'string') { return; }
      if (url.indexOf('fn=radiant:remove_trace') === -1) { return; }
      try {
         var body = settings && settings.data;
         if (typeof body !== 'string') { return; }
         var arr = JSON.parse(body);
         if (Object.prototype.toString.call(arr) !== '[object Array]') { arr = [arr]; }
         for (var i = 0; i < arr.length; i++) {
            var id = arr[i];
            if (validCallId(id)) {
               forgetId(id);
               stats.traces_forgotten++;
               if (pending[id] !== undefined) {
                  pendingCount -= pending[id].length;
                  delete pending[id];
               }
            }
         }
      } catch (e) { /* not our shape; leave the mirror alone */ }
   }

   function validCallId(v) {
      // Stock treats call_id 0 as "failed to install trace" (:243), so
      // it is not a replay target either.
      return typeof v === 'number' && isFinite(v) && v > 0;
   }

   // The one synchronous endpoint whose known malformed body may be
   // ignored by the mirror (G-739). Exact url (radiant builds
   // '/r/call/?obj=' + obj + '&fn=' + fn, object.js:299) AND the exact
   // boolean-hole shape; anything else is not this incident.
   var SYNC_HOST_URL = '/r/call/?obj=stonehearth.session&fn=is_host_player_command';
   var SYNC_HOST_HOLE = /"is_host"\s*:\s*[,}]/;
   function isKnownSyncHostMalformed(url, bodyHead) {
      return url === SYNC_HOST_URL && SYNC_HOST_HOLE.test(String(bodyHead || ''));
   }

   /*
      DEFERRED LIFECYCLE EMIT.

      Handler-path detaches used to log to console only, so in the one
      naturally degraded boot that mattered the log showed
      brygglyssnare=0 with no way to tell whether the bridge had
      detached or why. Half the information from a rare carrier was
      thrown away.

      browser_log must still never be called from inside a bridge
      handler -- it is itself a bridge call and would add traffic to the
      window under test. So the reason is recorded and flushed on a
      zero-delay timeout, which runs after the handler stack has
      unwound.
   */
   var pendingEmit = null;
   function emitLater(msg) {
      if (pendingEmit !== null) { return; }
      pendingEmit = msg;
      try {
         setTimeout(function () {
            var m = pendingEmit;
            pendingEmit = null;
            if (m !== null) { lifecycle(m); }
         }, 0);
      } catch (e) { pendingEmit = null; }
   }

   function detach(why) {
      if (detached) { return; }
      detached = true;
      outstanding = {};
      outstandingCount = 0;
      pending = {};
      pendingCount = 0;
      knownIds = {};
      knownCount = 0;
      if (gateTimer != null) { clearTimeout(gateTimer); gateTimer = null; }
      bootstrapArming = false;
      try { $(top).off(NS); } catch (e) {}
      try { $(document).off(NS); } catch (e2) {}
      var line = 'DETACHED (' + why + ') ' + summary();
      log(line);
      // Reaches the game log without ever calling browser_log from
      // inside the handler that triggered the detach.
      emitLater(line);
   }

   // Detach that is also announced in the game log. Only ever called
   // from the config callback, so it never runs inside a bridge handler.
   // detach() now emits on its own, so this only guarantees the line is
   // sent immediately rather than on the next tick -- the config
   // callback is not a handler and can call browser_log directly.
   function detachLifecycle(why) {
      var already = detached;
      detach(why);
      if (!already) {
         pendingEmit = null;
         lifecycle('DETACHED (' + why + ') ' + summary());
      }
   }

   function summary() {
      return 'buffered=' + stats.buffered + ' replayed=' + stats.replayed
         + ' ttl=' + stats.dropped_ttl
         + ' buf_cap=' + stats.dropped_buf + ' req_cap=' + stats.dropped_req
         + ' peak=' + stats.peak_outstanding + ' malformed=' + stats.malformed
         + ' kanda=' + stats.known_skipped + ' evict=' + stats.evicted_progress
         + ' trace_glomda=' + stats.traces_forgotten
         + ' bootstrap=' + stats.bootstrap_replays
         + ' req=' + stats.requests + ' matchade=' + stats.matched_requests;
   }

   // Drops everything past its TTL. Called on overflow rather than on
   // every event, so the common path stays O(1).
   function sweep(now) {
      for (var id in pending) {
         if (!pending.hasOwnProperty(id)) { continue; }
         var arr = pending[id];
         var keep = [];
         for (var i = 0; i < arr.length; i++) {
            if (now - arr[i].t > TTL_MS) { stats.dropped_ttl++; pendingCount--; }
            else { keep.push(arr[i]); }
         }
         if (keep.length === 0) { delete pending[id]; }
         else { pending[id] = keep; }
      }
   }

   // Passive observer. Runs for every stock bridge event and does one
   // array push, bounded twice: per id and globally.
   function observe(e, payload) {
      if (detached || replaying || enabled === false) { return; }
      if (payload == null || typeof payload !== 'object') { return; }

      var id = payload.call_id;
      if (!validCallId(id)) {
         stats.malformed++;
         return;
      }

      // A terminal ends the call, so the id leaves the mirror and any
      // buffer it still held is void -- stock has finished with it.
      var terminal = TERMINALS[e.type] === true;

      /*
         MIRROR MAINTENANCE IS UNCONDITIONAL.

         This block used to sit AFTER an `outstandingCount === 0` early
         return, so an id was only forgotten if a registration happened
         to be open when its terminal arrived. In a real session most
         terminals arrive with nothing outstanding, so ids accumulated
         in the mirror forever: it would grow without bound, and any
         call reusing one of those numbers would be permanently
         unbufferable -- its genuine early terminal skipped as "already
         known" and dropped by stock. That is the original bug again,
         and the cell caught it (spegel-glommer-vid-terminal).

         Forgetting is cheap and must happen whenever the terminal is
         seen; only BUFFERING depends on a registration being open.
      */
      if (knownIds[id] !== undefined) {
         stats.known_skipped++;
         if (terminal) {
            forgetId(id);
            if (pending[id] !== undefined) {
               pendingCount -= pending[id].length;
               delete pending[id];
            }
         }
         return;
      }

      // Unknown id: only a race candidate while a registration is open.
      if (outstandingCount === 0) { return; }

      var now = nowMs();
      if (pendingCount >= MAX_PENDING) {
         sweep(now);
         // FAIL-CLOSED (G-542 p2). A real global overflow means the
         // buffer can no longer be trusted to hold what a replay would
         // need, and a silently dropped terminal recreates the very bug
         // this fix exists for. Stop entirely rather than continue on
         // incomplete state.
         if (pendingCount >= MAX_PENDING) {
            stats.dropped_buf++;
            detach('buffertoverflow -- fail-closed');
            return;
         }
      }

      var arr = pending[id];
      if (arr === undefined) { arr = pending[id] = []; }
      if (arr.length >= MAX_PER_ID) {
         // EVERY BINDING CAP IS FAIL-CLOSED (G-543 p3). A terminal
         // still evicts the oldest progress -- losing a terminal is
         // what strands a deferred, so that trade is the safe one and
         // is booked as evicted_progress. But dropping a PROGRESS is a
         // real behaviour change we have not proven safe, so it is no
         // longer a silent pass-through: an unknown id producing more
         // than MAX_PER_ID events inside one round trip is a shape this
         // fix does not model, and it stops.
         // EVERY binding cap detaches (G-544 p2). The earlier form let a
         // terminal evict a real progress and carry on with partial
         // history -- an unproven behaviour loss dressed up as a safe
         // trade. Dropping a notify the consumer expected is not
         // demonstrably harmless, and this fix has no coalescing model
         // that would make it so. So the cap stops the fix instead of
         // quietly rewriting the sequence.
         stats.dropped_buf++;
         detach('per-id-tak (' + MAX_PER_ID + ', '
            + (terminal ? 'terminal' : 'progress') + ') -- fail-closed');
         return;
      }

      seq++;
      arr.push({ type: e.type, payload: payload, seq: seq, t: now });
      pendingCount++;
      stats.buffered++;
   }

   // Pulls the call_ids a registration response just handed out. The two
   // shapes are stock's own: a single deferred (:210) and the trace
   // batch's url -> call_id map (:241).
   // NARROW BY URL (G-542 p3). An earlier version read every positive
   // numeric field of every /r/call response as a call_id, so any
   // foreign endpoint returning numbers could have driven a replay.
   // The url -> id map is stock's install_traces shape and is accepted
   // ONLY for that endpoint; every other response must be the exact
   // radiant_call_deferred form or it yields nothing.
   function registeredIds(xhr, url) {
      var data = null;
      try {
         data = xhr.responseJSON;
         if (data == null && typeof xhr.responseText === 'string' && xhr.responseText !== '') {
            data = JSON.parse(xhr.responseText);
         }
      } catch (e) {
         return null;   // unparseable -> fail closed, replay nothing
      }
      if (data == null || typeof data !== 'object') { return null; }

      if (data.type === 'radiant_call_deferred') {
         return validCallId(data.call_id) ? [data.call_id] : [];
      }

      // EXACT fn match (G-544 p1). `indexOf` was still a substring test
      // despite C-520 claiming otherwise: any url merely containing the
      // string would have been accepted as the trace batch.
      var isTraceBatch = (typeof url === 'string')
         && url.indexOf('fn=radiant:install_traces') !== -1;
      if (!isTraceBatch) {
         // A direct call that answered in an unexpected shape. Not an
         // error of ours, but not a replay target either.
         return [];
      }

      var ids = [];
      for (var k in data) {
         if (!data.hasOwnProperty(k)) { continue; }
         if (validCallId(data[k])) { ids.push(data[k]); }
      }
      return ids;
   }

   // Replays the events that belong to the ids this response just
   // registered. `sentSeq` is the sequence number at the moment the
   // request was SENT: only events that arrived after it can be part of
   // this request's race, so an id registered by some earlier request
   // can never be resurrected here. That is what keeps normal ordering
   // at zero replays and makes call-id reuse safe.
   // Returns { fired, terminated } -- `terminated` lists the ids whose
   // REPLAYED event was a terminal.
   //
   // Those must not be entered into the mirror afterwards (G-543 p1).
   // The replay runs with replaying=true, so observe() returns early
   // and never forgets the id; if ajaxComplete then registered it, the
   // id would stay known forever, and a later call reusing that number
   // would have its genuine early terminal classified as "already
   // known", skipped, and dropped by stock -- the original bug, back
   // again through the fix's own bookkeeping.
   function replayFor(sentSeq, ids) {
      var terminated = [];
      if (!ids || ids.length === 0) { return { fired: 0, terminated: terminated }; }
      var fired = 0;
      var now = nowMs();

      for (var i = 0; i < ids.length; i++) {
         var id = ids[i];
         var arr = pending[id];
         if (arr === undefined) { continue; }

         // Arrival order is preserved -- the array is already in it.
         for (var j = 0; j < arr.length; j++) {
            var ev = arr[j];
            if (ev.seq <= sentSeq) { continue; }
            if (now - ev.t > TTL_MS) { stats.dropped_ttl++; continue; }
            if (stats.replayed >= MAX_REPLAYS) {
               detach('replay-tak natt');
               return { fired: fired, terminated: terminated };
            }
            replaying = true;
            try {
               $(top).trigger(ev.type, ev.payload);
               stats.replayed++;
               fired++;
               if (TERMINALS[ev.type] === true) { terminated.push(id); }
            } catch (e) {
               stats.malformed++;
            }
            replaying = false;
         }
         // Exactly once: this id's buffer is consumed whether or not
         // every entry qualified.
         pendingCount -= arr.length;
         delete pending[id];
      }
      return { fired: fired, terminated: terminated };
   }

   // All listener installation lives here so detach/reattach are exact
   // inverses. Namespaced throughout, so teardown can never touch a
   // stock handler.
   function attachAll() {
      for (var i = 0; i < EVENTS.length; i++) {
         try { $(top).on(EVENTS[i] + NS, observe); } catch (eOn) {}
      }

      $(document).on('ajaxSend' + NS, function (e, xhr, settings) {
         if (detached || enabled === false) { return; }
         if (!settings || !isRegistrationUrl(settings.url)) { return; }
         if (outstandingCount >= MAX_OUTSTANDING) {
            // Fail-closed (G-543 p3): untracked registrations mean the
            // fix can no longer tell an early event from a late one.
            stats.dropped_req++;
            detach('request-tak (' + MAX_OUTSTANDING + ') -- fail-closed');
            return;
         }
         var token = nextToken++;
         // The token rides on the settings object, which jQuery hands
         // back for the same request. Nothing of stock's is overwritten
         // -- these are new, namespaced fields.
         forgetRemovedTraces(settings.url, settings);
         settings._aocV360Token = token;
         // Our own gate request is tagged as it goes out. jQuery fires
         // ajaxSend synchronously inside $.ajax, so the flag set
         // immediately before the call can only belong to that call.
         if (bootstrapArming) {
            settings._aocV360Bootstrap = true;
            bootstrapArming = false;
         }
         outstanding[token] = { t: nowMs(), seq: seq };
         outstandingCount++;
         if (outstandingCount > stats.peak_outstanding) { stats.peak_outstanding = outstandingCount; }
         stats.requests++;
      });

      $(document).on('ajaxComplete' + NS, function (e, xhr, settings) {
         if (detached) { return; }
         var token = settings && settings._aocV360Token;
         if (token == null) { return; }
         var slot = outstanding[token];
         if (!slot) { return; }

         // ajaxComplete runs after the request's own .done, so a
         // deferred registration (:211/:247) has already happened.
         // A failed request registers nothing, so its bucket is simply
         // discarded.
         // GATE BOOTSTRAP (G-542 p1). Replay normally requires the gate
         // to be on, but the gate itself is answered over this bridge:
         // if the config call's own terminal is lost to the race, its
         // .done never runs, `enabled` stays null and the fix is
         // silenced by exactly the bug it exists to fix.
         //
         // So while the gate is undecided, replay is allowed for ONE
         // request only -- our own tagged config call. Nothing else can
         // replay before the gate answers, and an operator who has the
         // fix switched off sees at most that single bootstrap.
         var isBootstrap = settings && settings._aocV360Bootstrap === true;
         var mayReplay = (enabled === true) || (enabled === null && isBootstrap);

         // GUARANTEED CLEANUP (G-543 p2). An earlier version read
         // ids.length after the null branch, so an unparseable response
         // threw inside jQuery's dispatch and the request stayed
         // outstanding forever -- a leak introduced by the very branch
         // meant to handle bad input. The bookkeeping is now in
         // `finally`, so no path can skip it.
         try {
            if (xhr && xhr.status >= 200 && xhr.status < 300) {
               var ids = registeredIds(xhr, settings.url);
               if (ids === null) {
                  // Unparseable: we cannot know what was registered, so
                  // the mirror would go out of sync with stock's ledger.
                  stats.malformed++;
                  // R182 boot 3: name the shape so the next natural hit
                  // is diagnosable -- url plus a short body prefix
                  // (local console only; never the bridge from here).
                  var bodyHead = '';
                  try {
                     bodyHead = String(xhr.responseText || '').substring(0, 120);
                  } catch (eB) { bodyHead = '<olasbar>'; }
                  if (isKnownSyncHostMalformed(settings.url, bodyHead)) {
                     // G-739 (V-360 A): stonehearth.session/is_host_player_command
                     // answers synchronously (session_service.lua:18-21) and can
                     // never register a deferred id, so its known boolean-hole
                     // body tells the mirror nothing it needs. Ignoring it keeps
                     // an otherwise healthy bridge attached; the consumer side is
                     // repaired in v360_host_fix.js. Every other unparseable
                     // endpoint still detaches fail-closed.
                     stats.sync_host_ignored++;
                     log('MALFORMED synk vardandpunkt ignorerad (ingen deferred-id mojlig) body=' + bodyHead);
                  } else {
                     detach('oparsbar response -- fail-closed url='
                        + String(settings.url).substring(0, 80)
                        + ' body=' + bodyHead);
                  }
               } else {
                  var terminatedIds = {};
                  if (mayReplay) {
                     var r = replayFor(slot.seq, ids);
                     if (r.fired > 0) {
                        stats.matched_requests++;
                        if (isBootstrap && enabled === null) {
                           stats.bootstrap_replays += r.fired;
                        }
                        log('REPLAY ' + r.fired + ' event -- ' + settings.url);
                     }
                     for (var ti = 0; ti < r.terminated.length; ti++) {
                        terminatedIds[r.terminated[ti]] = true;
                     }
                  }
                  // The mirror learns which ids are live even when
                  // replay is not allowed -- that is what keeps later
                  // events from being buffered as if they were early.
                  // An id whose replayed event was a TERMINAL is
                  // deliberately NOT entered: that call is over.
                  for (var qi = 0; qi < ids.length; qi++) {
                     // A cap may have detached us mid-loop (the replay
                     // cap or the mirror cap both can). Continuing to
                     // noteRegistered would refill the mirror that
                     // detach() just emptied, leaving the fix detached
                     // but with stale state (G-544 p2).
                     if (detached) { break; }
                     if (terminatedIds[ids[qi]] === true) {
                        forgetId(ids[qi]);
                     } else {
                        noteRegistered(ids[qi]);
                     }
                  }
               }
            }
         } finally {
            if (outstanding[token] !== undefined) {
               delete outstanding[token];
               outstandingCount--;
            }
            // With no registration outstanding, nothing buffered can
            // ever be part of a race any more. Releasing here is what
            // keeps a healthy boot from carrying a buffer at all.
            if (outstandingCount === 0 && pendingCount > 0) {
               pending = {};
               pendingCount = 0;
            }
         }
      });

      // The page going away takes the buffer with it; being explicit
      // keeps the F5 leg's handle balance provable.
      $(window).on('unload' + NS, function () { detach('unload'); });
   }

   try {
      attachAll();
   } catch (eInstall) {
      detach('installationsfel');
   }

   // The gate is resolved asynchronously; until it answers we only
   // observe. A single mods.aoc read decides master and own switch, so
   // one failed request cannot leave the two halves disagreeing.
   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         // OWNED CONFIG TIMEOUT (G-542 p1). If neither .done nor .fail
         // ever runs -- which is precisely the failure this fix
         // targets, and which the bootstrap replay may not always
         // rescue -- the gate would stay undecided forever with the
         // buffer live. Undecided past this point is fail-closed.
         if (gateTimer == null) {
            gateTimer = setTimeout(function () {
               gateTimer = null;
               if (enabled === null) {
                  enabled = false;
                  detachLifecycle('config-timeout ' + GATE_TIMEOUT_MS + 'ms -- fail-closed');
               }
            }, GATE_TIMEOUT_MS);
         }
         bootstrapArming = true;
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .always(function () {
               bootstrapArming = false;
               if (gateTimer != null) { clearTimeout(gateTimer); gateTimer = null; }
            })
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) {
                  enabled = false;
                  detachLifecycle('patches disabled');
                  return;
               }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (cfg.v360_bridge_fix === false) {
                  enabled = false;
                  detachLifecycle('kill switch: v360_bridge_fix=false');
                  return;
               }
               enabled = true;
               // The cell gate is read HERE, from the fix's own config
               // answer, so the test surface can never be unlocked by a
               // caller's say-so.
               testAllowed = (cfg.v360_bridge_cell === true);
               lifecycle('ARMED (buffert aktiv, replay tillaten) ttl=' + TTL_MS
                  + ' per_id=' + MAX_PER_ID + ' max_pending=' + MAX_PENDING
                  + ' max_replay=' + MAX_REPLAYS + ' testyta=' + testAllowed);
            })
            .fail(function () {
               enabled = false;
               detachLifecycle('configfel -- fail-closed');
            });
      }
      gate();
   });

   // Read-only surface for the deterministic cells.
   window._aocV360Bridge.state = function () {
      return { enabled: enabled, detached: detached,
               outstanding: outstandingCount, stats: stats };
   };

   // Test surface, HANDED OUT ONLY ON REQUEST (G-542 p8). It was
   // previously attached unconditionally, so a mutating handle that can
   // re-arm the fix after a master or kill switch was reachable in
   // every normal session. It is now built only when the cell gate is
   // actually on; the normal surface stays read-only.
   var testSurface = {
      setEnabled: function (v) { var was = enabled; enabled = v; return was; },
      reattach: function () {
         // Re-arm after a detach so a fail-closed leg can be followed by
         // another leg in the same page.
         if (!detached) { return false; }
         detached = false;
         outstanding = {};
         outstandingCount = 0;
         try { attachAll(); } catch (e) { detached = true; return false; }
         return true;
      },
      resetStats: function () {
         for (var k in stats) { if (stats.hasOwnProperty(k)) { stats[k] = 0; } }
         return true;
      },
      bounds: function () {
         return { ttl: TTL_MS, per_id: MAX_PER_ID, max_pending: MAX_PENDING,
                  outstanding: MAX_OUTSTANDING, replays: MAX_REPLAYS };
      },
      // G-544 p3: advance the fix's clock so TTL expiry is testable
      // without sleeping through it.
      advanceClock: function (ms) { clockOffset += ms; return clockOffset; },
      resetClock: function () { clockOffset = 0; },
      // G-544 p4: POSTSTATE could see outstanding and listeners but not
      // the buffer, the gate timer or the deferred emit -- so residue in
      // any of those was invisible to the check meant to catch residue.
      internals: function () {
         return { pending: pendingCount, known: knownCount,
                  outstanding: outstandingCount,
                  gateTimer: gateTimer !== null,
                  pendingEmit: pendingEmit !== null,
                  clockOffset: clockOffset };
      }
   };

   // The cell asks for the surface once, and only after its own gate
   // has answered true. Any other caller gets null, so a normal session
   // has no writable handle into the fix at all.
   window._aocV360Bridge.claimTestSurface = function (token) {
      // testAllowed is set only by THIS script's own mods.aoc read.
      // Master off, kill switch off, config error or a config that
      // never answered all leave it false, so the surface cannot be
      // used to walk back a switch the operator set.
      if (!testAllowed) { return null; }
      if (token !== 'v360_bridge_cell') { return null; }
      if (testSurfaceClaimed) { return null; }
      testSurfaceClaimed = true;
      return testSurface;
   };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f96f2ea1 */
