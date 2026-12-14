(window._aocUiEntries = window._aocUiEntries || []).push('aoc_gfx_fallback_ask');
// V-1275 One question for players on the fallback renderer (Alviun 2026-11-22: a one-time question box in the game,
// Switch or Keep, Keep never asks again, and it says plainly that the fallback renderer very likely costs frames;
// gate mods.aoc.gfx_fallback_ask, default on, kill switch mods.aoc.gfx_fallback_ask=false; client page only).
// Why: of the players who share diagnostics 17 run the fallback renderer, 14 of them on the game's Minimum preset,
// which switches it on; all 17 have OpenGL 4.6 drivers. Measured on one computer (graphics sweep 7, 2026-11-22): the
// Minimum preset drew a frame in 5.82 / 5.92 / 7.09 ms (day, night, night with the town running) against 3.59 / 3.90 /
// 5.11 ms for the normal renderer with the same low values, 39 to 62 % more frames per second. With the fallback
// renderer lamps and fires give no light either.
// What: in a loaded world, once, when renderer.use_high_quality is false and the engine allows the normal renderer,
// the game's own confirm dialog asks. Switch does what unticking "fallback renderer" on the Graphics page and pressing
// OK does: radiant:set_config_options with every option as the engine holds it, use_high_quality true, the preset
// Custom, saved (persistConfig); a light limit of 1 (the Minimum preset's, where lamps give no light anyway) becomes
// 50, as the Graphics page does when the fallback renderer is switched off. Keep changes nothing. Switch and Keep
// are stored in mods.aoc.gfx_fallback_answer and the question is never shown again. Closing the dialog without a
// choice is no answer (Alviun 2026-11-22): nothing is stored and the next session asks again, as it does after a
// Switch whose options could not be read or sent. A session asks once at most.
// The dialog waits ASK_DELAY_MS after the world is there and for any other confirm dialog to close. A harness session
// (cells_boot's drive_rpc / telemetry_enabled) on the fallback renderer is not asked unless
// mods.aoc.gfx_fallback_ask_test=true. One bounded `V1275 DELIVERED #1` row with the answer.
// G-1340 (2026-11-23): the mod's settings and the graphics options are read together, again right before the dialog
// is shown and again when Switch is clicked. A refused or unanswered settings read asks nothing (it says nothing
// about the kill switch or an earlier answer); a player who switched on the Graphics page while the question waited
// is not asked; and Switch on a renderer that is normal already stores the answer and sends nothing, so no preset or
// light limit is touched.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH gfx_fallback_ask';
   var MOD = 'mods.aoc';
   var KEY = 'gfx_fallback_ask', ANSWER = 'gfx_fallback_answer', TEST = 'gfx_fallback_ask_test';
   var ASK_DELAY_MS = 15000, ASK_WAIT_MS = 300000, CALL_WAIT_MS = 8000;
   var LIGHTS_AFTER = 50, PRESET_CUSTOM = -1;
   // every option the Graphics page sends (ACE settings.js getGraphicsConfig), as the engine reports it
   var OPTIONS = ['enable_shadows', 'enable_vsync', 'fullscreen', 'msaa_samples', 'shadow_quality', 'max_lights', 'max_shadows', 'draw_distance',
      'enable_dynamic_icons', 'enable_ssao'];
   var T = {
      title: 'Fallback renderer',
      // the shorter of two texts shown to Alviun 2026-11-22
      message: 'Your game is set to the fallback renderer, which very likely makes the game slower and gives no light from lamps and fires. ' +
         'Switch to the normal renderer now?',
      btnSwitch: 'Switch',
      btnKeep: 'Keep fallback'
   };
   var counters = { install_state: '', asked: 0, switched: 0, kept: 0, closed: 0, sent: 0, faults: 0, delivered: 0, stale: 0, already: 0 };
   var api = window._aocGfxFallbackAsk = { counters: counters, T: T };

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
   // one bridge call, answered once: cb(true, reply) or cb(false) on a refusal or after CALL_WAIT_MS
   function call(route, args, cb) {
      var settled = false;
      function finish(ok, reply) { if (!settled) { settled = true; cb(ok, reply); } }
      try {
         radiant.call.apply(radiant, [route].concat(args || []))
            .done(function (o) { finish(true, o); })
            .fail(function () { finish(false); });
      } catch (e) { fault(route, e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS);
   }

   // What Switch sends: every option as it stands, the normal renderer, saved. null when an option cannot be read
   // (nothing is sent on a partial answer).
   function configFrom(o) {
      if (!o || !o.use_high_quality) { return null; }
      var c = {};
      for (var i = 0; i < OPTIONS.length; i++) {
         var k = OPTIONS[i];
         if (!o[k] || o[k].value === undefined || o[k].value === null) { return null; }
         c[k] = o[k].value;
      }
      if (Number(c.max_lights) === 1) { c.max_lights = LIGHTS_AFTER; }
      c.use_high_quality = true;
      c.graphics_preset = PRESET_CUSTOM;
      c.persistConfig = true;
      return c;
   }

   function receipt(answer, detail) {
      if (counters.delivered) { return; }
      counters.delivered = 1;
      jslog('[aoc] V1275 DELIVERED #1 the fallback renderer question was answered: ' + answer + (detail ? ' (' + detail + ')' : ''));
   }
   function store(answer) {
      try { radiant.call('radiant:set_config', MOD + '.' + ANSWER, answer); } catch (e) { fault('store the answer', e); }
   }
   // What the mod's settings settle on their own (the graphics options are then not read at all), or null
   function settled(t) {
      if (t[KEY] === false) { return { installed: false, why: 'kill switch ' + MOD + '.' + KEY + '=false' }; }
      if (t.patches_enabled === false) { return { installed: false, why: 'patches disabled -- baseline mode' }; }
      if (typeof t[ANSWER] === 'string' && t[ANSWER] !== '') { return { installed: true, why: 'answered before: ' + t[ANSWER] + '; never asked again' }; }
      return null;
   }
   // What is true now: cb({ t: the mod's settings, o: the graphics options or null, settled }), or cb(null) when the
   // settings could not be read. The options are read when the settings leave the question open, or when asked for.
   function current(cb, withOptions) {
      call('radiant:get_config', [MOD], function (ok, reply) {
         if (!ok || !reply || typeof reply !== 'object') { cb(null); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         var s = settled(t);
         if (s && !withOptions) { cb({ t: t, o: null, settled: s }); return; }
         call('radiant:get_config_options', [], function (okc, o) {
            cb({ t: t, o: (okc && o && o.use_high_quality) ? o : null, settled: s });
         });
      });
   }
   // { ask, installed, why } for what current() read
   function decide(now) {
      if (!now) { return { installed: false, why: 'the mod settings could not be read: nothing asked' }; }
      if (now.settled) { return now.settled; }
      var t = now.t, o = now.o;
      if (!o) { return { installed: false, why: 'the graphics options could not be read' }; }
      if (o.use_high_quality.value !== false) { return { installed: true, why: 'the normal renderer is on: nothing to ask' }; }
      if (o.use_high_quality.allowed === false) { return { installed: true, why: 'the engine allows only the fallback renderer here: nothing to ask' }; }
      if ((t.drive_rpc === true || t.telemetry_enabled === true) && t[TEST] !== true) { return { installed: false, why: 'harness session on the fallback renderer' }; }
      return { ask: true, installed: true, why: 'the fallback renderer is on: the question is shown once' };
   }
   function doSwitch() {
      current(function (now) {
         if (!now) { fault('switch', 'the mod settings could not be read; nothing changed'); return; }
         var o = now.o;
         if (!o) { fault('switch', 'the graphics options could not be read; nothing changed'); return; }
         // the player switched meanwhile: the wish is in force, so the answer is stored and no option is sent
         if (o.use_high_quality.value !== false) {
            counters.switched++;
            counters.already++;
            store('switch');
            receipt('switch', 'the normal renderer was on already; nothing sent');
            return;
         }
         if (o.use_high_quality.allowed === false) { fault('switch', 'the engine allows only the fallback renderer now; nothing changed'); return; }
         var c = configFrom(o);
         if (!c) { fault('switch', 'the graphics options could not be read; nothing changed'); return; }
         call('radiant:set_config_options', [c], function (sent) {
            if (!sent) { fault('switch', 'the options were not accepted; asked again next session'); return; }
            counters.sent++;
            counters.switched++;
            store('switch');
            receipt('switch', 'lights ' + c.max_lights);
         });
      }, true);   // the options are read whatever the settings say
   }
   function keep() {
      counters.kept++;
      store('keep');
      receipt('keep');
   }

   function otherDialogOpen() {
      try {
         var kids = (App.gameView && App.gameView.get('childViews')) || [];
         for (var i = 0; i < kids.length; i++) {
            var v = kids[i];
            if (v && !v.isDestroyed && !v.isDestroying && v instanceof App.StonehearthConfirmView) { return true; }
         }
      } catch (e) { }
      return false;
   }
   // the game's own confirm dialog: a button's click runs and the dialog destroys itself, which calls onDestroy too
   function ask() {
      var picked = false;
      counters.asked++;
      App.gameView.addView(App.StonehearthConfirmView, {
         title: T.title,
         message: T.message,
         buttons: [
            { id: 'aocGfxFallbackSwitch', label: T.btnSwitch, click: function () { picked = true; doSwitch(); } },
            { id: 'aocGfxFallbackKeep', label: T.btnKeep, click: function () { picked = true; keep(); } }
         ],
         // closed without a choice: nothing stored, the next session asks again
         onDestroy: function () { if (!picked) { picked = true; counters.closed++; } }
      });
   }
   function askWhenFree() {
      var waited = 0;
      var poll = setInterval(function () {
         waited += 1000;
         if (waited < ASK_DELAY_MS) { return; }
         if (otherDialogOpen() && waited < ASK_WAIT_MS) { return; }
         clearInterval(poll);
         if (otherDialogOpen()) { return; }   // still busy: asked in the next session
         // what held when the wait began may not hold now (the Graphics page, another window's answer): look again
         current(function (now) {
            var d = decide(now);
            if (!d.ask) {
               counters.stale++;
               jslog(TAG + ' the question is not shown (' + d.why + ')');
               return;
            }
            try { ask(); } catch (e) { fault('ask', e); }
         });
      }, 1000);
   }

   function run() {
      current(function (now) {
         var d = decide(now);
         state(d.installed, d.why);
         if (d.ask) { askWhenFree(); }
      });
   }

   // a loaded world only: the title screen is waited out for as long as it stands
   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && App && App.StonehearthConfirmView;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      if (document.getElementById('titlescreen') || !App.gameView) { return; }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 1000);

   api._internals = { configFrom: configFrom, ask: ask, run: run, otherDialogOpen: otherDialogOpen, OPTIONS: OPTIONS, current: current, decide: decide };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dab4a0fb */
