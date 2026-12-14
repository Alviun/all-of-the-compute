(window._aocUiEntries = window._aocUiEntries || []).push('clock_tooltip_digital');
// The Digital clock option (setting mods.aoc.ui_digital_clock, default off, exposed in ACE's Mods settings tab): the
// sun/moon clock's hover tooltip shows the time as a 24-hour digital clock (15:07) instead of the locale's AM/PM form
// (Alviun 2026-10-28: on hover, never as a readout that stays on screen).
//
// G-623 boundary: this file must NOT touch the clock tooltip. _updateClockTooltip is owned exclusively by the R-401
// replica (v401_tooltip_width.js), which reads window._aocClockDigital when it formats the time; this file only keeps
// that flag in step with the setting.
// Kill switch for the whole file: mods.aoc.ui_clock_fix=false (the flag then stays off and the tooltip keeps AM/PM).
// ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH ui_clock_fix';
   var digitalOn = false;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // read by the R-401 replica on every tooltip update; setEnabled is the test seam that toggles the format without
   // writing the player's settings file
   window._aocClockDigital = {
      setEnabled: function (v) { digitalOn = (v === true); },
      isEnabled: function () { return digitalOn; },
   };

   function apply() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(apply, 2000); return; }
      if (window._aocClockFixApplied) { return; }
      window._aocClockFixApplied = true;

      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (om) {
            if (om['mods.aoc.patches_enabled'] === false) {
               jslog(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_clock_fix')
               .done(function (o) {
                  if (o['mods.aoc.ui_clock_fix'] === false) {
                     jslog(TAG + ' SKIPPED (ui_clock_fix=false)');
                     return;
                  }
                  var readDigital = function () {
                     try {
                        (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_digital_clock')
                           .done(function (o2) { digitalOn = (o2['mods.aoc.ui_digital_clock'] === true); });
                     } catch (e) {}
                  };
                  readDigital();
                  // ACE's settings page fires this event on Apply (modded_settings on_change.fire_event): the new
                  // format applies at once, and the R-401 replica redraws the tooltip through its own refresh hook
                  try {
                     $(typeof top !== 'undefined' && top ? top : window).on('aoc_digital_clock_changed', function (ev, e) {
                        if (!e || e.setting !== 'ui_digital_clock') { return; }
                        digitalOn = (e.value === true);
                        try { if (window._aocClockRefresh) { window._aocClockRefresh(); } } catch (e3) {}
                     });
                  } catch (e4) {}
                  // a cheap poll as the fallback, so a change made elsewhere still applies without a restart
                  setInterval(readDigital, 30000);
                  jslog(TAG + ' INSTALLED (Digital clock option: 24-hour time in the clock tooltip, read by R-401)');
               });
         });
   }

   $(document).ready(apply);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a182904 */
