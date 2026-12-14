(window._aocUiEntries = window._aocUiEntries || []).push('v360_ge_cell');
// V-360 get_events integration cell (gate mods.aoc.v360_ge_cell,
// default OFF -- G-670 p5 + G-672 p3/p4). Drives REAL $.ajax requests
// through the REAL jQuery converter chain and the stock dispatch form
// of radiant/object.js ($.each + $(top).trigger + a cell-local
// pendingCalls analog). A cell-local ajaxTransport serves bodies for
// requests carrying the explicit aocBody field (G-672 p3: transport
// marker field, not a URL substring); the cell URL is the EXACT real
// endpoint so the production URL gate wraps cell requests too.
//
// Leg groups:
//  - U1: exact-endpoint URL gate truth table (G-672 p3).
//  - legs 1-5: production-instance post-arm/off behavior (G-670 p5).
//  - B1-B6: bounded self-bootstrap contract (G-672 p4b), driven as
//    SANDBOX instances built by the production factory over the real
//    stock converter -- identical code, but a forged gate terminal can
//    never arm the real candidate.
(function () {
   'use strict';
   var TAG = '[aoc] V360GECELL';
   var CELL_URL = '/r/call/?fn=radiant:get_events&aoc_cell=1';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function run() {
      var pass = 0, fail = 0, done = 0, total = 0;
      function isArmed() {
         try { return !!(window._aocV360GeState && window._aocV360GeState().armed); }
         catch (e) { return false; }
      }

      // Cell-local transport: serve options.aocBody for marked requests.
      $.ajaxTransport('json', function (options) {
         if (typeof options.aocBody !== 'string') {
            return;   // not ours: fall through to the real transport
         }
         return {
            send: function (headers, complete) {
               complete(200, 'success', { text: options.aocBody });
            },
            abort: function () {}
         };
      });

      function leg(name, fn) {
         total++;
         try { fn(); }
         catch (e) {
            fail++;
            done++;   // a sync throw must not starve the FINAL row
            jslog(TAG + ' ' + name + ' FAIL korfel=' + e);
            finishMaybe();
         }
      }
      function ok(name, cond, detail) {
         done++;
         if (cond) { pass++; jslog(TAG + ' ' + name + ' PASS'); }
         else { fail++; jslog(TAG + ' ' + name + ' FAIL ' + (detail || '')); }
         finishMaybe();
      }
      function finishMaybe() {
         if (done >= total) {
            jslog(TAG + ' FINAL pass=' + pass + ' fail=' + fail
               + ' armed=' + isArmed() + ' state=' + JSON.stringify(
                  window._aocV360GeState ? window._aocV360GeState() : null));
         }
      }
      function req(body, extra) {
         return $.ajax($.extend({
            url: CELL_URL,
            dataType: 'json',
            aocBody: body
         }, extra || {}));
      }

      // U1: the exact-endpoint gate's truth table (G-672 p3).
      leg('U1_urlgrind', function () {
         var g = window._aocV360GeUrlGate;
         if (typeof g !== 'function') { ok('U1_urlgrind', false, 'grinden saknas'); return; }
         var t = [
            ['/r/call/?fn=radiant:get_events', true],
            ['/r/call/?fn=radiant%3Aget_events', true],
            [CELL_URL, true],
            ['/r/call/?fn=radiant:get_eventsx', false],
            ['/r/call/?fn=radiant:get_events&fn=radiant:get_events', false],
            ['/r/other/?fn=radiant:get_events', false],
            ['/r/call/extra?fn=radiant:get_events', false],
            ['/r/call/', false]
         ];
         var bad = [];
         for (var i = 0; i < t.length; i++) {
            if (g(t[i][0]) !== t[i][1]) { bad.push(t[i][0]); }
         }
         ok('U1_urlgrind', bad.length === 0, 'fel pa: ' + bad.join(' '));
      });

      // Leg 1: poisoned batch, >=3 ordered events + one hole; exactly-
      // once ordered delivery through stock dispatch when armed.
      leg('leg1_forgiftad_batch', function () {
         var batch = '[{"type":"aoc_ge_evt","data":{"call_id":901,"v":1}},'
            + '{"type":"aoc_ge_evt","data":{"call_id":902,"v":}},'
            + '{"type":"aoc_ge_evt","data":{"call_id":903,"v":3}}]';
         var seen = [];
         var pend = {};
         var resolves = 0;
         [901, 902, 903].forEach(function (id) {
            var d = $.Deferred();
            d.done(function () { resolves++; });
            pend[id] = d;
         });
         var h = function (e, o) {
            seen.push(o.call_id);
            if (pend[o.call_id]) { pend[o.call_id].resolve(o); delete pend[o.call_id]; }
         };
         $(top).on('aoc_ge_evt', h);
         req(batch)
            .done(function (data) {
               $.each(data, function (_, o) { $(top).trigger(o.type, o.data); });
               $(top).off('aoc_ge_evt', h);
               if (isArmed()) {
                  ok('leg1_forgiftad_batch',
                     seen.length === 3 && seen[0] === 901 && seen[1] === 902
                        && seen[2] === 903 && resolves === 3 && data[1].data.v === null,
                     'ordning=' + seen.join(',') + ' resolves=' + resolves);
               } else {
                  ok('leg1_forgiftad_batch', false, 'oparsbar batch levererades UTAN kandidat');
               }
            })
            .fail(function () {
               $(top).off('aoc_ge_evt', h);
               ok('leg1_forgiftad_batch', !isArmed() && resolves === 0,
                  'fail-gren med armed=' + isArmed());
            });
      });

      // Leg 2: valid batch -- identical, zero repair.
      leg('leg2_giltig_batch', function () {
         var batch = '[{"type":"aoc_ge_evt2","data":{"call_id":911,"v":"x"}},'
            + '{"type":"aoc_ge_evt2","data":{"call_id":912,"v":[1,2]}}]';
         var seen = [];
         var h = function (e, o) { seen.push(o.call_id); };
         $(top).on('aoc_ge_evt2', h);
         req(batch).done(function (data) {
            $.each(data, function (_, o) { $(top).trigger(o.type, o.data); });
            $(top).off('aoc_ge_evt2', h);
            ok('leg2_giltig_batch',
               seen.length === 2 && seen[0] === 911 && seen[1] === 912
                  && JSON.stringify(data) === JSON.stringify(JSON.parse(batch)),
               'ordning=' + seen.join(','));
         }).fail(function () {
            $(top).off('aoc_ge_evt2', h);
            ok('leg2_giltig_batch', false, 'giltig batch avvisades');
         });
      });

      // Leg 3: string/escape/nested/whitespace/multiple holes.
      leg('leg3_svara_hal', function () {
         var body = '{"a":"x:,y","b":"q\\":,","c":{"d": ,"e":[1,{"f":,}]},"g":,"h":1}';
         req(body).done(function (data) {
            if (!isArmed()) { ok('leg3_svara_hal', false, 'levererad utan kandidat'); return; }
            ok('leg3_svara_hal',
               data.a === 'x:,y' && data.b === 'q":,' && data.c.d === null
                  && data.c.e[1].f === null && data.g === null && data.h === 1,
               'data=' + JSON.stringify(data).substring(0, 80));
         }).fail(function () {
            ok('leg3_svara_hal', !isArmed(), 'fail-gren med armed=' + isArmed());
         });
      });

      // Leg 4: unsupported syntax -- original error must surface.
      leg('leg4_ostodd_syntax', function () {
         req('<html>trasig</html>')
            .done(function () { ok('leg4_ostodd_syntax', false, 'levererades'); })
            .fail(function () { ok('leg4_ostodd_syntax', true); });
      });

      // Leg 5: foreign converter -- candidate must not touch it.
      leg('leg5_frammande_konverter', function () {
         req('{"k":}', { converters: { 'text json': function (t) { return JSON.parse(t); } } })
            .done(function () { ok('leg5_frammande_konverter', false, 'levererades'); })
            .fail(function () { ok('leg5_frammande_konverter', true); });
      });

      // ---- B-legs (G-672 p4b): bounded self-bootstrap on SANDBOX
      // instances of the production factory. The sandbox converter is
      // request-local (foreign to the production prefilter), so a
      // forged gate terminal can never arm the real candidate.
      var STOCK = ($.ajaxSettings && $.ajaxSettings.converters)
         ? $.ajaxSettings.converters['text json'] : null;
      var factory = window._aocV360GeFactory;

      var GATE_OK = '{"type":"radiant_call_done","data":{"call_id":77,"data":{"mods.aoc":{"patches_enabled":true,"v360_getevents_fix":true}}}}';
      var HOLE_EVT = '{"type":"aoc_ge_b","data":{"call_id":801,"v":}}';
      var TAIL_EVT = '{"type":"aoc_ge_b","data":{"call_id":802,"v":2}}';

      function bootLeg(name, batchBody, expectDeliver, extraCheck) {
         leg(name, function () {
            if (typeof factory !== 'function' || typeof STOCK !== 'function') {
               ok(name, false, 'fabrik/stockkonverter saknas'); return;
            }
            var st = { armed: false, bootstrapped: false, repairs: 0, holes: 0 };
            var rows = 0;
            var conv = factory(STOCK, st, function () { rows++; });
            req(batchBody, { converters: { 'text json': conv } })
               .done(function (data) {
                  if (!expectDeliver) { ok(name, false, 'levererades trots ogiltig bootstrap'); return; }
                  var extra = extraCheck ? extraCheck(data, st, rows) : true;
                  ok(name, st.armed && st.bootstrapped && st.repairs === 1 && extra,
                     'armed=' + st.armed + ' repairs=' + st.repairs + ' rows=' + rows);
               })
               .fail(function () {
                  if (expectDeliver) { ok(name, false, 'giltig bootstrap avvisades'); return; }
                  ok(name, !st.armed && st.repairs === 0,
                     'armed=' + st.armed + ' repairs=' + st.repairs);
               });
         });
      }

      // B1: no terminal at all => original error, stays unarmed.
      bootLeg('B1_utan_terminal', '[' + HOLE_EVT + ',' + TAIL_EVT + ']', false);
      // B2: terminal present but own=false => refuse.
      bootLeg('B2_own_av',
         '[' + HOLE_EVT + ',{"type":"radiant_call_done","data":{"call_id":78,"data":{"mods.aoc":{"patches_enabled":true,"v360_getevents_fix":false}}}}]',
         false);
      // B2b (default ON, Alviun 2026-09-01): subtree WITHOUT the own key
      // must arm -- clean installs never set any mods.aoc key.
      bootLeg('B2b_nyckel_franvarande_armar',
         '[' + HOLE_EVT + ',{"type":"radiant_call_done","data":{"call_id":80,"data":{"mods.aoc":{"patches_enabled":true}}}},' + TAIL_EVT + ']',
         true);
      // B3: master off => refuse.
      bootLeg('B3_master_av',
         '[' + HOLE_EVT + ',{"type":"radiant_call_done","data":{"call_id":79,"data":{"mods.aoc":{"patches_enabled":false,"v360_getevents_fix":true}}}}]',
         false);
      // B4: duplicate terminals => refuse.
      bootLeg('B4_dubbel_terminal',
         '[' + HOLE_EVT + ',' + GATE_OK + ',' + GATE_OK + ']',
         false);
      // B5: malformed terminal (call_id missing) => refuse.
      bootLeg('B5_fel_shape',
         '[' + HOLE_EVT + ',{"type":"radiant_call_done","data":{"data":{"mods.aoc":{"patches_enabled":true,"v360_getevents_fix":true}}}}]',
         false);
      // B6: exactly one valid terminal => arm + deliver ONCE in order,
      // hole repaired, all three events dispatched exactly once.
      bootLeg('B6_giltig_bootstrap',
         '[' + HOLE_EVT + ',' + GATE_OK + ',' + TAIL_EVT + ']',
         true,
         function (data) {
            var seen = [];
            var h = function (e, o) { seen.push(o.call_id); };
            $(top).on('aoc_ge_b', h);
            $.each(data, function (_, o) { $(top).trigger(o.type, o.data); });
            $(top).off('aoc_ge_b', h);
            return data.length === 3 && data[0].data.v === null
               && seen.length === 2 && seen[0] === 801 && seen[1] === 802;
         });
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 1000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v360_ge_cell')
            .done(function (o) {
               if (o && o['mods.aoc.v360_ge_cell'] === true) {
                  // Give the candidate's async arming a beat so the
                  // armed/off mode read is stable, then run.
                  setTimeout(run, 4000);
               }
            })
            .fail(function () {});
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 27f9a0c4 */
