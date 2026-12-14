(window._aocUiEntries = window._aocUiEntries || []).push('v385_settlement_teardown');
// V-385 (green B): SelectSettlement's didInsertElement registers two
// ANONYMOUS delegated body click-handlers ('#selectSettlementButton',
// '#clearSelectionButton', select_settlement.js:46/:50) that destroy
// (:142) never removes -- every revisit stacks another pair plus its
// whole view closure, and one click then fires N historical worldgen
// RPCs.
//
// G-450 final form:
//   - introspection is FAIL-CLOSED: if jQuery's internal registry
//     cannot be read, the fix logs loudly and never reopens;
//   - the capture takes ONLY the exactly-two stock-shaped functions
//     (their source carries _selectSettlement(selectedX, selectedY)
//     resp. _clearSelection()); any unknown/extra same-selector
//     handler -- e.g. a 3P wrapper registered under our _super -- is
//     left foreign and counted;
//   - destroy verifies removal by reading the registry back: an entry
//     is counted removed only when its exact function reference is
//     gone; failures stay on the instance ledger for the next destroy
//     pass and are counted kept_failed, never silently dropped;
//   - exact current-body guards on didInsertElement and destroy.
// ES5. Kill switch: mods.aoc.v385_fix=false (fail-closed master+per-
// fix gate).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v385_settlement_teardown';
   var counters = { captured: 0, removed: 0, foreign_kept: 0,
                    unknown_shape_kept: 0, remove_failed: 0, introspect_fail: 0 };
   window._aocV385 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   var SELECTORS = { '#selectSettlementButton': true, '#clearSelectionButton': true };
   var SHAPES = {
      '#selectSettlementButton': '_selectSettlement(',
      '#clearSelectionButton': '_clearSelection('
   };

   // FAIL-CLOSED introspection: null on ANY error, and the caller
   // refuses to install/operate rather than treating it as empty.
   function bodyClickHandlers() {
      try {
         var ev = $._data(document.body, 'events');
         if (!ev) { return []; }
         return ev.click ? ev.click.slice() : [];
      } catch (e) {
         counters.introspect_fail++;
         return null;
      }
   }

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthSelectSettlementView) {
         return false;
      }
      var proto = App.StonehearthSelectSettlementView.proto();
      if (proto._aocV385) {
         return true;
      }
      // Preflight introspection must WORK before we reopen anything.
      if (bodyClickHandlers() === null) {
         jslog(TAG + ' SKIPPED (jQuery registry unreadable -- fail-closed, no reopen)');
         return true;
      }
      // Exact current-body guards (G-450): the didInsert that adds the
      // pair and the destroy that misses them must both be current.
      // select_settlement_trace_fix may have reopened these first; it
      // publishes the pre-reopen originals as cooperation markers.
      var insSrc = realBody(proto._aocSSOrigInsert || proto.didInsertElement);
      var desSrc = realBody(proto._aocSSOrigDestroy || proto.destroy);
      if (!insSrc || insSrc.indexOf('#selectSettlementButton') === -1
         || insSrc.indexOf('#clearSelectionButton') === -1
         || insSrc.indexOf('_selectSettlement(') === -1) {
         jslog(TAG + ' SKIPPED (didInsertElement body drifted -- stock kept)');
         return true;
      }
      // Real multi-token destroy-guard (G-456): the stock body's three
      // stable tokens, read through the published pre-reopen original.
      if (!desSrc || desSrc.indexOf('_clearSelectionKeyHandler') === -1
         || desSrc.indexOf('_loadingAnimationInterval') === -1
         || desSrc.indexOf('clearInterval') === -1) {
         jslog(TAG + ' SKIPPED (destroy body drifted -- stock kept)');
         return true;
      }
      App.StonehearthSelectSettlementView.reopen({
         _aocV385: true,
         didInsertElement: function () {
            var before = bodyClickHandlers();
            var r = this._super();
            var after = bodyClickHandlers();
            if (before === null || after === null) {
               // Introspection broke mid-flight: own nothing.
               this._aocV385Handlers = null;
               jslog(TAG + ' introspection failed at didInsert -- owns no handlers');
               return r;
            }
            // Own ONLY new entries whose selector AND source shape are
            // the exact stock pair; everything else stays foreign.
            var mine = [];
            for (var i = 0; i < after.length; i++) {
               var h = after[i];
               if (!h || !SELECTORS[h.selector]) { continue; }
               if (before.indexOf(h) !== -1) {
                  counters.foreign_kept++;
                  continue;
               }
               var src = h.handler ? String(h.handler) : '';
               if (src.indexOf(SHAPES[h.selector]) === -1) {
                  counters.unknown_shape_kept++;
                  continue;
               }
               mine.push({ selector: h.selector, fn: h.handler });
            }
            this._aocV385Handlers = mine;
            counters.captured += mine.length;
            return r;
         },
         destroy: function () {
            try {
               var mine = this._aocV385Handlers;
               if (mine && mine.length) {
                  var still = [];
                  for (var i = 0; i < mine.length; i++) {
                     try {
                        $('body').off('click', mine[i].selector, mine[i].fn);
                     } catch (eOff) {}
                     // Verified removal: count only when the exact
                     // reference is gone from the registry.
                     var now = bodyClickHandlers();
                     var gone = true;
                     if (now === null) {
                        gone = false;
                     } else {
                        for (var j = 0; j < now.length; j++) {
                           if (now[j] && now[j].handler === mine[i].fn
                              && now[j].selector === mine[i].selector) {
                              gone = false;
                              break;
                           }
                        }
                     }
                     if (gone) {
                        counters.removed++;
                     } else {
                        counters.remove_failed++;
                        still.push(mine[i]);
                     }
                  }
                  // Failed entries stay owned for a later pass; they
                  // are never silently dropped.
                  this._aocV385Handlers = still.length ? still : null;
               }
            } catch (e) {}
            return this._super();
         }
      });
      App.StonehearthSelectSettlementView.proto();   // M12: flush lazy reopen
      jslog(TAG + ' INSTALLED (exakt-tva stockformade handlers, verifierad borttagning)');
      return true;
   }

   $(document).ready(function () {
      // G-455 first-view gap: install IMMEDIATELY when the configs
      // answer -- a view inserted+destroyed inside a fixed warmup
      // window would leave a permanent stale handler pair. Poll only
      // when the class genuinely is not defined yet.
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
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
            query('mods.aoc.v385_fix', function (ok2, val) {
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
      gate();   // G-455: no fixed warmup -- the gate itself waits only
                // for the radiant bridge, then installs immediately.
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f643c183 */
