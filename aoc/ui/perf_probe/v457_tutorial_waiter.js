(window._aocUiEntries = window._aocUiEntries || []).push('v457_tutorial_waiter');
// V-457 (blue C, G-723/research/V457_V459_EVIDENCE_PROMOTION_2026-09-03.md):
// StonehearthTutorialManager._waitForDomElement rearms an unowned 500 ms
// timeout until its selector (and optional parent predicate) succeeds
// (tutorial_manager.js:164-181). A trace update may replace the current
// step and start a new one (:30-67); _cleanUpViews (:205-218) cannot reach
// the old timer, so an old selector that later becomes valid resolves the
// old waiter and replaces the current highlight.
//
// Form: patch the prototype only after ordered multi-token guards on
// _startStep, _waitForDomElement and _cleanUpViews. Each manager owns one
// generation, one timeout handle and one waiter record. _startStep and
// _cleanUpViews invalidate the previous generation (clear only the owned
// handle) before delegating to the saved originals via Function.apply.
// The replacement waiter captures generation, _currentStep, _substepsList
// identity, _currentSubstepNumber and selector; all five plus the owned
// record identity must still match before every DOM check, after the
// optional predicate and immediately before resolution. A timeout callback
// nulls the handle only when its identity is still current. A valid but
// missing selector keeps rearming every waitTime ms with no deadline
// (stock's unlimited wait). A cancelled waiter leaves its Deferred
// unresolved and unreferenced: it advances neither the old nor the current
// substep. SimpleClass has no reopen: originals are saved and composed.
// If a manager instance already exists at install time, this page
// generation is skipped (an in-flight stock timeout cannot be adopted).
// ES5. Kill switch: mods.aoc.v457_fix=false (fail-closed master+gate).
// Receipt: one bounded DELIVERED row at the first cancelled waiter of a page
// generation; never while a cell has raised window._aocV457.cell_active.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v457_fix';
   var counters = { waiters: 0, resolved: 0, rearms: 0, invalidations: 0, cleared_handles: 0,
                    cancelled_before_check: 0, cancelled_after_predicate: 0, cancelled_before_resolve: 0,
                    late_install_skip: 0, cell_cleared: 0,
                    // Raised only by a harness cell while it replaces a step on the live manager: a handle
                    // cleared meanwhile is booked as cell_cleared and never takes the receipt.
                    cell_active: false };
   window._aocV457 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function orderedTokens(src, tokens) {
      if (!src) { return false; }
      var pos = 0;
      for (var i = 0; i < tokens.length; i++) {
         var at = src.indexOf(tokens[i], pos);
         if (at === -1) { return false; }
         pos = at + tokens[i].length;
      }
      return true;
   }

   function invalidate(self) {
      self._aocV457Gen = (self._aocV457Gen || 0) + 1;
      counters.invalidations++;
      if (self._aocV457Handle) {
         clearTimeout(self._aocV457Handle);
         self._aocV457Handle = null;
         if (counters.cell_active === true) {
            counters.cell_cleared++;
         } else {
            counters.cleared_handles++;
            // One bounded receipt per page generation at the first real delivery.
            if (counters.cleared_handles === 1) { jslog(TAG + ' DELIVERED #1 stale tutorial waiter cancelled (stock left it uncontrollable)'); }
         }
      }
      self._aocV457Waiter = null;
   }

   function tryInstall() {
      if (typeof StonehearthTutorialManager === 'undefined' || !StonehearthTutorialManager
         || !StonehearthTutorialManager.prototype) {
         return false;
      }
      var proto = StonehearthTutorialManager.prototype;
      if (proto._aocV457) { return true; }
      var origStart = proto._startStep, origWait = proto._waitForDomElement, origClean = proto._cleanUpViews;
      if (typeof origStart !== 'function' || typeof origWait !== 'function' || typeof origClean !== 'function') {
         jslog(TAG + ' SKIPPED (methods missing -- stock kept)');
         return true;
      }
      if (origStart._aocWrapped || origWait._aocWrapped || origClean._aocWrapped) {
         jslog(TAG + ' SKIPPED (already wrapped by another owner)');
         return true;
      }
      if (!orderedTokens(String(origStart), ['substeps[stepIndex]', '"highlight_element"', 'wait_for_parent_menu',
                                             'wait_for_parent', 'skip_if_selected', '_highlightElement(', '_finishSubstep('])
         || !orderedTokens(String(origWait), ['$.Deferred()', '$(selector).length > 0', 'solved_fn(selector)',
                                              'domElementDeferred.resolve()', 'setTimeout(wait, self.waitTime)', 'wait();'])
         || !orderedTokens(String(origClean), ['_highlight.destroy()', '_highlight = null', '_dingStep.destroy()',
                                               '_dingStep = null', 'hideTip()'])) {
         jslog(TAG + ' SKIPPED (method body drifted -- stock kept)');
         return true;
      }
      if (typeof App !== 'undefined' && App.stonehearthTutorials) {
         // A stock manager already runs with an unobservable in-flight
         // timeout; the next CEF generation is the recovery path.
         counters.late_install_skip++;
         proto._aocV457 = 'late';
         jslog(TAG + ' SKIPPED (the tutorial manager already existed -- late install, this page generation is left stock)');
         return true;
      }

      var startStep = function (stepName, substeps, stepIndex) {
         invalidate(this);
         return origStart.apply(this, arguments);
      };
      var cleanUpViews = function () {
         invalidate(this);
         return origClean.apply(this, arguments);
      };
      var waitForDomElement = function (selector, solved_fn) {
         var self = this;
         var d = $.Deferred();
         if (self._aocV457Gen === undefined) { self._aocV457Gen = 0; }
         var rec = { gen: self._aocV457Gen, step: self._currentStep, list: self._substepsList,
                     idx: self._currentSubstepNumber, selector: selector, handle: null };
         self._aocV457Waiter = rec;
         counters.waiters++;
         function valid() {
            return self._aocV457Gen === rec.gen && self._aocV457Waiter === rec
               && self._currentStep === rec.step && self._substepsList === rec.list
               && self._currentSubstepNumber === rec.idx;
         }
         var wait = function () {
            // Null the owned handle only when it is still this callback's.
            if (rec.handle && self._aocV457Handle === rec.handle) { self._aocV457Handle = null; }
            rec.handle = null;
            if (!valid()) { counters.cancelled_before_check++; return; }
            if ($(selector).length > 0) {
               var solved = true;
               if (solved_fn) {
                  solved = solved_fn(selector);
                  if (!valid()) { counters.cancelled_after_predicate++; return; }
               }
               if (solved) {
                  if (!valid()) { counters.cancelled_before_resolve++; return; }
                  self._aocV457Waiter = null;
                  counters.resolved++;
                  d.resolve();
                  return;
               }
            }
            rec.handle = setTimeout(wait, self.waitTime);
            self._aocV457Handle = rec.handle;
            counters.rearms++;
         };
         wait();
         return d;
      };
      startStep._aocWrapped = true; cleanUpViews._aocWrapped = true; waitForDomElement._aocWrapped = true;
      proto._startStep = startStep;
      proto._cleanUpViews = cleanUpViews;
      proto._waitForDomElement = waitForDomElement;
      proto._aocV457 = true;
      proto._aocV457Orig = { _startStep: origStart, _waitForDomElement: origWait, _cleanUpViews: origClean };
      jslog(TAG + ' INSTALLED (one owned timeout + generation per tutorial manager; old waiters can never resolve)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         if (tryInstall()) { return; }
         var polls = 0;
         var t = setInterval(function () {
            polls++;
            if (tryInstall()) { clearInterval(t); return; }
            if (polls >= 120) { clearInterval(t); jslog(TAG + ' SKIPPED (the class never appeared within 120 s)'); }
         }, 1000);
      }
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
            query('mods.aoc.v457_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch: v457_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9cdee954 */
