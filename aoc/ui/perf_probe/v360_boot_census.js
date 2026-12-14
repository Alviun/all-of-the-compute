(window._aocUiEntries = window._aocUiEntries || []).push('v360_boot_census');
(function () {
   'use strict';

   /*
      V-360 eight-leg readiness census (gate mods.aoc.v360_boot_census,
      default OFF).

      WHY. gameLoad is a barrier: App._loadGameServices
      (stonehearth/ui/root/js/app.js:239-320) builds one deferred per
      service and the HUD waits for all of them. A single dropped first
      response therefore stops the clock, the date, the weather,
      Citizens and the farm UI together, and from the outside every one
      of those looks like its own widget bug.

      The eight legs, in source order (app.js:244-290):
        1 population        StonehearthPopulation
        2 job_controller    StonehearthJobController
        3 catalog           StonehearthCatalog
        4 bulletin_board    StonehearthBulletinBoard
        5 presence          StonehearthPresenceClient
        6 resource_const    DataTrace stonehearth:data:resource_constants
        7 happiness_const   DataTrace stonehearth:data:happiness_constants
        8 job_data          call_obj stonehearth.job get_all_job_data

      WHAT IT ANSWERS. When gameLoad never resolves, WHICH leg was the
      first that never arrived -- and what the bridge was doing at that
      moment. That is the question G-540 says must be reported if the
      early-event model turns out to be wrong, and it is equally the
      confirmation if it is right.

      HOW IT OBSERVES. Legs 1-5 own their deferred, so the census adds a
      .done() callback to the very deferred the service was handed --
      nothing is replaced and no resolution is intercepted. Legs 6-8
      resolve immediately after writing their result onto App, so those
      are observed with an accessor on that one property. Both are
      additive; if a surface is missing the leg is recorded as
      unobservable rather than silently counted as fine.

      Read-only, default OFF, and it heals nothing: this is the
      instrument that tells the fix whether it worked.
   */

   var TAG = '[aoc] v360_boot_census';
   var t0 = new Date().getTime();

   var LEGS = ['population', 'job_controller', 'catalog', 'bulletin_board',
               'presence', 'resource_const', 'happiness_const', 'job_data'];

   var marks = {};        // leg -> ms since script evaluation
   var observed = {};     // leg -> how it is being watched
   var reported = false;
   var acvArmed = null;   // when the addCompleteViews wrap got installed
   var armedAt = null;    // when observation was installed

   /*
      PER-LEG CHAIN (G-542 p7). Resolve alone does not say WHERE a leg
      died. The chain each leg must walk is:

         send -> eventpoll -> registration-response -> pending -> replay -> resolve

      The steps this instrument can see from outside are the request
      going out, its response coming back, and the deferred resolving.
      Legs whose request URL identifies them are tracked that way;
      legs that go out through anonymous service constructors are
      recorded as chain=okand rather than guessed at, because an
      invented step is worse than a missing one.
   */
   var chain = {};        // leg -> { send, resp }
   // EXACT endpoints, not substrings (G-543). A substring match on a
   // batch body credits the whole batch to the first leg whose URI
   // appears in it, which is how the impossible 178/190/178 row was
   // produced. The direct call is matched on its fn= endpoint; the two
   // DataTrace legs are matched on their full quoted URI inside the
   // batch body, and the row is still labelled untrustworthy whenever
   // the resulting order comes out impossible.
   var URL_LEGS = [
      { leg: 'job_data',        fn: 'get_all_job_data' },
      { leg: 'resource_const',  uri: 'stonehearth:data:resource_constants' },
      { leg: 'happiness_const', uri: 'stonehearth:data:happiness_constants' }
   ];

   function chainMark(leg, step) {
      var c = chain[leg];
      if (c === undefined) { c = chain[leg] = {}; }
      if (c[step] == null) { c[step] = now(); }
   }

   function classify(settings) {
      if (!settings || typeof settings.url !== 'string') { return null; }
      var hay = settings.url;
      try {
         if (typeof settings.data === 'string') { hay += ' ' + settings.data; }
      } catch (e) {}
      for (var i = 0; i < URL_LEGS.length; i++) {
         var spec = URL_LEGS[i];
         if (spec.fn && settings.url.indexOf('fn=' + spec.fn) !== -1) { return spec.leg; }
         if (spec.uri && hay.indexOf(JSON.stringify(spec.uri)) !== -1) { return spec.leg; }
      }
      return null;
   }

   // Independent listener-balance count (G-542 p6). Read out of
   // jQuery's own event store, so the bridge fix cannot vouch for its
   // own teardown.
   function bridgeListeners() {
      try {
         var ev = $._data(top, 'events') || {};
         var n = 0;
         for (var k in ev) {
            if (!ev.hasOwnProperty(k)) { continue; }
            for (var i = 0; i < ev[k].length; i++) {
               if (ev[k][i].namespace === 'aocV360Bridge') { n++; }
            }
         }
         return n;
      } catch (e) { return -1; }
   }

   // Direct evidence that the HUD is really there, independent of
   // whether the wrap caught addCompleteViews. Used to tell "the
   // instrument was late" apart from "the HUD never completed".
   //
   // Checked in the DOM rather than through App.gameView internals: an
   // earlier version read App.gameView._views, which does not exist and
   // returned null on every boot -- a check that always answers
   // "unknown" is not a check. What the player sees is elements, so
   // that is what is counted.
   // A bare count is not readable: "3/4" gives no way to tell a normal
   // boot from a half-HUD. The missing selectors are named.
   // CORE is what a healthy boot must always have. #statusText was in
   // this list and read 3/4 on every single healthy boot -- so it was
   // not a healthy-state control at all, it was a permanent false
   // negative (G-543). It is now informational only, and the verdict
   // rests on the three that are actually stable.
   var HUD_CORE = ['#clock', '#unitFrame', '#startMenu'];
   var HUD_INFO = ['#statusText'];
   function hudComplete() {
      try {
         if (typeof $ !== 'function') { return 'okand'; }
         var found = 0;
         var absent = [];
         for (var i = 0; i < HUD_CORE.length; i++) {
            if ($(HUD_CORE[i]).length > 0) { found++; }
            else { absent.push(HUD_CORE[i]); }
         }
         var info = [];
         for (var j = 0; j < HUD_INFO.length; j++) {
            info.push(HUD_INFO[j] + '=' + ($(HUD_INFO[j]).length > 0));
         }
         return found + '/' + HUD_CORE.length
            + (absent.length ? '(saknas:' + absent.join(',') + ')' : '')
            + ' info[' + info.join(',') + ']';
      } catch (e) { return 'okand'; }
   }

   function now() { return new Date().getTime() - t0; }

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   function bridge() {
      try {
         var b = window._aocV360Bridge;
         return b && b.state ? b.state().stats : null;
      } catch (e) { return null; }
   }

   function mark(leg) {
      if (marks[leg] != null) { return; }
      marks[leg] = now();
   }

   // Legs 1-5: add a callback to the deferred the constructor receives.
   // `new` semantics are preserved exactly -- the wrapper builds the
   // instance from the original prototype and honours an explicit
   // object return, so a service that returns something else still
   // behaves as stock.
   // Everything arm() touches records how to put it back (G-543 p6).
   // The census observes before its own config answer, so a gate that
   // says "off" must leave the session byte-identical to one where the
   // census never ran -- otherwise a default-off instrument is silently
   // rewriting five constructors and three App properties in every
   // normal game.
   var undo = [];
   var timers = [];
   // Generation token (G-544 p5). A callback captured before restore --
   // waitForGameLoad().then in particular -- can fire afterwards and
   // arm a fresh timer on a census that is supposed to be gone.
   var gen = 0;
   var active = true;

   function restoreAll() {
      for (var i = undo.length - 1; i >= 0; i--) {
         try { undo[i](); } catch (e) {}
      }
      undo = [];
      for (var j = 0; j < timers.length; j++) {
         try { clearTimeout(timers[j]); } catch (e2) {}
      }
      timers = [];
      gen++;
      active = false;
      try { $(document).off('.aocV360Census'); } catch (e3) {}
      // The read-only surface is residue too: a default-off instrument
      // must leave the page exactly as it found it.
      try { delete window._aocV360Boot; } catch (e4) {}
   }

   function own(fn) {
      if (!active) { return null; }
      var myGen = gen;
      var id = setTimeout(function () {
         if (myGen !== gen || !active) { return; }
         fn.f();
      }, fn.ms);
      timers.push(id);
      return id;
   }

   function watchService(globalName, leg) {
      if (typeof window[globalName] !== 'function') {
         observed[leg] = 'saknas';
         return false;
      }
      var Orig = window[globalName];
      var mine = null;
      // COMPARE-AND-RESTORE (G-544 p5). Blind restoration would wipe a
      // wrapper some other mod installed on top of ours after we did.
      // Only our own function is taken back out.
      undo.push(function () {
         if (window[globalName] === mine) { window[globalName] = Orig; }
      });
      window[globalName] = function () {
         try {
            var d = arguments[0];
            if (d && typeof d.done === 'function') {
               d.done(function () { mark(leg); });
            } else {
               observed[leg] = 'ingen deferred';
            }
         } catch (e) {}
         var inst = Object.create(Orig.prototype);
         var r = Orig.apply(inst, arguments);
         return (r !== null && typeof r === 'object') ? r : inst;
      };
      window[globalName].prototype = Orig.prototype;
      mine = window[globalName];
      observed[leg] = 'deferred';
      return true;
   }

   // Legs 6-8: the result is written onto App immediately before the
   // deferred resolves, so the write is the observation point.
   function watchProperty(prop, leg) {
      try {
         var store;
         var existing = App[prop];
         if (existing !== undefined) {
            // Already set before the census armed -- that is itself the
            // answer for this leg, and it is recorded as such.
            marks[leg] = 0;
            observed[leg] = 'redan satt';
            return true;
         }
         var prior = Object.getOwnPropertyDescriptor(App, prop);
         Object.defineProperty(App, prop, {
            configurable: true,
            enumerable: true,
            get: function () { return store; },
            set: function (v) { store = v; mark(leg); }
         });
         // Restoring a property means putting back the DESCRIPTOR, not
         // just the value: a plain assignment would leave our accessor
         // in place and keep intercepting writes forever.
         undo.push(function () {
            var current = App[prop];
            if (prior) { Object.defineProperty(App, prop, prior); }
            else {
               delete App[prop];
               if (current !== undefined) { App[prop] = current; }
            }
         });
         observed[leg] = 'property';
         return true;
      } catch (e) {
         observed[leg] = 'ej observerbar';
         return false;
      }
   }

   function report(why) {
      if (reported) { return; }
      // Data is collected unconditionally but only PUBLISHED when the
      // gate said yes -- or when it never answered, which is reported
      // explicitly rather than silently.
      if (gateState === false) { reported = true; return; }
      if (gateState === null && why !== 'gate-svarade-aldrig') { return; }
      reported = true;

      var missing = [];
      var parts = [];
      for (var i = 0; i < LEGS.length; i++) {
         var leg = LEGS[i];
         if (marks[leg] == null) {
            missing.push(leg);
            parts.push(leg + '=SAKNAS(' + (observed[leg] || '?') + ')');
         } else {
            parts.push(leg + '=' + marks[leg]);
         }
      }

      var b = bridge();
      // known_skipped is what makes buffered=0 READABLE. A zero buffer
      // could equally mean the mirror suppressed everything (correct)
      // or that the observer never ran at all (broken instrument), and
      // those must not look the same in the log.
      var bs = b ? ('buffered=' + b.buffered + ' replayed=' + b.replayed
                    + ' matchade=' + b.matched_requests
                    + ' kanda=' + b.known_skipped + ' evict=' + b.evicted_progress
                    + ' bootstrap=' + b.bootstrap_replays
                    + ' buf_cap=' + b.dropped_buf + ' req_cap=' + b.dropped_req
                    + ' peak=' + b.peak_outstanding
                    + ' ttl=' + b.dropped_ttl + ' req=' + b.requests)
                 : 'brygga=ej laddad';

      // Three distinct states, never collapsed into one:
      //   <ms>          the wrap saw the call
      //   OOBSERVERAD   output label when the wrapper armed too late;
      //                 the separately reported HUD state is authoritative
      //   ALDRIG        output label when the wrapper armed in time but
      //                 the call did not arrive
      var acv;
      if (marks._completeViews != null) {
         acv = String(marks._completeViews);
      } else if (acvArmed == null || (marks._gameLoad != null && acvArmed > marks._gameLoad)) {
         acv = 'OOBSERVERAD(wrap@' + acvArmed + ')';
      } else {
         acv = 'ALDRIG';
      }

      log('V360BOOT ' + (missing.length === 0 ? 'ALLA-BEN' : 'OFULLSTANDIG')
         + ' orsak=' + why
         + ' gameLoad=' + (marks._gameLoad == null ? 'ALDRIG' : marks._gameLoad)
         + ' completeViews=' + acv
         + ' hud_klar=' + hudComplete()
         + ' brygglyssnare=' + bridgeListeners()
         + ' | ' + parts.join(' '));
      log('V360BOOT brygga ' + bs);
      // R182 sampling lesson: hud_klar at report time races the HUD
      // build (completeViews often lands ~1.1-1.2 s). A late resample
      // makes the degraded/healthy call binding regardless of wrap
      // timing.
      setTimeout(function () {
         try { log('V360BOOT hud_sen@8s ' + hudComplete()); } catch (eL) {}
      }, 8000);
      // G-661 p7: FUNCTION receipts, not selector existence. The game
      // clock's text must CHANGE between two samples (live databinding
      // through the whole trace/RPC chain), and the complete-view
      // containers must have rendered children.
      // The clock DOM is static between samples (the sun moves per
      // game-hour; AOC's digital text is opt-in). The LIVE databinding
      // receipt is the calendar view's `date` field -- it ticks every
      // game minute through the full trace/RPC chain (same surface
      // clock_speed_guard proved live).
      function calendarDateJson() {
         try {
            var gv = App && App.gameView;
            if (!gv) { return null; }
            var out = null;
            gv.get('childViews').forEach(function (v) {
               try {
                  var d = v.get('date');
                  if (d && d.minute != null) { out = JSON.stringify(d); }
               } catch (eV) {}
            });
            return out;
         } catch (e) { return null; }
      }
      setTimeout(function () {
         try {
            var s1 = calendarDateJson();
            setTimeout(function () {
               try {
                  var s2 = calendarDateJson();
                  var changed = (s1 != null && s2 != null && s1 !== s2) ? 'JA'
                     : (s2 == null ? 'INGEN_KALENDERVY' : 'NEJ');
                  var uf = $('#unitFrame').children().length;
                  var sm = $('#startMenu').children().length;
                  log('V360BOOT hud_fn kalender_tickar=' + changed
                     + ' unitframe_barn=' + uf + ' startmeny_barn=' + sm);
               } catch (e2) {}
            }, 8000);
         } catch (e1) {}
      }, 8000);

      // Chain rows. For every leg the instrument can identify by URL,
      // the row says which STEP is the first one missing -- send,
      // response or resolve -- instead of only whether it resolved.
      var chainParts = [];
      for (var ci = 0; ci < LEGS.length; ci++) {
         var cl = LEGS[ci];
         var c = chain[cl];
         if (c === undefined) { chainParts.push(cl + '=okand'); continue; }
         var firstMissing = (c.send == null) ? 'send'
            : (c.resp == null) ? 'response'
            : (marks[cl] == null) ? 'resolve' : null;

         // ATTRIBUTION CHECK. A trace leg rides an install_traces batch
         // that can carry several URIs, and this instrument credits the
         // whole batch to the first leg whose URI matches. When that
         // guesses wrong the row shows an impossible order -- a resolve
         // earlier than its own response. Such a row is labelled
         // untrustworthy rather than published as a timeline: measured
         // 178/190/178 for happiness_const on 2026-08-27.
         var incoherent = (c.send != null && c.resp != null && c.resp < c.send)
            || (c.resp != null && marks[cl] != null && marks[cl] < c.resp);

         chainParts.push(cl + '=' + (c.send == null ? '-' : c.send)
            + '/' + (c.resp == null ? '-' : c.resp)
            + '/' + (marks[cl] == null ? '-' : marks[cl])
            + (incoherent ? '(OTILLFORLITLIG:batchattribution)' : '')
            + (firstMissing ? '(stannade:' + firstMissing + ')' : ''));
      }
      log('V360BOOT kedja send/resp/resolve ' + chainParts.join(' '));

      if (missing.length > 0) {
         // The decisive line: the first leg that never arrived is the
         // one the next investigation follows, whatever the verdict on
         // the replay model turns out to be.
         log('V360BOOT FORSTA-BLOCKERADE=' + missing[0]
            + ' totalt_saknade=' + missing.length
            + ' (' + missing.join(',') + ')');
      }
   }

   /*
      EARLY, FAIL-CLOSED ARMING (G-542 p7).

      The census used to wait for its own radiant:get_config before it
      installed anything. That config answer travels the same bridge
      this instrument exists to measure, so a boot degraded badly
      enough to be interesting could silence the instrument -- and the
      log would then show nothing at all, which reads as "no problem".

      Observation is therefore armed at script evaluation, before any
      config answer can arrive. Only REPORTING is gated: if the gate
      says off, the collected data is simply dropped. If the gate never
      answers, the report goes out anyway and says so, because an
      unanswered config in this instrument is itself evidence.
   */
   var gateState = null;          // null undecided, true on, false off
   var REPORT_TIMEOUT_MS = 45000;

   try { arm(); } catch (eArm) {}

   $(document).ready(function () {
      var tries = 0;
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            if (++tries < 100) { setTimeout(gate, 300); }
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               gateState = (cfg.v360_boot_census === true);
               if (gateState) {
                  log('ARMED (' + LEGS.length + ' ben, observation fran ' + armedAt + 'ms)');
               } else {
                  // A default-off instrument must leave nothing behind
                  // (G-543 p6): constructors, property descriptors,
                  // listeners and timers all go back.
                  restoreAll();
               }
            })
            .fail(function () { gateState = false; restoreAll(); });
      }
      gate();

      // If the gate never answers, report anyway: an instrument that
      // goes quiet in the failure it was built for is useless.
      // OWNED (G-544 p5). This used a raw setTimeout, so restoreAll()
      // never cleared it: a gate-off session still carried a live 45 s
      // timer from a default-off instrument.
      own({ f: function () {
         if (gateState === null) {
            gateState = true;
            report('gate-svarade-aldrig');
         }
      }, ms: REPORT_TIMEOUT_MS });
   });

   function arm() {
      // Chain observation. Cheap, additive, and installed before any
      // config answer so a degraded boot still produces a timeline.
      try {
         $(document).on('ajaxSend.aocV360Census', function (e, xhr, settings) {
            var leg = classify(settings);
            if (leg) { chainMark(leg, 'send'); }
         });
         $(document).on('ajaxComplete.aocV360Census', function (e, xhr, settings) {
            var leg = classify(settings);
            if (leg) { chainMark(leg, 'resp'); }
         });
      } catch (eAjax) {}

      watchService('StonehearthPopulation', 'population');
      watchService('StonehearthJobController', 'job_controller');
      watchService('StonehearthCatalog', 'catalog');
      watchService('StonehearthBulletinBoard', 'bulletin_board');
      watchService('StonehearthPresenceClient', 'presence');
      watchProperty('resourceConstants', 'resource_const');
      watchProperty('happinessConstants', 'happiness_const');
      watchProperty('jobConstants', 'job_data');

      try {
         App.waitForGameLoad().then(function () {
            marks._gameLoad = now();
            // Give the post-gameLoad chain a moment to finish so the
            // report covers Setup/camp/complete views too.
            own({ f: function () { report('gameLoad'); }, ms: 8000 });
         });
      } catch (e) {}

      // Complete-views entry, observed without altering it.
      //
      // The wrap can only be installed once App.gameView exists, and
      // addCompleteViews may already have run by then. A missed wrap
      // must therefore NOT be reported as "never called" -- that would
      // read as a broken HUD when the instrument was simply late. The
      // two cases are recorded separately, and the terminal views are
      // checked directly so a late wrap can still tell them apart.
      var acvTries = 0;
      (function watchAcv() {
         try {
            if (App.gameView && typeof App.gameView.addCompleteViews === 'function'
                  && !App.gameView._aocV360CensusAcv) {
               App.gameView._aocV360CensusAcv = true;
               acvArmed = now();
               var old = App.gameView.addCompleteViews;
               var gv = App.gameView;
               var acvMine = null;
               undo.push(function () {
                  try {
                     if (gv.addCompleteViews === acvMine) { gv.addCompleteViews = old; }
                     delete gv._aocV360CensusAcv;
                  } catch (eU) {}
               });
               App.gameView.addCompleteViews = function () {
                  if (marks._completeViews == null) { marks._completeViews = now(); }
                  return old.apply(this, arguments);
               };
               acvMine = App.gameView.addCompleteViews;
               return;
            }
         } catch (e) {}
         if (++acvTries < 120) { own({ f: watchAcv, ms: 1000 }); }
      })();

      // Hard deadline. An unresolved gameLoad is exactly the state
      // worth reporting, so the census must not wait on it forever.
      own({ f: function () { report('deadline90s'); }, ms: 90000 });

      // Logged only once the gate has said yes -- see the gate block.
      armedAt = now();
   }

   window._aocV360Boot = {
      marks: function () { return marks; },
      observed: function () { return observed; },
      report: function () { reported = false; report('manuell'); }
   };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c984c91e */
