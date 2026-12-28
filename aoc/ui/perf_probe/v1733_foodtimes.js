(window._aocUiEntries = window._aocUiEntries || []).push('v1733_foodtimes');
// V-1733 (UI half; kill switch mods.aoc.v1733_fix=false; with ACE). "Keeps about 14 days" stands with a food while the
// host's choice "food_times" is on (patches/v1733_foodtimes.lua has the rest).
// ACE builds every item tooltip in App.guiHelper.createUriTooltip and keeps the finished text per item; the line is put
// into the answer, never into what ACE keeps, so it goes when the choice is switched off. The server says whether the
// choice is on and how long each food keeps: asked at the start, when the choice changes, and again at the first food
// tooltip after a minute (the host may have changed it). ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1733_page', AGAIN_MS = 60000;
   var counters = { install_state: 'none', shown: 0, asked: 0, faults: 0 };
   var api = window._aocV1733 = { counters: counters, on: false, days: {} };
   var askedAt = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function ask() {
      askedAt = Date.now();
      counters.asked++;
      radiant.call('aoc:v1733_times').done(function (o) {
         api.on = !!(o && o.on);
         if (o && o.days) { api.days = o.days; }
      });
   }
   api.ask = ask;

   function line(uri) {
      var days = api.days[uri];
      if (typeof days !== 'number') { return ''; }
      var text = days === 0 ? i18n.t('aoc:food_times.never') : i18n.t('aoc:food_times.keeps', { days: days });
      return '<div class="stat"><span class="header">' + text + '</span></div>';
   }
   // first among the details, before what the item satisfies
   function put(tooltip, uri) {
      if (typeof tooltip !== 'string') { return tooltip; }
      var l = line(uri);
      if (!l) { return tooltip; }
      counters.shown++;
      var at = tooltip.indexOf('<div class="details">');
      if (at >= 0) { at += '<div class="details">'.length; return tooltip.slice(0, at) + l + tooltip.slice(at); }
      at = tooltip.lastIndexOf('</div>');
      return at < 0 ? tooltip : tooltip.slice(0, at) + '<div class="details">' + l + '</div>' + tooltip.slice(at);
   }
   api.put = put;

   function install() {
      var H = App.guiHelper, orig = H.createUriTooltip;
      H.createUriTooltip = function (uri) {
         var tooltip = orig.apply(this, arguments);
         try {
            if (Date.now() - askedAt > AGAIN_MS) { ask(); }
            return api.on ? put(tooltip, uri) : tooltip;
         } catch (e) { counters.faults++; return tooltip; }
      };
      $(typeof top !== 'undefined' && top ? top : window).on('aoc_food_times_changed', function () { setTimeout(ask, 500); });
      ask();
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a food says how long it keeps while the choice food_times is on)');
   }
   api.install = install;

   function waitReady(tries) {
      if (window.App && App.guiHelper && typeof App.guiHelper.createUriTooltip === 'function' && window.i18n) {
         try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + String(e && e.message || e) + ')'); }
         return;
      }
      if (tries >= 60) { jslog(TAG + ' SKIPPED (no item tooltip of ACE to install on)'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
         var t = (o && o['mods.aoc']) || {};
         if (t.patches_enabled === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         if (t.v1733_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1733_fix=false)'); return; }
         waitReady(0);
      }).fail(function () { jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 456228c7 */
