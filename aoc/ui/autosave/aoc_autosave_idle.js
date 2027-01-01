(window._aocUiEntries = window._aocUiEntries || []).push('aoc_autosave_idle');
// V-1290 An autosave is skipped when nothing can have changed since the last save (Alviun 2026-11-23: "det att inte
// gora det nar spelaren inte gor nagot later bra om det gors bra"; gate mods.aoc.autosave_idle_skip, default on, kill
// switch mods.aoc.autosave_idle_skip=false; client page, server call aoc:autosave_clock).
// Why: the game's autosave runs on a real-time timer (every 5 minutes; with ACE 5 to 30) whether or not anything
// happened, and each save stops the game for seconds (players' diagnostics, 0.97.8: typically 3.6 s). A paused game
// left alone is saved again and again in the same state.
// What: the root controller's _autoSave (the game's, or ACE's replacement of it) is wrapped. It is skipped only when
// ALL of this holds, and runs exactly as before otherwise:
//   - a save made on this page succeeded (any save: the autosave's own or the player's), and
//   - the game clock is the same as at that save (the game stood still the whole time), and
//   - no key and no mouse button was pressed and the wheel was not turned since that save (a paused game can still be
//     built in: any press counts as "something may have changed"), and
//   - nobody else can have acted: the save is not open to other players and no other client is connected.
// A clock or a settings read that fails, an unknown shape of _autoSave and every doubt mean the original runs.
// The first autosave after the game was paused therefore still saves; only the ones after it, with nothing touched,
// are skipped. One bounded `V1290 DELIVERED #1` row.
// An autosave that is due while the town is in a fight waits (default on, Alviun 2026-12-24; its own kill switch
// mods.aoc.autosave_fight_wait=false, independent of the other): the fight is asked for every 5 seconds and the save is
// made when no blow has fallen for a while, after 2 minutes at the latest. An answer that fails means the autosave runs.
// One bounded `V1290 DELIVERED #2` row.
// The autosave is made when the player pauses (default on, Alviun 2026-12-30; kill switch mods.aoc.autosave_at_pause=false):
// a save stops the town, not the picture, and a paused town stands still anyway. When the player presses pause and more
// than half the interval has gone since the last save (or since the timer started), the save is made a second later and
// the timer starts over, so two autosaves are never further apart than the interval. Not when the player goes on within
// that second, in a fight, with other players, for a guest, with the Esc menu open or while a save is being made. An
// autosave in a town the player has paused shows its text in small above the speed buttons instead of the window over the
// whole page, so building goes on; the window is back as soon as the Esc menu opens. One bounded `V1290 DELIVERED #3` row.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH autosave_idle_skip';
   var MOD = 'mods.aoc', KEY = 'autosave_idle_skip', WAIT_KEY = 'autosave_fight_wait', PAUSE_KEY = 'autosave_at_pause';
   var STATE = { autosave_idle_skip: 'install_state', autosave_fight_wait: 'wait_state', autosave_at_pause: 'pause_state' };
   var skipOn = false, waitOn = false, pauseOn = false;
   var CALL_WAIT_MS = 4000, CLOCK_SAME = 0.001, FIGHT_ASK_MS = 5000, FIGHT_MAX = 24, SETTLE_MS = 1000, SAVE_MAX_MS = 60000, STOCK_INTERVAL_MS = 5 * 60 * 1000;
   var counters = { install_state: '', wait_state: '', pause_state: '', pauses: 0, pause_saves: 0, quiet: 0, delivered3: 0, inputs: 0, saves: 0, save_fails: 0, tries: 0, skipped: 0, ran: 0, unknown: 0, faults: 0, delivered: 0, waited: 0, fight_asks: 0, delivered2: 0, why: '' };
   var api = window._aocAutosaveIdle = { counters: counters };
   var last = null;   // the last save that succeeded on this page: { clock: game seconds or null, inputs: presses before it }

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function state(key, installed, why) {
      counters[STATE[key]] = installed ? 'installed' : 'skipped';
      jslog('[aoc] PATCH ' + key + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }
   function skipped(why) {   // a switch that is off has said so already
      [KEY, WAIT_KEY, PAUSE_KEY].forEach(function (key) { if (!counters[STATE[key]]) { state(key, false, why); } });
   }
   function autosaveOn() {
      try { return App.stonehearthClient.getSaveView().get('auto_save') === true; } catch (e) { return false; }
   }
   // the game clock and whether others could have acted: cb({ t, others }) or cb(null)
   function clock(call, cb) {
      var settled = false;
      function finish(v) { if (!settled) { settled = true; cb(v); } }
      try {
         call.call(radiant, 'aoc:autosave_clock')
            .done(function (r) { finish((r && r.ok_n === 1 && typeof r.t === 'number') ? { t: r.t, others: r.others_n !== 0, fight: r.fight_n === 1 } : null); })
            .fail(function () { finish(null); });
      } catch (e) { fault('clock', e); finish(null); return; }
      setTimeout(function () { finish(null); }, CALL_WAIT_MS);
   }
   function onInput() { counters.inputs++; }

   // Every save that leaves this page is seen here, whoever started it: the clock is asked first, so its answer is
   // never later than the save, and the save counts only when it succeeded.
   function watchSaves() {
      if (radiant._aocAutosaveIdle) { return; }
      radiant._aocAutosaveIdle = true;
      var inner = radiant.call;
      api._call = inner;
      radiant.call = function () {
         if (arguments[0] === 'stonehearth:set_player_game_speed' && pauseOn) {
            var answer = inner.apply(this, arguments);
            try { playerSpeed(arguments[1]); } catch (e) { fault('pause', e); }
            return answer;
         }
         if (arguments[0] !== 'radiant:client:save_game') { return inner.apply(this, arguments); }
         var mark = { clock: null, inputs: counters.inputs, atPause: pauseSave === ASKED };
         if (mark.atPause) { pauseSave = SENT; }
         clock(inner, function (c) { mark.clock = c ? c.t : null; });
         var ret = inner.apply(this, arguments);
         try {
            if (ret && typeof ret.done === 'function') {
               saving++;
               ret.done(function () { saving--; counters.saves++; last = mark; savedAt = Date.now(); if (mark.atPause) { pauseSave = NONE; restartTimer(); } });
               if (typeof ret.fail === 'function') { ret.fail(function () { saving--; counters.save_fails++; if (mark.atPause) { pauseSave = NONE; } }); }
            } else if (mark.atPause) { pauseSave = NONE; }
         } catch (e) { fault('save watch', e); }
         return ret;
      };
   }

   // true: skip. Every doubt is false.
   function decide(cb) {
      if (!autosaveOn()) { cb(false, 'the autosave is switched off'); return; }
      if (!last) { cb(false, 'no save made on this page yet'); return; }
      if (last.clock === null) { cb(false, 'the clock of the last save is not known'); return; }
      if (counters.inputs !== last.inputs) { cb(false, 'a key or a mouse button was pressed since the last save'); return; }
      var mark = last;
      clock(api._call || radiant.call, function (c) {
         if (!c) { counters.unknown++; cb(false, 'the game clock could not be read', true); return; }
         if (c.others) { cb(false, 'other players can act in this game'); return; }
         if (mark !== last || counters.inputs !== mark.inputs) { cb(false, 'something happened while the clock was read'); return; }
         if (Math.abs(c.t - mark.clock) > CLOCK_SAME) { cb(false, 'the game has run since the last save'); return; }
         cb(true, 'the game stood still and nothing was pressed since the last save');
      });
   }

   // calls go() now, or when the fight is over
   var waiting = false;
   function afterFight(go) {
      if (!waitOn || !autosaveOn()) { go(); return; }
      var call = api._call || radiant.call, asks = 0;
      function ask() {
         clock(call, function (c) {
            counters.fight_asks++;
            if (!c || !c.fight || asks >= FIGHT_MAX) { waiting = false; go(); return; }
            asks++;
            if (asks === 1) {
               counters.waited++;
               if (!counters.delivered2) {
                  counters.delivered2 = 1;
                  jslog('[aoc] V1290 DELIVERED #2 an autosave waits until the fight is over');
               }
            }
            waiting = true;
            setTimeout(ask, FIGHT_ASK_MS);
         });
      }
      ask();
   }

   // The save at the player's own pause.
   var NONE = 0, ASKED = 1, SENT = 2;
   var pauseSave = NONE, saving = 0, savedAt = null, startedAt = null, controller = null, original = null, turn = 0, paused = false;

   function escOpen() {
      var v = App.gameView ? App.gameView.getView(App.StonehearthEscMenuView) : null;
      return !!v && !v.isDestroyed && !v.isDestroying;
   }
   function halfway() {
      if (!controller || startedAt === null) { return false; }
      var whole = controller._autoSaveInterval > 0 ? controller._autoSaveInterval : STOCK_INTERVAL_MS;   // ACE's choice, or the game's five minutes
      return Date.now() - Math.max(startedAt, savedAt || 0) >= whole / 2;
   }
   function free(c) {
      return !!c && !c.others && !c.fight && !saving && !waiting && pauseSave === NONE && !escOpen() && autosaveOn() && App.stonehearthClient.isHostPlayer() && halfway();
   }
   function restartTimer() {
      try { controller.send('tryAutoSave', false); controller.send('tryAutoSave', true); } catch (e) { fault('timer', e); }
   }
   // the root controller's own action starts and stops the timer: it gives the live controller and the time
   function watchTimer(proto) {
      var acts = proto._actions || proto.actions, inner = acts && acts.tryAutoSave;
      if (typeof inner !== 'function' || String(inner).indexOf('_autoSave') < 0) { return false; }
      acts.tryAutoSave = function (start) {
         controller = this;
         startedAt = start ? Date.now() : null;
         return inner.apply(this, arguments);
      };
      // a loaded town starts its timer before this file gets here: the page made the controller as {{render "Root"}}
      var live = App.__container__ && App.__container__.lookup('controller:Root');
      if (live && (live._timeoutTicket !== undefined || live._intervalTicket !== undefined)) { controller = live; startedAt = Date.now(); }
      return true;
   }
   // every press of a speed button, or its key, ends here; a later one calls an earlier one off
   function playerSpeed(speed) {
      var mine = ++turn, call = api._call;
      paused = speed === 0;
      if (!paused || !halfway()) { return; }
      counters.pauses++;
      clock(call, function (a) {
         if (mine !== turn || !free(a)) { return; }
         setTimeout(function () {
            if (mine !== turn) { return; }
            clock(call, function (b) {
               if (mine !== turn || !free(b) || Math.abs(b.t - a.t) > CLOCK_SAME) { return; }
               counters.pause_saves++;
               pauseSave = ASKED;
               setTimeout(function () { if (pauseSave === ASKED) { pauseSave = NONE; } }, CALL_WAIT_MS);
               setTimeout(function () { pauseSave = NONE; }, SAVE_MAX_MS);   // a save that is never answered holds no later autosave back
               if (!counters.delivered3) {
                  counters.delivered3 = 1;
                  jslog('[aoc] V1290 DELIVERED #3 the autosave was made when the player paused');
               }
               beQuiet();
               original.apply(controller);
            });
         }, SETTLE_MS);
      });
   }

   var QUIET = 'aoc-quiet-save', quietTicket = 0;
   var CSS = '.' + QUIET + ' #savePopup { pointer-events: none; }' +
      '.' + QUIET + ' #savePopup #message { position: absolute; right: 24px; bottom: 52px; margin: 0; padding: 0; font-size: 18px; color: #fff;' +
      ' text-shadow: -1px -1px 0 #000, 1px -1px 0 #000, -1px 1px 0 #000, 1px 1px 0 #000, 0 2px 0 #000; }' +
      '.' + QUIET + ' #savePopup #message br, .' + QUIET + ' #savePopup #message i { display: none; }';
   function beQuiet() {
      try {
         if (!document.getElementById(QUIET)) {
            var s = document.createElement('style');
            s.id = QUIET;
            s.appendChild(document.createTextNode(CSS));
            document.head.appendChild(s);
         }
         var began = Date.now(), root = document.documentElement;
         counters.quiet++;
         root.classList.add(QUIET);
         clearInterval(quietTicket);
         quietTicket = setInterval(function () {
            var age = Date.now() - began;
            if (!escOpen() && (saving || age < 1500) && age < SAVE_MAX_MS) { return; }
            clearInterval(quietTicket);
            root.classList.remove(QUIET);
         }, 100);
      } catch (e) { fault('quiet', e); }
   }

   function install() {
      var RC = App.RootController;
      var proto = RC.proto();
      var orig = proto._autoSave;
      var src = typeof orig === 'function' ? String(orig) : '';
      // the game's _autoSave and ACE's replacement both pause, send the save view its saveGame with 'auto_save', resume
      if (!src || src.indexOf("'saveGame'") < 0 || src.indexOf('auto_save') < 0 || src.indexOf('dm_pause_game') < 0) {
         skipped('the root controller\'s _autoSave is not the game\'s or ACE\'s: the autosave runs as it is');
         return;
      }
      original = orig;
      if (skipOn || pauseOn) { watchSaves(); }
      if (skipOn) {
         document.addEventListener('mousedown', onInput, true);
         document.addEventListener('keydown', onInput, true);
         document.addEventListener('wheel', onInput, true);
      }
      // The original is called by reference, not through Ember's super call: that one only works inside the call
      // itself, and the decision comes back later.
      RC.reopen({
         _autoSave: function () {
            var self = this, args = arguments;
            counters.tries++;
            function run() {
               if (pauseSave !== NONE) { return; }   // the player paused while the clock was read: that save is this one
               counters.ran++;
               if (pauseOn && paused) { beQuiet(); }
               return orig.apply(self, args);
            }
            try {
               if (waiting || pauseSave !== NONE) { return; }   // one is due already and is made after the fight, or is being made at a pause
               if (!skipOn) { afterFight(run); return; }
               decide(function (skip, why, unread) {
                  counters.why = why;
                  if (unread) { run(); return; }   // the fight is asked for by the same call
                  if (!skip) { afterFight(run); return; }
                  counters.skipped++;
                  if (!counters.delivered) {
                     counters.delivered = 1;
                     jslog('[aoc] V1290 DELIVERED #1 an autosave was skipped: ' + why);
                  }
               });
            } catch (e) { fault('decide', e); run(); }
         }
      });
      RC.proto();   // flush the lazy reopen
      if (pauseOn) {
         pauseOn = watchTimer(RC.proto());
         state(PAUSE_KEY, pauseOn, pauseOn ? 'the autosave is made when the player pauses, once half the interval has gone; single player only'
            : 'the root controller\'s timer is not the game\'s or ACE\'s: the autosave keeps its own time');
      }
      if (skipOn) { state(KEY, true, 'an autosave is skipped when the game stood still and no key or mouse button was pressed since the last save; single player only'); }
      if (waitOn) { state(WAIT_KEY, true, 'an autosave that is due in a fight waits until the blows stop, two minutes at the most'); }
   }

   function run() {
      var settled = false;
      function finish(ok, reply) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { skipped('the mod settings could not be read: the autosave runs as it is'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t.patches_enabled === false) { skipped('patches disabled -- baseline mode'); return; }
         skipOn = t[KEY] !== false;
         waitOn = t[WAIT_KEY] !== false;
         pauseOn = t[PAUSE_KEY] !== false;
         if (!skipOn) { state(KEY, false, 'kill switch ' + MOD + '.' + KEY + '=false'); }
         if (!waitOn) { state(WAIT_KEY, false, 'kill switch ' + MOD + '.' + WAIT_KEY + '=false'); }
         if (!pauseOn) { state(PAUSE_KEY, false, 'kill switch ' + MOD + '.' + PAUSE_KEY + '=false'); }
         if (!skipOn && !waitOn && !pauseOn) { return; }
         try { install(); } catch (e) { skipped('install fault: ' + errText(e)); }
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_config', MOD).done(function (o) { finish(true, o); }).fail(function () { finish(false); });
      } catch (e) { fault('settings', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS * 2);
   }

   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && App && App.RootController && App.stonehearthClient && radiant.call;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); skipped('the game page never became ready'); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { skipped('start fault: ' + errText(e)); }
   }, 500);

   api._internals = { decide: decide, waiting: function () { return waiting; }, clock: clock, last: function () { return last; }, setLast: function (v) { last = v; },
      pause: function () { return { started: startedAt, saved: savedAt, controller: controller, saving: saving, stage: pauseSave, paused: paused, halfway: halfway() }; }, rewind: function (ms) { startedAt -= ms; if (savedAt !== null) { savedAt -= ms; } } };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3cf95b74 */
