(window._aocUiEntries = window._aocUiEntries || []).push('crashguard');
// V-763 64-bit guidance (client half lib/crashguard.lua; kill switch mods.aoc.crash_guard=false). Once the title
// screen is up: read the engine's build architecture (radiant:client_about_info), the game's force_32_bit setting and
// whether Windows is 64-bit, ask the client which notice applies, and show at most one in the game's own confirm view.
// The only setting ever written is force_32_bit=false, by the player's click, through the same radiant:set_config call
// the Settings page makes; it applies at the next start and the player can change it back under Settings > System.
// Nothing on the bridge changes until the client has answered that the guard is active.
// The Intel notice also shows the tested Steam launch option (G-1168/G-1169; the client answers steam_n, kill switch
// crash_guard_steam_hint=false). Only the player edits Steam; this script never writes Steam, the environment or any file.
$(document).ready(function () {
   'use strict';
   var tries = 0;
   var shown = false;
   // For an empty Launch Options field: masks OpenSSL's SHA capability bit (~0x20000000) for the process Steam starts.
   // A command, not prose, so it is never translated.
   var STEAM_LINE = 'cmd /c set OPENSSL_ia32cap=:~0x20000000&& %command%';

   // 1 = 64-bit Windows, 0 = 32-bit Windows, -1 = unknown. Chromium names a 32-bit browser on 64-bit Windows 'WOW64'
   // and a 64-bit one 'Win64; x64'; plain 'Windows NT' is 32-bit Windows.
   function windows64(ua) {
      ua = String(ua || '');
      if (ua.indexOf('WOW64') >= 0 || ua.indexOf('Win64') >= 0 || ua.indexOf('x64') >= 0) { return 1; }
      if (ua.indexOf('Windows NT') >= 0) { return 0; }
      return -1;
   }

   // The game's own exits (the title screen's Exit, the Esc menu's Exit in a world) both go through
   // radiant.call('radiant:exit'); the client's radiant:shut_down does not get to write before the process ends
   // (benchmarks/logs/v763flow_20261012_192945: a title-screen exit left the record 'running'). Mark the record
   // 'exit_requested' first, then send the exit exactly once -- after the reply or after 400 ms at most -- with the
   // caller's own context and arguments. The caller gets the exit call's own outcome; a rejected exit reopens the record.
   function installExitMark() {
      if (typeof radiant === 'undefined' || !radiant.call || radiant._aocCrashGuardExit) { return; }
      radiant._aocCrashGuardExit = true;
      var origCall = radiant.call;
      radiant.call = function () {
         if (arguments[0] !== 'radiant:exit') { return origCall.apply(this, arguments); }
         var ctx = this;
         var args = arguments;
         var out = $.Deferred();
         var sent = false;
         var reopen = function () {
            try { origCall.call(radiant, 'aoc:crashguard_ack', 'session', 'reopen', ''); } catch (e) { }
         };
         var exitNow = function () {
            if (sent) { return; }
            sent = true;
            var r;
            try {
               r = origCall.apply(ctx, args);
            } catch (e) {
               reopen();
               out.reject(e);
               return;
            }
            if (r && typeof r.done === 'function' && typeof r.fail === 'function') {
               r.done(function () { out.resolve.apply(out, arguments); });
               r.fail(function () { reopen(); out.reject.apply(out, arguments); });
            } else {
               out.resolve(r);
            }
         };
         try {
            var mark = origCall.call(radiant, 'aoc:crashguard_ack', 'session', 'exit', '');
            if (mark && typeof mark.always === 'function') { mark.always(exitNow); }
         } catch (e) {
            exitNow();
         }
         setTimeout(exitNow, 400);
         return out.promise();
      };
   }

   // The game loads a new page for every load, and a world's page never shows #titlescreen, so the poll below never
   // reached decide() there: the Esc menu's Exit left the record 'running' and the next start asked whether the game
   // had crashed (Manji 2026-12-07). Every page arms the mark once the client answers that a session record is live
   // (aoc:crashguard_ack session mark); decide() arms the same wrapper on the title page. A rejected call (the client
   // not ready yet) or a no is asked again once a second for a minute, then the page stays as the game made it.
   var markTries = 0;
   function armMark() {
      if (typeof radiant !== 'undefined' && radiant._aocCrashGuardExit) { return; }
      if (++markTries > 60) { return; }
      var again = function () { setTimeout(armMark, 1000); };
      if (typeof radiant === 'undefined' || !radiant.call) { again(); return; }
      var r;
      try { r = radiant.call('aoc:crashguard_ack', 'session', 'mark', ''); } catch (e) { r = null; }
      if (!r || typeof r.done !== 'function' || typeof r.fail !== 'function') { again(); return; }
      r.done(function (o) { if (o && o.ok_n === 1) { installExitMark(); } else { again(); } }).fail(again);
   }
   armMark();

   var poll = setInterval(function () {
      tries++;
      // the 32-bit build can take several minutes to reach the title screen
      if (tries > 1200) { clearInterval(poll); return; }
      if (typeof App === 'undefined' || !App.shellView || !App.StonehearthConfirmView || typeof radiant === 'undefined' ||
          !document.getElementById('titlescreen')) {
         return;
      }
      clearInterval(poll);
      run();
   }, 500);

   function tr(key, data) {
      try { return i18n.t('aoc:crashguard.' + key, data || {}); } catch (e) { return key; }
   }

   function ack(what, choice, id) {
      try { radiant.call('aoc:crashguard_ack', what, choice, id || ''); } catch (e) { }
   }

   function confirm(title, message, buttons) {
      return App.shellView.addView(App.StonehearthConfirmView, { title: title, message: message, buttons: buttons });
   }

   // The confirm template passes its message through i18n.t again, and i18next would split the line at its ':'; so the
   // line goes into the rendered dialog as an input value, with a copy button that leaves the dialog open.
   function addSteamLine(view, n) {
      var el = null;
      try { el = (view && !view.isDestroyed && !view.isDestroying) ? view.get('element') : null; } catch (e) { el = null; }
      if (!el) {
         if (n < 40 && view && !view.isDestroyed && !view.isDestroying) {
            setTimeout(function () { addSteamLine(view, n + 1); }, 100);
         }
         return;
      }
      var $box = $(el).find('.window p').first();
      if (!$box.length) { return; }
      var $line = $('<input>').attr({ id: 'aocSteamLine', type: 'text', readonly: 'readonly', spellcheck: 'false' })
         .val(STEAM_LINE)
         .css({ width: '100%', 'box-sizing': 'border-box', 'font-family': 'monospace', '-webkit-user-select': 'text' });
      $line.on('focus click', function () { try { this.select(); } catch (e) { } });
      var $copy = $('<button>').attr({ id: 'aocSteamCopy', type: 'button' }).text(tr('steam_copy'));
      $copy.on('click', function (ev) {
         if (ev && ev.preventDefault) { ev.preventDefault(); }
         if (ev && ev.stopPropagation) { ev.stopPropagation(); }
         var copied = false;
         try {
            $line[0].focus();
            $line[0].select();
            copied = document.execCommand('copy') === true;
         } catch (e) {
            copied = false;
         }
         $copy.text(copied ? tr('steam_copied') : tr('steam_copy_manual'));
      });
      $box.append($('<div>').attr('id', 'aocSteamBox').append($line, $copy));
   }

   function showSteam() {
      addSteamLine(confirm(tr('steam_title'), tr('steam_message'), [{ label: tr('btn_ok') }]), 0);
   }

   function isOff(v) { return v === false || v === 'false' || v === 0; }

   function isOn(v) { return v === true || v === 'true' || v === 1; }

   // read back on: nothing was switched; anything else unconfirmed: the setting may or may not have changed
   function stillOn() {
      confirm(tr('switch_failed_title'), tr('switch_failed_message'), [{ label: tr('btn_ok') }]);
   }
   function unconfirmed() {
      confirm(tr('switch_unknown_title'), tr('switch_unknown_message'), [{ label: tr('btn_ok') }]);
   }

   // Success only when the write succeeded AND force_32_bit reads back as off; only then is the attempt recorded.
   function doSwitch() {
      radiant.call('radiant:set_config', 'force_32_bit', false).done(function () {
         radiant.call('radiant:get_config', 'force_32_bit').done(function (c) {
            var v = c ? c.force_32_bit : undefined;
            if (isOff(v)) {
               ack('switch', 'yes');
               confirm(tr('switched_title'), tr('switched_message'), [{ label: tr('btn_ok') }]);
            } else if (isOn(v)) {
               stillOn();
            } else {
               unconfirmed();
            }
         }).fail(unconfirmed);
      }).fail(unconfirmed);
   }

   function offerSwitch() {
      confirm(tr('switch_title'), tr('switch_message'), [
         { id: 'aocSwitch64', label: tr('btn_switch'), click: doSwitch },
         { id: 'aocSwitchLater', label: tr('btn_not_now'), click: function () { ack('switch', 'later'); } },
         { id: 'aocSwitchNever', label: tr('btn_never'), click: function () { ack('switch', 'never'); } }
      ]);
   }

   function decide(s) {
      if (!s || s.ok_n !== 1 || s.active_n !== 1) { return; }
      installExitMark();
      if (shown) { return; }
      if (s.switch_n === 1) {
         shown = true;
         offerSwitch();
      } else if (s.intel_n === 1) {
         // off AMD the 64-bit build may crash at every start before AOC loads: explain it, offer no switch
         shown = true;
         if (s.steam_n === 1) {
            confirm(tr('intel_title'), tr('intel_message_steam'), [
               { label: tr('btn_ok'), click: function () { ack('intel', 'ok'); } },
               // the confirm view destroys itself right after this click: open the steps once it is gone
               { id: 'aocIntelSteam', label: tr('btn_steam'), click: function () { ack('intel', 'ok'); setTimeout(showSteam, 0); } },
               { label: tr('btn_never'), click: function () { ack('intel', 'never'); } }
            ]);
         } else {
            confirm(tr('intel_title'), tr('intel_message'), [
               { label: tr('btn_ok'), click: function () { ack('intel', 'ok'); } },
               { label: tr('btn_never'), click: function () { ack('intel', 'never'); } }
            ]);
         }
      } else if (s.undo_n === 1) {
         shown = true;
         var minutes = Math.max(1, Math.round((s.ran_s || 0) / 60));
         confirm(tr('undo_title'), tr('undo_message', { minutes: minutes }), [
            { label: tr('btn_ok'), click: function () { ack('undo', 'ok', s.abnormal_id); } },
            { label: tr('btn_never'), click: function () { ack('undo', 'never', s.abnormal_id); } }
         ]);
      }
   }

   function run() {
      var os64 = windows64(typeof navigator !== 'undefined' ? navigator.userAgent : '');
      radiant.call('radiant:client_about_info').always(function (o) {
         var arch = (o && o.architecture) ? String(o.architecture) : '';
         radiant.call('radiant:get_config', 'force_32_bit').always(function (c) {
            var v = c ? c.force_32_bit : undefined;
            var force32 = (v === true || v === 'true' || v === 1) ? 1 : 0;
            radiant.call('aoc:crashguard_status', arch, force32, os64).done(decide);
         });
      });
   }
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83981099 */
