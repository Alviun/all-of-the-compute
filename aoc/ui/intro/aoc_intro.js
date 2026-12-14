(window._aocUiEntries = window._aocUiEntries || []).push('aoc_intro');
// AOC startup intro (gate startup_intro, default on; kill switch mods.aoc.startup_intro=false; UI, with or without
// ACE). Once per game process, when the shell page first runs AOC's scripts: the Radiant logo, then AOC's "Stiftbräda"
// ident (research/previews/aoc_ten_silent variant 10: the floppy from aoc_icon.png above the AOC letters, round dots on
// an 8 px grid that grow into the letters from left to right), small and centred on black, silent. Everything moves
// through CSS animations of opacity and transform, which the compositor runs while the page's main thread is busy
// loading (the title view's own jQuery fade of the Radiant logo steps on that thread). The overlay waits for nothing:
// it hands over the moment the title screen shows (or on a click or a key) and removes itself; the title keeps the
// game's own timing. A failed logo image or the kill switch leaves the game's own Radiant screen.
// A start that goes straight into a game shows no intro at all (Alviun 2026-11-27, as before the intro existed): a
// save named in game.load_game, or another main mod than the game's own (the microworld of a test start). The overlay
// is shown only when the logo image is loaded and the three config answers are in; they arrive before the title view
// is built, and a start whose answers are late shows the intro at ASK_CAP_MS as an ordinary start does.
(function () {
   'use strict';
   var SEEN = 'aoc_startup_intro_shown';
   var now = function () { return (window.performance && performance.now) ? performance.now() : Date.now(); };
   var t0 = now();
   var state = window._aocIntro = { t0: t0, phase: 'off' };
   try {
      if (window.sessionStorage && sessionStorage.getItem(SEEN) === '1') { state.phase = 'seen'; return; }
      if (window.sessionStorage) { sessionStorage.setItem(SEEN, '1'); }
   } catch (e) {
   }
   if (!document.body) { state.phase = 'no_body'; return; }

   // geometry of the ident (the reference clip's 480 x 232 frame): the letters box and the floppy's box
   var FRAME_W = 480, FRAME_H = 232, BOX_L = 44, BOX_T = 76, BOX_W = 393, BOX_H = 127, DISK_B = 76, DISK_ART = 52;
   var R = 7.8;                                   // full dot radius (variant 10)
   var DOTS = [[61,-4],[69,-4],[181,-4],[189,-4],[197,-4],[205,-4],[213,-4],[221,-4],[317,-4],[325,-4],[333,-4],[341,-4],[349,-4],[357,-4],[365,-4],[381,-4],[389,-4],[397,-4],[53,4],[61,4],[69,4],[165,4],[173,4],[181,4],[189,4],[197,4],[205,4],[213,4],[221,4],[229,4],[237,4],[309,4],[317,4],[325,4],[333,4],[341,4],[349,4],[357,4],[365,4],[373,4],[381,4],[389,4],[397,4],[53,12],[61,12],[69,12],[77,12],[149,12],[157,12],[165,12],[173,12],[181,12],[189,12],[197,12],[205,12],[213,12],[221,12],[229,12],[237,12],[245,12],[293,12],[301,12],[309,12],[317,12],[325,12],[333,12],[341,12],[349,12],[357,12],[365,12],[373,12],[381,12],[389,12],[397,12],[45,20],[53,20],[61,20],[69,20],[77,20],[149,20],[157,20],[165,20],[173,20],[181,20],[213,20],[221,20],[229,20],[237,20],[245,20],[253,20],[285,20],[293,20],[301,20],[309,20],[317,20],[325,20],[333,20],[365,20],[373,20],[381,20],[389,20],[397,20],[45,28],[53,28],[61,28],[69,28],[77,28],[85,28],[141,28],[149,28],[157,28],[165,28],[173,28],[181,28],[221,28],[229,28],[237,28],[245,28],[253,28],[261,28],[285,28],[293,28],[301,28],[309,28],[317,28],[325,28],[373,28],[381,28],[389,28],[397,28],[45,36],[53,36],[61,36],[69,36],[77,36],[85,36],[133,36],[141,36],[149,36],[157,36],[165,36],[173,36],[221,36],[229,36],[237,36],[245,36],[253,36],[261,36],[277,36],[285,36],[293,36],[301,36],[309,36],[317,36],[381,36],[389,36],[397,36],[37,44],[45,44],[53,44],[61,44],[69,44],[77,44],[85,44],[93,44],[133,44],[141,44],[149,44],[157,44],[165,44],[173,44],[229,44],[237,44],[245,44],[253,44],[261,44],[269,44],[277,44],[285,44],[293,44],[301,44],[309,44],[317,44],[381,44],[389,44],[397,44],[37,52],[45,52],[53,52],[61,52],[69,52],[77,52],[85,52],[93,52],[133,52],[141,52],[149,52],[157,52],[165,52],[173,52],[229,52],[237,52],[245,52],[253,52],[261,52],[269,52],[277,52],[285,52],[293,52],[301,52],[309,52],[317,52],[29,60],[37,60],[45,60],[53,60],[61,60],[69,60],[77,60],[85,60],[93,60],[101,60],[133,60],[141,60],[149,60],[157,60],[165,60],[173,60],[229,60],[237,60],[245,60],[253,60],[261,60],[269,60],[277,60],[285,60],[293,60],[301,60],[309,60],[317,60],[29,68],[37,68],[45,68],[61,68],[69,68],[77,68],[85,68],[93,68],[101,68],[133,68],[141,68],[149,68],[157,68],[165,68],[173,68],[229,68],[237,68],[245,68],[253,68],[261,68],[269,68],[277,68],[285,68],[293,68],[301,68],[309,68],[317,68],[21,76],[29,76],[37,76],[45,76],[53,76],[61,76],[69,76],[77,76],[85,76],[93,76],[101,76],[133,76],[141,76],[149,76],[157,76],[165,76],[173,76],[229,76],[237,76],[245,76],[253,76],[261,76],[269,76],[277,76],[285,76],[293,76],[301,76],[309,76],[317,76],[21,84],[29,84],[37,84],[45,84],[53,84],[61,84],[69,84],[77,84],[85,84],[93,84],[101,84],[109,84],[133,84],[141,84],[149,84],[157,84],[165,84],[173,84],[229,84],[237,84],[245,84],[253,84],[261,84],[269,84],[277,84],[285,84],[293,84],[301,84],[309,84],[317,84],[13,92],[21,92],[29,92],[37,92],[45,92],[53,92],[61,92],[69,92],[77,92],[85,92],[93,92],[101,92],[109,92],[141,92],[149,92],[157,92],[165,92],[173,92],[181,92],[221,92],[229,92],[237,92],[245,92],[253,92],[261,92],[277,92],[285,92],[293,92],[301,92],[309,92],[317,92],[381,92],[389,92],[13,100],[21,100],[29,100],[77,100],[85,100],[93,100],[101,100],[109,100],[117,100],[141,100],[149,100],[157,100],[165,100],[173,100],[181,100],[221,100],[229,100],[237,100],[245,100],[253,100],[261,100],[285,100],[293,100],[301,100],[309,100],[317,100],[325,100],[373,100],[381,100],[389,100],[397,100],[5,108],[13,108],[21,108],[29,108],[77,108],[85,108],[93,108],[101,108],[109,108],[117,108],[149,108],[157,108],[165,108],[173,108],[181,108],[189,108],[213,108],[221,108],[229,108],[237,108],[245,108],[253,108],[285,108],[293,108],[301,108],[309,108],[317,108],[325,108],[333,108],[341,108],[349,108],[357,108],[365,108],[373,108],[381,108],[389,108],[397,108],[-3,116],[5,116],[13,116],[21,116],[29,116],[37,116],[45,116],[69,116],[77,116],[85,116],[93,116],[101,116],[109,116],[117,116],[125,116],[133,116],[157,116],[165,116],[173,116],[181,116],[189,116],[197,116],[205,116],[213,116],[221,116],[229,116],[237,116],[245,116],[293,116],[301,116],[309,116],[317,116],[325,116],[333,116],[341,116],[349,116],[357,116],[365,116],[373,116],[381,116],[389,116],[-3,124],[5,124],[13,124],[21,124],[29,124],[37,124],[45,124],[69,124],[77,124],[85,124],[93,124],[101,124],[109,124],[117,124],[125,124],[133,124],[165,124],[173,124],[181,124],[189,124],[197,124],[205,124],[213,124],[221,124],[229,124],[237,124],[309,124],[317,124],[325,124],[333,124],[341,124],[349,124],[357,124],[365,124],[373,124],[181,132],[189,132],[197,132],[205,132],[213,132],[325,132],[333,132],[341,132],[349,132],[357,132]];
   var RADIANT_IN = 0.35, RADIANT_HOLD = 0.65, RADIANT_OUT = 0.3;
   var IDENT_AT = RADIANT_IN + RADIANT_HOLD + RADIANT_OUT;
   var CAP_S = 14;                                // the overlay never stays longer than this
   // variant 10's front reaches x at 0.17 + 0.86 (x + 49) / 575 s; a dot then grows to full in 75 px of front
   var dotAt = function (cx) { return 0.17 + 0.86 * (cx + 49) / 575; };
   var GROW = 0.86 * 75 / 575;
   var lastDot = 0;
   for (var i = 0; i < DOTS.length; i++) { lastDot = Math.max(lastDot, dotAt(DOTS[i][0] + BOX_L)); }
   var LETTERS_AT = lastDot + GROW;

   var css = [
      'html.aoc-intro #radiant { background-image: none !important; }',
      '#aocIntro { position: fixed; left: 0; top: 0; right: 0; bottom: 0; z-index: 2147483000; background: #000;',
      '  pointer-events: none; opacity: 1; transition: opacity 0.8s ease-in-out; }',
      '#aocIntro.aoc-out { opacity: 0; }',
      '#aocIntro .aoc-radiant { position: absolute; left: 0; top: 0; right: 0; bottom: 0; background: no-repeat center center;',
      '  opacity: 0; will-change: opacity;',
      '  animation: aocRadiant ' + IDENT_AT + 's linear 0s 1 both; }',
      '@keyframes aocRadiant { 0% { opacity: 0; } ' + (100 * RADIANT_IN / IDENT_AT).toFixed(2) + '% { opacity: 1; } ' +
      (100 * (RADIANT_IN + RADIANT_HOLD) / IDENT_AT).toFixed(2) + '% { opacity: 1; } 100% { opacity: 0; } }',
      '#aocIntro .aoc-ident { position: absolute; left: 50%; top: 50%; width: ' + FRAME_W + 'px; height: ' + FRAME_H + 'px;',
      '  margin: -' + (FRAME_H / 2) + 'px 0 0 -' + (FRAME_W / 2) + 'px; opacity: 0; will-change: opacity;',
      '  animation: aocIdent 2.275s linear ' + IDENT_AT + 's 1 both; }',
      '@keyframes aocIdent { 0% { opacity: 1; } ' + (100 * 2.02 / 2.275).toFixed(2) + '% { opacity: 1; animation-timing-function: ease-in-out; } 100% { opacity: 0; } }',
      '#aocIntro .aoc-disk { position: absolute; left: ' + ((FRAME_W - DISK_ART) / 2) + 'px; top: ' + (7 + (DISK_B - DISK_ART) / 2) + 'px;',
      '  width: ' + DISK_ART + 'px; height: ' + DISK_ART + 'px; background: url(/aoc/ui/images/aoc_icon.png) no-repeat center center;',
      '  background-size: contain; opacity: 0; animation: aocFade 0.16s ease-in-out ' + IDENT_AT + 's 1 both; }',
      '@keyframes aocFade { from { opacity: 0; } to { opacity: 1; } }',
      '#aocIntro .aoc-box { position: absolute; left: ' + BOX_L + 'px; top: ' + BOX_T + 'px; width: ' + BOX_W + 'px; height: ' + BOX_H + 'px; }',
      '#aocIntro .aoc-dots { position: absolute; left: 0; top: 0; width: 100%; height: 100%;',
      '  animation: aocHide 0.01s linear ' + (IDENT_AT + LETTERS_AT).toFixed(3) + 's 1 both; }',
      '@keyframes aocHide { from { visibility: visible; } to { visibility: hidden; } }',
      '#aocIntro .aoc-letters { position: absolute; left: 0; top: 0; width: 100%; height: 100%;',
      '  background: url(/aoc/ui/images/aoc_intro_letters.png) no-repeat 0 0; visibility: hidden;',
      '  animation: aocShow 0.01s linear ' + (IDENT_AT + LETTERS_AT).toFixed(3) + 's 1 both; }',
      '@keyframes aocShow { from { visibility: hidden; } to { visibility: visible; } }',
      '#aocIntro .aoc-dot { position: absolute; width: ' + (2 * R) + 'px; height: ' + (2 * R) + 'px; border-radius: 50%;',
      '  overflow: hidden; background-image: url(/aoc/ui/images/aoc_intro_letters.png); background-repeat: no-repeat;',
      '  transform: scale(0); animation-name: aocDot; animation-duration: ' + GROW.toFixed(3) + 's;',
      '  animation-timing-function: linear; animation-fill-mode: both; animation-iteration-count: 1; }',
      '@keyframes aocDot { from { transform: scale(0); } to { transform: scale(1); } }'
   ].join('\n');

   var html = document.documentElement;
   var style = document.createElement('style');
   style.id = 'aocIntroStyle';
   style.appendChild(document.createTextNode(css));
   (document.head || html).appendChild(style);

   var root = document.createElement('div');
   root.id = 'aocIntro';
   var radiantEl = document.createElement('div');
   radiantEl.className = 'aoc-radiant';
   root.appendChild(radiantEl);
   var ident = document.createElement('div');
   ident.className = 'aoc-ident';
   var disk = document.createElement('div');
   disk.className = 'aoc-disk';
   ident.appendChild(disk);
   var box = document.createElement('div');
   box.className = 'aoc-box';
   var dots = document.createElement('div');
   dots.className = 'aoc-dots';
   var parts = [];
   for (var d = 0; d < DOTS.length; d++) {
      var x = DOTS[d][0], y = DOTS[d][1];
      var l = (x - R), t = (y - R);
      parts.push('<div class="aoc-dot" style="left:' + l + 'px;top:' + t + 'px;background-position:' + (-l) + 'px ' + (-t) +
                 'px;animation-delay:' + (IDENT_AT + dotAt(x + BOX_L)).toFixed(3) + 's"></div>');
   }
   dots.innerHTML = parts.join('');
   box.appendChild(dots);
   var letters = document.createElement('div');
   letters.className = 'aoc-letters';
   box.appendChild(letters);
   ident.appendChild(box);
   root.appendChild(ident);

   var log = function (msg) {
      try { if (window.radiant && radiant.call) { radiant.call('radiant:browser_log', '[aoc] ' + msg); } } catch (e) { }
   };
   var timers = [];
   var done = false;
   var finish = function (why, keepStock) {
      if (done) { return; }
      done = true;
      for (var k = 0; k < timers.length; k++) { clearInterval(timers[k]); clearTimeout(timers[k]); }
      try { $(document).off('.aocIntro'); } catch (e2) { }
      state.phase = why;
      state.handover_ms = Math.round(now() - t0);
      if (keepStock) { html.classList.remove('aoc-intro'); }
      if (why === 'title') {
         // the title's own jQuery fade steps on the busy main thread: it ends at once (its callbacks still run) and
         // the overlay's compositor fade is the transition
         try { $('#titlescreen').stop(true, true); } catch (e5) { }
      } else {
         root.style.transition = 'opacity 0.3s ease-out';
      }
      root.classList.add('aoc-out');
      // once the overlay is gone the title covers the game's Radiant screen: its logo comes back for a later visit to the
      // title (a return to the main menu builds that view again)
      setTimeout(function () {
         if (root.parentNode) { root.parentNode.removeChild(root); }
         html.classList.remove('aoc-intro');
         if (style.parentNode) { style.parentNode.removeChild(style); }
      }, 900);
      if (why === 'title' || why === 'input') {
         log('AOCINTRO DELIVERED #1 startup intro handed over (' + why + ') at +' + state.handover_ms +
             ' ms; the game\'s own Radiant screen appeared at +' + (state.radiant_view_ms === undefined ? 'none' : state.radiant_view_ms) + ' ms');
      }
   };

   // shown only for a start through the main menu: wait for the kill switch and the two keys of a direct start
   var ASK_CAP_MS = 350;
   var imgReady = false, shown = false, capped = false, pending = 0, direct = false, off = false;
   var decide = function () {
      if (done) { return; }
      if (off) { finish('switch', true); return; }
      if (direct) { state.direct = true; finish('direct', true); return; }
      if (shown || !imgReady || (pending > 0 && !capped)) { return; }
      shown = true;
      html.classList.add('aoc-intro');
      document.body.appendChild(root);
      state.phase = 'running';
      state.shown_ms = Math.round(now() - t0);
   };
   var ask = function (key, onValue) {
      pending++;
      var got = false;
      var answer = function (v) {
         if (got) { return; }
         got = true;
         pending--;
         try { onValue(v); } catch (e6) { }
         decide();
      };
      try {
         (window._aocConfig || radiant).call('radiant:get_config', key).done(function (o) { answer(o ? o[key] : undefined); }).fail(function () { answer(undefined); });
      } catch (e4) {
         answer(undefined);
      }
   };
   var isSet = function (v) { return v !== undefined && v !== null && String(v) !== ''; };
   ask('mods.aoc.startup_intro', function (v) { if (v === false) { off = true; } });
   ask('game.load_game', function (v) { if (isSet(v)) { direct = true; } });
   ask('game.main_mod', function (v) { if (isSet(v) && String(v) !== 'stonehearth') { direct = true; } });

   // the game's Radiant logo image first: without it the game's own Radiant screen stays
   var img = new Image();
   img.onload = function () {
      if (done) { return; }
      radiantEl.style.backgroundImage = 'url(' + img.src + ')';
      imgReady = true;
      decide();
   };
   img.onerror = function () { finish('no_logo', true); };
   img.src = '/stonehearth/ui/shell/title/images/radiant.png';
   timers.push(setTimeout(function () { capped = true; decide(); }, ASK_CAP_MS));

   // hand over when the title screen shows, on a click or a key, or at the cap
   timers.push(setInterval(function () {
      if (state.radiant_view_ms === undefined && document.getElementById('radiant')) { state.radiant_view_ms = Math.round(now() - t0); }
      var ts = document.getElementById('titlescreen');
      if (ts && ts.style.display !== 'none' && ts.offsetWidth > 0) { finish('title', false); return; }
      if (document.getElementById('loadingScreen')) { finish('game', true); }
   }, 50));
   timers.push(setTimeout(function () { finish('cap', true); }, CAP_S * 1000));
   try {
      $(document).on('click.aocIntro keyup.aocIntro', function () { finish('input', false); });
   } catch (e3) {
   }

})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a2d8f33 */
