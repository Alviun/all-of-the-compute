(window._aocUiEntries = window._aocUiEntries || []).push('v297_svprobe');
// V-297 client half: trace the synthetic attest store and verify the
// _sv underscore contract at runtime. Publics must arrive with exact
// type/value; every underscore-private must be ABSENT. All bridge work
// after document.ready (M13); results go through browser_log.
(function () {
   'use strict';

   function jslog(msg) {
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
      try { console.log(msg); } catch (e2) {}
   }

   function verify(data) {
      var pubFails = [];
      var keys = [];
      var k;
      for (k in data) {
         if (Object.prototype.hasOwnProperty.call(data, k)) { keys.push(k); }
      }
      // Exact publics: presence + type + value.
      if (typeof data.pub_num !== 'number' || data.pub_num !== 42) {
         pubFails.push('pub_num=' + String(data.pub_num));
      }
      if (typeof data.pub_str !== 'string' || data.pub_str !== 'attest') {
         pubFails.push('pub_str=' + String(data.pub_str));
      }
      if (!data.pub_tbl || typeof data.pub_tbl !== 'object' || data.pub_tbl.a !== 1) {
         pubFails.push('pub_tbl');
      }
      // Fail-closed on any visible USER private: single leading
      // underscore. Double-underscore keys are the remoting layer's own
      // meta (__self/__type/__controller, live-attested 2026-08-20) and
      // are characterized separately, never counted as user leaks.
      var leaked = [];
      var meta = [];
      for (var i = 0; i < keys.length; i++) {
         if (keys[i].charAt(0) === '_') {
            if (keys[i].charAt(1) === '_') { meta.push(keys[i]); }
            else { leaked.push(keys[i]); }
         }
      }
      var verdict = (pubFails.length === 0 && leaked.length === 0) ? 'PASS' : 'FAIL';
      jslog('[aoc] V297PROBE RESULT ' + verdict
         + ' pubs_ok=' + (pubFails.length === 0 ? 1 : 0)
         + ' priv_leaked=' + leaked.length
         + ' meta=[' + meta.join(',') + ']'
         + ' keys=[' + keys.join(',') + ']'
         + (pubFails.length ? ' pub_fails=[' + pubFails.join('; ') + ']' : '')
         + (leaked.length ? ' leaked=[' + leaked.join(',') + ']' : ''));
   }

   function start() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(start, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v297_probe')
         .done(function (o) {
            if (!o || o['mods.aoc.v297_probe'] !== true) { return; }
            radiant.call('aoc:v297_get_probe')
               .done(function (resp) {
                  if (!resp || !resp.store) {
                     jslog('[aoc] V297PROBE RESULT FAIL store_unavailable=1');
                     return;
                  }
                  try {
                     var trace = new RadiantTrace();
                     var answered = false;
                     trace.traceUri(resp.store, {})
                        .progress(function (data) {
                           if (answered) { return; }
                           answered = true;
                           try { verify(data || {}); } catch (eV) {
                              jslog('[aoc] V297PROBE RESULT FAIL verify_error=' + eV);
                           }
                           try { trace.destroy(); } catch (e5) {}
                        });
                     setTimeout(function () {
                        if (!answered) {
                           answered = true;
                           jslog('[aoc] V297PROBE RESULT FAIL no_payload_60s=1');
                           try { trace.destroy(); } catch (e7) {}
                        }
                     }, 60000);
                  } catch (e3) {
                     jslog('[aoc] V297PROBE RESULT FAIL trace_error=' + e3);
                  }
               });
         });
   }

   $(document).ready(function () {
      setTimeout(start, 5000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 55d31cbd */
