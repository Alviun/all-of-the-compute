(window._aocUiEntries = window._aocUiEntries || []).push('ui_chain_guard');
// Repairs a stock load race that can leave the HUD uninitialized.
// ACE creates the HUD only after place_camp_if_needed_command completes;
// a lost bridge response leaves that chain without a terminal view.
// After gameLoad, poll for StartMenu, CreateCamp or HelpCamera. If none
// appears, repeat the same stock RPC and preserve its original branches.
// Healthy boots pass one silent check and disarm the guard. Recovery stays
// on the current page because navigating from the incomplete state is unsafe.
// The guard acts on the game screen only: gameLoad also resolves on the title
// screen, where the stock chain never runs (see onGameScreen below).
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH ui_chain_guard';
   // Heal timing history: 25 s (original) -> 9 s (stable, many clean
   // heals) -> 4 s (player fast-heal order 2026-08-23). The 4 s
   // profile crashed natively on its first degraded boot: heal at
   // attempt 1 -> start-menu promise resolved -> engine fast-fail
   // 0xC0000409 ('decRef on a 0 refcount' in native json) 100 ms
   // later. The degraded pre-camp state is engine-fragile; entering
   // it earlier/deeper is what broke. REVERTED to the proven 9 s
   // profile until the G-409 service-owned redesign (repair the
   // blocked service generation-owned, no view/camp mutation while
   // gameLoad is pending) lands. The bulletinBoard-readiness gate
   // below is kept -- it fixed the start_menu:208 TypeError.
   var FIRST_CHECK_MS = 9000;
   var RETRY_MS = 6000;
   var MAX_ATTEMPTS = 12;
   var attempts = 0;
   var healedLogged = false;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // The stock chain runs only in the game screen's init (root_view.js).
   // gameLoad itself resolves on the title screen too, because
   // App._loadGameServices runs at app start. A replay there builds the
   // whole HUD under the title screen, and ACE's preload of the citizens
   // and mercantile windows then closes an open Settings window: App.View
   // dismisses every other 'exclusive' window when one is created
   // (Alviun 2026-11-22: Settings closed by itself at the main menu).
   function onGameScreen() {
      try {
         return typeof App.getCurrentScreenName === 'function'
            && App.getCurrentScreenName() === 'game';
      } catch (e) {
         return false;
      }
   }

   // The chain's terminal views: any of these present means the stock
   // chain completed (or camp placement is legitimately in progress).
   var TERMINAL_VIEWS = [
      'App.StonehearthStartMenuView',
      'App.StonehearthCreateCampView',
      'App.StonehearthHelpCameraView'
   ];

   function chainCompleted() {
      try {
         if ($('#startMenu').length > 0) { return true; }
         var cvs = App.gameView && App.gameView.get && App.gameView.get('childViews');
         if (!cvs) { return false; }
         var found = false;
         cvs.forEach(function (v) {
            var n = v && v.constructor ? v.constructor.toString() : '';
            if (TERMINAL_VIEWS.indexOf(n) >= 0) { found = true; }
         });
         return found;
      } catch (e) {
         return false;
      }
   }

   // G-409/start_menu.js:208: the rebuilt StartMenu reads
   // App.bulletinBoard.getTrace().progress(...) unguarded, and the
   // trace exists only after the bulletin-board RPC's continuation
   // (bulletin_board.js:42-45,66-70). Healing EARLIER must therefore
   // wait for that trace before rebuilding -- bounded (10 s) so a
   // genuinely dead bulletin RPC still lets the HUD heal (the menu
   // badge is then the only casualty, loudly logged).
   function whenBulletinReady(cb) {
      var waited = 0;
      function poll() {
         var ready = false;
         try {
            ready = !!(App.bulletinBoard && App.bulletinBoard.getTrace
               && App.bulletinBoard.getTrace());
         } catch (e) {}
         if (ready) { cb(); return; }
         waited += 500;
         if (waited >= 10000) {
            jslog(TAG + ' WARNING: bulletinBoard trace never became ready -- healing anyway (badge may be missing)');
            cb();
            return;
         }
         setTimeout(poll, 500);
      }
      poll();
   }

   // Exact replica of the stock continuation (ACE root_view.js:182-198),
   // verified line-by-line this session. No reload, no navigation.
   function replayStockChain() {
      radiant.call_obj('stonehearth.world_generation', 'place_camp_if_needed_command')
         .done(function (e) {
            if (chainCompleted()) {
               // The original (or an earlier retry's) response landed while
               // ours was in flight -- never double-add the view set.
               jslog(TAG + ' DIAG svar kom men kedjan var redan klar (attempt ' + attempts + ')');
               return;
            }
            if (e.result === true) {
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.stonehearth.tutorial')
                  .done(function (o) {
                     if (chainCompleted()) { return; }
                     var tutorial_config = o['mods.stonehearth.tutorial'];
                     if (tutorial_config && tutorial_config.hide_camera_tutorial) {
                        App.gameView.addView(App.StonehearthCreateCampView);
                     } else {
                        App.gameView.addView(App.StonehearthHelpCameraView);
                     }
                     jslog(TAG + ' HEALED camp-placement arm (attempt ' + attempts + ')');
                     healedLogged = true;
                  });
            } else {
               whenBulletinReady(function () {
                  if (chainCompleted()) { return; }
                  App.gameView.addCompleteViews();
                  jslog(TAG + ' HEALED addCompleteViews (attempt ' + attempts + ')');
                  healedLogged = true;
               });
            }
         });
   }

   function check() {
      // Left the game screen since arming: there is no chain to repair.
      if (!onGameScreen()) { return; }
      if (chainCompleted()) {
         if (attempts === 0) {
            jslog(TAG + ' OK (HUD-kedjan fullbordad utan ingripande)');
         } else if (!healedLogged) {
            // A retry's response is still in flight or the original landed
            // late; either way the HUD exists now.
            jslog(TAG + ' OK (kedjan klar efter ' + attempts + ' omforsok)');
         }
         return;
      }
      attempts++;
      if (attempts > MAX_ATTEMPTS) {
         jslog(TAG + ' GAVE UP (' + MAX_ATTEMPTS + ' retries, HUD chain never completed)');
         return;
      }
      jslog(TAG + ' DETECTED dead HUD chain (no terminal views) -- resending the stock RPC chain, attempt ' + attempts);
      replayStockChain();
      setTimeout(check, RETRY_MS);
   }

   var armed = false;

   function armChecks(why) {
      if (armed) { return; }
      // Shape guard: the replay relies on these exact stock surfaces.
      if (!App.gameView || typeof App.gameView.addCompleteViews !== 'function'
            || typeof radiant.call_obj !== 'function'
            || typeof App.getCurrentScreenName !== 'function') {
         jslog(TAG + ' SKIPPED (' + why + ': addCompleteViews/call_obj/getCurrentScreenName missing -- foreign shape)');
         return;
      }
      armed = true;
      jslog(TAG + ' ARMED via ' + why);
      setTimeout(check, why === 'gameLoad' ? FIRST_CHECK_MS : 1000);
   }

   function arm() {
      if (typeof App === 'undefined' || !App.waitForGameLoad
            || !App.StonehearthGameUiView) {
         setTimeout(arm, 2000);
         return;
      }
      App.waitForGameLoad().then(function () {
         if (onGameScreen()) { armChecks('gameLoad'); }
      });
      // The game screen entered later on this page (or its route arriving
      // after gameLoad): the stock init fires this event immediately before
      // it sends the chain's first RPC.
      $(document).one('stonehearthGameStarted', function () {
         armChecks('gameLoad');
      });

      // CONTAINMENT (G-539/G-540). A 20 s fallback used to arm the
      // replay even when the gameLoad promise never resolved. That is
      // exactly the wrong response to the failure it was written for:
      // App._loadGameServices gates gameLoad behind eight RPC/trace
      // legs -- Population, JobController, Catalog, BulletinBoard,
      // Presence, resource constants, happiness constants and job data
      // -- so an unresolved gameLoad means one of those legs is still
      // missing. Calling addCompleteViews() there BUILDS A VISIBLE BUT
      // HALF-INITIALIZED HUD on top of the very failure, and turns a
      // diagnosable hang into a plausible-looking broken UI.
      //
      // The remaining arm is deliberate: after gameLoad has resolved,
      // every readiness leg is in, and a replay can only be repairing
      // the camp/complete-views step that follows it.
      //
      // An unresolved gameLoad is now left visibly unresolved. The
      // root-cause work for that state is V-360's early-event-replay
      // bridge fix, not a widget-local retry.
      jslog(TAG + ' arming via gameLoad only (the 20 s fallback was removed, G-540)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_chain_guard')
                  .done(function (o2) {
                     if (o2['mods.aoc.ui_chain_guard'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     arm();
                  })
                  .fail(function () { arm(); });
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b734589e */
