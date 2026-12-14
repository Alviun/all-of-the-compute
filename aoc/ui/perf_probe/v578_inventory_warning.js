(window._aocUiEntries = window._aocUiEntries || []).push('v578_inventory_warning');
// V-578 (P11, blue contract 2026-09-11): the start menu's town-inventory warning. ACE start_menu.js _updateInventoryState
// (:326-336, stock :241-251 is the same text) adds the warning only for `full` without a status and takes every other
// call to its else branch, so an unchanged `full` report while the warning is up removes it; the population trace
// calls the method on every population delivery (ACE :372-380, stock traces/population.js :79-90, no state dedupe),
// so a town that stays full sees its warning icon and its menu warning vanish on every second delivery.
//
// Fix (gate mods.aoc.v578_fix, default on since its fix/control cells (C720), kill switch mods.aoc.v578_fix=false;
// client page only, no server body, no save state): the contract's `else` -> `else if (inventory_state != "full")`,
// applied as a guarded prefilter on the class prototype that returns before the original when the original would
// have taken that else branch with a full state:
//   * `inventory_state == "full" && this._townMenuStatus` (the original's loose comparison, the same operand order)
//     returns without a call: icon, status id and menu warning stay exactly as they are.
//   * Every other call runs the certified original once with the same this/arguments and no catch: the first full
//     adds (same icon, offsets, warning string, selectors and order), non-full / undefined / null / unknown states
//     remove, and the original's own faults reach the caller unchanged.
//   * No second status cache: each menu instance keeps its own _townMenuStatus; the population trace is untouched.
// Install: the live prototype slot must be the pinned body (raw, or inside Ember 1.8.1's superWrapper, both builds
// pinned) and a plain writable value; otherwise SKIPPED and the page keeps the original. V-577 (status icon pulse and
// view teardown) and box_tool_rearm_guard (_onMenuClick) own other slots of the same class and helper.
// Bounded receipt: one `V578 DELIVERED #1` row the first time a natural full report on the live start menu is kept
// with its icon confirmed in the menu DOM. Cell traffic (window._aocV578.cell_active, an own _aocV578Cell === true on
// the view, or the fixture's population marker aoc_v578_cell === true, which survives a page reload) is booked as
// kept_cell and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v578_fix';
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, calls: 0, delegated: 0, kept: 0, kept_cell: 0, kept_stub: 0,
                    receipt_unconfirmed: 0, book_faults: 0, delivered: 0 };
   var api = window._aocV578 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null };
   var ORIGINAL = null;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- full-body guard (the v683_focus_owner form: normalized text, FNV-1a 32 + length) ---------------------------
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   // Ember 1.8.1's superWrapper in both shipped forms (ember-1.8.1.min.js as loaded: 67af46d8/196; ember-1.8.1.js:
   // ee49ae14/308). A wrappedFunction marker alone is never admission.
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196 },
      { fnv: 'ee49ae14', len: 308 }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length === w.len && fnv1a(outer) === w.fnv) { return true; }
      }
      return false;
   }
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
   }
   function signatureOf(fn) {
      var body = normBody(fn);
      return body === null ? null : fnv1a(body) + '/' + body.length;
   }
   function matches(pin, fn) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 80) + '"';
      }
      var body = normBody(fn);
      if (body === null) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 80) + '"';
   }

   // ACE start_menu.js 0BC710330389604CBE31C105A8BC25E99AB8A190C6BF7EDC9D27497E53741221 :326-336 and stock
   // start_menu.js EFF37D301017CC60DE472A6AAAE43AD14613EC34AEBB784D67D328E8AFD9699E :241-251 normalize to one text.
   var BODY = { fnv: '9b39570c', len: 497 };
   // the caller _tracePopulation identifies which file the class came from; informational, never admission
   var CALLERS = { 'dc5584c9/474': 'ACE', 'c101f405/455': 'stock' };

   // ---- provenance: data reads only, no getter is ever invoked ----------------------------------------------------
   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function isCellTraffic(view) {
      if (api.cell_active === true || ownTrue(view, '_aocV578Cell')) { return true; }
      var pop = null;
      try { pop = window.App && App.population && App.population.getPopulationData(); } catch (e) { pop = null; }
      return ownTrue(pop, 'aoc_v578_cell');
   }
   function isLiveView(view) {
      var C = window.App && App.StonehearthStartMenuView;
      return !!C && typeof C === 'function' && view instanceof C && !view.isDestroying && !view.isDestroyed;
   }
   function fault(e) {
      counters.book_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' receipt bookkeeping fault (warning kept): ' + errText(e)); }
   }
   // The kept warning is the changed outcome: stock would remove the icon and clear the menu warning right here.
   function booked(view) {
      if (isCellTraffic(view)) { counters.kept_cell++; return; }
      if (!isLiveView(view)) { counters.kept_stub++; return; }
      counters.kept++;
      if (counters.delivered > 0) { return; }
      var id = view._townMenuStatus;
      var $menu = typeof view.$ === 'function' ? view.$('#town_menu') : null;
      var icons = ($menu && $menu.length === 1 && typeof id === 'number' && isFinite(id))
         ? $menu.children('[statusId=' + id + ']').length : -1;
      if (icons !== 1) { counters.receipt_unconfirmed++; return; }
      counters.delivered = 1;
      jslog('[aoc] V578 DELIVERED #1 an unchanged full town inventory report kept the start-menu warning (status ' + id
         + ' icon still in #town_menu, menu warning kept; stock would remove both here and re-add them on the next full report)');
   }

   // The prefilter. Not strict: an unbound call sees the same `this` the original would.
   var WRAP = function (inventory_state) {
      counters.calls++;
      if (inventory_state == "full" && this._townMenuStatus) {   // the contract's else-if: nothing to do
         try { booked(this); } catch (e) { fault(e); }
         return;
      }
      counters.delegated++;
      return ORIGINAL.apply(this, arguments);
   };

   api.wrapper = WRAP;
   api.signatureOf = signatureOf;
   api.pins = { body: BODY.fnv + '/' + BODY.len };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthStartMenuView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthStartMenuView is not an Ember class'); }
      var P = C.proto();
      var live = P._updateInventoryState;
      if (live === WRAP || (live && live.wrappedFunction === WRAP)) { return skip('already applied (the prototype carries this prefilter)', 'installed'); }
      if (!matches(BODY, live)) { return skip('_updateInventoryState body signature differs: read ' + describeBody(live)); }
      var d = Object.getOwnPropertyDescriptor(P, '_updateInventoryState');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _updateInventoryState slot is not a plain writable value'); }
      var caller = CALLERS[signatureOf(P._tracePopulation)] || ('other ' + signatureOf(P._tracePopulation));
      try {
         ORIGINAL = live;
         P._updateInventoryState = WRAP;
         if (C.proto()._updateInventoryState !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._updateInventoryState === WRAP) { P._updateInventoryState = live; } } catch (e2) {}
         ORIGINAL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (full report with the warning already up keeps it: prefilter on _updateInventoryState '
         + BODY.fnv + '/' + BODY.len + ' (' + (live.wrappedFunction ? 'ember-wrapped' : 'plain') + ', caller ' + caller
         + '); every other call runs the original once; default on since its fix/control cells (C720); kill switch '
         + 'mods.aoc.v578_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite reads it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply --------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthStartMenuView && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('start menu class never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v578_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v578_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83e66b47 */
