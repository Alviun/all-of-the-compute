(window._aocUiEntries = window._aocUiEntries || []).push('v1646_buildspeed');
/*
   V-1646 (page half) tells the server when the building editor opens and closes: the game's own mode is "build" exactly
   while the editor is on the screen (build_mode.js _toggleBuildingDesignerView, mode_manager.js setGameMode). The setting
   build_speed and the kill switch are the server's (patches/v1646_fightspeed.lua); with the setting off the call changes
   nothing. Only a real change of mode is sent, and leaving waits a moment, because a tool may switch the mode and back.
*/
(function () {
   var V = window.__aocV1646 = { open: false, sent: 0, LEAVE_MS: 400, timer: null };
   function send(open) {
      if (V.open === open) { return; }
      V.open = open;
      V.sent++;
      radiant.call('aoc:v1646_building', open);
   }
   V.mode = function (mode) {
      clearTimeout(V.timer);
      if (mode === 'build') { send(true); } else { V.timer = setTimeout(function () { send(false); }, V.LEAVE_MS); }
   };
   function watch(tries) {
      if (window.App && typeof App.waitForGameLoad === 'function' && typeof $ === 'function') {
         App.waitForGameLoad().then(function () {
            // after the build view's own start, which clears the listeners that were there before it (V-458)
            setTimeout(function () { $(top).off('mode_changed.aocV1646').on('mode_changed.aocV1646', function (_, mode) { V.mode(mode); }); V.on = true; }, 1000);
         });
      } else if (tries < 60) { setTimeout(function () { watch(tries + 1); }, 1000); }
   }
   watch(0);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c5221a8 */
