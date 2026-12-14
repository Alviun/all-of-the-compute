(window._aocUiEntries = window._aocUiEntries || []).push('v360_getevents_fix');
// V-360 product candidate. It is enabled by default by player decision;
// mods.aoc.v360_getevents_fix=false remains the explicit kill switch.
//
// Class: deferred-call completions are delivered ONLY inside the
// radiant:get_events poll batch; a batch the stock JSON converter
// cannot parse is dropped silently (the poll's .fail is a console.log
// that never reaches the game log) and every in-flight deferred
// strands permanently -- the natural HUD-wide death (carrier autopsies
// 2026-08-31, two live carriers). The native encoder's value-less key
// ('"k":,') is a proven natural batch poisoner.
//
// Contract:
//  - EXACT endpoint gate (G-672 p3): path must end '/r/call/' and the
//    query must carry exactly one fn parameter whose decoded value is
//    exactly 'radiant:get_events'. Anything else goes stock.
//  - request-local wrapper around the EXACT stock 'text json'
//    converter; stock parser first; scanner only on throw; unchanged /
//    still-unparseable / foreign converter => original error.
//  - fail-closed while unarmed, EXCEPT the bounded self-bootstrap
//    (G-672 p4b): a repaired batch that itself carries EXACTLY ONE
//    well-shaped radiant_call_done terminal for the 'mods.aoc' config
//    subtree with master+own=true arms the candidate and is delivered
//    to stock exactly once in original order. Missing/duplicate/
//    malformed terminal, master off or own off => original error.
//  - one wrapper registration per page generation; one visible row per
//    repair (holes/len/hash/generation, never the payload).
(function () {
   'use strict';
   var TAG = '[aoc] V360GEFIX';

   if (window._aocV360GeWrapped) { return; }
   window._aocV360GeWrapped = true;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function pageGen() {
      try { return window.sessionStorage.getItem('aocV461PageGen') || '?'; }
      catch (e) { return '?'; }
   }

   function bodyHash(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) {
         h = ((h << 5) + h + s.charCodeAt(i)) & 0xffffffff;
      }
      return (h >>> 0).toString(16);
   }

   // Character-level repair scanner (12/12 in v360_datafilter_cell).
   // R268 carrier (2026-09-02): a repaired value becomes null, and a lost
   // boolean silently disables UI branches (the probe never saw
   // bench_done=true). `keys` samples the first few key NAMES whose value
   // was missing -- names only, never payload -- so the lost value class
   // can be bound.
   var KEY_SAMPLE_MAX = 6;
   function keyBefore(s, colonIdx) {
      var j = colonIdx - 1;
      while (j >= 0 && (s.charAt(j) === ' ' || s.charAt(j) === '\t')) { j--; }
      if (j < 0 || s.charAt(j) !== '"') { return null; }
      var end = j;
      j--;
      while (j >= 0 && !(s.charAt(j) === '"' && s.charAt(j - 1) !== '\\')) { j--; }
      if (j < 0) { return null; }
      return s.substring(j + 1, end).substring(0, 40);
   }
   function repairEmptyValues(s) {
      if (typeof s !== 'string' || s.length === 0) {
         return { text: s, changed: false, repairs: 0, keys: [] };
      }
      var out = null;
      var last = 0;
      var inStr = false;
      var esc = false;
      var repairs = 0;
      var expectValue = false;
      var colonAt = -1;
      var keys = [];
      for (var i = 0; i < s.length; i++) {
         var ch = s.charAt(i);
         if (inStr) {
            if (esc) { esc = false; }
            else if (ch === '\\') { esc = true; }
            else if (ch === '"') { inStr = false; }
            continue;
         }
         if (ch === '"') { inStr = true; expectValue = false; continue; }
         if (expectValue) {
            if (ch === ' ' || ch === '\t' || ch === '\r' || ch === '\n') { continue; }
            if (ch === ',' || ch === '}' || ch === ']') {
               if (out === null) { out = ''; }
               out += s.substring(last, i) + 'null';
               last = i;
               if (keys.length < KEY_SAMPLE_MAX) {
                  var k = keyBefore(s, colonAt);
                  if (k !== null) { keys.push(k); }
               }
               if (ch === ',') {
                  var j = i + 1;
                  while (j < s.length) {
                     var cj = s.charAt(j);
                     if (cj === ' ' || cj === '\t' || cj === '\r' || cj === '\n') { j++; }
                     else { break; }
                  }
                  if (j < s.length && (s.charAt(j) === '}' || s.charAt(j) === ']')) {
                     last = i + 1;
                  }
               }
               repairs++;
            }
            expectValue = false;
         }
         if (ch === ':') { expectValue = true; colonAt = i; }
      }
      if (repairs === 0) {
         return { text: s, changed: false, repairs: 0, keys: [] };
      }
      out += s.substring(last);
      return { text: out, changed: true, repairs: repairs, keys: keys };
   }

   // G-672 p3: exact endpoint match. Path must end '/r/call/', exactly
   // one fn query parameter, decoded value exactly 'radiant:get_events'.
   function isGetEventsUrl(url) {
      if (typeof url !== 'string') { return false; }
      var q = url.indexOf('?');
      if (q < 0) { return false; }
      var path = url.substring(0, q);
      if (!/\/r\/call\/$/.test(path)) { return false; }
      var fnSeen = 0;
      var fnOk = false;
      var parts = url.substring(q + 1).split('&');
      for (var i = 0; i < parts.length; i++) {
         var kv = parts[i].split('=');
         if (kv[0] !== 'fn') { continue; }
         fnSeen++;
         var v = kv.slice(1).join('=');
         try { v = decodeURIComponent(v); } catch (e) { return false; }
         fnOk = (v === 'radiant:get_events');
      }
      return fnSeen === 1 && fnOk;
   }

   // G-672 p4b: find the config gate-terminal inside a parsed batch.
   // Returns {master, own} when the batch holds EXACTLY ONE well-shaped
   // 'mods.aoc' radiant_call_done terminal; null otherwise.
   function findGateTerminal(batch) {
      if (Object.prototype.toString.call(batch) !== '[object Array]') { return null; }
      var found = null;
      var count = 0;
      for (var i = 0; i < batch.length; i++) {
         var e = batch[i];
         if (!e || e.type !== 'radiant_call_done' || !e.data) { continue; }
         var payload = e.data.data;
         if (!payload || typeof payload !== 'object') { continue; }
         var sub = payload['mods.aoc'];
         if (sub === undefined) { continue; }
         count++;
         if (count > 1) { return null; }   // duplicate => refuse
         if (typeof e.data.call_id !== 'number' || !(e.data.call_id > 0)) { return null; }
         if (sub === null || typeof sub !== 'object') { return null; }
         // Default ON (Alviun 2026-09-01): explicit false is the kill
         // switch; an absent key means enabled on clean installs.
         found = { master: sub.patches_enabled !== false,
                   own: sub.v360_getevents_fix !== false };
      }
      return found;
   }

   // Shared converter-wrapper factory: production binds the module
   // state; the integration cell binds sandbox states so bootstrap
   // legs never arm the real candidate (identical code either way).
   function makeWrappedConverter(stockConv, state, logFn) {
      return function (text) {
         try { return stockConv(text); }
         catch (eStock) {
            var r;
            try { r = repairEmptyValues(text); }
            catch (eScan) { throw eStock; }
            if (!r.changed) { throw eStock; }
            var parsed;
            try { parsed = stockConv(r.text); }
            catch (eAgain) { throw eStock; }
            if (!state.armed) {
               // Bounded self-bootstrap: only a batch that itself
               // carries the exact gate terminal may pass while
               // unarmed -- and only when master+own say true.
               var gate = findGateTerminal(parsed);
               if (!gate || !gate.master || !gate.own) { throw eStock; }
               state.armed = true;
               state.bootstrapped = true;
               logFn('SJALVBOOTSTRAP: gate-terminal i reparerad batch -- armerad (gen=' + pageGen() + ')');
            }
            state.repairs++;
            state.holes += r.repairs;
            // G-674 p3: bounded logging. The log row itself is a bridge
            // RPC on the SAME event channel and can amplify a storm --
            // full rows only for the first few repairs, a compact
            // sample row every 100th (no body hash for suppressed
            // repairs; the hash is not even computed), and a bounded
            // aggregate row at most once a minute (armed elsewhere).
            if (state.repairs <= 10) {
               logFn('REPARERAD holes=' + r.repairs + ' len=' + text.length
                  + ' hash=' + bodyHash(text) + ' gen=' + pageGen() + ' nr=' + state.repairs
                  + ' keys=[' + (r.keys || []).join(',') + ']');
            } else if (state.repairs % 100 === 0) {
               logFn('REPARERAD-SAMPLE nr=' + state.repairs + ' len=' + text.length
                  + ' gen=' + pageGen());
            }
            return parsed;
         }
      };
   }

   var STOCK = ($.ajaxSettings && $.ajaxSettings.converters)
      ? $.ajaxSettings.converters['text json'] : null;

   var _state = { armed: false, bootstrapped: false, repairs: 0, holes: 0 };
   var pollsSeen = 0;
   var pollsWrapped = 0;
   var foreignLogged = false;
   // G-674 p3: after config answers FALSE (master or own) the wrapper
   // must stop replacing the converter entirely -- later polls keep
   // the exact stock converter, not a passthrough copy.
   var disabledByConfig = false;
   var lastAggRepairs = 0;

   function prodLog(msg) { jslog(TAG + ' ' + msg); }

   // Registered synchronously at evaluation; the wrapper exists for
   // every later poll. Repair requires armed OR a self-bootstrapping
   // batch (above); everything else is fail-closed.
   $.ajaxPrefilter(function (options) {
      if (disabledByConfig) { return; }
      if (!isGetEventsUrl(options && options.url)) { return; }
      pollsSeen++;
      var conv = options.converters ? options.converters['text json'] : null;
      if (typeof conv !== 'function' || typeof STOCK !== 'function' || conv !== STOCK) {
         if (!foreignLogged) {
            foreignLogged = true;
            jslog(TAG + ' FOREIGN CONVERTER: the repair layer leaves the request untouched (gen=' + pageGen() + ')');
         }
         return;
      }
      pollsWrapped++;
      options.converters = $.extend({}, options.converters);
      options.converters['text json'] = makeWrappedConverter(conv, _state, prodLog);
   });

   // Cell surface: sandboxed factory + live state (read-only use).
   window._aocV360GeRepair = repairEmptyValues;
   window._aocV360GeFactory = function (stockConv, state, logFn) {
      return makeWrappedConverter(stockConv, state, logFn);
   };
   window._aocV360GeUrlGate = isGetEventsUrl;
   window._aocV360GeState = function () {
      return { armed: _state.armed, bootstrapped: _state.bootstrapped,
               pollsSeen: pollsSeen, pollsWrapped: pollsWrapped,
               repairs: _state.repairs, holes: _state.holes,
               disabledByConfig: disabledByConfig,
               stockKnown: typeof STOCK === 'function' };
   };

   // Async arming (healthy path): ONE subtree call carries master and
   // own in a single terminal (stock settings.js:473 form). Batches
   // lost before this terminal are covered only by the self-bootstrap
   // above -- a late answer never pretends to have protected them.
   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               // Default ON (Alviun 2026-09-01): explicit false is the
               // kill switch. An absent subtree or absent key means a
               // clean install running defaults -- that MUST arm, since
               // affected players never set any mods.aoc key.
               var sub = o && o['mods.aoc'];
               if (sub && typeof sub === 'object' &&
                     (sub.patches_enabled === false || sub.v360_getevents_fix === false)) {
                  // G-674 p3: latch fully disabled -- later polls get
                  // the exact stock converter, no wrapper at all.
                  disabledByConfig = true;
                  jslog(TAG + ' SKIPPED (config off; later polls keep the exact stock converter, wrapped_before=' + pollsWrapped + ')');
                  return;
               }
               _state.armed = true;
               jslog(TAG + ' ARMED polls_forbi=' + pollsSeen
                  + ' bootstrap=' + _state.bootstrapped
                  + ' stock_konverter=' + (typeof STOCK === 'function')
                  + ' gen=' + pageGen());
               // Bounded aggregate row: at most one per minute, only
               // when new repairs happened, RPC-quiet otherwise.
               setInterval(function () {
                  if (_state.repairs !== lastAggRepairs) {
                     lastAggRepairs = _state.repairs;
                     jslog(TAG + ' REPAIR-AGG total=' + _state.repairs
                        + ' holes=' + _state.holes + ' gen=' + pageGen());
                  }
               }, 60000);
            })
            .fail(function () {});
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1f26339b */
