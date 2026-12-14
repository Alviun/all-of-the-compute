(window._aocUiEntries = window._aocUiEntries || []).push('v399_tooltip_scrub');
// V-399 (blue, UI triage): ACE's workshop visibility observer runs
// self.$('.tooltipstered').tooltipster('hide') (show_team_workshop.js
// :287) and its willDestroyElement runs
// self.$().find('.tooltipstered').tooltipster('destroy'). Elements can
// carry the marker class WITHOUT live plugin data (Tooltipster removes
// data before class on teardown races), and Tooltipster then throws
// its uninitialized-element exception -- seen live at :287. Fix: a
// VIEW-LOCAL stale-class scrub right before both stock broad calls --
// elements whose plugin data is gone just lose the stale marker; every
// genuinely initialized tooltip is still hidden/destroyed by the
// untouched stock call. Never a global no-op. ES5.
//
// Gate contract (G-438/G-442): FAIL-CLOSED. Installs only after BOTH
// mods.aoc.patches_enabled and mods.aoc.v399_fix answered and neither
// is false. Any RPC failure or timeout leaves stock untouched with a
// loud SKIPPED line. Exact current-body guards cover BOTH wrapped
// methods; a drifted body falls back to stock loudly.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v399_tooltip_scrub';
   var counters = { scrubbed: 0, kept: 0, calls: 0, destroy_calls: 0 };
   window._aocV399 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Remove the tooltipstered class from elements with NO live plugin
   // data inside the view's own element only.
   function scrubStale(view) {
      try {
         view.$('.tooltipstered').each(function () {
            var el = $(this);
            if (!el.data('tooltipster')) {
               el.removeClass('tooltipstered');
               counters.scrubbed++;
            } else {
               counters.kept++;
            }
         });
      } catch (e) {}
   }

   function realBody(fn) {
      // Ember 1.8 wraps _super-calling methods in a superWrapper whose
      // toString() hides the body; the original sits on wrappedFunction.
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthTeamCrafterView) {
         return false;
      }
      var proto = App.StonehearthTeamCrafterView.proto();
      if (proto._aocV399) {
         return true;
      }
      // Exact current-body guards for BOTH wrapped methods
      // (show_team_workshop.js: the :287 hide and the willDestroy
      // destroy). Drift in either -> loud stock fallback.
      var visSrc = realBody(proto._reactToVisibilityChanged);
      // V-182's wheel fix may have wrapped willDestroyElement first
      // (raw proto assignment); it publishes the real original as a
      // cooperation marker so the exact bodyguard still sees ACE.
      var desTarget = proto._aocV182OrigDestroy || proto.willDestroyElement;
      var desSrc = realBody(desTarget);
      // Multi-token exact guards (G-445): each wrapped body must carry
      // ALL of its distinctive current-source lines, not one loose
      // substring -- show_team_workshop.js visibility observer and
      // willDestroyElement respectively.
      function carries(src, tokens) {
         if (!src) { return false; }
         for (var i = 0; i < tokens.length; i++) {
            if (src.indexOf(tokens[i]) === -1) { return false; }
         }
         return true;
      }
      var VIS_TOKENS = [
         "self.$('.tooltipstered').tooltipster('hide')",
         "_destroyModifyOrderDiv",
         "_onOrdersUpdated"
      ];
      var DES_TOKENS = [
         ".tooltipstered').tooltipster('destroy')",
         "removeDynamicTooltip",
         "enableSelection"
      ];
      if (!carries(visSrc, VIS_TOKENS)) {
         jslog(TAG + ' SKIPPED (visibility-kroppen driftad -- stock behalls)');
         return true;
      }
      if (!carries(desSrc, DES_TOKENS)) {
         jslog(TAG + ' SKIPPED (willDestroyElement-kroppen driftad -- stock behalls)');
         return true;
      }
      App.StonehearthTeamCrafterView.reopen({
         _aocV399: true,
         _reactToVisibilityChanged: function () {
            counters.calls++;
            // Field regression (Alviun 2026-09-03, release-949 + v344_fix):
            // Ember 1.8's set() notifies observers even for an unchanged
            // value, so hide() on a workshop whose element is not rendered
            // yet reaches ACE's else-branch, where self.$('.tooltipstered')
            // is undefined and .tooltipster('hide') throws. Nothing is
            // rendered, so there is nothing to scrub or hide: skip the
            // whole observer body until the element exists.
            var el = null;
            try { el = this.$(); } catch (e) { el = null; }
            if (!el) {
               counters.prerender_skips = (counters.prerender_skips || 0) + 1;
               return;
            }
            if (!this.get('isVisible')) {
               scrubStale(this);
            }
            return this._super();
         }.observes('isVisible'),
         willDestroyElement: function () {
            counters.destroy_calls++;
            scrubStale(this);
            return this._super();
         }
      });
      App.StonehearthTeamCrafterView.proto();   // M12: flush lazy reopen
      jslog(TAG + ' INSTALLED (viewlokal stale-scrub fore stock hide/destroy)');
      return true;
   }

   function arm() {
      var t = setInterval(function () {
         if (tryInstall()) { clearInterval(t); }
      }, 3000);
   }

   $(document).ready(function () {
      // FAIL-CLOSED gate: both keys must answer, neither may be false.
      // Timeouts retry; final failure leaves stock untouched, loudly.
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) {
               if (settled) { return; }
               settled = true;
               cb(true, o[key]);
            })
            .fail(function () {
               if (settled) { return; }
               settled = true;
               cb(false);
            });
         setTimeout(function () {
            if (settled) { return; }
            settled = true;
            cb(false);
         }, 8000);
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
            if (master === false) {
               jslog(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            query('mods.aoc.v399_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               if (val === false) {
                  jslog(TAG + ' SKIPPED (kill switch)');
                  return;
               }
               arm();
            });
         });
      }
      setTimeout(gate, 2500);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af7fd6c2 */
