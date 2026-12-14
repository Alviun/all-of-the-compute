(window._aocUiEntries = window._aocUiEntries || []).push('v360_host_fix');
(function () {
   'use strict';

   /*
      V-360 host-authority endpoint repair (gate mods.aoc.v360_host_fix,
      default OFF until verdict; G-739 reopened V-360 as green A).

      THE PRODUCT ROOT. Player session 2 (2026-09-03 16:56) received the
      direct synchronous response of stonehearth.session/is_host_player_command
      as `{"is_host":,"id":"player_1"}`: the engine dropped the boolean. The
      body is not JSON, so radiant's _docall rejects the consumer deferred with
      { error: <body> } (object.js:206-208) and every early consumer stays
      blind: stonehearth_client.js:87 (gameState.isHostPlayer), root_view.js:200
      (tutorial start), settings.js:73 (host-only settings), esc_menu.js:32,
      select_game_story.js:91. The bridge fix also saw an unparseable
      registration response and detached fail-closed.

      THE REPAIR, exactly as contracted:
      * radiant.call_obj is wrapped at SCRIPT EVALUATION time (the early
        consumers run before any async config could answer), but the wrapper
        diverts ONLY ('stonehearth.session', 'is_host_player_command') with no
        extra arguments; every other call reaches the stock function untouched.
      * A well-formed answer (boolean is_host) is passed through verbatim.
      * A missing/non-boolean is_host -- or the rejection whose body carries the
        known malformed shape -- is classified UNKNOWN, never false. Waiting
        consumers are coalesced onto ONE generation-owned in-flight repair:
        stonehearth.session/get_player_id_command and
        stonehearth.player/get_host_player_id_command, both nonempty strings,
        and the real boolean is derived by equality. Each waiting consumer is
        completed exactly once with { is_host, id }.
      * RPC failure or missing identity rejects the waiters (error/unknown),
        never resolves false. A page generation that ended (unload) completes
        nobody.
      * Gate undecided: malformed outcomes wait for the gate answer; gate or
        master off rejects them with the stock error (pure stock behaviour).
      * Foreign call_obj (not radiant's stock body, or already carrying our
        marker) -> loud SKIP, nothing wrapped.
      The bridge's mirror side of the same incident (do not detach for this one
      known synchronous endpoint) lives in v360_bridge_fix.js.
   */

   var TAG = '[aoc] PATCH v360_host_fix';
   var OBJ = 'stonehearth.session';
   var FN = 'is_host_player_command';
   var GATE_TIMEOUT_MS = 20000;
   var MALFORMED_RE = /"is_host"\s*:\s*[,}]/;

   var counters = {
      calls: 0, passthrough: 0, malformed: 0, coalesced: 0, repairs: 0,
      derived_host: 0, derived_nonhost: 0, rejected_identity: 0, rejected_rpc: 0,
      rejected_gate: 0, dropped_generation: 0, install_state: 'ej installerad'
   };
   window._aocV360Host = { counters: counters };

   var enabled = null;        // null = undecided
   var generation = 1;
   var waiters = [];          // { deferred, gen, stockErr }
   var inflight = null;       // { gen } while a repair pair is outstanding
   var orig = null;
   var wrapped = false;

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   function isMalformedBody(err) {
      var body = err && (typeof err.error === 'string' ? err.error : (typeof err === 'string' ? err : ''));
      return typeof body === 'string' && MALFORMED_RE.test(body);
   }

   function rejectWaiters(list, err, counterKey) {
      for (var i = 0; i < list.length; i++) {
         counters[counterKey]++;
         try { list[i].deferred.reject(err || list[i].stockErr || { error: 'aoc v360_host_fix: host authority unknown' }); } catch (e) {}
      }
   }

   // One repair per generation: both identity calls through the stock
   // function, completion only when both answered, waiters completed once.
   function runRepair() {
      if (inflight !== null || waiters.length === 0) { return; }
      var gen = generation;
      inflight = { gen: gen };
      counters.repairs++;
      var playerId, hostId, pending = 2, failed = null;

      function finish() {
         if (inflight === null || inflight.gen !== gen) { return; }
         inflight = null;
         var mine = [];
         var rest = [];
         for (var i = 0; i < waiters.length; i++) { if (waiters[i].gen === gen) { mine.push(waiters[i]); } else { rest.push(waiters[i]); } }
         waiters = rest;
         if (gen !== generation) { counters.dropped_generation += mine.length; return; }   // page generation ended
         if (failed !== null) {
            rejectWaiters(mine, { error: 'aoc v360_host_fix: identity rpc failed (' + failed + ')' }, 'rejected_rpc');
            return;
         }
         if (typeof playerId !== 'string' || playerId === '' || typeof hostId !== 'string' || hostId === '') {
            rejectWaiters(mine, { error: 'aoc v360_host_fix: identity missing (player=' + String(playerId) + ' host=' + String(hostId) + ')' }, 'rejected_identity');
            return;
         }
         var isHost = (playerId === hostId);
         if (isHost) { counters.derived_host++; } else { counters.derived_nonhost++; }
         log('REPAIRED is_host=' + isHost + ' (player=' + playerId + ' host=' + hostId + ') consumers=' + mine.length);
         for (var j = 0; j < mine.length; j++) {
            try { mine[j].deferred.resolve({ is_host: isHost, id: playerId }); } catch (e) {}
         }
      }
      function one(field, obj, fn) {
         var d;
         try { d = orig.call(radiant, obj, fn); } catch (e) { failed = fn + ': ' + e; if (--pending === 0) { finish(); } return; }
         d.done(function (e) {
            var v = e && (field === 'player' ? e.id : e.player_id);
            if (field === 'player') { playerId = v; } else { hostId = v; }
            if (--pending === 0) { finish(); }
         }).fail(function (err) {
            if (failed === null) { failed = fn; }
            if (--pending === 0) { finish(); }
         });
      }
      one('player', 'stonehearth.session', 'get_player_id_command');
      one('host', 'stonehearth.player', 'get_host_player_id_command');
   }

   function onMalformed(deferred, stockErr) {
      counters.malformed++;
      var w = { deferred: deferred, gen: generation, stockErr: stockErr };
      if (enabled === false) { rejectWaiters([w], stockErr, 'rejected_gate'); return; }
      waiters.push(w);
      if (waiters.length > 1) { counters.coalesced++; }
      if (enabled === true) { runRepair(); }
      // enabled === null: the gate answer (or its timeout) kicks or rejects.
   }

   function install() {
      if (typeof radiant === 'undefined' || typeof radiant.call_obj !== 'function') { return false; }
      var src;
      try { src = String(radiant.call_obj); } catch (e) { src = ''; }
      if (src.indexOf('_aocV360Host') !== -1) { counters.install_state = 'skipped: redan wrappad'; return true; }
      var isStock = src.indexOf('requires at least 2 arguments') !== -1 && src.indexOf('radiant.call_objv(obj, fn, args).deferred') !== -1;
      // AOC's own z31 join-race probe (join_race_probe.js:36-67) is a pure
      // observing passthrough over the stock body and may already sit here
      // when its gate answered before our document.ready retry; that chain
      // is ours and accepted. Anything else is foreign.
      var isZ31 = radiant._sperf_z31 === true && src.indexOf('place_camp_if_needed_command') !== -1 && src.indexOf('oldCall.apply(this, arguments)') !== -1;
      if (!isStock && !isZ31) {
         counters.install_state = 'skipped: call_obj ar inte radiants stockkropp (frammande wrapper)';
         return true;
      }
      orig = radiant.call_obj;
      var wrapper = function () {
         var args = Array.prototype.slice.call(arguments);
         if (args.length !== 2 || args[0] !== OBJ || args[1] !== FN) {
            return orig.apply(this, args);
         }
         counters.calls++;
         var consumer = $.Deferred();
         var stock;
         try { stock = orig.apply(this, args); } catch (e) { consumer.reject({ error: String(e) }); return consumer.promise ? consumer.promise() : consumer; }
         stock.done(function (e) {
            if (e && typeof e.is_host === 'boolean') { counters.passthrough++; consumer.resolve(e); return; }
            onMalformed(consumer, { error: 'aoc v360_host_fix: non-boolean is_host' });
         }).fail(function (err) {
            if (isMalformedBody(err)) { onMalformed(consumer, err); return; }
            consumer.reject(err);   // any other failure is the consumer's to see
         });
         return consumer;
      };
      wrapper._aocV360Host = true;
      radiant.call_obj = wrapper;
      wrapped = true;
      return true;
   }

   // Passive install at evaluation time; the gate only decides what a
   // malformed outcome becomes.
   var installed = false;
   try { installed = install(); } catch (eI) { counters.install_state = 'skipped: installationsfel ' + eI; installed = true; }

   function decide(on, why) {
      if (enabled !== null) { return; }
      enabled = on;
      if (!wrapped) {
         log('SKIPPED (' + counters.install_state.replace(/^skipped: /, '') + ')');
         return;
      }
      if (on) {
         counters.install_state = 'installerad';
         log('INSTALLED (exakt ' + OBJ + '/' + FN + ': saknad is_host = okand -> en generationsagd identitetsreparation, aldrig false)' + (waiters.length ? ' vantande=' + waiters.length : ''));
         runRepair();
      } else {
         counters.install_state = 'av: ' + why;
         log('SKIPPED (' + why + ') -- stockutfall for ' + waiters.length + ' vantande');
         var list = waiters; waiters = [];
         rejectWaiters(list, null, 'rejected_gate');
      }
   }

   $(document).ready(function () {
      if (!installed) { try { installed = install(); } catch (e) { installed = true; } }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         var t = setTimeout(function () { decide(false, 'config-timeout ' + GATE_TIMEOUT_MS + 'ms -- fail-closed'); }, GATE_TIMEOUT_MS);
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .always(function () { clearTimeout(t); })
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) { decide(false, 'patches disabled'); return; }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (cfg.v360_host_fix === false) { decide(false, 'kill switch: v360_host_fix=false'); return; }
               decide(true, 'gate on');
            })
            .fail(function () { decide(false, 'configfel -- fail-closed'); });
      }
      gate();
   });

   // A page that goes away completes nobody: the next evaluation starts fresh.
   try { $(window).on('unload.aocV360Host', function () { generation++; waiters = []; inflight = null; }); } catch (eU) {}

   window._aocV360Host.state = function () {
      return { enabled: enabled, wrapped: wrapped, waiters: waiters.length, inflight: inflight !== null, generation: generation, counters: counters };
   };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 20cbad66 */
