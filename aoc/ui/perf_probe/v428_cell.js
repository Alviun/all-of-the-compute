(window._aocUiEntries = window._aocUiEntries || []).push('v428_cell');
(function () {
   'use strict';

   /*
      V-428 deterministic cell (gate mods.aoc.v428_cell, default OFF).

      The operator's environment runs ACE, where this patch correctly
      SKIPs -- so the ACE arm is a real negative control here, but the
      vanilla POSITIVE arm cannot be exercised by simply booting. It
      would need a vanilla environment, and toggling ACE off cascades
      the content mods the player's world depends on.

      So the positive arm is proven the way the V-360 cell proves its
      own: the SHIPPED wrapper (window._aocV428.makeWrapper) is driven
      against synthetic bodies that reproduce vanilla's two paths
      verbatim from mods.js:329-333 and :340-348. What is under test is
      the wrapper, and the wrapper is the whole patch -- the guards
      decide only whether it is installed.

      What each leg must show:
        no-change   exactly one return_to_main_menu intercepted, the
                    polling-off call passed through, exactly one title
                    navigation, and radiant.call restored;
        change      the confirmation callback runs AFTER _applyMods has
                    returned, so it must reach the REAL radiant.call and
                    still restart -- suppressing that would skip the
                    dependency/mixinto/init-script graph, which the
                    contract forbids;
        throw       a body that throws still restores radiant.call;
        nested      a second call inside the first must not leave a
                    wrapper behind.
   */

   var TAG = '[aoc] v428_cell';
   var RETURN_CALL = 'radiant:client:return_to_main_menu';
   var POLL_CALL = 'radiant:set_workshop_polling_enabled';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   var results = [];
   function check(name, ok, why) {
      results.push({ name: name, ok: !!ok, why: why || '' });
      if (!ok) { log('LEG FAIL ' + name + ' -- ' + (why || '')); }
   }

   function runAll() {
      var V = window._aocV428;
      var realCall = radiant.call;
      var realNavigate = App.navigate;

      // Every call the wrapper lets through is recorded here instead of
      // reaching the engine: the cell must never actually restart the
      // client or navigate the shell.
      var seen = [];
      var navs = 0;
      radiant.call = function (fn) {
         seen.push(fn);
         try { return $.Deferred().resolve({}).promise(); } catch (e) { return undefined; }
      };
      App.navigate = function (r) { navs++; };
      var stubCall = radiant.call;

      try {
         // --- vanilla no-change body (mods.js:329-333) ---
         var noChange = function () {
            radiant.call(POLL_CALL, false);
            radiant.call(RETURN_CALL);
            return;
         };
         seen = []; navs = 0;
         V.makeWrapper(noChange).call({});
         check('no-change: polling slapps igenom',
            seen.length === 1 && seen[0] === POLL_CALL,
            'sedda anrop=' + JSON.stringify(seen));
         check('no-change: omstart avlyssnad', seen.indexOf(RETURN_CALL) === -1,
            'return_to_main_menu nadde motorn');
         check('no-change: exakt en navigation', navs === 1, 'navs=' + navs);
         check('no-change: radiant.call aterstalld', radiant.call === stubCall,
            'wrappern lamnades kvar');

         // --- vanilla real-change body (mods.js:340-348) ---
         // The dialog's accept callback is captured during _applyMods
         // but INVOKED afterwards, which is the whole reason the
         // wrapper is restored in finally.
         var accept = null;
         var change = function () {
            accept = function () {
               radiant.call('radiant:set_config', 'mods.x.enabled', true);
               radiant.call(POLL_CALL, false);
               radiant.call(RETURN_CALL);
            };
            return;
         };
         seen = []; navs = 0;
         V.makeWrapper(change).call({});
         check('andring: inget avlyssnat under _applyMods',
            seen.length === 0 && navs === 0,
            'sedda=' + JSON.stringify(seen) + ' navs=' + navs);
         accept();
         check('andring: omstarten nar motorn efterat',
            seen.indexOf(RETURN_CALL) !== -1,
            'omstarten undertrycktes -- beroendegrafen hade hoppats over');
         check('andring: ingen navigation', navs === 0, 'navs=' + navs);

         // --- a throwing body must still restore ---
         seen = []; navs = 0;
         var threw = false;
         try {
            V.makeWrapper(function () { throw new Error('v428cell'); }).call({});
         } catch (e) { threw = true; }
         check('kast: felet propagerar', threw, 'wrappern slukade felet');
         check('kast: radiant.call aterstalld', radiant.call === stubCall,
            'wrappern lamnades kvar efter kast');

         // --- nested invocation must not strand a wrapper ---
         seen = []; navs = 0;
         var inner = V.makeWrapper(function () {
            radiant.call(POLL_CALL, false);
            radiant.call(RETURN_CALL);
         });
         var outer = V.makeWrapper(function () { inner.call({}); });
         outer.call({});
         check('nastlad: radiant.call aterstalld', radiant.call === stubCall,
            'nastlad wrapper lamnades kvar');
         check('nastlad: omstart avlyssnad', seen.indexOf(RETURN_CALL) === -1,
            'sedda=' + JSON.stringify(seen));
      } finally {
         radiant.call = realCall;
         App.navigate = realNavigate;
      }

      var pass = 0;
      for (var i = 0; i < results.length; i++) { if (results[i].ok) { pass++; } }
      log('V428CELL ' + (pass === results.length ? 'PASS' : 'FAIL')
         + ' schema=1 legs=' + results.length + ' pass=' + pass
         + ' | vanilla-positiv-arm=syntetisk, ACE-arm=verklig');
      window._aocV428CellResults = results;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         radiant.call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.v428_cell !== true) { return; }
               setTimeout(function () {
                  if (!window._aocV428 || !window._aocV428.makeWrapper) {
                     log('V428CELL FAIL patchen ar inte laddad -- ingen testyta');
                     return;
                  }
                  if (typeof App === 'undefined' || typeof App.navigate !== 'function') {
                     log('V428CELL FAIL App.navigate saknas');
                     return;
                  }
                  try { runAll(); } catch (e) { log('V428CELL FAIL korfel: ' + e); }
               }, 4000);
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e40fa63 */
