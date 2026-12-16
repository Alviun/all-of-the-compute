(window._aocUiEntries = window._aocUiEntries || []).push('main_menu_badge');
// Main-menu badge: mod icon + name + version on the title screen.
// Anchored inside #titlescreen so it disappears with the screen. Insertion is
// gated on patches_enabled and fails closed: config off or an RPC failure
// means no badge. Styling mirrors the sibling mod ACM's main-menu badge.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH main_menu_badge';
   // Single source of truth: resolved from /aoc/manifest.json
   // (info.mod_version) before the badge is built; a failed fetch
   // shows '?' instead of a stale number.
   var MOD_VERSION = '?';
   // What players see: X.Y.Z and the release label; a fourth number in mod_version only numbers a later upload of
   // the same X.Y.Z (1.0.0.2 = 1.0.0 Release Candidate 2) for the diagnostics.
   var SHOWN = 'AOC v?';

   function shownText(ver, label) {
      var parts = String(ver).split('.');
      var display = parts.length > 3 ? parts.slice(0, 3).join('.') : String(ver);
      if (!label || label === 'Release') { return 'AOC v' + display; }
      return 'AOC v' + display + ' ' + String(label).toLowerCase();
   }

   function loadVersion(cb) {
      try {
         $.getJSON('/aoc/manifest.json')
            .done(function (m) {
               try {
                  if (m && m.info && m.info.mod_version) {
                     MOD_VERSION = m.info.mod_version;
                     SHOWN = shownText(MOD_VERSION, m.info.release_label);
                  }
               } catch (e) {}
               cb();
            })
            .fail(function () { cb(); });
      } catch (e2) { cb(); }
   }
   var LOGO_URL = '/aoc/ui/images/aoc_icon.png';
   var BADGE_ID = 'aocMainMenuBadge';

   function buildBadge() {
      var badge = document.createElement('div');
      badge.id = BADGE_ID;
      // Match the title-screen's own chrome: the red menu buttons with
      // yellow Grobold text. ONE surface only -- the logo sits directly
      // on the panel with a soft light glow instead of a tile.
      badge.style.cssText =
         'position: fixed; top: 14px; left: 14px; z-index: 9000;' +
         'display: flex; display: -webkit-flex; align-items: center;' +
         '-webkit-align-items: center; padding: 6px 13px 6px 9px;' +
         'background: linear-gradient(180deg, #a03526, #7c241a);' +
         'border: 1px solid rgba(38, 16, 10, 0.9); border-radius: 3px;' +
         'box-shadow: 0 2px 6px rgba(0, 0, 0, 0.45), inset 0 1px rgba(255, 205, 140, 0.25);' +
         "font-family: 'AutourOneRegular', 'Segoe UI', sans-serif;" +
         'cursor: default; -webkit-user-select: none;';

      var logo = document.createElement('img');
      logo.src = LOGO_URL;
      logo.style.cssText =
         'width: 38px; height: 38px; margin-right: 10px;' +
         '-webkit-filter: drop-shadow(0 0 3px rgba(255, 236, 190, 0.85));' +
         'filter: drop-shadow(0 0 3px rgba(255, 236, 190, 0.85));' +
         'flex-shrink: 0; -webkit-flex-shrink: 0;';
      logo.onerror = function () {
         try { logo.style.display = 'none'; } catch (e) {}
      };
      badge.appendChild(logo);

      var text = document.createElement('div');
      text.style.cssText =
         'display: flex; display: -webkit-flex; flex-direction: column;' +
         '-webkit-flex-direction: column; line-height: 1.25;' +
         'white-space: nowrap;';

      var title = document.createElement('div');
      title.textContent = 'All Of The Compute';
      title.style.cssText =
         "font-family: 'groboldregular', 'AutourOneRegular', sans-serif;" +
         'color: #ffd94a; font-size: 14px; letter-spacing: 0.3px;' +
         'text-shadow: -1px 0 #3d1610, 0 1px #3d1610, 1px 0 #3d1610, 0 -1px #3d1610;';
      text.appendChild(title);

      var sub = document.createElement('div');
      sub.textContent = SHOWN;
      sub.style.cssText = 'color: #f5dfae; font-size: 11px;' +
         'text-shadow: 0 1px 1px rgba(40, 15, 8, 0.85);';
      text.appendChild(sub);

      badge.appendChild(text);
      return badge;
   }

   function startEnsure() {
      var timer = setInterval(function () {
         try {
            if (typeof App !== 'undefined' &&
                  typeof App.getCurrentScreenName === 'function' &&
                  App.getCurrentScreenName() === 'game') {
               clearInterval(timer);
               return;
            }
            var screen = document.getElementById('titlescreen');
            if (!screen) { return; }
            if (document.getElementById(BADGE_ID)) { return; }
            screen.appendChild(buildBadge());
            try { console.log(TAG + ' INSTALLED (v' + MOD_VERSION + ')'); } catch (e2) {}
         } catch (e) {
            clearInterval(timer);
         }
      }, 500);
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            var enabled = !o || o['mods.aoc.patches_enabled'] !== false;
            if (!enabled) {
               try { console.log(TAG + ' SKIPPED (patches_enabled=false)'); } catch (e) {}
               return;
            }
            loadVersion(startEnsure);
         })
         .fail(function () {
            try { console.log(TAG + ' SKIPPED (configuration request failed; badge remains hidden)'); } catch (e) {}
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 08de4ced */
