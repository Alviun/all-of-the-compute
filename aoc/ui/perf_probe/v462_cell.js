(window._aocUiEntries = window._aocUiEntries || []).push('v462_cell');
// V-462 mock cell (gate mods.aoc.v462_cell, default OFF; G-657 p7):
// drives the EXACT shipped b7 flow (window._aocB7.makeB7) with mocked
// deps through four legs -- config-reject, delayed true + late class,
// master false, repeated callbacks. Reject/false must yield zero
// reopen/retry-timer/install; true exactly one reopen. Browser-local:
// no game state touched. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] V462CELL';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function mkApp() {
      var reopens = 0;
      var proto = {
         _updateCitizensArray: function () {},
         _onSortChanged: function () {}
      };
      return {
         app: {
            StonehearthCitizensView: {
               reopen: function () { reopens = reopens + 1; },
               proto: function () { return proto; }
            }
         },
         reopens: function () { return reopens; }
      };
   }

   function mkCall(mode) {   // 'true' | 'false' | 'fail'
      return function () {
         var obj = {};
         obj.done = function (cb) {
            if (mode !== 'fail') {
               cb({ 'mods.aoc.patches_enabled': (mode === 'true') });
            }
            return obj;
         };
         obj.fail = function (cb) {
            if (mode === 'fail') { cb(); }
            return obj;
         };
         return obj;
      };
   }

   function run() {
      if (!window._aocB7 || typeof window._aocB7.makeB7 !== 'function') {
         jslog(TAG + ' FAIL (export surface _aocB7 missing)');
         return;
      }
      var makeB7 = window._aocB7.makeB7;
      var pass = 0, fail = 0;
      function check(name, ok, detail) {
         if (ok) { pass++; jslog(TAG + ' ' + name + ' PASS'); }
         else { fail++; jslog(TAG + ' ' + name + ' FAIL ' + (detail || '')); }
      }

      // Leg 1: config-reject -- nothing touched.
      (function () {
         var m = mkApp();
         var b7 = makeB7({
            getApp: function () { return m.app; },
            call: mkCall('fail'),
            log: function () {},
            setTimeout: function () { throw new Error('timer i reject-leg'); }
         });
         var ok = true;
         try { b7.configGate(); } catch (e) { ok = false; }
         check('leg1_config_reject', ok && b7.state.installed === 0
            && b7.state.timers === 0 && m.reopens() === 0
            && b7.state.skipped === 'config_failed',
            JSON.stringify(b7.state));
      })();

      // Leg 2: master false -- nothing touched.
      (function () {
         var m = mkApp();
         var b7 = makeB7({
            getApp: function () { return m.app; },
            call: mkCall('false'),
            log: function () {},
            setTimeout: function () { throw new Error('timer i false-leg'); }
         });
         b7.configGate();
         check('leg2_master_false', b7.state.installed === 0
            && b7.state.timers === 0 && m.reopens() === 0
            && b7.state.skipped === 'master_off',
            JSON.stringify(b7.state));
      })();

      // Leg 3: delayed true + class appears late -- retry timer runs,
      // then exactly one install/reopen.
      (function () {
         var m = mkApp();
         var appVisible = false;
         var queue = [];
         var b7 = makeB7({
            getApp: function () { return appVisible ? m.app : null; },
            call: mkCall('true'),
            log: function () {},
            setTimeout: function (fn) { queue.push(fn); }
         });
         b7.configGate();
         // Three retries with the class hidden, then reveal it.
         var steps = 0;
         while (queue.length > 0 && steps < 10) {
            steps++;
            if (steps === 3) { appVisible = true; }
            var fn = queue.shift();
            fn();
         }
         check('leg3_late_class', b7.state.installed === 1
            && m.reopens() === 1 && b7.state.timers >= 3,
            JSON.stringify(b7.state) + ' reopens=' + m.reopens());

         // Leg 4: repeated callbacks on the SAME instance -- still one.
         b7.apply();
         b7.apply();
         b7.configGate();
         check('leg4_repeated', b7.state.installed === 1 && m.reopens() === 1,
            JSON.stringify(b7.state) + ' reopens=' + m.reopens());
      })();

      jslog(TAG + ' FINAL pass=' + pass + ' fail=' + fail);
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 1000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v462_cell')
            .done(function (o) {
               if (o && o['mods.aoc.v462_cell'] === true) { run(); }
            })
            .fail(function () {});
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1f70b56f */
