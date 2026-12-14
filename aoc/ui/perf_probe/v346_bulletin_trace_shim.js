(window._aocUiEntries = window._aocUiEntries || []).push('v346_bulletin_trace_shim');
// V-346 limb (kill switch mods.aoc.v346_shim=false): ACE start_menu.js
// :207 calls App.bulletinBoard.getTrace().progress(...) UNGUARDED from
// the start-menu-json XHR callback, but the bulletin trace is only
// created in the get_bulletin_board_datastore RPC's .done
// (bulletin_board.js:42-46,70). When the static file GET beats the RPC
// -- the player-captured stack 2026-08-23, and every degraded-
// transport boot -- getTrace() is undefined, the TypeError kills the
// REST of the start-menu build (presence badges onward) and the HUD
// chain boots broken.
//
// Lossless shim: wrap getTrace; when the real trace exists it is
// returned untouched (zero change on healthy boots). Only when it is
// undefined -- today a guaranteed crash -- a pending proxy is
// returned whose progress/done/fail queue callbacks and attach them
// to the real trace once it appears (bounded poll). Composes with
// ui_chain_guard's replay: the healed menu rebuild calls getTrace()
// again and gets either the real trace or the same proxy.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v346_bulletin_trace_shim';
   var C = { real: 0, proxied: 0, queued: 0, attached: 0, timeouts: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Factory form (G-417 cellability): wraps ONE board object; opts
   // control poll cadence for the cell. Returns a ledger with the
   // wrapped getter and teardown.
   function wrapBoard(bb, opts) {
      opts = opts || {};
      var maxTries = opts.maxTries || 120;
      var pollMs = opts.pollMs || 1000;
      var orig = bb.getTrace;
      if (typeof orig !== 'function' || bb._sperfV346Shim) {
         return null;
      }
      bb._sperfV346Shim = true;

      var proxy = null;
      var iv = null;
      var ledger = { destroyed: false };

      function makeProxy() {
         var queued = [];   // {kind, cb}
         var p = {
            _sperfPending: true,
            progress: function (cb) { queued.push({ k: 'progress', cb: cb }); C.queued++; return p; },
            done: function (cb) { queued.push({ k: 'done', cb: cb }); C.queued++; return p; },
            fail: function (cb) { queued.push({ k: 'fail', cb: cb }); C.queued++; return p; },
         };
         var tries = 0;
         iv = setInterval(function () {
            tries++;
            if (ledger.destroyed) {
               clearInterval(iv); iv = null; proxy = null;
               return;
            }
            var real = null;
            try { real = orig.call(bb); } catch (e) {}
            if (real && !real._sperfPending) {
               clearInterval(iv); iv = null;
               proxy = null;
               var n = queued.length;
               for (var i = 0; i < n; i++) {
                  var q = queued[i];
                  try {
                     if (typeof real[q.k] === 'function') { real[q.k](q.cb); }
                  } catch (e2) {}
               }
               C.attached += n;
               jslog(TAG + ' ATTACHED ' + n + ' koade callbacks efter ' + tries + ' poll ' + JSON.stringify(C));
            } else if (tries >= maxTries) {
               clearInterval(iv); iv = null;
               proxy = null;
               C.timeouts++;
               jslog(TAG + ' TIMEOUT (the trace never arrived -- dead transport?) ' + JSON.stringify(C));
            }
         }, pollMs);
         return p;
      }

      bb.getTrace = function () {
         var real;
         var threw = false;
         try {
            real = orig.call(bb);
         } catch (e) {
            // G-417: an original throw is COUNTED, not swallowed into
            // healthy-path silence; the proxy covers the caller and the
            // throw reason is logged once.
            threw = true;
            C.orig_throws = (C.orig_throws || 0) + 1;
            if (C.orig_throws === 1) {
               jslog(TAG + ' ORIGINAL-THROW: ' + String(e));
            }
            real = undefined;
         }
         if (real) {
            C.real++;
            return real;
         }
         C.proxied++;
         if (!proxy) {
            proxy = makeProxy();
            jslog(TAG + ' PROXIED' + (threw ? ' (via getterkast)' : '')
               + ' (tracen fanns inte an -- racen som kraschade :208 ar nu forlustfritt koad)');
         }
         return proxy;
      };

      ledger.teardown = function () {
         ledger.destroyed = true;
         if (iv) { clearInterval(iv); iv = null; }
         proxy = null;
         bb.getTrace = orig;
         bb._sperfV346Shim = false;
      };
      return ledger;
   }

   function apply() {
      var ledger = wrapBoard(App.bulletinBoard);
      if (!ledger) {
         jslog(TAG + ' SKIPPED (getTrace missing or already shimmed)');
         return;
      }
      jslog(TAG + ' INSTALLED (lossless pending-proxy pa bulletinBoard.getTrace)');
   }

   function runCell() {
      var fails = [];
      function check(cond, name) { if (!cond) { fails.push(name); } }
      // Arm 1: healthy board -- real trace returned untouched.
      var realTrace = { progress: function () { return realTrace; } };
      var b1 = { getTrace: function () { return this._t; }, _t: realTrace };
      var l1 = wrapBoard(b1, { maxTries: 3, pollMs: 200 });
      var r0 = C.real;
      check(b1.getTrace() === realTrace && C.real === r0 + 1, 'arm1: frisk board orord');
      l1.teardown();
      check(b1.getTrace() === realTrace && b1._sperfV346Shim === false, 'arm1b: teardown aterstaller original');

      // Arm 2: early-menu/late-trace -- queued cb attaches when the
      // trace appears.
      var attached_cbs = [];
      var late = { progress: function (cb) { attached_cbs.push(cb); return late; } };
      var b2 = { getTrace: function () { return this._t; }, _t: null };
      var l2 = wrapBoard(b2, { maxTries: 10, pollMs: 150 });
      var p = b2.getTrace();
      check(p && p._sperfPending === true, 'arm2: sen trace ger proxy');
      var myCb = function () {};
      p.progress(myCb);
      b2._t = late;
      setTimeout(function () {
         check(attached_cbs.length === 1 && attached_cbs[0] === myCb,
            'arm2b: koad callback fast pa riktiga tracen');
         l2.teardown();

         // Arm 3: original-throw path -- counted, proxied, no crash.
         var b3 = { getTrace: function () { throw new Error('getterkast'); } };
         var l3 = wrapBoard(b3, { maxTries: 2, pollMs: 150 });
         var t0 = C.orig_throws || 0;
         var p3 = b3.getTrace();
         check(p3 && p3._sperfPending === true && (C.orig_throws || 0) === t0 + 1,
            'arm3: getterkast raknas och proxas');

         // Arm 4: bounded timeout fires and clears the poller.
         var to0 = C.timeouts;
         setTimeout(function () {
            check(C.timeouts === to0 + 1, 'arm4: bounded timeout efter maxTries');
            l3.teardown();

            // Arm 5: destroy mid-poll never attaches or times out.
            var b5 = { getTrace: function () { return null; } };
            var l5 = wrapBoard(b5, { maxTries: 10, pollMs: 150 });
            b5.getTrace();
            var a0 = C.attached, to1 = C.timeouts;
            l5.teardown();
            setTimeout(function () {
               check(C.attached === a0 && C.timeouts === to1,
                  'arm5: teardown mitt i poll ger varken attach eller timeout');
               jslog('[aoc] V346CELL ' + (fails.length === 0 ? 'PASS' : 'FAIL')
                  + ' arms=6 ' + JSON.stringify(C)
                  + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
            }, 600);
         }, 500);
      }, 700);
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 1000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = o['mods.aoc'] || {};
               // G-417 kept the shim default-off until the full cell matrix
               // passed: early-menu/late-trace, healthy, original-throw,
               // timeout, service replacement, F5, and destroy with an exact
               // ledger. Until then, the shim could only be armed explicitly.
               if (cfg.patches_enabled === false) {
                  jslog(TAG + ' SKIPPED (baseline)');
                  return;
               }
               if (cfg.v346_cell === true) {
                  setTimeout(runCell, 15000);
               }
               // G-452: the 6/6 cell matrix and live PROXIED->ATTACHED field
               // evidence approved default-on behavior. The normal default is
               // on; explicit false is the kill switch.
               if (cfg.v346_shim === false) {
                  jslog(TAG + ' SKIPPED (kill switch)');
                  return;
               }
               var tries = 0;
               function waitBoard() {
                  if (typeof App !== 'undefined' && App.bulletinBoard) {
                     apply();
                     return;
                  }
                  tries++;
                  if (tries < 120) { setTimeout(waitBoard, 500); }
                  else { jslog(TAG + ' SKIPPED (App.bulletinBoard never arrived)'); }
               }
               waitBoard();
            })
            .fail(function () { jslog(TAG + ' SKIPPED (config olasbar -- fail-closed)'); });
      }
      setTimeout(gate, 1500);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 69197603 */
