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
(function () {
   'use strict';
   var TAG = '[aoc] PATCH autosave_idle_skip';
   var MOD = 'mods.aoc', KEY = 'autosave_idle_skip';
   var CALL_WAIT_MS = 4000, CLOCK_SAME = 0.001;
   var counters = { install_state: '', inputs: 0, saves: 0, save_fails: 0, tries: 0, skipped: 0, ran: 0, unknown: 0, faults: 0, delivered: 0, why: '' };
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
   function state(installed, why) {
      counters.install_state = installed ? 'installed' : 'skipped';
      jslog(TAG + (installed ? ' INSTALLED (' : ' SKIPPED (') + why + ')');
   }
   // the game clock and whether others could have acted: cb({ t, others }) or cb(null)
   function clock(call, cb) {
      var settled = false;
      function finish(v) { if (!settled) { settled = true; cb(v); } }
      try {
         call.call(radiant, 'aoc:autosave_clock')
            .done(function (r) { finish((r && r.ok_n === 1 && typeof r.t === 'number') ? { t: r.t, others: r.others_n !== 0 } : null); })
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
         if (arguments[0] !== 'radiant:client:save_game') { return inner.apply(this, arguments); }
         var mark = { clock: null, inputs: counters.inputs };
         clock(inner, function (c) { mark.clock = c ? c.t : null; });
         var ret = inner.apply(this, arguments);
         try {
            if (ret && typeof ret.done === 'function') {
               ret.done(function () { counters.saves++; last = mark; });
               if (typeof ret.fail === 'function') { ret.fail(function () { counters.save_fails++; }); }
            }
         } catch (e) { fault('save watch', e); }
         return ret;
      };
   }

   // true: skip. Every doubt is false.
   function decide(cb) {
      var enabled = false;
      try { enabled = App.stonehearthClient.getSaveView().get('auto_save') === true; } catch (e) { enabled = false; }
      if (!enabled) { cb(false, 'the autosave is switched off'); return; }
      if (!last) { cb(false, 'no save made on this page yet'); return; }
      if (last.clock === null) { cb(false, 'the clock of the last save is not known'); return; }
      if (counters.inputs !== last.inputs) { cb(false, 'a key or a mouse button was pressed since the last save'); return; }
      var mark = last;
      clock(api._call || radiant.call, function (c) {
         if (!c) { counters.unknown++; cb(false, 'the game clock could not be read'); return; }
         if (c.others) { cb(false, 'other players can act in this game'); return; }
         if (mark !== last || counters.inputs !== mark.inputs) { cb(false, 'something happened while the clock was read'); return; }
         if (Math.abs(c.t - mark.clock) > CLOCK_SAME) { cb(false, 'the game has run since the last save'); return; }
         cb(true, 'the game stood still and nothing was pressed since the last save');
      });
   }

   function install() {
      var RC = App.RootController;
      var proto = RC.proto();
      var orig = proto._autoSave;
      var src = typeof orig === 'function' ? String(orig) : '';
      // the game's _autoSave and ACE's replacement both pause, send the save view its saveGame with 'auto_save', resume
      if (!src || src.indexOf("'saveGame'") < 0 || src.indexOf('auto_save') < 0 || src.indexOf('dm_pause_game') < 0) {
         state(false, 'the root controller\'s _autoSave is not the game\'s or ACE\'s: the autosave runs as it is');
         return;
      }
      watchSaves();
      document.addEventListener('mousedown', onInput, true);
      document.addEventListener('keydown', onInput, true);
      document.addEventListener('wheel', onInput, true);
      // The original is called by reference, not through Ember's super call: that one only works inside the call
      // itself, and the decision comes back later.
      RC.reopen({
         _autoSave: function () {
            var self = this, args = arguments;
            counters.tries++;
            function run() { counters.ran++; return orig.apply(self, args); }
            try {
               decide(function (skip, why) {
                  counters.why = why;
                  if (!skip) { run(); return; }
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
      state(true, 'an autosave is skipped when the game stood still and no key or mouse button was pressed since the last save; single player only');
   }

   function run() {
      var settled = false;
      function finish(ok, reply) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read: the autosave runs as it is'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t[KEY] === false) { state(false, 'kill switch ' + MOD + '.' + KEY + '=false'); return; }
         if (t.patches_enabled === false) { state(false, 'patches disabled -- baseline mode'); return; }
         try { install(); } catch (e) { state(false, 'install fault: ' + errText(e)); }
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
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 500);

   api._internals = { decide: decide, clock: clock, last: function () { return last; }, setLast: function (v) { last = v; } };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3cf95b74 */
