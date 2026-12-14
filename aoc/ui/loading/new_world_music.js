(window._aocUiEntries = window._aocUiEntries || []).push('new_world_music');
// V-989 AOC's loading theme also plays while a new world is generated (default on since 0.96.4 after the c143 new-world
// fix/control cells; kill switch mods.aoc.v989_fix=false; master mods.aoc.patches_enabled; mods.aoc.ui_loading_music=false
// keeps the title music as for loads).
// AOC plays its loading theme from its own loading.html, which the engine shows when a SAVE is loaded. A new world takes
// another path: after the settlement is picked on the map, the shell shows stock's StonehearthLoadingScreenView
// (ui/shell/loading_screen/loading_screen.js) while the world is generated, and at progress 100 it embarks and reloads the
// page into the game (:73-81). No AOC theme ever played there, and V-143 fades the title music at the embark, so the
// wait ran on the title music and then silence (Alviun's report 2026-11-05: "man har inte vår musik om man gör en ny
// save när man valt plats på kartan").
// Fix: the view's didInsertElement (pinned) runs unchanged, then one of the three themes starts as an HTML audio at
// volume 0, ramps to the configured music volume exactly as loading.html does (bgm x master, mute, per-track gain), and
// the title music gets the same fade request V-143 sends (aoc:menu_fade_out). The view's destroy (pinned) fades it out;
// the reload into the game ends the page and its audio. Unknown bodies, a missing class or a gate off leave the stock
// view. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v989_fix';
   var PINS = { didInsertElement: 'eb374757', destroy: 'a3214002' };
   var TRACKS = [
      '/aoc/data/sound/loading_theme.ogg',
      '/aoc/data/sound/loading_theme_2.ogg',
      '/aoc/data/sound/loading_theme_3.ogg'
   ];
   var MAX_TRIES = 30;
   var tries = 0;
   var C = { starts: 0, playing: 0, stops: 0, errors: 0, fade_requests: 0 };
   // known: the player's volume settings have answered; the fade-in waits for them (G-1332: a muted player heard the
   // theme rise until a late answer), and without an answer the theme stays silent
   var S = { audio: null, ramp: null, out: null, max: 0.55, gain: 1, ok: false, drawn: null, known: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function djb2(t) { var h = 5381; for (var i = 0; i < t.length; i++) { h = ((h * 33) + t.charCodeAt(i)) >>> 0; } return ('00000000' + h.toString(16)).slice(-8); }
   function text(fn) { return Function.prototype.toString.call(fn).replace(/\s+/g, ''); }
   // Ember 1.8.1 wraps every override of a function slot in a superWrapper (Ember.View already has didInsertElement and
   // destroy), so the stock body is the wrapper's wrappedFunction. Only the two known wrapper texts (ui_page_gate.js:
   // ember-1.8.1.min.js as loaded, ember-1.8.1.js) are unwrapped; any other outer wrapper is unknown.
   var EMBER_SUPERWRAPPERS = [
      'functionr(){for(varr,n=this&&this.__nextSuper,i=newArray(arguments.length),a=0,s=i.length;s>a;a++)i[a]=arguments[a];returnthis&&(this.__nextSuper=t),r=_(this,e,i),this&&(this.__nextSuper=n),r}',
      'functionsuperWrapper(){varret;varsup=this&&this.__nextSuper;varargs=newArray(arguments.length);for(vari=0,l=args.length;i<l;i++){args[i]=arguments[i];}if(this){this.__nextSuper=superFunc;}ret=apply(this,func,args);if(this){this.__nextSuper=sup;}returnret;}'
   ];
   function bodyPin(fn) {
      try {
         if (typeof fn !== 'function') { return 'missing'; }
         if (fn.wrappedFunction != null) {
            if (typeof fn.wrappedFunction !== 'function' || EMBER_SUPERWRAPPERS.indexOf(text(fn)) < 0) { return 'unknown_wrapper'; }
            fn = fn.wrappedFunction;
         }
         return djb2(text(fn));
      } catch (e) { return 'unreadable'; }
   }

   function clearTimers() {
      if (S.ramp) { clearInterval(S.ramp); S.ramp = null; }
      if (S.out) { clearInterval(S.out); S.out = null; }
   }
   // loading.html's level: 0.55 x bgm x master (0 when muted) x the drawn track's gain
   function readVolume() {
      try {
         radiant.call('radiant:get_audio_config').done(function (o) {
            if (!o) { return; }
            var vol = 1;
            if (typeof o.bgm_volume === 'number') { vol = Math.max(0, Math.min(1, o.bgm_volume)); }
            if (typeof o.master_volume === 'number') { vol = vol * Math.max(0, Math.min(1, o.master_volume)); }
            if (o.mute === true || o.master_mute === true) { vol = 0; }
            S.max = 0.55 * vol * S.gain;
            S.known = true;
            if (S.audio && S.audio.volume > S.max) { S.audio.volume = S.max; }
         });
      } catch (e) {}
   }
   function start() {
      if (S.audio) { return; }
      C.starts++;
      try {
         S.drawn = TRACKS[Math.floor(Math.random() * TRACKS.length)];
         S.gain = S.drawn.indexOf('loading_theme_3') >= 0 ? 0.8 : 1;   // the same per-track trim as loading.html
         S.max = S.max * S.gain;
         S.known = false;
         readVolume();
         var a = new Audio(S.drawn);
         S.audio = a;
         a.preload = 'auto';
         a.loop = true;
         a.volume = 0;
         a.addEventListener('playing', function () {
            if (S.audio !== a) { try { a.pause(); } catch (eP) {} return; }
            S.ok = true;
            C.playing++;
            if (!S.ramp) {
               S.ramp = setInterval(function () {
                  if (S.audio !== a || !S.ok) { clearTimers(); return; }
                  if (!S.known) { return; }
                  if (a.volume < S.max) { a.volume = Math.min(S.max, a.volume + 0.035); }
                  else { if (a.volume > S.max) { a.volume = S.max; } clearInterval(S.ramp); S.ramp = null; }
               }, 50);
            }
            jslog('[aoc] LOADMUSIC new world playing ' + S.drawn);
         });
         a.addEventListener('error', function () {
            C.errors++;
            clearTimers();
            jslog('[aoc] LOADMUSIC new world ERROR ' + S.drawn + ' code=' + (a.error ? a.error.code : -1));
         });
         a.load();
         var p = a.play();
         if (p && typeof p.catch === 'function') { p.catch(function () { C.errors++; }); }
      } catch (e) {
         C.errors++;
         S.audio = null;
      }
      // the same request V-143 sends at the embark: the FMOD title music fades while this theme ramps in
      try {
         radiant.call('aoc:menu_fade_out', 'new_world_loading');
         C.fade_requests++;
      } catch (eF) {}
   }
   function stop() {
      var a = S.audio;
      if (!a) { return; }
      C.stops++;
      S.audio = null;
      S.ok = false;
      clearTimers();
      try {
         S.out = setInterval(function () {
            if (a.volume > 0.04) { a.volume = a.volume - 0.04; }
            else { a.volume = 0; try { a.pause(); } catch (eP) {} clearInterval(S.out); S.out = null; }
         }, 50);
      } catch (e) {
         try { a.pause(); } catch (e2) {}
      }
   }

   function install() {
      var LS = (typeof App !== 'undefined') && App.StonehearthLoadingScreenView;
      if (!LS || !LS.reopen || !LS.proto) {
         if (++tries < MAX_TRIES) { setTimeout(install, 2000); }
         else { jslog(TAG + ' SKIPPED (the loading screen class never appeared)'); }
         return;
      }
      if (LS._aocV989) { return; }
      var got = { didInsertElement: bodyPin(LS.proto().didInsertElement), destroy: bodyPin(LS.proto().destroy) };
      for (var k in PINS) {
         if (PINS.hasOwnProperty(k) && got[k] !== PINS[k]) {
            jslog(TAG + ' SKIPPED (' + k + ' is not the pinned body: ' + got[k] + ')');
            return;
         }
      }
      LS._aocV989 = true;
      LS.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            try { start(); } catch (e) { C.errors++; }
            return r;
         },
         destroy: function () {
            try { stop(); } catch (e) { C.errors++; }
            return this._super.apply(this, arguments);
         }
      });
      window._aocV989 = { counters: C, state: S };
      jslog(TAG + ' INSTALLED (the new-world loading screen plays AOC\'s loading theme)');
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
            var c = (o && typeof o === 'object' && o['mods.aoc']) || null;
            if (!c || c.patches_enabled === false) { jslog(TAG + ' SKIPPED (master off or unreadable)'); return; }
            if (c.ui_loading_music === false) { jslog(TAG + ' SKIPPED (loading music off: stock keeps the title music)'); return; }
            if (c.v989_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v989_fix=false)'); return; }
            install();
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7490aa60 */
