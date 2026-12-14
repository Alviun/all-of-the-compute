(window._aocUiEntries = window._aocUiEntries || []).push('v374_dock_observer');
// V-374: debugtools' StonehearthDebugDockView.init starts an UNOWNED
// setInterval that runs a jQuery '#titanstorm:visible' query every
// 300 ms forever (debug_dock.js:8-17) -- ~12,000 queries/hour whose only
// job is mirroring the titanstorm overlay's visibility onto the dock's
// class. The interval is never cleared, not even after view death.
//
// Fix (gate mods.aoc.v374_fix, default ON per G-475; explicit false is
// the kill switch, unreadable config stays fail-closed after the
// master gate):
// reopen init so the stock body runs EXACTLY as written but its
// setInterval is captured and cleared; then install an owned, target-
// bounded replacement: one initial sync plus a MutationObserver on the
// #titanstorm element (attributes) and one on its parent (childList,
// non-subtree) for insertion/removal. Every observer handle is owned by
// the view and disconnected on willDestroyElement. The class decision
// uses the same Boolean($('#titanstorm:visible')[0]) as stock, computed
// only when a relevant mutation fires.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v374_dock_observer';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function syncClass(view) {
      try {
         if (view.$()) {
            view.$().toggleClass('titanstorm', Boolean($('#titanstorm:visible')[0]));
         }
      } catch (e) {}
   }

   function installObservers(view) {
      view._sperfV374Observers = [];
      var attach = function () {
         var el = document.getElementById('titanstorm');
         syncClass(view);
         if (el && typeof MutationObserver === 'function') {
            view._sperfV374ObservedEl = el;
            var mo = new MutationObserver(function () { syncClass(view); });
            mo.observe(el, { attributes: true, attributeFilter: ['style', 'class'] });
            view._sperfV374Observers.push(mo);
            // Parent childList (non-subtree): catches detach/re-add AND
            // (G-403) ATOMIC REPLACE -- when the callback runs, a NEW
            // #titanstorm may already exist, so compare by identity
            // against the observed node instead of only checking
            // absence; on mismatch tear down and re-attach to the new
            // node immediately.
            if (el.parentNode) {
               var mp = new MutationObserver(function () {
                  syncClass(view);
                  var cur = document.getElementById('titanstorm');
                  if (cur !== view._sperfV374ObservedEl) {
                     teardownObservers(view);
                     if (cur) {
                        view._sperfV374Attach();
                     } else {
                        retachLater(view);
                     }
                  }
               });
               mp.observe(el.parentNode, { childList: true });
               view._sperfV374Observers.push(mp);
            }
            return true;
         }
         return false;
      };
      view._sperfV374Attach = attach;
      if (!attach()) {
         // No #titanstorm yet: watch body childList (non-subtree is not
         // enough if the overlay nests, so bound the wait with a slow
         // owned retry instead of a subtree observer).
         retachLater(view);
      }
   }

   function retachLater(view) {
      if (view._sperfV374Retry) { return; }
      view._sperfV374Retry = setInterval(function () {
         if (view.isDestroyed || view.isDestroying) {
            clearInterval(view._sperfV374Retry);
            view._sperfV374Retry = null;
            return;
         }
         if (document.getElementById('titanstorm')) {
            clearInterval(view._sperfV374Retry);
            view._sperfV374Retry = null;
            teardownObservers(view);
            view._sperfV374Attach();
         }
      }, 5000);   // 5 s owned retry vs stock's 300 ms forever-poll
   }

   function teardownObservers(view) {
      var obs = view._sperfV374Observers || [];
      for (var i = 0; i < obs.length; i++) {
         try { obs[i].disconnect(); } catch (e) {}
      }
      view._sperfV374Observers = [];
   }

   // Run a body with setInterval intercepted; clear ONLY registrations
   // matching the stock poll exactly (delay 300 and titanstorm in the
   // callback source). Exposed for the cell's extra-interval mutant.
   function captureStockIntervals(view, runBody, args) {
      var realSetInterval = window.setInterval;
      var captured = [];
      window.setInterval = function (fn, delay) {
         var id = realSetInterval.apply(window, arguments);
         captured.push({ id: id, fn: fn, delay: delay });
         return id;
      };
      try {
         runBody(view, args);
      } finally {
         window.setInterval = realSetInterval;
      }
      // G-405 fail-open: a foreign 300 ms callback that also mentions
      // titanstorm would be indistinguishable -- so the stock poll is
      // cleared ONLY when exactly one candidate matches. Zero or
      // several matches leave every interval untouched (the fix is
      // then inert, never destructive).
      var candidates = [];
      for (var i = 0; i < captured.length; i++) {
         var c = captured[i];
         if (c.delay === 300 && c.fn && String(c.fn).indexOf('titanstorm') >= 0) {
            candidates.push(c);
         }
      }
      var cleared = 0;
      if (candidates.length === 1) {
         clearInterval(candidates[0].id);
         cleared = 1;
      }
      return { cleared: cleared, total: captured.length, matches: candidates.length };
   }

   // G-406: the observer install is gated on EXACTLY ONE cleared stock
   // poll. At 0 or 2 candidates fail-open must be inert: the stock
   // poll(s) keep running alone, no AOC observers exist. Extracted so
   // the cell can drive both branches directly.
   function gatedInstall(view, res) {
      view._sperfV374Cleared = res.cleared;
      if (res.cleared === 1) {
         installObservers(view);
         return true;
      }
      return false;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthDebugDockView
            || !App.StonehearthDebugDockView.reopen) {
         return false;
      }
      if (App.StonehearthDebugDockView._sperfV374) {
         return true;
      }
      App.StonehearthDebugDockView._sperfV374 = true;
      App.StonehearthDebugDockView.reopen({
         init: function () {
            var self = this;
            // G-403: clear EXACTLY the stock 300 ms titanstorm poll --
            // delay === 300 AND the callback source references
            // titanstorm. Any other interval registered during _super
            // (own or foreign) is left untouched.
            var res = captureStockIntervals(this, function (view, args) {
               view._super.apply(view, args);
            }, arguments);
            this._sperfV374Cleared = res.cleared;
            if (gatedInstall(this, res)) {
               jslog(TAG + ' aktiv (stockpoll rensad: ' + res.cleared + '/'
                  + res.total + ' intervall; agd MutationObserver + initial synk)');
            } else {
               jslog(TAG + ' INERT fail-open (kandidater=' + res.matches
                  + ' cleared=' + res.cleared + '/' + res.total
                  + '; stockpollen behalls, inga observers)');
            }
         },
         willDestroyElement: function () {
            teardownObservers(this);
            if (this._sperfV374Retry) {
               clearInterval(this._sperfV374Retry);
               this._sperfV374Retry = null;
            }
            return this._super.apply(this, arguments);
         }
      });
      jslog(TAG + ' INSTALLED (owned observer replaces 300ms forever-poll)');
      runCellIfWanted();
      return true;
   }

   // Cell (gate mods.aoc.v374_cell): synthetic #titanstorm element on a
   // fake view -- hidden/visible/hidden, same-state, removal and
   // teardown; the class must mirror visibility via observers alone and
   // every observer must be disconnected by the teardown.
   function runCellIfWanted() {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v374_cell')
         .done(function (o) {
            if (!o || o['mods.aoc.v374_cell'] !== true) { return; }
            try {
               var host = $('<div id="sperfV374Host"></div>').appendTo('body');
               var ts = $('<div id="titanstorm" style="display:none"></div>').appendTo(host);
               var dockEl = $('<div id="sperfV374Dock"></div>').appendTo('body');
               var fake = {
                  isDestroyed: false, isDestroying: false,
                  $: function () { return dockEl; }
               };
               installObservers(fake);
               var steps = [];
               var step = function (name, fn, expect) {
                  fn();
                  setTimeout(function () {
                     var cur = document.getElementById('titanstorm');
                     steps.push({
                        name: name,
                        got: dockEl.hasClass('titanstorm'),
                        want: expect,
                        tracked: (cur !== null && cur === fake._sperfV374ObservedEl),
                        nobs: (fake._sperfV374Observers || []).length
                     });
                     next();
                  }, 60);   // one macrotask past the MutationObserver microtask
               };
               var seq = [
                  ['visible', function () { ts.show(); }, true],
                  ['same-state', function () { ts.show(); }, true],
                  ['hidden', function () { ts.hide(); }, false],
                  ['visible2', function () { ts.show(); }, true],
                  // G-403 mutant: ATOMIC REPLACE -- the new node exists
                  // the instant the childList callback runs; observers
                  // must re-attach by identity and keep tracking.
                  ['replace', function () {
                     var fresh = document.createElement('div');
                     fresh.id = 'titanstorm';
                     fresh.style.display = 'none';
                     ts[0].parentNode.replaceChild(fresh, ts[0]);
                     ts = $(fresh);
                  }, false],
                  ['visible-after-replace', function () { ts.show(); }, true],
                  ['removed', function () { ts.remove(); }, false]
               ];
               var i = 0;
               var next = function () {
                  if (i < seq.length) {
                     var s = seq[i]; i = i + 1;
                     step(s[0], s[1], s[2]);
                     return;
                  }
                  var obsCount = (fake._sperfV374Observers || []).length;
                  teardownObservers(fake);
                  if (fake._sperfV374Retry) { clearInterval(fake._sperfV374Retry); fake._sperfV374Retry = null; }
                  var fails = [];
                  for (var k = 0; k < steps.length; k++) {
                     if (steps[k].got !== steps[k].want) {
                        fails.push(steps[k].name + '=' + steps[k].got
                           + '(tracked=' + steps[k].tracked + ',nobs=' + steps[k].nobs + ')');
                     }
                  }
                  var after = (fake._sperfV374Observers || []).length;
                  // G-403 mutant: EXTRA INTERVAL -- a synthetic super
                  // registers both the stock-shaped 300 ms titanstorm
                  // poll and a foreign 500 ms interval; exactly the
                  // stock one is cleared and the foreign one still
                  // ticks.
                  var foreignId = null, foreignTicks = 0;
                  var res = captureStockIntervals({ _super: function () {} }, function () {
                     window.setInterval(function () { var t = 'titanstorm'; return t; }, 300);
                     foreignId = window.setInterval(function () { foreignTicks++; }, 500);
                  }, []);
                  // G-405 arm: a marker-COLLIDING foreign 300 ms
                  // interval makes two candidates -> fail-open clears
                  // NOTHING and both keep ticking.
                  var colA = null, colB = null, colTicks = 0;
                  var res2 = captureStockIntervals({ _super: function () {} }, function () {
                     colA = window.setInterval(function () { var t = 'titanstorm'; return t; }, 300);
                     colB = window.setInterval(function () { colTicks++; var m = 'titanstorm'; return m; }, 300);
                  }, []);
                  setTimeout(function () {
                     var intervalPass = (res.cleared === 1 && res.total === 2 && foreignTicks >= 1);
                     var collidePass = (res2.cleared === 0 && res2.matches === 2 && colTicks >= 1);
                     if (foreignId) { clearInterval(foreignId); }
                     if (colA) { clearInterval(colA); }
                     if (colB) { clearInterval(colB); }
                     intervalPass = intervalPass && collidePass;
                     // G-406 gate arms: at 0 candidates (and at 2, via
                     // res2) gatedInstall must install ZERO observers
                     // and report inert; at exactly 1 it installs and
                     // tears down cleanly.
                     var gv0 = {};
                     var g0 = gatedInstall(gv0, { cleared: 0, total: 1, matches: 0 });
                     var gv2 = {};
                     var g2 = gatedInstall(gv2, res2);
                     var gv1 = { isDestroyed: false, isDestroying: false,
                                 $: function () { return dockEl; } };
                     // The cell's own #titanstorm was removed by the
                     // 'removed' step above; the g1 install arm needs
                     // a live target again or installObservers ends in
                     // the retry path with zero observers.
                     var ts3 = $('<div id="titanstorm" style="display:none"></div>').appendTo('body');
                     var g1 = gatedInstall(gv1, { cleared: 1, total: 1, matches: 1 });
                     var g1n = (gv1._sperfV374Observers || []).length;
                     teardownObservers(gv1);
                     if (gv1._sperfV374Retry) { clearInterval(gv1._sperfV374Retry); gv1._sperfV374Retry = null; }
                     ts3.remove();
                     var gatePass = (g0 === false && (gv0._sperfV374Observers || []).length === 0
                        && g2 === false && (gv2._sperfV374Observers || []).length === 0
                        && g1 === true && g1n > 0
                        && (gv1._sperfV374Observers || []).length === 0);
                     jslog('[aoc] V374CELL ' + (fails.length === 0 && after === 0 && intervalPass && gatePass ? 'PASS' : 'FAIL')
                        + ' gate=[0:' + g0 + '/' + (gv0._sperfV374Observers || []).length
                        + ' 2:' + g2 + '/' + (gv2._sperfV374Observers || []).length
                        + ' 1:' + g1 + '/' + g1n + ']'
                        + ' steps=' + steps.length + ' observers=' + obsCount
                        + ' after_teardown=' + after
                        + ' intervals=' + res.cleared + '/' + res.total
                        + ' foreign_ticks=' + foreignTicks
                        + ' collide=' + res2.cleared + '/' + res2.matches
                        + ' collide_ticks=' + colTicks
                        + (fails.length ? ' fails=[' + fails.join(',') + ']' : ''));
                     host.remove();
                     dockEl.remove();
                  }, 700);
               };
               next();
            } catch (eC) {
               jslog('[aoc] V374CELL FAIL err=' + eC);
            }
         });
   }

   $(document).ready(function () {
      // Fail-closed gate order (G-438): master switch first, then the
      // per-fix key; an unreadable config installs nothing.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var cfg = (o && o['mods.aoc']) || {};
            if (cfg.patches_enabled === false) {
               jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
               return;
            }
            if (cfg.v374_fix === false) {
               jslog(TAG + ' SKIPPED (kill switch)');
               return;
            }
            if (tryInstall()) { return; }
            var tries = 0;
            var iv = setInterval(function () {
               tries = tries + 1;
               if (tryInstall() || tries > 30) {
                  clearInterval(iv);
                  if (tries > 30) {
                     jslog(TAG + ' GAVE UP (DebugDockView never became available -- debugtools missing?)');
                  }
               }
            }, 1000);
         })
         .fail(function () {
            jslog(TAG + ' gate RPC fail -- fail-closed, patch NOT applied');
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df346bfd */
