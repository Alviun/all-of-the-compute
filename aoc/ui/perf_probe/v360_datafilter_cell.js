(window._aocUiEntries = window._aocUiEntries || []).push('v360_datafilter_cell');
// V-360 pre-parser repair scanner + disposable cell (gate
// mods.aoc.v360_df_cell, default OFF; G-661 p6). The native response
// encoder can emit a key with NO value ('"k":,' / '"k":}') for
// boxed/undecided fields -- invalid JSON that strands the caller's
// deferred BEFORE stock's .done registers the call id. The eventual
// barrier (NOT built here) would be an exact /r/call-scoped
// ajaxPrefilter/dataFilter running this scanner so stock's own .done
// and _pendingCalls still run. Per the verdict: cell first, no product
// branch before an all-green cell plus a naturally relevant body.
//
// The scanner is a character-level state machine -- NOT a regex -- so
// string literals (with escapes) are never mutated. It inserts the
// single allowlisted repair form 'null' where a value is missing
// between ':' and ',' / '}' / ']' OUTSIDE strings. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] V360DFCELL';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Returns { text, changed, repairs } -- text unchanged when no hole.
   function repairEmptyValues(s) {
      if (typeof s !== 'string' || s.length === 0) {
         return { text: s, changed: false, repairs: 0 };
      }
      var out = null;      // lazily created on first repair
      var last = 0;        // start of the unc copied span
      var inStr = false;
      var esc = false;
      var repairs = 0;
      var expectValue = false;   // saw ':' outside a string; skipping ws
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
               // Missing value: splice in null before this char. When
               // the hole is ':,}' / ':,]' the comma itself is part of
               // the encoder damage -- look ahead past whitespace and
               // drop it, or we would manufacture a trailing comma.
               if (out === null) { out = ''; }
               out += s.substring(last, i) + 'null';
               last = i;
               if (ch === ',') {
                  var j = i + 1;
                  while (j < s.length) {
                     var cj = s.charAt(j);
                     if (cj === ' ' || cj === '\t' || cj === '\r' || cj === '\n') { j++; }
                     else { break; }
                  }
                  if (j < s.length && (s.charAt(j) === '}' || s.charAt(j) === ']')) {
                     last = i + 1;   // skip the damaged comma
                  }
               }
               repairs++;
            }
            expectValue = false;
            // fall through: current char handled as normal below
         }
         if (ch === ':') { expectValue = true; }
      }
      if (repairs === 0) {
         return { text: s, changed: false, repairs: 0 };
      }
      out += s.substring(last);
      return { text: out, changed: true, repairs: repairs };
   }

   // G-663 p5: no export in the normal default-off surface -- the
   // scanner is published only when the cell gate answers true (below).

   function run() {
      window._aocV360Scan = repairEmptyValues;
      var pass = 0, fail = 0;
      function leg(name, input, expectText, expectChanged) {
         var r = repairEmptyValues(input);
         var okParse = true;
         if (expectChanged) {
            try { JSON.parse(r.text); } catch (e) { okParse = false; }
         }
         var ok = (r.text === expectText) && (r.changed === expectChanged) && okParse;
         if (ok) { pass++; jslog(TAG + ' ' + name + ' PASS'); }
         else {
            fail++;
            jslog(TAG + ' ' + name + ' FAIL fick=' + JSON.stringify(r.text).substring(0, 90)
               + ' changed=' + r.changed + ' parse=' + okParse);
         }
      }

      // 1-2: the two naturally observed hole shapes.
      leg('leg1_is_host', '{"is_host":,"id":"player_1"}',
         '{"is_host":null,"id":"player_1"}', true);
      leg('leg2_game_joined', '{"route":"game","game_joined":}',
         '{"route":"game","game_joined":null}', true);
      // 3-4: NEGATIVES -- hole-lookalikes inside string literals.
      leg('leg3_neg_strang', '{"a":"x:,y","b":1}', '{"a":"x:,y","b":1}', false);
      leg('leg4_neg_escaped', '{"a":"q\\":,","b":2}', '{"a":"q\\":,","b":2}', false);
      // 5: nested + array holes, structure preserved.
      leg('leg5_nested_array', '{"a":[1,{"b":,}],"c":{"d":}}',
         '{"a":[1,{"b":null}],"c":{"d":null}}', true);
      // 6: valid JSON passes through byte-identical.
      leg('leg6_giltig', '{"a":{"b":[1,2]},"c":"x"}', '{"a":{"b":[1,2]},"c":"x"}', false);
      // 7: non-JSON body untouched.
      leg('leg7_icke_json', '<html>fel</html>', '<html>fel</html>', false);
      // 8: deferred-registration shape with a hole.
      leg('leg8_deferred_reg', '{"type":"radiant_call_deferred","call_id":}',
         '{"type":"radiant_call_deferred","call_id":null}', true);
      // 9: hole in array position value.
      leg('leg9_array_varde', '{"a":[,1]}', '{"a":[,1]}', false);
      // 10: whitespace between colon and hole.
      leg('leg10_ws_hal', '{"k": ,"m":1}', '{"k": null,"m":1}', true);
      // 11: empty object/array untouched.
      leg('leg11_tomma', '{"a":{},"b":[]}', '{"a":{},"b":[]}', false);
      // 12: multiple holes in one body.
      leg('leg12_flera', '{"x":,"y":,"z":1}', '{"x":null,"y":null,"z":1}', true);

      jslog(TAG + ' FINAL pass=' + pass + ' fail=' + fail);
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 1000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v360_df_cell')
            .done(function (o) {
               if (o && o['mods.aoc.v360_df_cell'] === true) { run(); }
            })
            .fail(function () {});
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e571db6a */
