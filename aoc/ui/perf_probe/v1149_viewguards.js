(window._aocUiEntries = window._aocUiEntries || []).push('v1149_viewguards');
// V-1149 / V-1150: two guards from players' error reports. Each has its own kill switch (default on), wraps one pinned
// method on its class prototype and is independent of the other. Client page only, no server body, no save state.
//
// V-1149 (mods.aoc.v1149_fix): the embark roster row's _selectRow (ACE select_roster.js :755-764, the same body as
//   stock :649-658) reads this.$() and this.rosterView.$('.rosterEntry'). When the roster screen's teardown was cut
//   short (a throw in a willDestroyElement leaves the destroyed screen in the page with its rows still clickable) or
//   the row itself is gone, the next click (:429) or a late reroll answer raises "Cannot read property 'element' of
//   undefined" (:759) or "... 'hasClass' of undefined" (:757).
// V-1150 (mods.aoc.v1150_fix): the storage view's _resumeLastTab (ACE stockpile.js :874-889; stock :228-235 is pinned
//   too) is queued with Ember.run.scheduleOnce('afterRender', self, '_resumeLastTab') (:543, :870). A view destroyed
//   before the queue runs, or one that has no element yet, answers undefined from this.$(...): "Cannot read property
//   'removeClass' of undefined" (:875).
//
// Guard: a view counts as closed when it is destroyed or destroying, or when its Ember state is one whose $() answers
// undefined (preRender, destroying: ember-1.8.1.js states/default :40998). V-1149 checks the row and its rosterView,
// V-1150 the view. A closed view returns undefined without the body; every other call runs the original with the same
// this/arguments and returns its result, so a view that is still rendering (inBuffer) keeps the stock path.
// Seam: both methods are looked up by name on the instance when they are used (self._selectRow(...); backburner's
// deferOnce resolves the string through target[method] when it is scheduled, ember-1.8.1.js :229-231), and neither is
// an observer or an action, so the class prototype slot is the only seam needed: instances made before and after the
// install see the wrapper, no superWrapper layer is added, and a later reopen reaches the wrapper through _super. A
// call that was already queued before the install keeps the original function.
// Install: the live slot must be a plain writable value holding the pinned body (normalized text, FNV-1a 32 + length),
// plain or inside Ember 1.8.1's own superWrapper; anything else is SKIPPED and the method is left as it is.
// Bounded receipt: one `V1149 DELIVERED #1` / `V1150 DELIVERED #1` row the first time a guard acts. Cell traffic
// (window._aocV1149.cell_active) is booked as cell_guarded and never emits it. ES5.
(function () {
   var counters = {
      v1149: { install_state: 'none', installed: 0, calls: 0, guarded: 0, cell_guarded: 0, check_faults: 0, delivered: 0 },
      v1150: { install_state: 'none', installed: 0, calls: 0, guarded: 0, cell_guarded: 0, check_faults: 0, delivered: 0 }
   };
   var api = window._aocV1149 = { counters: counters, cell_active: false, pins: {}, wrappers: {}, originals: {} };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- full-body guard (the v684_craftable_bench form: normalized text, FNV-1a 32 + length) ------------------------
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
   function matchesAny(pins, fn) {
      var body = normBody(fn);
      if (body === null) { return false; }
      for (var i = 0; i < pins.length; i++) {
         if (body.length === pins[i].len && fnv1a(body) === pins[i].fnv) { return true; }
      }
      return false;
   }
   function pinText(pins) {
      var o = [];
      for (var i = 0; i < pins.length; i++) { o.push(pins[i].fnv + '/' + pins[i].len); }
      return o.join(',');
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable (' + typeof fn + ')'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 80) + '"';
      }
      var body = normBody(fn);
      if (body === null) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 80) + '"';
   }

   // ---- the shared test: is this view closed? ''  when it is not -----------------------------------------------------
   // isDestroyed/isDestroying are plain fields on every Ember object; _state is the name of the view's current state.
   function closed(view) {
      if (view === null || view === undefined) { return 'missing'; }
      if (view.isDestroyed) { return 'destroyed'; }
      if (view.isDestroying) { return 'being destroyed'; }
      var s = view._state;
      if (s === 'preRender' || s === 'destroying') { return 'without an element (' + s + ')'; }
      return '';
   }

   var GUARDS = {
      v1149: {
         name: 'v1149', id: 'V1149', tag: '[aoc] PATCH v1149_fix', key: 'mods.aoc.v1149_fix',
         cls: 'StonehearthCitizenRosterEntryView', method: '_selectRow',
         // ACE select_roster.js C6A324303291ABCD... :755-764 and stock 50988B89C57425ED... :649-658 (one body)
         pins: [{ fnv: 'd4d8de9e', len: 339 }],
         check: function (row) {
            var why = closed(row);
            if (why) { return 'the row is ' + why; }
            why = closed(row.rosterView);
            return why ? 'its roster screen is ' + why : '';
         },
         what: 'a roster row selection',
         stock: 'the shipped body raises "Cannot read property \'element\' of undefined"',
         installed: 'the roster row\'s _selectRow returns without the body when the row or its roster screen is closed'
      },
      v1150: {
         name: 'v1150', id: 'V1150', tag: '[aoc] PATCH v1150_fix', key: 'mods.aoc.v1150_fix',
         cls: 'StonehearthStockpileView', method: '_resumeLastTab',
         // ACE stockpile.js 100C78236723CE92... :874-889, then stock 5CA36A8D83C60CFC... :228-235
         pins: [{ fnv: 'e656477a', len: 554 }, { fnv: '3865b591', len: 222 }],
         check: function (view) {
            var why = closed(view);
            return why ? 'the storage view is ' + why : '';
         },
         what: 'a queued storage tab restore',
         stock: 'the shipped body raises "Cannot read property \'removeClass\' of undefined"',
         installed: 'the storage view\'s queued _resumeLastTab returns without the body when the view is closed'
      }
   };

   function booked(g, why) {
      var c = counters[g.name];
      if (api.cell_active === true) { c.cell_guarded++; return; }
      c.guarded++;
      if (c.delivered > 0) { return; }
      c.delivered = 1;
      jslog('[aoc] ' + g.id + ' DELIVERED #1 ' + g.what + ' was dropped because ' + why + ' (' + g.stock + ')');
   }
   function makeWrapper(g) {
      var c = counters[g.name];
      return function () {
         c.calls++;
         var why = '';
         // a fault in the test itself keeps the shipped path
         try { why = g.check(this); } catch (e) { c.check_faults++; why = ''; }
         if (why) { booked(g, why); return undefined; }
         return g.original.apply(this, arguments);
      };
   }
   function each(fn) {
      for (var name in GUARDS) {
         if (hasOwn(GUARDS, name)) { fn(GUARDS[name]); }
      }
   }
   each(function (g) {
      g.original = null;
      g.wrapper = makeWrapper(g);
      api.wrappers[g.name] = g.wrapper;
      api.originals[g.name] = null;
      api.pins[g.name] = pinText(g.pins);
   });
   api.signatureOf = signatureOf;

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(g, reason, state) {
      counters[g.name].install_state = state || 'skipped';
      jslog(g.tag + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install(g) {
      var c = counters[g.name];
      if (c.install_state === 'installed') { return skip(g, 'already applied on this page', 'installed'); }
      var C = window.App && App[g.cls];
      if (!C || typeof C.proto !== 'function') { return skip(g, 'App.' + g.cls + ' is not an Ember class'); }
      var P = C.proto();
      var live = P[g.method];
      if (live === g.wrapper) { return skip(g, 'already applied (the prototype carries this guard)', 'installed'); }
      if (!matchesAny(g.pins, live)) {
         return skip(g, g.method + ' body signature differs: read ' + describeBody(live) + ', pinned ' + pinText(g.pins) + ' -- shipped method kept');
      }
      var d = Object.getOwnPropertyDescriptor(P, g.method);
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip(g, 'the prototype ' + g.method + ' slot is not a plain writable value'); }
      try {
         g.original = live;
         P[g.method] = g.wrapper;
         if (C.proto()[g.method] !== g.wrapper) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P[g.method] === g.wrapper) { P[g.method] = live; } } catch (e2) {}
         g.original = null;
         return skip(g, 'install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.originals[g.name] = live;
      c.installed = 1;
      c.install_state = 'installed';
      jslog(g.tag + ' INSTALLED (' + g.installed + '; ' + g.method + ' ' + signatureOf(live) + ' ('
         + (live.wrappedFunction ? 'ember-wrapped' : 'plain') + ') on the App.' + g.cls + ' prototype; default on, kill switch '
         + g.key + '=false)');
      return true;
   }
   // the offline suite and the CEF cell read it; one install per guard and page
   api.install = function (name) { return hasOwn(GUARDS, name) ? install(GUARDS[name]) : false; };

   // ---- gate: master, then each guard's own flag (default on: only false skips), fail-closed on a missing reply ------
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function ask(key, attempt, cb) {
      query(key, function (ok, val) {
         if (!ok && attempt < 3) { setTimeout(function () { ask(key, attempt + 1, cb); }, 1000); return; }
         cb(ok, val);
      });
   }
   function waitReady(g, tries) {
      if (window.App && App[g.cls] && typeof App[g.cls].proto === 'function' && window.Ember) {
         try { install(g); } catch (e) { skip(g, 'install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip(g, 'App.' + g.cls + ' never became available'); return; }
      setTimeout(function () { waitReady(g, tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { each(function (g) { skip(g, 'radiant bridge never became ready'); }); return; }
         setTimeout(gate, 1000);
         return;
      }
      ask('mods.aoc.patches_enabled', 1, function (ok1, master) {
         if (!ok1) { each(function (g) { skip(g, 'master gate unanswered -- fail-closed'); }); return; }
         if (master === false) { each(function (g) { skip(g, 'patches_enabled=false -- disabled via config'); }); return; }
         each(function (g) {
            ask(g.key, 1, function (ok2, val) {
               if (!ok2) { skip(g, 'config reply missing -- fail-closed'); return; }
               if (val === false) { skip(g, 'kill switch ' + g.key + '=false'); return; }
               waitReady(g, 0);
            });
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 24adfcd7 */
