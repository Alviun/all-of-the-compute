(window._aocUiEntries = window._aocUiEntries || []).push('v401_tooltip_width');
// V-401 (blue, UI triage): the sun/moon clock tooltip re-renders its
// localized time every minute; Tooltipster's content update resets
// width:auto and re-measures the proportional text, so the black box
// and its left edge jump each minute.
//
// Final form (G-440/G-445, extended per G-623 + Alviun's digit-jitter
// report): an exact replica of ACE's _updateClockTooltip
// (clock_widget.js:281-304) with exactly TWO changes, both owned by
// this module alone:
//   1. a locale-computed min-width on the tooltip div BEFORE the
//      single stock content push -- maximum over ALL 24x60 times
//      formatted by the REAL formatter (same Date object and
//      TWO_DIGIT options as stock), deduplicated, measured inside a
//      hidden probe in Tooltipster's own font/content shell and
//      removed synchronously; cached per view + i18n.lng();
//   2. every digit of the rendered time wrapped in a fixed-width
//      inline-block span (.aocV401digit), so the text inside the box
//      cannot wobble against the AM/PM suffix as digit widths change.
//      The probe measures the SAME wrapped markup so min-width and
//      live rendering share metrics.
// With AOC's Digital clock option on (window._aocClockDigital, kept by
// clock_tooltip_digital.js from mods.aoc.ui_digital_clock) the time is
// formatted as 24-hour HH:MM instead of the locale's AM/PM form; the
// width cache is keyed on that choice too.
// Formatter or measurement errors fail CLOSED: no width is set and
// the stock body runs untouched (digit spans are part of the replica
// and carry no failure mode beyond it). ES5.
// Kill switch: mods.aoc.v401_fix=false.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v401_tooltip_width';
   var counters = { applied: 0, measured_px: 0, unique_strings: 0, measure_errors: 0 };
   window._aocV401 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Fixed-width digit wrapping (change 2). Global class so the
   // hidden measuring probe and the live tooltip share metrics.
   var _cssDone = false;
   function ensureDigitCss() {
      if (_cssDone) { return; }
      _cssDone = true;
      $('<style type="text/css"></style>').text(
         '.aocV401digit { display: inline-block; width: 0.62em; text-align: center; }'
      ).appendTo('head');
   }

   function wrapDigits(s) {
      var out = '';
      for (var i = 0; i < s.length; i++) {
         var c = s.charAt(i);
         if (c >= '0' && c <= '9') {
            out += '<span class="aocV401digit">' + c + '</span>';
         } else if (c === '<' || c === '>' || c === '&') {
            // Locale time strings never contain markup; drop defensively.
         } else {
            out += c;
         }
      }
      return out;
   }

   function digitalOn() {
      try { return !!(window._aocClockDigital && window._aocClockDigital.isEnabled()); } catch (e) { return false; }
   }

   function pad2(n) { return (n < 10 ? '0' : '') + n; }

   // The tooltip's time text: the stock locale form, or 24-hour HH:MM
   // with the Digital clock option.
   function formatTime(view, d, digital) {
      if (digital) { return pad2(d.getHours()) + ':' + pad2(d.getMinutes()); }
      return d.toLocaleTimeString(i18n.lng(), { hour: view.TWO_DIGIT, minute: view.TWO_DIGIT });
   }

   // Max width over every hh:mm the clock can show, in the live
   // Tooltipster font. Returns 0 on ANY error (fail closed).
   function measureMinWidth(view, digital) {
      try {
         var d = new Date(0, 0, 0, 0, 0);
         var seen = {};
         var unique = [];
         for (var h = 0; h < 24; h++) {
            for (var m = 0; m < 60; m++) {
               d.setHours(h);
               d.setMinutes(m);
               var s = formatTime(view, d, digital);
               if (!seen[s]) {
                  seen[s] = true;
                  unique.push(s);
               }
            }
         }
         counters.unique_strings = unique.length;
         // Hidden probe inside Tooltipster's own shell classes so the
         // measured font/padding context matches the live tooltip.
         // No duplicate ids anywhere.
         var shell = $('<div class="tooltipster-base tooltipster-default" style="position:absolute;visibility:hidden;left:-9999px;top:-9999px;">'
            + '<div class="tooltipster-content"><span class="aocV401probe" style="white-space:nowrap;"></span></div></div>').appendTo('body');
         var probe = shell.find('.aocV401probe');
         var w = 0;
         for (var i = 0; i < unique.length; i++) {
            // Same wrapped markup as the live tooltip (change 2), so
            // the measured width matches the rendered width exactly.
            probe.html(wrapDigits(unique[i]));
            var pw = probe.outerWidth();
            if (pw > w) { w = pw; }
         }
         shell.remove();   // synchronous removal, nothing lingers
         return Math.ceil(w);
      } catch (e) {
         counters.measure_errors++;
         return 0;
      }
   }

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthCalendarView) {
         return false;
      }
      var proto = App.StonehearthCalendarView.proto();
      if (proto._aocV401) {
         return true;
      }
      // Multi-token exact guard on the replicated body
      // (clock_widget.js:281-304): formatter, node creation and the
      // single content-publication path must all be current.
      var src = realBody(proto._updateClockTooltip);
      var TOKENS = [
         "toLocaleTimeString(i18n.lng()",
         "'<div id=\"clockTooltip\">' + localizedTime + '</div>'",
         ".tooltipster('content'"
      ];
      var okBody = !!src;
      for (var i = 0; okBody && i < TOKENS.length; i++) {
         if (src.indexOf(TOKENS[i]) === -1) { okBody = false; }
      }
      if (!okBody) {
         jslog(TAG + ' SKIPPED (stockkroppen driftad -- replica installeras inte)');
         return true;
      }

      ensureDigitCss();
      App.StonehearthCalendarView.reopen({
         _aocV401: true,
         _updateClockTooltip: function (date) {
            var self = this;

            if (!date) {
               return;
            }
            // the view and time of the last update, for window._aocClockRefresh (the Digital clock option's redraw)
            window._aocClockView = self;
            self._aocLastDate = { hour: date.hour, minute: date.minute };

            if (!self._dateObj) {
               self._dateObj = new Date(0, 0, 0, date.hour, date.minute);
            } else {
               self._dateObj.setHours(date.hour);
               self._dateObj.setMinutes(date.minute);
            }

            var digital = digitalOn();
            var localizedTime = formatTime(self, self._dateObj, digital);
            // Change 2: digits pinned to a fixed width in both
            // render paths.
            var wrapped = wrapDigits(localizedTime);
            var isNewNode = false;
            if (!self._tooltipDiv) {
               var el = '<div id="clockTooltip">' + wrapped + '</div>';
               self._tooltipDiv = $(el);
               isNewNode = true;
            } else {
               self._tooltipDiv.html(wrapped);
            }

            // THE fix: width applied BEFORE the single stock content
            // push below. Per-view + per-locale cache; recompute on a
            // new node, new locale or first run. Zero width (measure
            // error) means fail-closed: stock look, stock push.
            try {
               var lng = i18n.lng();
               var cache = self._aocV401Cache;
               if (!cache || cache.lng !== lng || cache.digital !== digital || isNewNode) {
                  var px = measureMinWidth(self, digital);
                  cache = self._aocV401Cache = { lng: lng, digital: digital, px: px };
                  counters.measured_px = px;
               }
               if (cache.px > 0) {
                  self._tooltipDiv.css('min-width', cache.px + 'px');
                  counters.applied++;
               }
            } catch (e) {}

            self.$('#clock').tooltipster('content', self._tooltipDiv);
         }
      });
      App.StonehearthCalendarView.proto();   // M12: flush lazy reopen
      // redraw the tooltip of the last updated clock view at its last time (a destroyed view is skipped)
      window._aocClockRefresh = function () {
         var v = window._aocClockView;
         if (!v || v.isDestroyed || v.isDestroying || !v._aocLastDate) { return false; }
         v._updateClockTooltip(v._aocLastDate);
         return true;
      };
      jslog(TAG + ' INSTALLED (24x60-enumererad min-width fore contentpush; fasta sifferbredder)');
      return true;
   }

   $(document).ready(function () {
      // G-463: no fixed warmup -- install the instant the configs
      // answer so no early hover can slip through a 2.5-5.5 s gap.
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 1000);
      }
      // FAIL-CLOSED gate (G-438): patches_enabled AND v401_fix must
      // both answer and neither be false.
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v401_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch)'); return; }
               arm();
            });
         });
      }
      gate();   // G-463: gate itself only waits for the radiant bridge.
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0076d7a1 */
