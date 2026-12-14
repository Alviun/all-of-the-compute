(window._aocUiEntries = window._aocUiEntries || []).push('v143_embark_fade');
// V-143 new-world branch (G-967..G-974: caller-owned, no global embark stub; default ON since 0.89.0 by Alviun's decision
// 2026-10-23 after the CR-35 new-world fix/control runs; kill switch mods.aoc.v143_embark_fade=false). The original
// premise -- the title music overlapping AOC's HTML loading track after the embark -- did not hold: the real new-world runs
// (C-882) show no AOC loading overlay on this path, and no new-world loading gain is claimed. The two callers that commit
// an embark request the title music fade at the exact moment they call stonehearth:embark_client, and nothing else changes:
//   - stock loading_screen.js updateProgress (:52-83): at progress 100 it destroys its trace and embarks; a reopen checks
//     the same condition, sends aoc:menu_fade_out once, then runs the unchanged body (_super), so the embark RPC, its
//     .done navigate/reload and every error path stay the stock ones
//   - ACE loadout_screen.js _settleOrEmbark (:83-100): the embark branch sits inside its own .done, so a pinned replica
//     adds the one fade call before stonehearth:embark_client in that branch only
// The request goes to client_music.lua in the client VM; no call is delayed. It only QUEUES a music recommendation (a native
// fade needs a later music tick, which the title->game switch can overtake, G-974), so no receipt is booked anywhere.
// Gates: the AOC master, ui_loading_music, then this module's own kill switch. Unknown bodies leave the stock callers.
// ES5 for Chromium 55 (the replica keeps ACE's own syntax).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v143_embark_fade';
   var PINS = { updateProgress: 'a6dc4d13', settleOrEmbark: '2e45263c' };
   var MAX_TRIES = 30;
   var tries = 0;
   var C = { requests: 0, answers: 0, faded: 0, request_errors: 0, loading_screen: 0, loadout: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function djb2(t) { var h = 5381; for (var i = 0; i < t.length; i++) { h = ((h * 33) + t.charCodeAt(i)) >>> 0; } return ('00000000' + h.toString(16)).slice(-8); }
   function bodyPin(fn) { try { return djb2(Function.prototype.toString.call(fn).replace(/\s+/g, '')); } catch (e) { return 'unreadable'; } }

   // one fade request per page, before the embark call that commits the new world. The page only logs its request (the owner,
   // client_music.lua menu_fade_out, logs a 'queued' row). A throw or a failed request leaves the stock embark untouched (the
   // caller continues right after this returns).
   function fadeForEmbark(who) {
      if (window._aocV143EmbarkFade) { return; }
      window._aocV143EmbarkFade = who;
      C.requests++;
      C[who]++;
      var sent = false;
      try {
         radiant.call('aoc:menu_fade_out', 'new_world_embark').done(function (r) {
            C.answers++;
            if (r && r.faded === 1) { C.faded++; }
         });
         sent = true;
      } catch (e) {
         C.request_errors++;
      }
      jslog(TAG + ' fade ' + (sent ? 'requested' : 'request failed') + ' with the embark (' + who + ')');
   }

   function install() {
      var LS = (typeof App !== 'undefined') && App.StonehearthLoadingScreenView;
      var LO = (typeof App !== 'undefined') && App.StonehearthLoadoutScreenView;
      if (!LS || !LS.reopen || !LS.proto || !LO || !LO.reopen || !LO.proto) {
         if (++tries < MAX_TRIES) { setTimeout(install, 2000); }
         else { jslog(TAG + ' SKIPPED (the loading/loadout screen classes never appeared)'); }
         return;
      }
      var up = LS.proto().updateProgress, se = LO.proto()._settleOrEmbark;
      var got = { updateProgress: bodyPin(up), settleOrEmbark: bodyPin(se) };
      for (var k in PINS) {
         if (PINS.hasOwnProperty(k) && got[k] !== PINS[k]) {
            jslog(TAG + ' SKIPPED (' + k + ' is not the pinned body: ' + got[k] + ')');
            return;
         }
      }
      if (LS._aocV143Embark) { return; }
      LS._aocV143Embark = true;

      LS.reopen({
         updateProgress: function (result) {
            // the stock body embarks exactly when result.progress is truthy and 100 (loading_screen.js :55, :73-81)
            try { if (result && result.progress && result.progress == 100 && this.trace) { fadeForEmbark('loading_screen'); } } catch (e) {}
            return this._super(result);
         }
      });

      LO.reopen({
         // ACE loadout_screen.js :83-100, unchanged except the fade in the embark branch
         _settleOrEmbark: function () {
            var self = this;
            radiant.call_obj('stonehearth.game_creation', 'is_world_generated_command')
               .done(function (e) {
                  radiant.call_obj('stonehearth.terrain', 'set_fow_command', false);
                  if (e.already_generated) {
                     fadeForEmbark('loadout');
                     radiant.call('stonehearth:embark_client');
                     App.navigate('game');
                     radiant.call('radiant:reload_browser');
                  } else {
                     App.navigate('shell/select_settlement', { options: self._options, analytics: self._analytics });
                  }
                  self.destroy();
               })
               .fail(function (e) {
                  console.error('checking if world already generated failed: ', e);
               });
         }
      });
      window._aocV143Embark = { counters: C };
      jslog(TAG + ' INSTALLED (the new-world embark callers queue a title music fade with the embark)');
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (m) {
            if (!m || typeof m !== 'object' || m['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (master off or unreadable)'); return; }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_loading_music').done(function (u) {
               if (!u || typeof u !== 'object' || u['mods.aoc.ui_loading_music'] === false) { jslog(TAG + ' SKIPPED (loading music off: stock keeps the title music)'); return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v143_embark_fade').done(function (o) {
                  // default on since 0.89.0 (Alviun 2026-10-23, CR-36); false is the kill switch
                  if (o && typeof o === 'object' && o['mods.aoc.v143_embark_fade'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v143_embark_fade=false)'); }
                  else { install(); }
               });
            });
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 675df39b */
