(window._aocUiEntries = window._aocUiEntries || []).push('v1423_citizens_pause');
// V-1423 (gate mods.aoc.v1423_fix, default on, kill switch mods.aoc.v1423_fix=false; client page only, no save state;
// Alviun 2026-11-30 «Bygg trafikpausen»). ACE builds the Citizens list hidden at game start (game.js:123,
// showCitizenManager(true)); the game's own list hides on close after its first opening. Either way the hidden list
// keeps its population trace for the whole session: with every window closed it took 81 % of the trace traffic the
// game sends the page (Ottoman, 105 citizens, 2026-11-27: about 1 760 traced objects, 7.2 MB of JSON a minute), each
// update written as JSON on the game's client main thread and applied to rows nobody sees.
//
// Fix: GRACE_MS (30 s) after the list is hidden its traces are released through the view's own paths: V-063's
// retireAndDestroy when V-063 owns the list (it fences the old graph and confirms every node dead), else App.View's
// _destroyRadiantTrace with the same fence, then _destroyRootTrace; every row that traces on its own the same way.
// The view, its rows, its DOM and its last model stay. When the list is shown it traces again through its own
// _updatedUri (each released row through its own, a few per tick once the list's answer is in), which installs every
// trace anew: the game sends each object's current state and the list catches up as on any trace update (V-063
// rebinds its rows, the container adds and removes rows). Until that answer the opened list shows the state at the pause. The removal requests of a release are sent in
// small chunks over a few ticks, and a list shown before they are all answered traces again only after that (see the
// outbox below). A list before its first population model,
// or with a row still waiting for its first model, is not paused yet (the prebuilt list is never emptied). A fault
// while releasing traces the list again at once and leaves the pause off for the page. One bounded
// `V1423 DELIVERED #1` at the first pause. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1423_fix';
   // 30 s (5 s until 2026-12-01): a list closed and opened again soon after (a character sheet or a workshop in between,
   // which close it as exclusive windows) is still traced and opens at once; a list closed for longer is released
   var GRACE_MS = 30000;
   var POLL_MS = 3000;
   // whitespace-free bodies, FNV-1a 32 + length: App.View's (stock and ACE alike) and V-063's reopened wrappers
   var PINS = {
      destroyRadiant: '5529e2be:89', destroyRoot: '85cc5e2b:109', updatedUri: 'f9c28363:313',
      v063Manager: '38114aa:58', v063Row: '96b3af11:54'
   };
   var C = {
      install_state: 'none', attached: 0, pauses: 0, resumes: 0, not_ready: 0, rows_released: 0, rows_retraced: 0,
      tracers_released: 0, pause_ms: 0, resume_ms: 0, rows_ms: 0, faults: 0, owner: '', removals: 0, removals_early: 0, prefetches: 0, selection_fixed: 0, picker_waits: 0, drain_ms: 0,
      resume_waits: 0, wait_capped: 0, trace_scans: 0
   };
   var api = window._aocV1423 = { counters: C, paused: false, disabled: false, view: null, GRACE_MS: GRACE_MS, PINS: PINS };
   var view = null, timer = null, pausedRows = [], delivered = false, skipped = {};

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function pin(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      var s;
      try { s = String(real).replace(/\s+/g, ''); } catch (e) { return null; }
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) { h = Math.imul(h ^ s.charCodeAt(i), 16777619) >>> 0; }
      return h.toString(16) + ':' + s.length;
   }
   api.pin = pin;

   function alive(v) { return !!(v && !v.isDestroying && !v.isDestroyed); }
   function traced(v) { return !!(v && (v._radiantTrace || v._rootTrace)); }
   function visible(v) { try { return !!v.get('isVisible'); } catch (e) { return true; } }
   function tracerCount() {
      var n = 0;
      try { for (var k in radiant._tracerMap) { if (Object.prototype.hasOwnProperty.call(radiant._tracerMap, k)) { n++; } } } catch (e) {}
      return n;
   }
   function v063Owner(tv) {
      var o = tv._aocV063;
      return (o && o.alive && o.tv === tv && typeof o.retireAndDestroy === 'function') ? o : null;
   }
   // the view's own release and retrace paths are the ones this layer calls: known bodies only
   function shapeOf(v, isManager) {
      if (typeof v.addObserver !== 'function' || typeof v.get !== 'function') { return 'not an Ember view'; }
      if (pin(v._destroyRadiantTrace) !== PINS.destroyRadiant) { return '_destroyRadiantTrace differs: ' + pin(v._destroyRadiantTrace); }
      if (pin(v._destroyRootTrace) !== PINS.destroyRoot) { return '_destroyRootTrace differs: ' + pin(v._destroyRootTrace); }
      var u = pin(v._updatedUri);
      if (u === PINS.updatedUri) { return true; }
      if (isManager && u === PINS.v063Manager && v063Owner(v)) { return true; }
      if (!isManager && u === PINS.v063Row) { return true; }
      return '_updatedUri differs: ' + u;
   }
   function skip(why) {
      if (skipped[why]) { return; }
      skipped[why] = true;
      C.install_state = 'skipped';
      jslog(TAG + ' SKIPPED (' + why + '; the list keeps its traces as in the game)');
   }
   // a late progress of a released graph must never reach the view (V-063 fences its own graphs the same way)
   function fence(v) {
      var rt = v._radiantTrace, top = rt && rt._top_deferred;
      if (top) {
         top.notify = function () { return this; };
         top.notifyWith = function () { return this; };
      }
   }
   function release(v) {
      fence(v);
      v._destroyRadiantTrace();
      v._destroyRootTrace();
   }

   function schedule() {
      if (timer) { clearTimeout(timer); }
      timer = setTimeout(tryPause, GRACE_MS);
   }

   // Every released traced object is one radiant:remove_trace request (1 779 for 105 citizens): made in one call they
   // blocked the page for 209-442 ms (cells_fix_20261201_071126). Removals made while the list releases are held here
   // and sent CHUNK per tick. The game keeps one trace per object under the first call id it handed out (V-571), so a
   // new trace of an object installed before the old one's removal is answered could be ended by that removal: the
   // list traces again only once every removal has been answered (WAIT_CAP_MS bounds a request that never answers).
   var CHUNK = 60, WAIT_CAP_MS = 15000;
   var outbox = [], inflight = 0, pumpTimer = null, waiting = null, pauseAt = 0;
   // Codex G-1405 (addendum, rule 9): how many removals of each string URI wait in the outbox, so a trace of an object
   // with none does not search the whole outbox (691 waiting, 30 unrelated traces: 20 730 comparisons, no match)
   var pendingUri = Object.create(null);
   function note(a, d) {
      var u = a && a[1];
      if (typeof u !== 'string') { return; }
      var n = (pendingUri[u] || 0) + d;
      if (n > 0) { pendingUri[u] = n; } else { delete pendingUri[u]; }
   }
   function take() { var a = outbox.shift(); note(a, -1); return a; }
   function sendRemoval(args) {
      inflight++;
      C.removals++;
      var settled = false;
      var settle = function () {
         if (settled) { return; }
         settled = true;
         inflight--;
         if (!inflight && !outbox.length) { C.drain_ms = Date.now() - pauseAt; releaseWait(); }
      };
      try {
         var d = radiant.call.apply(radiant, args);
         if (d && typeof d.always === 'function') { d.always(settle); } else { settle(); }
      } catch (e) { settle(); }
   }
   function pump() {
      pumpTimer = null;
      for (var i = 0; i < CHUNK && outbox.length; i++) { sendRemoval(take()); }
      if (outbox.length) { pumpTimer = setTimeout(pump, 16); }
   }
   // Another view may trace one of these objects again while its removal still waits here (the character sheet opened
   // right after the list was released; Codex G-1400): the removal must reach the game before that view's install, as
   // in the game's own order, or it ends the new view's stream. A new trace of an object with a queued removal sends
   // that removal at once; the install itself goes out later (radiant batches installs on a 0 ms timer).
   var traceHooked = false;
   function hookTrace() {
      if (traceHooked || typeof radiant === 'undefined' || typeof radiant.trace !== 'function') { return; }
      traceHooked = true;
      var inner = radiant.trace;
      radiant.trace = function (uri) {
         // a string URI with no removal waiting cannot match; anything else is searched as before
         if (outbox.length && (typeof uri !== 'string' || pendingUri[uri])) {
            C.trace_scans++;
            for (var i = outbox.length - 1; i >= 0; i--) {
               if (outbox[i][1] === uri) { var a = outbox.splice(i, 1)[0]; note(a, -1); C.removals_early++; sendRemoval(a); }
            }
         }
         return inner.apply(this, arguments);
      };
   }
   // runs fn with radiant:remove_trace requests held in the outbox; everything else passes through
   function holdingRemovals(fn) {
      hookTrace();
      var orig = radiant.call;
      radiant.call = function (name) {
         if (name === 'radiant:remove_trace') { var a = Array.prototype.slice.call(arguments); outbox.push(a); note(a, 1); return undefined; }
         return orig.apply(this, arguments);
      };
      try { fn(); } finally {
         radiant.call = orig;
         if (outbox.length && !pumpTimer) { pumpTimer = setTimeout(pump, 0); }
      }
   }
   function releaseWait() {
      var w = waiting;
      if (!w) { return; }
      waiting = null;
      clearTimeout(w.cap);
      doResume(w.force);
   }
   function tryPause() {
      timer = null;
      var tv = view;
      if (api.disabled || api.paused || !alive(tv) || visible(tv)) { return; }
      var m = tv._model;
      // the change-everyone's-employer picker commits from this list's roster (citizens.js openPlayerPickerView): while
      // it is open (the list closed with its title's X leaves it) the list stays traced (Codex G-1400)
      var picker = tv._playerPickerView;
      if (picker && !picker.isDestroyed && !picker.isDestroying) { C.picker_waits++; schedule(); return; }
      if (!traced(tv) || !m || !m.citizens || !tv._containerView || typeof tv._containerView.forEach !== 'function') {
         C.not_ready++;
         schedule();
         return;
      }
      var rows = [], unready = false, bad = null;
      tv._containerView.forEach(function (row) {
         if (!alive(row) || !traced(row)) { return; }
         if (!row._model) { unready = true; }
         var s = shapeOf(row, false);
         if (s !== true && !bad) { bad = s; }
         rows.push(row);
      });
      if (bad) { skip('a citizen row: ' + bad); return; }
      if (unready) { C.not_ready++; schedule(); return; }
      // rows still queued from the last opening have no trace yet: they trace again at the next opening
      if (rowTimer) { clearTimeout(rowTimer); rowTimer = null; }
      var queued = rowQueue;
      rowQueue = [];
      var t0 = Date.now(), n0 = tracerCount(), o = v063Owner(tv), step = 'list';
      api.paused = true;   // set first: a fault resumes from this state
      pausedRows = [];
      for (var q = 0; q < queued.length; q++) { if (alive(queued[q])) { pausedRows.push(queued[q]); } }
      pauseAt = t0;
      try {
         holdingRemovals(function () {
            if (o) {
               o.retireAndDestroy(tv);
               tv._destroyRootTrace();
            } else {
               release(tv);
            }
            step = 'rows';
            for (var i = 0; i < rows.length; i++) {
               release(rows[i]);
               pausedRows.push(rows[i]);
            }
         });
      } catch (e) {
         fault('release of the ' + step, e);
         return;
      }
      var n1 = tracerCount();
      C.pauses++;
      C.owner = o ? 'v063' : 'stock';
      C.rows_released += rows.length;
      C.tracers_released += Math.max(0, n0 - n1);
      C.pause_ms = Date.now() - t0;
      if (!delivered) {
         delivered = true;
         jslog('[aoc] V1423 DELIVERED #1 the hidden Citizens list released its traces (' + (n0 - n1) + ' traced objects, ' +
            rows.length + ' row traces, owner ' + C.owner + ', ' + C.pause_ms + ' ms); they come back when it is shown');
      }
   }
   function resume(force) {
      if (timer) { clearTimeout(timer); timer = null; }
      if (!api.paused) { return; }
      if (outbox.length || inflight) {
         // the old traces' removals are answered first; the player is waiting, so the rest is sent at once
         if (waiting) { waiting.force = waiting.force || force; return; }
         C.resume_waits++;
         if (pumpTimer) { clearTimeout(pumpTimer); pumpTimer = null; }
         while (outbox.length) { sendRemoval(take()); }
         if (inflight) {
            waiting = { force: force, cap: setTimeout(function () {
               C.wait_capped++;
               jslog(TAG + ' ' + inflight + ' removal(s) unanswered after ' + WAIT_CAP_MS + ' ms; the list traces again');
               releaseWait();
            }, WAIT_CAP_MS) };
            return;
         }
      }
      doResume(force);
   }
   function doResume(force) {
      if (!api.paused) { return; }
      api.paused = false;
      var tv = view, rows = pausedRows, t0 = Date.now();
      pausedRows = [];
      var before = alive(tv) ? tv._model : null;
      if (alive(tv) && (force || !traced(tv))) { retrace(tv, true); }
      C.resumes++;
      C.resume_ms = Date.now() - t0;
      queueRows(rows, force, before);
   }
   // Rows trace again after the list's own answer has arrived (its model replaced), ROW_CHUNK per tick in the shown
   // order: a row then reads objects the page already holds (radiant's tracer hands a new trace its last update), so
   // their expansion and rendering are many small tasks instead of one long one at the opening (215 ms with every row
   // in the list's tick, cells_fix_20261201_072322). ROW_WAIT_MS bounds the wait for the list's answer.
   var ROW_CHUNK = 10, ROW_WAIT_MS = 3000;
   var rowQueue = [], rowTimer = null;
   // A hearthling selected in the world while the list was released has no row to take the selection then; the
   // opened list keeps the older one (Codex G-1400). Once the list's answer is in, the world's current selection is
   // asked once and its row selected the way ACE's own selection listener does (_selectRow(false)).
   function reselect(tv) {
      if (!alive(tv) || !tv._containerView) { return; }
      try {
         radiant.call_obj('stonehearth.selection', 'get_selected_command').done(function (o) {
            var uri = o && o.selected_entity;
            if (!uri || !alive(view) || view !== tv) { return; }
            var cur = tv.get('selected');
            if (cur && cur.__self === uri) { return; }
            tv._containerView.forEach(function (row) {
               if (alive(row) && row.get('uri') === uri && typeof row._selectRow === 'function') {
                  row._selectRow(false);
                  C.selection_fixed++;
               }
            });
         });
      } catch (e) {}
   }
   function queueRows(rows, force, before) {
      for (var i = 0; i < rows.length; i++) { rowQueue.push(rows[i]); }
      if (rowTimer) { return; }   // an empty queue still waits for the answer: the selection is checked then
      var t0 = Date.now();
      var reselected = false;
      var step = function () {
         rowTimer = null;
         var tv = view;
         if (!force && alive(tv) && tv._model === before && Date.now() - t0 < ROW_WAIT_MS) { rowTimer = setTimeout(step, 16); return; }
         if (!reselected) { reselected = true; reselect(tv); }
         for (var n = 0; n < ROW_CHUNK && rowQueue.length; n++) {
            var row = rowQueue.shift();
            if (!alive(row) || (!force && traced(row))) { continue; }
            if (retrace(row, false)) { C.rows_retraced++; }
         }
         if (rowQueue.length) { rowTimer = setTimeout(step, 16); } else { C.rows_ms = Date.now() - t0; }
      };
      rowTimer = setTimeout(step, 0);
   }
   // the view's own _updatedUri releases what is left of its graph first; when that release throws again (a native
   // fault), the graph is fenced and let go and the view traces anew, so the list never stays without a trace
   function retrace(v, isList) {
      try { v._updatedUri(); return true; } catch (e) {
         C.faults++;
         try {
            fence(v);
            v._radiantTrace = null;
            v._rootTrace = null;
            v._updatedUri();
            jslog(TAG + ' FAULT (' + (isList ? 'the list' : 'a row') + ' could not release its old trace: ' + errText(e) + '; traced anew)');
            return true;
         } catch (e2) {
            jslog(TAG + ' FAULT (' + (isList ? 'the list' : 'a row') + ' did not trace again: ' + errText(e2) + ')');
            return false;
         }
      }
   }
   function fault(where, e) {
      C.faults++;
      api.disabled = true;
      jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + '); the list traces again and the pause stays off for this page');
      resume(true);
   }
   api.tryPause = tryPause;
   api.resume = resume;
   // The mouse on the start menu's Citizens button (#citizen_manager, stonehearth_menu.js names each item by its key):
   // the released list traces again while still hidden, so the time between pointing and clicking is spent catching up
   // before it is shown; not opened, it is released again after the grace.
   function prefetch() {
      var tv = view;
      if (api.disabled || !api.paused || !alive(tv) || visible(tv)) { return; }
      C.prefetches++;
      resume(false);
      schedule();
   }
   api.prefetch = prefetch;

   function onVisible() {
      var tv = view;
      if (!alive(tv)) { return; }
      if (visible(tv)) {
         resume(false);
      } else if (!api.disabled) {
         // hidden again before the removals were answered: it stays paused
         if (waiting && !waiting.force) { clearTimeout(waiting.cap); waiting = null; }
         schedule();
      }
   }
   function attach(tv) {
      var old = view;
      if (timer) { clearTimeout(timer); timer = null; }
      if (alive(old)) { try { old.removeObserver('isVisible', onVisible); } catch (e) {} }
      view = tv;
      api.view = tv;
      api.paused = false;
      pausedRows = [];
      rowQueue = [];
      if (rowTimer) { clearTimeout(rowTimer); rowTimer = null; }
      tv.addObserver('isVisible', onVisible);
      C.attached++;
      C.install_state = 'installed';
      if (C.attached === 1) {
         jslog(TAG + ' INSTALLED (the hidden Citizens list releases its traces ' + (GRACE_MS / 1000) +
            ' s after it is hidden and traces again when shown; default on, kill switch mods.aoc.v1423_fix=false)');
      }
      if (!visible(tv)) { schedule(); }
   }
   function poll() {
      var tv = null;
      try { tv = App.stonehearthClient && App.stonehearthClient._citizensManager; } catch (e) { tv = null; }
      if (!alive(tv) || tv === view) { return; }
      var s = shapeOf(tv, true);
      if (s !== true) { skip('the Citizens list: ' + s); return; }
      attach(tv);
   }
   api.poll = poll;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false'); return; }
         query('mods.aoc.v1423_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1423_fix=false'); return; }
            C.install_state = 'waiting';
            setInterval(poll, POLL_MS);
            try { $(document).on('mouseenter.aocV1423', '#citizen_manager', function () { prefetch(); }); } catch (eP) {}
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1519544e */
