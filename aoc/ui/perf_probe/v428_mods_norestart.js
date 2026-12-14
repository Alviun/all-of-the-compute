(window._aocUiEntries = window._aocUiEntries || []).push('v428_mods_norestart');
(function () {
   'use strict';

   /*
      V-428 vanilla Mods: no-change should not restart the game
      (gate mods.aoc.v428_fix, default ON; false = kill switch).

      THE BUG, in vanilla only. StonehearthModsView._applyMods
      (references/stonehearth/ui/shell/mods/mods.js:275-356) collects
      the checkbox deltas, and when there are none it takes the early
      exit at :329-333:

         if (modChanges.length <= 0) {
            radiant.call('radiant:set_workshop_polling_enabled', false);
            radiant.call('radiant:client:return_to_main_menu');
            return;
         }

      `return_to_main_menu` tears down client and server, rebuilds the
      resource graph and restarts the UI -- a full native restart for a
      dialog the player closed without changing anything. Two title
      screen carriers timed the same native return at 23,573 s and
      24,177 s, which is the scale of what is being spent.

      ACE ALREADY DOES THE RIGHT THING (ace mods.js:333-339): it
      comments out the restart and calls App.navigate('shell/title').
      So ACE is a pure negative control and this patch must SKIP under
      it -- there is nothing to fix and two fixes would collide.

      THE FIX, kept as small as the contract allows. Only the
      SYNCHRONOUS zero-change path is touched: radiant.call is wrapped
      for the duration of one _applyMods invocation, the single
      `radiant:client:return_to_main_menu` is intercepted, and title
      navigation replaces it. Everything else -- including
      set_workshop_polling_enabled -- passes through untouched.

      The wrapper is restored in `finally`, which is what keeps the REAL
      change path safe: the confirmation dialog's accept callback
      (:340-348) also calls return_to_main_menu, but it runs later,
      after _applyMods has returned and the wrapper is already gone. A
      genuine mod change still writes its configs and still restarts,
      exactly as stock does. That is deliberate -- the dependency,
      alias, mixinto and init-script graph may never be skipped when
      anything actually changed.

      FAIL-OPEN. ACE present, an unrecognised body, a missing
      App.navigate or a foreign wrapper all leave stock completely
      alone.
   */

   var TAG = '[aoc] PATCH v428_fix';
   var RETURN_CALL = 'radiant:client:return_to_main_menu';

   // Body markers for the exact vanilla v949 shape. The ACE marker is
   // listed as a NEGATIVE: if the live body already navigates to the
   // title screen, it is not the body this patch was written against.
   var REQUIRED = [
      'modChanges.length <= 0',
      "radiant.call('radiant:set_workshop_polling_enabled', false)",
      "radiant.call('" + RETURN_CALL + "')"
   ];
   var FORBIDDEN = ["App.navigate('shell/title')"];

   // Set only by this script's own config read (G-549 p3).
   var exposeTest = false;

   var counters = { applies: 0, intercepted: 0, navigated: 0,
                    passthrough: 0, restore_fail: 0, delivered: 0 };
   window._aocV428 = { counters: counters };
   // A session that runs either V-428 cell drives the wrapper itself: no product receipt there.
   var receiptsAllowed = true;

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   function bodyOk(fn) {
      var src;
      try { src = fn.toString(); } catch (e) { return false; }
      for (var i = 0; i < REQUIRED.length; i++) {
         if (src.indexOf(REQUIRED[i]) === -1) { return false; }
      }
      for (var j = 0; j < FORBIDDEN.length; j++) {
         if (src.indexOf(FORBIDDEN[j]) !== -1) { return false; }
      }
      return true;
   }

   // Exposed so the cell can drive the exact shipped wrapper against a
   // synthetic body instead of a copy of it.
   function makeWrapper(orig) {
      return function () {
         counters.applies++;
         var realCall = radiant.call;
         var intercepted = false;

         radiant.call = function (fn) {
            if (fn === RETURN_CALL) {
               // Swallow ONLY this call. A resolved deferred is
               // returned so a caller that chains off it behaves as if
               // the request succeeded -- stock ignores the result
               // here, but a third-party wrapper might not.
               intercepted = true;
               counters.intercepted++;
               try { return $.Deferred().resolve({}).promise(); } catch (eD) { return undefined; }
            }
            counters.passthrough++;
            return realCall.apply(this, arguments);
         };

         try {
            return orig.apply(this, arguments);
         } finally {
            // Restoring here is what protects the REAL change path: the
            // confirmation callback runs after this returns.
            if (radiant.call !== realCall) {
               var mine = radiant.call;
               radiant.call = realCall;
               if (mine !== realCall && typeof mine !== 'function') {
                  counters.restore_fail++;
               }
            }
            if (intercepted) {
               try {
                  App.navigate('shell/title');
                  counters.navigated++;
                  if (receiptsAllowed && counters.delivered === 0) {
                     counters.delivered = 1;
                     log('V428 DELIVERED #1 zero-change Mods apply went to the title screen instead of a native restart');
                  }
               } catch (eN) {
                  // Navigation failed after the restart was already
                  // suppressed: send the player back the stock way
                  // rather than stranding them on the mods screen.
                  counters.restore_fail++;
                  try { realCall(RETURN_CALL); } catch (eR) {}
               }
            }
         }
      };
   }

   // Returns true only when there is nothing left to wait for: either
   // the patch installed, or the shape is genuinely foreign.
   //
   // App.navigate is defined in stonehearth/ui/root/js/root_view.js and
   // is NOT present when this script first evaluates. The earlier form
   // returned true for a missing navigate, which the caller reads as
   // "done" -- so the poll stopped permanently and the patch never
   // installed even though the function appeared moments later.
   function install() {
      if (typeof App === 'undefined' || !App.StonehearthModsView) {
         return false;
      }
      if (typeof App.navigate !== 'function') {
         return false;   // not ready yet -- keep polling
      }
      var proto = App.StonehearthModsView.proto
         ? App.StonehearthModsView.proto()
         : (App.StonehearthModsView.prototype || null);
      if (!proto || typeof proto._applyMods !== 'function') {
         log('SKIPPED (_applyMods saknas -- frammande form)');
         return true;
      }
      if (proto._aocV428) { return true; }
      if (!bodyOk(proto._applyMods)) {
         log('SKIPPED (kroppen matchar inte vanilla v949 -- ACE eller drift)');
         return true;
      }

      proto._aocV428 = true;
      var orig = proto._applyMods;
      proto._applyMods = makeWrapper(orig);
      // TEST SURFACE ONLY ON REQUEST (G-549 p3). Both forms used to be
      // published whenever v428_fix was on, so every normal session
      // carried a writable handle to the unwrapped stock body. They are
      // exposed only when the DOM cell's gate was read true by THIS
      // script's own config answer, and the cell scrubs them after use.
      if (exposeTest) {
         window._aocV428.original = orig;
         window._aocV428.patched = proto._applyMods;
      }
      log('INSTALLED (vanilla no-change gar till title i stallet for native omstart; testyta='
         + exposeTest + ')');
      return true;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) { return; }
               // Default ON since 2026-09-28 (C-720 path); an explicit false is the kill switch.
               if (cfg.v428_fix === false) { log('SKIPPED (kill switch mods.aoc.v428_fix=false)'); return; }
               exposeTest = (cfg.v428_dom_cell === true);
               receiptsAllowed = !(cfg.v428_dom_cell === true || cfg.v428_cell === true);
               // The synthetic cell needs only makeWrapper; same rule.
               if (exposeTest || cfg.v428_cell === true) {
                  window._aocV428.makeWrapper = makeWrapper;
               }

               // ACE is the negative control: its own override already
               // navigates instead of restarting. ACE publishes itself
               // as a UI global (see its getModConfigSetting usage),
               // not on App. The body guard would catch ACE anyway via
               // its App.navigate marker; this check exists so the SKIP
               // reason in the log is the true one.
               if (typeof stonehearth_ace !== 'undefined') {
                  log('SKIPPED (ACE aktiv -- stocken ar redan korrekt)');
                  return;
               }

               var tries = 0;
               (function poll() {
                  if (install()) { return; }
                  if (++tries < 60) { setTimeout(poll, 1000); }
                  else {
                     // Say WHICH surface never arrived; "the view never
                     // showed up" was wrong when it was App.navigate.
                     log('SKIPPED efter ' + tries + ' forsok (vy='
                        + (typeof App !== 'undefined' && !!App.StonehearthModsView)
                        + ' navigate=' + (typeof App !== 'undefined' && typeof App.navigate === 'function')
                        + ')');
                  }
               })();
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 47c0d1fc */
