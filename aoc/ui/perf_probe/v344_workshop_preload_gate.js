(window._aocUiEntries = window._aocUiEntries || []).push('v344_workshop_preload_gate');
// V-344 (G-356, C): preloaded Team Workshop views are CSS-hidden but
// carry isVisible=true, so App.workshopManager.pauseOrResumeTrackingItems
// (show_team_workshop.js:51-76) sees "a workshop is visible" and keeps
// the usable-item tracker trace plus recipe/order work running for
// workshops the player never opened. Fix per the agreed contract: create
// the view logically hidden (createWorkshop's addView site,
// :86-87), so a preload starts hidden and the first real show() flips
// it. Everything else in createWorkshop is an exact stock replica.
// Gate mods.aoc.v344_fix, default ON since 2026-09-05 (G-805); an explicit
// false is the kill switch.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v344_workshop_preload_gate';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function src(fn) {
      try { return Function.prototype.toString.call(fn); } catch (e) { return ''; }
   }

   function apply() {
      var mgr = (typeof App !== 'undefined') && App.workshopManager;
      if (!mgr || typeof mgr.createWorkshop !== 'function') {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (workshopManager never appeared)');
         }
         return;
      }
      if (mgr._sperfV344) { return; }

      // Shape guard: the replica mirrors the exact stock body; a foreign
      // createWorkshop means full stock.
      var csrc = src(mgr.createWorkshop);
      if (csrc.indexOf('App.StonehearthTeamCrafterView, { uri: response.job_info_object }') < 0
            || csrc.indexOf("get_job_call'") < 0
            || csrc.indexOf('recipesInitialized') < 0) {
         jslog(TAG + ' SKIPPED (createWorkshop body is not the expected stock shape)');
         return;
      }
      mgr._sperfV344 = true;

      // Player report 2026-09-24 (release-949 x64, ACE + AOC): "Uncaught TypeError: Cannot read property
      // 'tooltipster' of undefined at show_team_workshop.js:287". The earlier form passed isVisible:false through
      // ACE's addView, which applies options with setProperties AFTER creating the view (container_view.js:78-81):
      // a true->false change on a view with no element yet, so ACE's hidden branch (:285-288) ran rootless, before
      // V-432's guard installs. ACE hides a preload itself once it is inserted (didInsertElement :601), so the view is
      // now created exactly as ACE creates it, and a preload that is still logically visible after rendering is hidden
      // only then, when it has its element.
      // G-968: the preload intent is a token owned by one createWorkshop call. Any show() drops it synchronously,
      // before ACE's 350 ms open animation (show_team_workshop.js:231-232 sets visible, then animates #craftWindow
      // from -1000 to 0), so a pending or retried hide can never close a window that is opening or open.
      var epoch = 0;
      var tproto = App.StonehearthTeamCrafterView.proto();
      var origShow = tproto.show;
      if (typeof origShow === 'function' && !origShow._aocV344Show) {
         var ownedShow = function () {
            this._aocV344Preload = 0;
            return origShow.apply(this, arguments);
         };
         ownedShow._aocV344Show = true;
         tproto.show = ownedShow;
      }
      function hideOnceRendered(view, token) {
         var tries = 0;
         function attempt() {
            if (!view || view.isDestroying || view.isDestroyed) { return; }
            if (view._aocV344Preload !== token) {
               // a show() since the preload invalidated this pending hide (the G-968 race window was reached)
               try { if (window._aocV344Counts) { window._aocV344Counts.race_skips = (window._aocV344Counts.race_skips || 0) + 1; } } catch (e5) {}
               return;
            }
            var el = null;
            try { el = view.$(); } catch (e) {}
            if (!el || !el.length) {
               if (++tries <= 10) { setTimeout(attempt, 200); }
               return;
            }
            // ACE's own hide parks #craftWindow at top -1000 (show_team_workshop.js:272); a view on the modal stack
            // is owned by an open window
            var cw = null;
            try { cw = view.$('#craftWindow'); } catch (e3) {}
            var parked = !!(cw && cw.length && parseInt(cw.css('top'), 10) < 0);
            var modal = false;
            try { modal = App.stonehearth.modalStack.indexOf(view) !== -1; } catch (e4) {}
            if (view.get('isVisible') && parked && !modal) {
               view._aocV344Preload = 0;
               view.set('isVisible', false);
               try { App.workshopManager.pauseOrResumeTrackingItems(); } catch (e2) {}
            }
         }
         Ember.run.scheduleOnce('afterRender', null, attempt);
      }

      // Exact stock replica of createWorkshop (show_team_workshop.js:78-102); a preload (show false) is marked and
      // hidden only after it rendered.
      mgr.createWorkshop = function (jobAlias, show, cb) {
         var self = this;
         if (self.workshops[jobAlias]) return;

         radiant.call_obj('stonehearth.job', 'get_job_call', jobAlias)
            .done(function (response) {
               if (self.workshops[jobAlias]) return;
               if (response.job_info_object) {
                  self.workshops[jobAlias] = App.stonehearth.showTeamWorkshopView = App.gameView.addView(
                        App.StonehearthTeamCrafterView, { uri: response.job_info_object });
                  if (!show) {
                     var token = ++epoch;
                     self.workshops[jobAlias]._aocV344Preload = token;
                     hideOnceRendered(self.workshops[jobAlias], token);
                  }
                  if (show || cb) {
                     var workshop = self.workshops[jobAlias];
                     $(workshop).on('recipesInitialized', function () {
                        $(workshop).off('recipesInitialized');
                        if (show) {
                           workshop.show(true);
                        }
                        if (cb) {
                           cb(workshop);
                        }
                     });
                  }
               }
            });
      };
      jslog(TAG + ' INSTALLED (preloads created as ACE creates them, logically hidden only once rendered; show() owns the view)');

      // Hidden-update counter (row leg): an _onOrdersUpdated call that
      // PROCEEDS (isVisible truthy) while the element is css-hidden is
      // the V-344 defect signature; with the gate on the count must
      // stay ZERO. Read live via window._aocV344Counts (F5 leg).
      try {
         var proto = App.StonehearthTeamCrafterView.proto();
         var origOU = proto._onOrdersUpdated;
         if (typeof origOU === 'function' && !origOU._sperfV344) {
            var counts = { hidden_proceed: 0, hidden_skipped: 0 };
            window._aocV344Counts = counts;
            var wrapped = function () {
               var hidden = false;
               try {
                  var el = this.$();
                  hidden = !!(el && el.length && !el.is(':visible'));
               } catch (eH) {}
               if (hidden) {
                  if (this.get('isVisible')) { counts.hidden_proceed++; }
                  else {
                     counts.hidden_skipped++;
                     // One bounded receipt per page at the first real delivery.
                     if (counts.hidden_skipped === 1) { jslog(TAG + ' DELIVERED #1 hidden workshop order update seen while isVisible=false'); }
                  }
               }
               return origOU.apply(this, arguments);
            };
            wrapped._sperfV344 = true;
            proto._onOrdersUpdated = wrapped;
            jslog(TAG + ' hidden-update counter armed (window._aocV344Counts)');
         }
      } catch (eC) {}
   }

   // V-344 residual cell (gate mods.aoc.v344_cell): the automated part
   // of the G-356 host matrix -- preload census (every preloaded
   // workshop must be LOGICALLY hidden with the fix on; the same
   // census run with v344_fix off is the red control and counts the
   // defect), open/close/reopen via the exact show(true)/hide calls
   // the stock recipesInitialized path uses, hidden-update counter
   // zero-hold, and TWO nonce-bound generation-stamped F5 rounds
   // (which simultaneously exercise V-374's per-generation reinstall
   // in the same batch boot). Pixel digests stay HOST.
   function runV344CellIfWanted(fixOn) {
      radiant.call('radiant:get_config', 'mods.aoc.v344_cell')
         .done(function (o) {
            if (!o || o['mods.aoc.v344_cell'] !== true) { return; }
            radiant.call('radiant:get_config', 'mods.aoc.benchmark_run_nonce')
               .done(function (oN) {
                  var nonce = oN && oN['mods.aoc.benchmark_run_nonce'] || 'none';
                  radiant.call('radiant:get_config', 'mods.aoc.v344_cell_gen')
                     .done(function (oG) {
                        var rec = oG && oG['mods.aoc.v344_cell_gen'];
                        var gen = (rec && rec.nonce === nonce && typeof rec.n === 'number')
                           ? rec.n : 0;
                        setTimeout(function () { runV344Cell(fixOn, nonce, gen); }, 45000);
                     });
               });
         });
   }

   function runV344Cell(fixOn, nonce, gen) {
      try {
         var mgr = App.workshopManager;
         var aliases = mgr && mgr.workshops ? Object.keys(mgr.workshops) : [];
         var preloaded = 0, logically_visible = 0, css_hidden = 0;
         var first = null;
         for (var i = 0; i < aliases.length; i++) {
            var w = mgr.workshops[aliases[i]];
            if (w && !w.isDestroyed) {
               preloaded++;
               if (!first) { first = w; }
               var lv = false, ch = false;
               try { lv = !!w.get('isVisible'); } catch (e1) {}
               try {
                  var el = w.$();
                  ch = !!(el && el.length && !el.is(':visible'));
               } catch (e2) {}
               if (lv) { logically_visible++; }
               if (ch) { css_hidden++; }
            }
         }
         var counts = window._aocV344Counts || { hidden_proceed: -1, hidden_skipped: -1 };
         var fails = [];
         if (preloaded === 0) { fails.push('inga preloadade vyer (carrier saknas)'); }
         if (fixOn) {
            if (logically_visible !== 0) {
               fails.push('logiskt synliga preloadvyer=' + logically_visible + ' (ska vara 0)');
            }
            if (counts.hidden_proceed !== 0) {
               fails.push('hidden_proceed=' + counts.hidden_proceed + ' (ska halla 0)');
            }
            // Open/close/reopen on the first preloaded view -- the same
            // calls the stock recipesInitialized path performs.
            if (first) {
               first.show(true);
               var vis1 = !!first.get('isVisible');
               first.hide();
               var vis2 = !!first.get('isVisible');
               first.show(true);
               var vis3 = !!first.get('isVisible');
               first.hide();
               if (!(vis1 === true && vis2 === false && vis3 === true)) {
                  fails.push('open/close/reopen=' + vis1 + '/' + vis2 + '/' + vis3);
               }
            }
         } else {
            // RED CONTROL: with the fix off the stock defect must be
            // observable -- preloaded views logically visible.
            if (logically_visible === 0) {
               fails.push('rod kontroll: defekten LARMAR inte (0 logiskt synliga med fix av)');
            }
         }
         jslog('[aoc] V344CELL gen=' + (gen + 1) + '/' + 3 + ' ' + (fails.length === 0 ? 'PASS' : 'FAIL')
            + ' fix=' + fixOn + ' preloaded=' + preloaded
            + ' logical_visible=' + logically_visible
            + ' css_hidden=' + css_hidden
            + ' hidden_proceed=' + counts.hidden_proceed
            + ' hidden_skipped=' + counts.hidden_skipped
            + ' nonce=' + nonce
            + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
         // Two generation-stamped F5 rounds: gen 0 -> reload -> gen 1
         // -> reload -> gen 2 (final; no further reload).
         if (gen < 2) {
            radiant.call('radiant:set_config', 'mods.aoc.v344_cell_gen',
               { nonce: nonce, n: gen + 1 })
               .always(function () {
                  jslog('[aoc] V344CELL F5-varv ' + (gen + 1) + ' initieras (generationsmarkt)');
                  setTimeout(function () {
                     radiant.call('radiant:reload_browser');
                  }, 2000);
               });
         } else {
            jslog('[aoc] V344CELL F5-matris komplett (3 generationer)');
         }
      } catch (eC) {
         jslog('[aoc] V344CELL FAIL err=' + eC);
      }
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         radiant.call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               radiant.call('radiant:get_config', 'mods.aoc.v344_fix')
                  .done(function (o2) {
                     // Default ON since 2026-09-05 (G-805); an explicit false is the kill switch.
                     var fixOn = o2['mods.aoc.v344_fix'] !== false;
                     if (!fixOn) {
                        jslog(TAG + ' SKIPPED (kill switch: v344_fix=false)');
                     } else {
                        apply();
                     }
                     // The cell runs in BOTH modes: fix on = green
                     // matrix, fix off = red control.
                     runV344CellIfWanted(fixOn);
                  })
                  .fail(function () {
                     jslog(TAG + ' SKIPPED (config request failed; default off ar fail-closed)');
                  });
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d42a47b9 */
