(window._aocUiEntries = window._aocUiEntries || []).push('v1358_workshop_bindings');
// V-1358 ACE's workshop rebuild adds its key and hover bindings again on every rebuild, and one workshop's teardown
// removes every workshop's document key listener (gate mods.aoc.v1358_fix, default on; kill switch
// mods.aoc.v1358_fix=false; client-local, no server body, no save state).
//
// ACE's _build_workshop_ui (show_team_workshop.js:1468-1647) runs on every recipes change (_contentChanged, :1423-1426)
// and binds four sites without an off first: a document keyup/keydown pair in the shared namespace show_team_workshop
// (:1486), a #craftButton hover pair (:1490), a .category mouseenter/mouseleave pair delegated to .itemContainer
// (:1501) and a #searchInput keydown/keyup pair (:1527-1547). After N rebuilds each key press anywhere runs N
// _updateCraftInsertShown per workshop and each key in the search field runs the filter N times. willDestroyElement's
// $(document).off('keyup.show_team_workshop keydown.show_team_workshop') (:647) removes every workshop's listener.
//
// Fix: the installed build (ACE's pinned body, or V-683's replica by identity) is wrapped. Every handler a build adds at
// those four sites is recorded per view by its exact function; after the next build of the same view the previous
// build's handlers are removed by that function, so one set stays. The document pair is moved from the shared
// namespace to the view's own (aocV1358v<n>), so another workshop's teardown cannot remove it; it releases itself on
// its first event after its view is destroyed (ACE never destroys a workshop within a session). Nothing else in the
// build changes. A view built before install keeps ACE's behaviour for its lifetime. Unknown build, jQuery event
// internals missing, or V-683 still undecided: nothing installed (SKIPPED). A build error propagates after its
// handlers are recorded; a failed removal stays recorded and is retried at the next build.
// Bounded receipt: one `V1358 DELIVERED #1` row the first time a rebuild replaces a previous set. Cell mode
// (window._aocV1358.cell_active) never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v1358_fix';
   var NS = 'aocV1358v';
   var REC = '_aocV1358';
   var counters = { install_state: 'none', builds: 0, owned_builds: 0, stock_builds: 0, stock_views: 0,
                    handlers_owned: 0, handlers_released: 0, doc_moved: 0, doc_self_released: 0,
                    release_faults: 0, delivered: 0, cell_delivered: 0 };
   var api = window._aocV1358 = { counters: counters, cell_active: false, inner: null };
   var seq = 0;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }
   function fault(where, e) {
      counters.release_faults++;
      if (faultRows < 5) { faultRows++; jslog(TAG + ' release fault at ' + where + ' (kept for the next build): ' + errText(e)); }
   }
   function receipt(n) {
      if (api.cell_active) { counters.cell_delivered++; return; }
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V1358 DELIVERED #1 a workshop rebuild replaced its previous key and hover bindings (' + n
         + ' released) instead of adding to them');
   }

   // ---- body guard (V-683's normalization: whitespace and function heads, FNV-1a 32 + length) --------------------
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
   // ACE 0.9.6.23 show_team_workshop.js :1468-1647 (the pin V-683 uses). ACE's build does not call _super, so Ember
   // leaves it unwrapped; a wrapped or foreign function is refused.
   var ACE_BUILD = { fnv: '7b091542', len: 6131 };
   function isAceBuild(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return false; }
      var t = normText(fn);
      return t.length === ACE_BUILD.len && fnv1a(t) === ACE_BUILD.fnv;
   }
   function describe(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length + (fn.wrappedFunction ? ' (wrapped)' : '') + ' head="' + t.substring(0, 80) + '"';
   }

   // ---- the four sites ---------------------------------------------------------------------------------------------
   function sites(view) {
      var q = function (sel) { try { return view.$(sel).toArray(); } catch (e) { return []; } };
      return [
         { doc: true, els: [document], types: ['keyup', 'keydown'], ns: 'show_team_workshop', sel: null },
         { els: q('#craftButton'), types: ['mouseenter', 'mouseleave'], ns: '', sel: null },
         { els: q('.category'), types: ['mouseenter', 'mouseleave'], ns: '', sel: '.itemContainer' },
         { els: q('#searchInput'), types: ['keydown', 'keyup'], ns: '', sel: null }
      ];
   }
   // Every handler function bound on el, by events key (real jQuery stores mouseenter under mouseover with origType).
   function handlersOf(el) {
      var out = [];
      var ev = $._data(el, 'events');
      if (!ev) { return out; }
      for (var key in ev) {
         if (!hasOwn(ev, key) || !ev[key]) { continue; }
         for (var i = 0; i < ev[key].length; i++) {
            var h = ev[key][i];
            out.push({ fn: h.handler, type: h.origType || h.type || key, ns: h.namespace || '', sel: h.selector || null });
         }
      }
      return out;
   }
   function snapshot(list) {
      var snap = [];
      for (var s = 0; s < list.length; s++) {
         for (var e = 0; e < list[s].els.length; e++) {
            var el = list[s].els[e];
            var fns = handlersOf(el).map(function (h) { return h.fn; });
            snap.push({ el: el, fns: fns });
         }
      }
      return snap;
   }
   function before(snap, el, fn) {
      for (var i = 0; i < snap.length; i++) {
         if (snap[i].el === el) { return snap[i].fns.indexOf(fn) >= 0; }
      }
      return false;
   }
   // The handlers this build added at the four sites, matched by type, namespace and selector.
   function added(view, snap) {
      var list = sites(view);
      var out = [];
      for (var s = 0; s < list.length; s++) {
         var site = list[s];
         for (var e = 0; e < site.els.length; e++) {
            var el = site.els[e];
            var hs = handlersOf(el);
            for (var i = 0; i < hs.length; i++) {
               var h = hs[i];
               if (site.types.indexOf(h.type) < 0 || h.ns !== site.ns || h.sel !== site.sel) { continue; }
               if (before(snap, el, h.fn)) { continue; }
               out.push({ doc: !!site.doc, el: el, type: h.type, sel: site.sel, fn: h.fn, ns: site.ns });
            }
         }
      }
      return out;
   }

   function off(b) {
      $(b.el).off(b.type + (b.ns ? '.' + b.ns : ''), b.sel === null ? undefined : b.sel, b.fn);
   }
   // Move a document handler from the shared namespace to the view's own, wrapped so it releases itself once its view
   // is gone (ACE's own teardown no longer reaches it).
   function moveDoc(view, rec, b) {
      off(b);
      var ns = NS + rec.id;
      var inner = b.fn;
      var moved = { doc: true, el: document, type: b.type, sel: null, ns: ns, fn: null };
      moved.fn = function () {
         if (dead(view)) {
            $(document).off(moved.type + '.' + ns, undefined, moved.fn);
            counters.doc_self_released++;
            return undefined;
         }
         return inner.apply(this, arguments);
      };
      $(document).on(b.type + '.' + ns, moved.fn);
      counters.doc_moved++;
      return moved;
   }

   function owned(view) {
      if (!hasOwn(view, REC)) {
         // a view ACE built before install (it sets searchInput in the build) keeps ACE's behaviour
         var rec = { id: ++seq, stock: hasOwn(view, 'searchInput'), held: [] };
         if (rec.stock) { counters.stock_views++; }
         try { Object.defineProperty(view, REC, { value: rec, enumerable: false, configurable: true, writable: true }); }
         catch (e) { view[REC] = rec; }
      }
      return view[REC];
   }

   function after(view, rec, snap) {
      var fresh = added(view, snap);
      var keep = [];
      var released = 0;
      for (var i = 0; i < rec.held.length; i++) {
         try { off(rec.held[i]); released++; }
         catch (e) { fault('previous binding', e); keep.push(rec.held[i]); }
      }
      for (var j = 0; j < fresh.length; j++) {
         var b = fresh[j];
         if (b.doc) {
            try { b = moveDoc(view, rec, b); }
            catch (e2) { fault('document move', e2); }
         }
         keep.push(b);
      }
      rec.held = keep;
      counters.handlers_owned += fresh.length;
      counters.handlers_released += released;
      if (released > 0) { receipt(released); }
   }

   function wrap(inner) {
      var wrapped = function () {
         var view = this;
         counters.builds++;
         var rec = owned(view);
         if (rec.stock) {
            counters.stock_builds++;
            return inner.apply(view, arguments);
         }
         counters.owned_builds++;
         var snap = snapshot(sites(view));
         var threw = false, err = null, r;
         try { r = inner.apply(view, arguments); }
         catch (e) { threw = true; err = e; }
         try { after(view, rec, snap); }
         catch (e3) { fault('record', e3); }
         if (threw) { throw err; }
         return r;
      };
      wrapped._aocV1358Inner = inner;
      return wrapped;
   }

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthTeamCrafterView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthTeamCrafterView is not an Ember class'); }
      var P = C.proto();
      var live = P._build_workshop_ui;
      if (live && live._aocV1358Inner) { return skip('already applied (the prototype carries this wrapper)', 'installed'); }
      var v683 = window._aocV683;
      var kind;
      if (v683 && v683.build && live === v683.build) { kind = 'V-683 replica'; }
      else if (isAceBuild(live)) { kind = 'ACE body'; }
      else { return skip('_build_workshop_ui is neither ACE\'s pinned body nor V-683\'s replica: read ' + describe(live)); }
      if (typeof $ !== 'function' || typeof $._data !== 'function' || !$.fn || typeof $.fn.on !== 'function' || typeof $.fn.off !== 'function') {
         return skip('jQuery event internals missing');
      }
      var d = Object.getOwnPropertyDescriptor(P, '_build_workshop_ui');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype build slot is not a plain writable value'); }
      var w = wrap(live);
      try {
         P._build_workshop_ui = w;
         if (C.proto()._build_workshop_ui !== w) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._build_workshop_ui === w) { P._build_workshop_ui = live; } } catch (e2) {}
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.inner = live;
      counters.install_state = 'installed';
      var existing = 0;
      try {
         var ws = (App.workshopManager && App.workshopManager.workshops) || {};
         for (var k in ws) { if (hasOwn(ws, k) && ws[k]) { existing++; } }
      } catch (e3) {}
      jslog(TAG + ' INSTALLED (around the ' + kind + ' of _build_workshop_ui: a rebuild replaces its previous key and hover '
         + 'bindings, and each workshop keeps its own document key listener; existing workshops ' + existing
         + ' kept as built; default on; kill switch mods.aoc.v1358_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell drive it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply -------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   // V-683 replaces the build only if it still finds ACE's body, so this wrapper goes on after V-683 has decided.
   function waitReady(tries) {
      var v683 = window._aocV683;
      var decided = v683 && v683.counters && v683.counters.install_state !== 'none';
      if (window.App && App.StonehearthTeamCrafterView && decided) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 120) { skip(decided ? 'workshop class never became ready' : 'V-683 never decided -- fail-closed'); return; }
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
         query('mods.aoc.v1358_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1358_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e8b53b5f */
