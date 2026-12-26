(window._aocUiEntries = window._aocUiEntries || []).push('v963_queue_drag');
// V-963: an order dragged in the workshop queue jumps back at once (Alviun 2026-11-03).
// ACE's team workshop view cancels a running jQuery UI sortable drag on every update of the order list
// (show_team_workshop.js:3067-3096, _updatedOrders: "If we're sorting as an order completes, cancel the sorting"),
// because Ember redraws the whole list under the drag. The list is one radiant trace (the order list's own
// object uri), and while a crafter works it updates all the time, so in a town with busy crafters a drag is
// cancelled almost at once.
//
// Fix (default on; kill switch mods.aoc.v963_fix=false): while a drag runs in a view that has an order list, the
// newest update of that one trace is kept back; nothing is redrawn, ACE's cancel never runs and the drop reaches the
// server as the player made it (ACE's own stop handler, change_order_position_command). When the drag ends the trace
// is let through again: the server's answer to the move arrives as the next update; a kept-back update is delivered
// only when no newer one came within FLUSH_MS (a drop that moved nothing). A drag that never ends is let go after
// MAX_HOLD_MS. No ACE function is wrapped: the drag is seen through jQuery UI's own sortstart/sortstop events at the
// document. A view or trace of another shape is left alone (counters no_view, no_trace).
// A drag that starts while the previous drag's kept-back update still waits for its flush (within FLUSH_MS) takes
// that update over (counter carried): the older flush is cancelled, the update stays kept back with the new drag and
// is delivered by the same rule when that drag ends, unless an update of its own replaced it. Before, the older
// flush delivered it during the new drag and ACE cancelled that drag (audit G-1315, 2026-11-15; this part is proven
// offline only, tools/tests/v963_queue_drag.test.js).
// Proven in the game (c305, tools/cells/v963.ps1, a real drag while the carpenter worked): without the fix the view
// cancelled the drag when the list updated and the order kept its place; with it the updates waited and the server
// moved the order.
// A drop in the same place (CX-38, Codex 2026-12-22; seen twice in the game, 9 orders and 8 rows): ACE's stop handler
// returns before it forgets the dragged row (:3032-3036), and the next update of the list takes that row away, since it
// believes Ember has drawn a new one (:3204-3215). After ACE's stop has run, a row that lies in its queue again and is
// still remembered is forgotten here. A real move is forgotten by ACE itself; a row in the bin stays as ACE wants it.
// Not covered: a change of the job's own record (a promotion, a recipe unlock) reads the order list again through a
// new trace, which is not kept back, so a drag at that moment is still cancelled.
// Bounded receipt: one `V963 DELIVERED #1` row the first time a drag ends with an update kept back.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v963_fix';
   // waiting: the records of ended drags whose kept-back update has not been flushed yet (at most one per deferred)
   var S = { held: null, timer: null, MAX_HOLD_MS: 20000, FLUSH_MS: 400, delivered: false, cell_active: false,
             waiting: [],
             counters: { holds: 0, kept: 0, flushed: 0, superseded: 0, timeouts: 0, no_view: 0, no_trace: 0, carried: 0, settled: 0 } };
   window._aocV963 = S;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // the view around a dragged element that owns an order list (ACE's team workshop view)
   function viewOf(el) {
      var $v = $(el).closest('.ember-view');
      var guard = 0;
      while ($v.length && guard < 40) {
         guard = guard + 1;
         var v = Ember.View.views[$v.attr('id')];
         if (v && typeof v.getOrderList === 'function' && typeof v._updatedOrders === 'function') { return v; }
         $v = $v.parent().closest('.ember-view');
      }
      return null;
   }

   // The ended drag whose kept-back update still waits for its flush on this deferred, or null. Its record is
   // retired here: the drag that starts now owns the deferred, so the older flush neither delivers nor restores.
   function takeWaiting(d) {
      var prev = null;
      for (var i = S.waiting.length - 1; i >= 0; i--) {
         var w = S.waiting[i];
         if (w.d === d) {
            S.waiting.splice(i, 1);
            w.retired = true;
            clearTimeout(w.timer);
            if (!prev) { prev = w; }
         }
      }
      return prev;
   }

   function hold(uri) {
      if (S.held) { return; }
      var tracer = radiant._tracerMap && radiant._tracerMap[uri];
      var traces = tracer && tracer._traces ? tracer._traces.slice() : [];
      var list = [];
      for (var i = 0; i < traces.length; i++) {
         (function (d) {
            if (!d || typeof d.notify !== 'function') { return; }
            var rec = { d: d, notify: d.notify, last: null, has: false, carried: false, fresh: false };
            var prev = takeWaiting(d);
            if (prev) {
               // the older pass wrapper is not stacked under this hold: the keeper goes onto the notify it wrapped
               if (d.notify === prev.pass) { rec.notify = prev.notify; }
               if (prev.fresh) {
                  S.counters.superseded = S.counters.superseded + 1;
               } else {
                  rec.last = prev.last;
                  rec.carried = true;
                  S.counters.carried = S.counters.carried + 1;
               }
            }
            d.notify = function (data) {
               rec.last = data;
               rec.has = true;
               S.counters.kept = S.counters.kept + 1;
               return d;
            };
            rec.keeper = d.notify;
            list.push(rec);
         })(traces[i]._deferred);
      }
      if (!list.length) { S.counters.no_trace = S.counters.no_trace + 1; return; }
      S.held = { uri: uri, list: list };
      S.counters.holds = S.counters.holds + 1;
      S.timer = setTimeout(function () {
         S.counters.timeouts = S.counters.timeouts + 1;
         release();
      }, S.MAX_HOLD_MS);
   }
   S._hold = hold;

   function release() {
      var h = S.held;
      if (!h) { return; }
      S.held = null;
      if (S.timer) { clearTimeout(S.timer); S.timer = null; }
      if (!S.delivered && !S.cell_active) {
         var keptNow = 0;
         for (var k = 0; k < h.list.length; k++) { if (h.list[k].has) { keptNow = keptNow + 1; } }
         if (keptNow > 0) {
            S.delivered = true;
            jslog('[aoc] V963 DELIVERED #1 an order was dragged in the workshop queue while the queue updated (stock cancels that drag)');
         }
      }
      for (var i = 0; i < h.list.length; i++) {
         (function (rec) {
            // only a deferred that still carries this hold is touched
            if (rec.d.notify !== rec.keeper) { return; }
            if (!rec.has && !rec.carried) { rec.d.notify = rec.notify; return; }
            // updates pass again; the kept-back one is delivered only if no newer one comes first
            var pass = function () {
               rec.fresh = true;
               return rec.notify.apply(rec.d, arguments);
            };
            rec.pass = pass;
            rec.d.notify = pass;
            S.waiting.push(rec);
            rec.timer = setTimeout(function () {
               // a newer drag took the deferred over (takeWaiting): the update and the restore are that drag's
               if (rec.retired) { return; }
               var at = S.waiting.indexOf(rec);
               if (at >= 0) { S.waiting.splice(at, 1); }
               if (rec.d.notify === pass) { rec.d.notify = rec.notify; }
               if (rec.fresh) {
                  S.counters.superseded = S.counters.superseded + 1;
               } else {
                  S.counters.flushed = S.counters.flushed + 1;
                  try { rec.notify.call(rec.d, rec.last); } catch (e) {}
               }
            }, S.FLUSH_MS);
         })(h.list[i]);
      }
   }
   S.release = release;

   function settle(v, item) {
      if (!v || !item || v.is_sorting !== item || !$(item).closest('.orders').length) { return; }
      v.is_sorting = null;
      S.counters.settled = S.counters.settled + 1;
   }

   function install() {
      $(document).off('sortstart.aocV963 sortstop.aocV963')
         .on('sortstart.aocV963', function (e) {
            try {
               var v = viewOf(e.target);
               if (!v) { S.counters.no_view = S.counters.no_view + 1; return; }
               var uri = v.getOrderList();
               if (typeof uri === 'string' && uri) { hold(uri); }
            } catch (err) {}
         })
         .on('sortstop.aocV963', function (e, ui) {
            var item = ui && ui.item && ui.item[0], v = null;
            try { v = item ? viewOf(e.target) : null; } catch (err) {}
            // after ACE's own stop handler, which sends the move to the server (jQuery UI fires this event before it)
            setTimeout(function () {
               try { settle(v, item); } catch (err) {}
               release();
            }, 0);
         });
      jslog(TAG + ' INSTALLED (order list updates wait while an order is dragged in the workshop queue)');
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (m) {
            if (m && m['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v963_fix')
               .done(function (o) {
                  if (o && o['mods.aoc.v963_fix'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v963_fix=false)'); return; }
                  install();
               })
               .fail(function () { jslog(TAG + ' SKIPPED (no config reply)'); });
         })
         .fail(function () { jslog(TAG + ' SKIPPED (no config reply)'); });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 51d399b7 */
