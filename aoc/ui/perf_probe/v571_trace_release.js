(window._aocUiEntries = window._aocUiEntries || []).push('v571_trace_release');
// V-571 (default ON since 0.88.0, kill switch mods.aoc.v571_fix=false; master patches_enabled). radiant/js/radiant/
// object.js queues a trace install (:219-254) and learns its numeric call id only from the install_traces response
// (:240-249). When the last Trace of a uri is destroyed before that response, removeTrace (:85-99) sends
// radiant:remove_trace with an undefined id (serialised as null, which the native side rejects) and drops the tracer;
// the late response then still gives the dead tracer its id and publishes its deferred in _pendingCalls, so the
// native trace stays installed with no owner and keeps sending updates for the rest of the session.
//
// Fix: a global ajaxSuccess listener for install_traces responses. jQuery runs the request's own .done (stock's
// setCallId and publication) before the global event, so for every (uri, id) in the response the live owner, if any,
// already holds that id. An id whose uri has no tracer at all belongs to a tracer that died before its response:
// that exact numeric id is released with radiant:remove_trace(uri, id). The native side keeps one trace per uri under
// the first id it handed out (batch26/27 cells): removing that id ends the stream for every id of the uri, removing a
// later id does nothing. So when a newer tracer of the same uri exists, the dead first id is kept (releasing it would
// silence the newer trace) and released once stock removes the uri's last tracer, whose own id the native side
// ignores. A newer tracer created after a release sends its install after that release. Only after the release call succeeds is the dead tracer's pending entry ended
// through stock's own terminal event path (radiant_call_fail for that id), so a failed release keeps its owner for a
// bounded retry. The batch, null ids and every live trace are untouched. Client-local. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v571_fix';
   var GATE = 'mods.aoc.v571_fix';
   var NS = '.aocV571';
   var MAX_TRIES = 3;
   var active = false;
   var C = { acks: 0, orphans: 0, kept_newer: 0, kept_released: 0, released: 0, release_failed: 0, retried: 0, abandoned: 0, ended: 0,
             unreadable: 0, faults: 0, delivered: 0, debt_moved: 0 };
   // V-895 (kill switch mods.aoc.v895_fix=false, default on; Codex G-1234): every dead id of a uri is kept, not only the
   // last one written, and released when the uri's last tracer ends (the first id owns the native stream; each id also has
   // its own pending entry to end); a release whose retry finds a newer tracer moves to that uri's kept ids instead of
   // being dropped. Until the switch is answered the single slot of V-571 applies.
   var MULTI = false;
   var M = { counters: C, inCell: false, owed: {}, stockRemoved: {}, keptByUri: {} };
   window._aocV571 = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function own(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   function receipt() {
      if (M.inCell || C.delivered !== 0) { return; }
      C.delivered = 1;
      jslog(TAG + ' DELIVERED #1 a trace whose owner died before its install answer was released by its id (stock leaves it installed)');
   }

   // Ends the dead tracer's pending deferred through stock's terminal handler (object.js:163-169).
   function endPending(id) {
      try {
         $(top).trigger('radiant_call_fail', { call_id: id, data: { error: 'aoc v571: orphan trace released' } });
         C.ended++;
      } catch (e) { C.faults++; }
   }

   function keep(uri, id) {
      if (!MULTI) { M.keptByUri[uri] = id; return; }
      var v = M.keptByUri[uri];
      var list = (typeof v === 'number') ? [v] : (v && typeof v === 'object' ? v : []);
      if (list.indexOf(id) === -1) { list.push(id); }
      M.keptByUri[uri] = list;
   }
   function keptIds(uri) {
      var v = M.keptByUri[uri];
      if (v === undefined) { return []; }
      return (typeof v === 'number') ? [v] : v.slice();
   }

   function release(uri, id) {
      var rec = M.owed[id];
      if (!rec) { return; }
      // checked again before every attempt: a tracer of the uri created during a retry delay would be silenced too
      var map = radiant._tracerMap;
      if (!map || typeof map !== 'object' || own(map, uri)) {
         delete M.owed[id];
         C.kept_newer++;
         if (MULTI && map && typeof map === 'object') { keep(uri, id); C.debt_moved++; }   // owed again when the newer tracer ends
         return;
      }
      rec.tries++;
      var d;
      try { d = radiant.call('radiant:remove_trace', uri, id); } catch (e) { d = null; }
      if (!d || typeof d.done !== 'function') { settleFail(uri, id, 'call threw'); return; }
      d.done(function () {
         if (!M.owed[id]) { return; }
         delete M.owed[id];
         C.released++;
         endPending(id);
         receipt();
      }).fail(function (e) {
         settleFail(uri, id, e && e.error ? e.error : 'rejected');
      });
   }
   function settleFail(uri, id, why) {
      var rec = M.owed[id];
      if (!rec) { return; }
      C.release_failed++;
      if (rec.tries < MAX_TRIES) {
         C.retried++;
         setTimeout(function () { release(uri, id); }, 1000 * rec.tries);
         return;
      }
      delete M.owed[id];
      C.abandoned++;
      jslog(TAG + ' ERROR release of orphan trace ' + id + ' failed ' + rec.tries + ' times (' + String(why).substring(0, 120) + '); left to stock');
   }

   function onSuccess(ev, xhr, settings, data) {
      if (!active) { return; }
      try {
         if (!settings || typeof settings.url !== 'string' || settings.url.indexOf('fn=radiant:install_traces') === -1) { return; }
         if (!data || typeof data !== 'object') {
            try { data = JSON.parse(xhr && xhr.responseText); } catch (eP) { data = null; }
         }
         var map = radiant._tracerMap;
         if (!data || typeof data !== 'object' || !map || typeof map !== 'object') { C.unreadable++; return; }
         for (var uri in data) {
            if (!own(data, uri)) { continue; }
            var id = data[uri];
            if (typeof id !== 'number' || id === 0 || id !== Math.floor(id)) { continue; }
            C.acks++;
            var t = own(map, uri) ? map[uri] : null;
            if (t && t._call_id === id) { continue; }   // the live owner holds this id
            // A newer tracer of the same uri: the native remove ends the uri's stream for every id (batch26 fix leg:
            // the new generation stopped receiving updates), so the dead id is left; it ends with the newer one.
            if (t) { C.kept_newer++; keep(uri, id); continue; }
            if (M.owed[id] || M.stockRemoved[id]) { continue; }
            C.orphans++;
            M.owed[id] = { uri: uri, tries: 0 };
            release(uri, id);
         }
      } catch (e) { C.faults++; }
      // only removes sent since the previous install answer can belong to this batch; the set never grows past that
      M.stockRemoved = {};
   }
   // A numeric remove stock sent itself (a trace of the same batch destroyed after its id arrived) is not repeated.
   // When the newer tracer of a uri whose dead first id was kept ends, stock removes the uri with the newer id, which
   // the native side ignores (batch27 control: both ids kept streaming); the kept first id is released once no tracer
   // of the uri is left (removeTrace drops the map entry right after this send).
   function releaseKept(uri) {
      var ids = keptIds(uri);
      if (!ids.length) { return; }
      var map = radiant._tracerMap;
      if (!map || typeof map !== 'object' || own(map, uri)) { return; }   // a newer tracer again: wait for its end
      delete M.keptByUri[uri];
      for (var i = 0; i < ids.length; i++) {
         var id = ids[i];
         if (M.owed[id]) { continue; }
         C.kept_released++;
         M.owed[id] = { uri: uri, tries: 0 };
         release(uri, id);
      }
   }
   function onSend(ev, xhr, settings) {
      if (!active) { return; }
      try {
         if (!settings || typeof settings.url !== 'string' || settings.url.indexOf('fn=radiant:remove_trace') === -1) { return; }
         var args = JSON.parse(settings.data || '[]');
         if (!args) { return; }
         if (typeof args[1] === 'number' && !M.owed[args[1]]) { M.stockRemoved[args[1]] = true; }
         var uri = args[0];
         if (typeof uri === 'string' && keptIds(uri).length && keptIds(uri).indexOf(args[1]) === -1) {
            setTimeout(function () { try { releaseKept(uri); } catch (e2) { C.faults++; } }, 0);
         }
      } catch (e) { C.faults++; }
   }
   M._internals = { onSuccess: onSuccess, onSend: onSend, setActive: function (v) { active = v; }, setMulti: function (v) { MULTI = v; } };

   function install() {
      if (typeof radiant === 'undefined' || !radiant._tracerMap || typeof radiant.trace !== 'function') {
         jslog(TAG + ' SKIPPED (radiant trace bridge missing; stock untouched)');
         return;
      }
      $(document).off('ajaxSuccess' + NS).on('ajaxSuccess' + NS, onSuccess);
      $(document).off('ajaxSend' + NS).on('ajaxSend' + NS, onSend);
      active = true;
      jslog(TAG + ' INSTALLED (late install answers of dead traces release their id; kill switch ' + GATE + '=false)');
   }

   $(document).ready(function () {
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (master gate unanswered; fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query(GATE, function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (config unanswered; fail-closed)');
                  return;
               }
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v571_fix=false)'); return; }
               install();
               query('mods.aoc.v895_fix', function (ok3, v895) {
                  if (!ok3) { jslog('[aoc] PATCH v895_fix SKIPPED (config unanswered; the single kept id of V-571 applies)'); return; }
                  if (v895 === false) { jslog('[aoc] PATCH v895_fix SKIPPED (kill switch mods.aoc.v895_fix=false)'); return; }
                  MULTI = true;
                  jslog('[aoc] PATCH v895_fix INSTALLED (every dead id of a uri is kept and released with its pending entry; a retried release moves to a newer owner)');
               });
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0812e7d9 */
