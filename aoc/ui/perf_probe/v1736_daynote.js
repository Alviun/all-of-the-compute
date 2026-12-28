(window._aocUiEntries = window._aocUiEntries || []).push('v1736_daynote');
// V-1736 (page half; kill switch mods.aoc.v1736_fix=false; with ACE). A day's weather changes at most once, but the
// clock went on listing what today may change into after it had changed.
// ACE's tooltip (clock_widget.js:138-167) and AOC's reserve for it (clock_speed_guard.js) look today's weather up in the
// view's _all_weathers by the picture's data-uri. When the server says that today has changed, today's entry gets a name
// of its own, whose weather is the same without the list; the days to come keep theirs. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1736_page', OWN = '#aoc_changed';
   var counters = { install_state: 'none', asked: 0, changed: 0, faults: 0 };
   var api = window._aocV1736 = { counters: counters };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function gone(v) { return v.isDestroyed || v.isDestroying; }

   // the forecast is new: is its first day one that has already changed?
   function look(v, tries) {
      var days = gone(v) ? null : v.get('weatherForecast');
      var day = days && days[0], uri = day && day.uri;
      if (!uri || uri.indexOf(OWN) >= 0) { return; }
      counters.asked++;
      radiant.call('aoc:v1736_today').done(function (o) {
         try {
            if (gone(v) || v.get('weatherForecast') !== days || !o || o.changed !== true || o.uri !== uri) { return; }
            var all = v._all_weathers, w = all && all[uri];
            if (!w) {   // the list of weathers comes on its own
               if (tries < 10) { setTimeout(function () { look(v, tries + 1); }, 1000); }
               return;
            }
            if (!w.dynamic_weather) { return; }
            all[uri + OWN] = $.extend({}, w, { dynamic_weather: null });
            Ember.set(day, 'uri', uri + OWN);
            counters.changed++;
         } catch (e) { counters.faults++; }
      });
   }
   api.look = look;

   function attach(v) {
      v.addObserver('weatherForecast', null, function () { look(v, 0); });
      look(v, 0);
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the clock stops listing what today may change into once it has changed)');
   }
   api.attach = attach;

   function clock() {
      var found = null;
      if (!App.gameView || !App.StonehearthCalendarView) { return null; }
      App.gameView.get('childViews').forEach(function (v) { if (v instanceof App.StonehearthCalendarView) { found = v; } });
      return found;
   }
   function wait(tries) {
      var v = null;
      try { v = clock(); if (v) { attach(v); return; } } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + String(e && e.message || e) + ')'); return; }
      if (tries >= 60) { jslog(TAG + ' SKIPPED (no clock)'); return; }
      setTimeout(function () { wait(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call || !window.App || typeof App.waitForGameLoad !== 'function') { setTimeout(gate, 1000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
         var t = (o && o['mods.aoc']) || {};
         if (t.patches_enabled === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         if (t.v1736_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1736_fix=false)'); return; }
         App.waitForGameLoad().then(function () { wait(0); });
      }).fail(function () { jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fde97e87 */
