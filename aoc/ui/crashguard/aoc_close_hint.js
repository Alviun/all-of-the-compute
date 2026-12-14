(window._aocUiEntries = window._aocUiEntries || []).push('aoc_close_hint');
// V-1289 Close hint, page half (client half lib/crashguard.lua; kill switch mods.aoc.close_hint=false). The engine
// ends the process the moment its window closes, so a window closed with Alt+F4 or its close button left the same
// session record as a crash (diagnostics 2026-11-22: 32 % of runs end without Exit). This page tells the record what
// it sees just before such a close, through aoc:crashguard_ack('session', 'hint', kind):
//   'alt'  the Alt key is held (Alt+F4: Alt goes down first)
//   'x'    in a windowed game, the pointer left the picture through its top edge within CORNER_PX of the right
//          corner, where the window's close button is
//   'top'  it left through the top edge elsewhere
//   ''     none of these (sent CLEAR_MS after the last of them ended, so a busy pointer writes little)
// Measured 2026-11-23 (cells_fix_20261123_111912): the page gets the Alt key's events, but no event when the pointer
// leaves the picture, and the client's own pointer position stays at the last place inside it. Leaving is therefore
// read from the path: a pointer moving up that is within EDGE_PX of the top edge, or whose next step at the same
// pace would cross it, has left unless another pointer event follows. Fullscreen has no close button and a pointer
// that rests on the top edge there, so the pointer is read only in a windowed game.
// The record alone decides what a hint means (lib/crashguard.lua); nothing here is sent anywhere else.
(function () {
   'use strict';
   var TAG = '[aoc] close hint page';
   var MOD = 'mods.aoc';
   var EDGE_PX = 8, MIN_UP_PX = 4, CORNER_PX = 320, CLEAR_MS = 400, CALL_WAIT_MS = 8000, RESIZE_MS = 1500;
   var KEY_ALT = 18;
   var counters = { state: '', sent: 0, alt: 0, x: 0, top: 0, cleared: 0, faults: 0, windowed: -1 };
   var api = window._aocCloseHint = { counters: counters };
   var held = '';         // what the record holds, as far as this page knows
   var altDown = false;
   var ptr = '';          // '', 'x' or 'top'
   var last = null;       // the pointer's last place in the picture
   var windowed = false;
   var clearTimer = null, resizeTimer = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function send(kind) {
      if (kind === held) { return; }
      held = kind;
      counters.sent++;
      if (kind === '') { counters.cleared++; } else { counters[kind]++; }
      try { radiant.call('aoc:crashguard_ack', 'session', 'hint', kind); } catch (e) { fault('send', e); }
   }
   // a hint goes out at once; its end waits CLEAR_MS, and is dropped if a hint is back by then
   function push() {
      var want = altDown ? 'alt' : ptr;
      if (want !== '') {
         if (clearTimer !== null) { clearTimeout(clearTimer); clearTimer = null; }
         send(want);
         return;
      }
      if (held === '' || clearTimer !== null) { return; }
      clearTimer = setTimeout(function () {
         clearTimer = null;
         if (!altDown && ptr === '') { send(''); }
      }, CLEAR_MS);
   }
   function onKeyDown(e) {
      if (e && e.keyCode === KEY_ALT && !altDown) { altDown = true; push(); }
   }
   function onKeyUp(e) {
      if (e && e.keyCode === KEY_ALT && altDown) { altDown = false; push(); }
   }
   // the window lost the keyboard: no key-up will come, and nothing is known about the pointer any more
   function onBlur() {
      if (altDown || ptr !== '') { altDown = false; ptr = ''; push(); }
   }
   // Where the pointer's path says it is going: '' (staying), 'x' or 'top'
   function leaving(x, y, dx, dy, width) {
      if (!(dy < 0)) { return ''; }
      if (!(y <= EDGE_PX || (dy <= -MIN_UP_PX && y + dy < 0))) { return ''; }
      var crossAt = x + dx * (y / -dy);   // where the path meets the top edge
      return crossAt >= width - CORNER_PX ? 'x' : 'top';
   }
   function onMouseMove(e) {
      if (!windowed || !e) { return; }
      var x = Number(e.clientX), y = Number(e.clientY);
      if (!(x >= 0) || !(y >= 0)) { return; }
      var p = last ? leaving(x, y, x - last.x, y - last.y, Number(window.innerWidth) || 0) : '';
      last = { x: x, y: y };
      if (p !== ptr) { ptr = p; push(); }
   }
   // windowed or fullscreen, as the engine holds it; asked again after the window changed size
   function readWindowed(then) {
      var settled = false;
      function finish(ok, o) {
         if (settled) { return; }
         settled = true;
         var w = !!(ok && o && o.fullscreen && o.fullscreen.value === false);
         if (w !== windowed) {
            windowed = w;
            if (!w) { last = null; if (ptr !== '') { ptr = ''; push(); } }
         }
         counters.windowed = w ? 1 : 0;
         if (then) { then(); }
      }
      try {
         radiant.call('radiant:get_config_options').done(function (o) { finish(true, o); }).fail(function () { finish(false); });
      } catch (e) { fault('options', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS);
   }
   function onResize() {
      if (resizeTimer !== null) { clearTimeout(resizeTimer); }
      resizeTimer = setTimeout(function () { resizeTimer = null; readWindowed(null); }, RESIZE_MS);
   }
   function arm() {
      document.addEventListener('keydown', onKeyDown, true);
      document.addEventListener('keyup', onKeyUp, true);
      document.addEventListener('mousemove', onMouseMove, true);
      window.addEventListener('blur', onBlur);
      window.addEventListener('resize', onResize);
   }
   function state(active, why) {
      counters.state = active ? 'active' : 'inactive';
      jslog(TAG + (active ? ' active (' : ' inactive (') + why + ')');
   }
   function run() {
      var settled = false;
      function finish(ok, reply) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t.close_hint === false) { state(false, 'kill switch ' + MOD + '.close_hint=false'); return; }
         if (t.crash_guard === false) { state(false, 'the crash guard is off'); return; }
         readWindowed(function () {
            arm();
            state(true, windowed ? 'windowed: the Alt key and the pointer by the close button' : 'fullscreen: the Alt key');
         });
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_config', MOD).done(function (o) { finish(true, o); }).fail(function () { finish(false); });
      } catch (e) { fault('settings', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS);
   }

   // the title screen counts too: the bridge is all this needs
   var tries = 0;
   var ready = setInterval(function () {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++tries > 600) { clearInterval(ready); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { fault('start', e); }
   }, 500);

   api._internals = { leaving: leaving, onKeyDown: onKeyDown, onKeyUp: onKeyUp, onBlur: onBlur, onMouseMove: onMouseMove, onResize: onResize,
      EDGE_PX: EDGE_PX, MIN_UP_PX: MIN_UP_PX, CORNER_PX: CORNER_PX, CLEAR_MS: CLEAR_MS };
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 29f1d15f */
