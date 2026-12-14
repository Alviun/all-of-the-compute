(window._aocUiEntries = window._aocUiEntries || []).push('v130_boot_census');
// Bootstrap census. The earlier wrapper-only approach was insufficient because
// bootstrap has already compiled its templates (app.js:124-158, :161-187),
// so the wrappers saw handlebars=1. This version measures the completed burst
// artifacts that persist past it: the Navigation Timing marks give the
// page bootstrap's wall time and Ember.TEMPLATES gives the compiled
// template volume, regardless of when this file evaluates. The wrappers
// remain to catch late compiles (the only ones they can see).
(function () {
   'use strict';

   var C = { hbs: 0, hbsMs: 0, less: 0, lessMs: 0 };

   function installLateCompileWrappers() {
      try {
         if (typeof Ember !== 'undefined' && Ember.Handlebars
               && typeof Ember.Handlebars.compile === 'function'
               && !Ember.Handlebars._sperfV130) {
            Ember.Handlebars._sperfV130 = true;
            var origCompile = Ember.Handlebars.compile;
            Ember.Handlebars.compile = function () {
               var t0 = Date.now();
               var result = origCompile.apply(this, arguments);
               C.hbs++;
               C.hbsMs += Date.now() - t0;
               return result;
            };
         }
      } catch (e) {}

      try {
         if (typeof less !== 'undefined' && less.Parser
               && less.Parser.prototype
               && typeof less.Parser.prototype.parse === 'function'
               && !less.Parser.prototype._sperfV130) {
            less.Parser.prototype._sperfV130 = true;
            var origParse = less.Parser.prototype.parse;
            less.Parser.prototype.parse = function () {
               var t0 = Date.now();
               var result = origParse.apply(this, arguments);
               C.less++;
               C.lessMs += Date.now() - t0;
               return result;
            };
         }
      } catch (e2) {}
   }

   function bootFacts() {
      var out = '';
      try {
         var t = window.performance && window.performance.timing;
         if (t && t.navigationStart) {
            // All marks relative to navigationStart; 0 = not yet reached.
            var rel = function (v) { return v ? (v - t.navigationStart) : -1; };
            out += ' domLoading=' + rel(t.domLoading)
               + ' domInteractive=' + rel(t.domInteractive)
               + ' domContentLoaded=' + rel(t.domContentLoadedEventEnd)
               + ' loadEnd=' + rel(t.loadEventEnd);
         }
      } catch (e) {}
      try {
         if (typeof Ember !== 'undefined' && Ember.TEMPLATES) {
            var n = 0;
            for (var k in Ember.TEMPLATES) {
               if (Ember.TEMPLATES.hasOwnProperty(k)) { n++; }
            }
            out += ' templates=' + n;
         }
      } catch (e2) {}
      try {
         if (typeof less !== 'undefined' && less.sheets) {
            out += ' less_sheets=' + less.sheets.length;
         }
      } catch (e3) {}
      try {
         out += ' stylesheets=' + document.styleSheets.length;
      } catch (e4) {}
      return out;
   }

   function report(tag) {
      var msg = '[aoc] V130CENSUS ' + tag
         + ' late_handlebars=' + C.hbs + ' late_hbs_ms=' + C.hbsMs
         + ' late_less=' + C.less + ' late_less_ms=' + C.lessMs
         + bootFacts();
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (o) {
            var telemetry = o && o['mods.aoc.telemetry_enabled'] === true;
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
               .done(function (o2) {
                  var benchmark = o2 && o2['mods.aoc.benchmark'] === true;
                  if (!telemetry && !benchmark) { return; }
                  installLateCompileWrappers();
                  // loadEventEnd is 0 until the load event finishes; the
                  // 20 s report exists to catch it settled, the late ones
                  // to catch post-boot compile stragglers.
                  setTimeout(function () { report('BOOT'); }, 20000);
                  setTimeout(function () { report('SUMMARY'); }, 60000);
                  setTimeout(function () { report('FINAL'); }, 180000);
               });
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0aeba24d */
