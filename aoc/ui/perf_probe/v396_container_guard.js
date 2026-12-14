(window._aocUiEntries = window._aocUiEntries || []).push('v396_container_guard');
// V-396 (P6): ACE's App.ContainerView keeps `_viewLookup` and `_routeLookup` as plain objects ON THE PROTOTYPE
// (container_view.js:71-72), so the Game, Shell and Debug containers the root creates in one generation
// (root_view.js:81-103) read and write ONE shared map: addView (:93) stores the last writer of a constructor key
// whatever its owner, getView (:133-135) answers with it, and the route cleanup (:165-170) deletes the key
// unconditionally -- an older same-type child destroyed after a replacement deletes the replacement, possibly
// another container's. Direct addView children get no cleanup at all (a destroyed view stays referenced). Six
// first-party constructors are written from both Game and Shell (Settings, Save, two load-match views,
// multiplayer settings, Confirm).
// Fix (gate mods.aoc.v396_fix, default OFF until its CEF fixture and Codex's verdict; kill switch v396_fix=false;
// page-local, no server body, no save mutation, the global modalStack untouched):
//   * every live App.ContainerView gets OWN `_viewLookup`/`_routeLookup` objects rebuilt off-side from its direct
//     childViews. Key = String(child.constructor), stock's own coercion. A key is adopted when the shared entry is
//     this container's child; when the shared entry is foreign or dead, only when exactly one live local child
//     carries the key (two or more = ambiguous = the whole install is refused before any write); a key the shared
//     map does not hold at all is adopted only from a single live child (children never registered through addView,
//     e.g. citizen rows, stay out of the map exactly as stock answers getView for them). Modal overlays are excluded.
//     The existing route table is copied into every own table. Publication is synchronous and all-or-none; the class
//     reopen stays INERT (pure _super pass-through) until publication succeeded.
//   * instances created later adopt private maps in init after _super where the subclass does not override init;
//     Ember 1.8.1 binds a subclass's `_super` statically at mixin application, so Game/Debug/citizen-row subclasses
//     never reach a reopened init -- they adopt on their first addView/addRoutes/getView/handleRoute instead (no
//     children yet: empty view map, copied routes).
//   * addView clones the caller's options and injects an exact-child cleanup before delegating to stock ONCE
//     (propagateClicks / insertIndex preserved): the prior callback runs once with the same receiver and arguments,
//     its return and its throw preserved; afterwards the owner's entry is deleted only if it is this very child, and
//     when the prior route callback deleted a NEWER same-type entry that entry and its route name are restored --
//     never a third, reentrant replacement. Existing registered children receive the same owned cleanup.
//   * handleRoute clears a stale `_lastViewName` only when its owned lookup is absent, then delegates to stock.
// Pins: every wrapped or relied-upon ACE body by normalized body signature (FNV-1a + length; Chromium's
// `function (` spacing normalized on both sides; App.View.destroy read through Ember 1.8.1's recognised
// superWrapper), plus the two prototype maps as own plain writable objects. Any drift keeps stock with one SKIPPED
// row that prints the read signature. The mass_ui_census raw addView wrapper is such a drift by design.
// Bounded receipt: one `V396 DELIVERED #1` row the first time the owned cleanup removed a destroyed direct child's
// reference (the shipped path leaves it) or restored a newer child the shipped route cleanup deleted.
// Addendum 2026-12-11 (diagnostics 4622470a: 15 installs, 98 reports since 0.96.9): the game's own Debug Tools put the
// Lua console icon into the debug dock, a container inside the debug view (debug_dock.js addToDock -> the dock's
// addView), and the console's Esc looks it up in the debug view (lua_console.js:145). The shared table answered that;
// the per-container tables did not, so Esc stopped with "Cannot read property '$' of undefined" instead of closing the
// console. A miss in the debug view's own lookup for exactly the console icon class now answers the dock's own entry;
// every other lookup stays per container. Control bit mods.aoc.v396_dock_lookup=false (diagnosis only) restores the miss.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v396_fix';
   var counters = { installed: 0, install_state: 'none', containers_retrofitted: 0, children_owned: 0, routes_copied: 0,
                    unregistered_skipped: 0, inits: 0, adopted_late: 0, late_refused: 0, delegated_unowned: 0,
                    owned_destroyed: 0, addviews: 0, cleanups: 0,
                    stale_prevented: 0, newer_restored: 0, prior_callbacks: 0, prior_throws: 0, last_view_cleared: 0,
                    rollback: 0, delivered: 0, dock_icon: 0 };
   window._aocV396Guard = counters;
   var armed = false;
   var dockLookup = true;   // the addendum's control bit (mods.aoc.v396_dock_lookup=false: the 0.99.6 miss)
   var shared = null;    // the prototype maps captured at install (stock's single tables)
   var wrappers = null;  // the reopen props, kept to verify the wrappers landed
   // G-944 point 3: there is no global ledger. Ownership lives on the instance as an own slot holding that
   // instance's own undo record, so a container (and the children its record references) is released with the
   // container itself. Install keeps its records LOCALLY, only for the duration of the install transaction.
   var MARK = '_aocV396Owned';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function receipt(kind, detail) {
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('V396 DELIVERED #1 ' + kind + ' (' + detail + ')');
   }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }
   function idOf(c) { try { return (c && c.get) ? String(c.get('elementId')) : '?'; } catch (e) { return '?'; } }
   function shortKey(k) { return String(k).substring(0, 48); }

   // ---- body signatures (normalized source, FNV-1a 32; the V-484 form) ----------------------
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
   // Ember 1.8.1's superWrapper, pinned as WHOLE-BODY signatures in both shipped forms (G-951). The game's
   // ui/root/index.html loads js/libs/ember-1.8.1.min.js (SHA C6944C7F..., 387802 bytes, identical inside
   // mods/stonehearth.smod), whose wrapper normalises to 67af46d8/196; the unminified ember-1.8.1.js gives
   // ee49ae14/308. Until 2026-09-13 only the unminified value was pinned, so the guard refused every real boot
   // ("UNKNOWN OUTER WRAPPER 67af46d8/196") -- correctly fail-closed, but never installed. A marker-only test on
   // __nextSuper is NOT used: a foreign wrapper carrying that marker must still be refused.
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196, form: 'minified (ember-1.8.1.min.js, what the game loads)' },
      { fnv: 'ee49ae14', len: 308, form: 'unminified (ember-1.8.1.js, the reference file)' }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      var h = null;
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length !== w.len) { continue; }
         if (h === null) { h = fnv1a(outer); }
         if (h === w.fnv) { return true; }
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
   // ACE container_view.js 37FE0FE161013261732AC16C0A24108C3E209E048C6169EBD9F18D891293C0D8 and
   // view.js 8BC9590A78003E3BD50A05BFD0D4068E33881265107CB8F2A1154D139C0246D2 (tools/tests/v396_container_guard.test.js
   // recomputes them from the reference files).
   var SIGS = {
      addView: { fnv: 'c4721f0b', len: 771 },
      childDestroyed: { fnv: '1a7abe5c', len: 49 },
      getView: { fnv: '159ff4a1', len: 49 },
      addRoutes: { fnv: '0d3011c2', len: 109 },
      handleRoute: { fnv: 'f39be3ff', len: 639 },
      viewDestroy: { fnv: '61a33e1d', len: 644 }
   };
   function signatureMatches(name, fn) {
      var body = normBody(fn);
      if (!body) { return false; }
      var want = SIGS[name];
      return body.length === want.len && fnv1a(body) === want.fnv;
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 80) + '"';
      }
      var body = normBody(fn);
      if (!body) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 80) + '"';
   }

   function keyOf(child) {
      try { return String(child.constructor); } catch (e) { return null; }
   }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function isPlainObject(o) {
      return !!o && typeof o === 'object' && Object.getPrototypeOf(o) === Object.prototype;
   }
   function plainWritableSlot(obj, name) {
      var d = Object.getOwnPropertyDescriptor(obj, name);
      return !!d && hasOwn(d, 'value') && d.writable === true && d.configurable === true;
   }
   function isOverlay(kid) {
      if (kid && kid.modalView && kid.modalView.modalOverlay === kid) { return true; }
      var T = window.App && App.StonehearthModalOverlayView;
      return !!(T && kid instanceof T);
   }
   function copyOf(o) { var c = {}; for (var k in o) { if (hasOwn(o, k)) { c[k] = o[k]; } } return c; }

   // ---- the container's own release, installed on the INSTANCE, not on a class ------------------------------
   // G-944 point 1: a subclass created BEFORE install with its own destroy captured its _super statically, so a
   // reopened base destroy never runs for it (the same problem as init). Measured in the fixture: such a subclass
   // reaches neither the reopened ContainerView.destroy NOR App.View.destroy's childDestroyedCb call, because its
   // captured _super points past both. The only seam that always runs is the instance's own destroy, so the
   // release is installed as an OWN property of the adopted container, delegating to whatever it shadows.
   function makeSelfRelease(container, prior) {
      var release = function () {
         try { releaseOwned(this); }
         catch (e2) { jslog(TAG + ' self-release fault (ignored, stock state kept): ' + (e2 && e2.message)); }
         // delegate to the destroy this own slot shadows: the instance's class chain, untouched
         if (typeof prior === 'function') { return prior.apply(this, arguments); }
         var proto = Object.getPrototypeOf(this);
         return (proto && typeof proto.destroy === 'function') ? proto.destroy.apply(this, arguments) : undefined;
      };
      release._aocV396 = true;
      release._aocV396Self = true;
      return release;
   }

   // ---- the owned cleanup: exact child, prior callback once, newer entry restored ---------------------------
   // `this` is the destroyed child (App.View.destroy calls this.childDestroyedCb() after its _super, view.js:43-45).
   function makeCleanup(owner, key, prior) {
      var cleanup = function () {
         var child = this;
         var map = owner ? owner._viewLookup : null;
         var beforeEntry = map ? map[key] : undefined;
         var beforeLast = owner ? owner._lastViewName : undefined;
         counters.cleanups++;
         var result, threw = false, error;
         if (prior !== undefined && prior !== null) {
            counters.prior_callbacks++;
            try { result = (typeof prior === 'function') ? prior.apply(this, arguments) : prior(); }
            catch (e) { threw = true; error = e; counters.prior_throws++; }
         }
         try {
            if (armed && map) {
               var now = map[key];
               if (now === child) {
                  // the shipped direct path leaves this reference behind
                  delete map[key];
                  counters.stale_prevented++;
                  receipt('owned cleanup removed a destroyed direct child\'s lookup entry', 'key ' + shortKey(key) + ' owner ' + idOf(owner));
               } else if (now === undefined && beforeEntry !== undefined && beforeEntry !== child && !dead(beforeEntry)) {
                  // the prior (route) callback deleted a NEWER same-type child's entry: restore it and its route name
                  map[key] = beforeEntry;
                  if (beforeLast !== undefined && owner._lastViewName === undefined) { owner._lastViewName = beforeLast; }
                  counters.newer_restored++;
                  receipt('newer same-type child restored after the shipped route cleanup deleted it', 'key ' + shortKey(key) + ' owner ' + idOf(owner));
               }
               // a third, reentrant replacement (`now` is another live child) is never overwritten
            }
         } catch (e2) { jslog(TAG + ' cleanup fault (ignored, stock state kept): ' + (e2 && e2.message)); }
         if (threw) { throw error; }
         return result;
      };
      cleanup._aocV396 = true;
      return cleanup;
   }

   // ---- off-side reconstruction of one container's maps (throws on any ambiguity) ------------------------------
   function proposeFor(container) {
      var id = idOf(container);
      if (Object.getOwnPropertyDescriptor(container, '_viewLookup') || Object.getOwnPropertyDescriptor(container, '_routeLookup')) {
         throw new Error('container ' + id + ' already carries an own lookup slot');
      }
      if (!Object.isExtensible(container)) { throw new Error('container ' + id + ' is not extensible'); }
      var kids = (container.get && container.get('childViews')) || [];
      var byKey = {};
      var order = [];
      for (var i = 0; i < kids.length; i++) {
         var k = kids[i];
         if (dead(k) || isOverlay(k)) { continue; }
         var key = keyOf(k);
         if (key === null) { throw new Error('unreadable constructor key on a child of ' + id); }
         if (!hasOwn(byKey, key)) { byKey[key] = []; order.push(key); }
         byKey[key].push(k);
      }
      var viewMap = {};
      var owned = [];
      var skipped = 0;
      for (var j = 0; j < order.length; j++) {
         var K = order[j];
         var locals = byKey[K];
         var entry = hasOwn(shared.view, K) ? shared.view[K] : undefined;
         var pick = null;
         if (entry !== undefined && locals.indexOf(entry) >= 0) {
            pick = entry;                                   // the shared entry is this container's child
         } else if (entry !== undefined) {
            if (locals.length !== 1) {                      // foreign or dead entry and no unique local child
               throw new Error('ambiguous same-type live children (' + locals.length + ') for ' + shortKey(K) + ' on ' + id);
            }
            pick = locals[0];
         } else if (locals.length === 1) {
            pick = locals[0];                               // unregistered or cleanup-erased single child
         } else {
            skipped++;                                      // never registered (e.g. rows): stock answers undefined too
         }
         if (pick) { viewMap[K] = pick; owned.push({ child: pick, key: K }); }
      }
      return { container: container, viewMap: viewMap, routeMap: copyOf(shared.route), owned: owned, skipped: skipped };
   }

   function liveContainers() {
      var out = [];
      var seen = {};
      var seenList = [];
      function mark(v) {
         var g = null;
         try { g = (window.Ember && typeof Ember.guidFor === 'function') ? Ember.guidFor(v) : null; } catch (e) { g = null; }
         if (g !== null && g !== undefined) { if (seen[g]) { return false; } seen[g] = true; return true; }
         if (seenList.indexOf(v) >= 0) { return false; }
         seenList.push(v); return true;
      }
      function walk(v, depth) {
         if (!v || typeof v !== 'object' || depth > 64 || !mark(v)) { return; }
         if (v instanceof App.ContainerView && !dead(v)) { out.push(v); }
         var kids = (v.get && v.get('childViews')) || [];
         for (var i = 0; i < kids.length; i++) { walk(kids[i], depth + 1); }
      }
      walk(App.gameView, 0); walk(App.shellView, 0); walk(App.debugView, 0);
      var all = (window.Ember && Ember.View && Ember.View.views) || {};
      for (var id in all) { if (hasOwn(all, id)) { walk(all[id], 0); } }
      return out;
   }

   // Publication of one proposal. G-943: the undo record must exist and be registered with the caller BEFORE the
   // first write, and every slot that will be written is preflighted first -- otherwise a refusal partway through
   // (a read-only childDestroyedCb, a non-writable lookup slot) leaves the container half-converted while the
   // install reports `rolled_back`. `sink` receives the record before any mutation happens.
   function preflight(p) {
      // the two own lookup slots must be creatable/writable on this instance
      if (!Object.isExtensible(p.container)) { throw new Error('container ' + idOf(p.container) + ' is not extensible'); }
      var names = ['_viewLookup', '_routeLookup'];
      for (var i = 0; i < names.length; i++) {
         var d = Object.getOwnPropertyDescriptor(p.container, names[i]);
         if (d && !(hasOwn(d, 'value') && d.writable === true && d.configurable === true)) {
            throw new Error('own ' + names[i] + ' on ' + idOf(p.container) + ' is not a plain writable slot');
         }
      }
      // the container's OWN destroy slot is written too (its self-release), so it is preflighted with the same
      // rule as the children's callbacks (G-944 point 1)
      var own = Object.getOwnPropertyDescriptor(p.container, 'destroy');
      if (own && !(hasOwn(own, 'value') && own.writable === true && own.configurable === true)) {
         throw new Error('destroy on container ' + idOf(p.container) + ' is not writable');
      }
      if (typeof p.container.destroy !== 'function') {
         throw new Error('container ' + idOf(p.container) + ' has no destroy to delegate to');
      }
      // the ownership marker is written last but must be provable before anything is touched
      var mk = Object.getOwnPropertyDescriptor(p.container, MARK);
      if (mk && !(hasOwn(mk, 'value') && mk.writable === true && mk.configurable === true)) {
         throw new Error('own ' + MARK + ' on ' + idOf(p.container) + ' is not a plain writable slot');
      }
      // every child callback slot we intend to replace must be writable and configurable
      var writable = [];
      for (var n = 0; n < p.owned.length; n++) {
         var child = p.owned[n].child;
         if (child.childDestroyedCb && child.childDestroyedCb._aocV396) { continue; }
         if (!child || typeof child !== 'object' || !Object.isExtensible(child)) {
            throw new Error('child of ' + idOf(p.container) + ' is not extensible');
         }
         var cd = Object.getOwnPropertyDescriptor(child, 'childDestroyedCb');
         if (cd && !(hasOwn(cd, 'value') && cd.writable === true && cd.configurable === true)) {
            throw new Error('childDestroyedCb on a child of ' + idOf(p.container) + ' is not writable');
         }
         writable.push({ child: child, key: p.owned[n].key });
      }
      return writable;
   }
   function publishOne(p, sink) {
      var writable = preflight(p);   // throws before any mutation
      var rec = { container: p.container, viewMap: p.viewMap, routeMap: p.routeMap, children: [], self: null, committed: false };
      if (typeof sink === 'function') { sink(rec); }   // rollback ownership registered BEFORE the first write
      p.container._viewLookup = p.viewMap;
      p.container._routeLookup = p.routeMap;
      // the container's self-release, so normal destruction of ANY container subclass drops our ownership
      if (!(p.container.destroy && p.container.destroy._aocV396Self)) {
         var hadOwnDestroy = hasOwn(p.container, 'destroy');
         rec.self = { prior: hadOwnDestroy ? p.container.destroy : null, had: hadOwnDestroy };
         p.container.destroy = makeSelfRelease(p.container, rec.self.prior);
      }
      for (var n = 0; n < writable.length; n++) {
         var child = writable[n].child;
         rec.children.push({ child: child, prior: child.childDestroyedCb, had: hasOwn(child, 'childDestroyedCb') });
         child.childDestroyedCb = makeCleanup(p.container, writable[n].key, child.childDestroyedCb);
         counters.children_owned++;
      }
      var rc = 0; for (var rk in p.routeMap) { if (hasOwn(p.routeMap, rk)) { rc++; } }
      counters.routes_copied += rc;
      counters.unregistered_skipped += p.skipped;
      // G-944: ownership is proved by an OWN marker holding this instance, never by an inherited truthy value.
      // The record is the marker's value, so `isOwned` can require identity and no global list is needed.
      setOwnMarker(p.container, rec);
      return rec;
   }
   // G-944 point 2: the marker must be an OWN slot whose value is this instance's own record. A read-only marker
   // inherited from a prototype would otherwise make a container look adopted (or make adoption refuse while both
   // own maps stay installed), so the marker is preflighted like any other slot and written before nothing else.
   function setOwnMarker(container, rec) {
      var d = Object.getOwnPropertyDescriptor(container, MARK);
      if (d && !(hasOwn(d, 'value') && d.writable === true && d.configurable === true)) {
         throw new Error('own ' + MARK + ' on ' + idOf(container) + ' is not a plain writable slot');
      }
      container[MARK] = rec;
      if (!hasOwn(container, MARK) || container[MARK] !== rec) {
         throw new Error(MARK + ' on ' + idOf(container) + ' did not take an own value (inherited read-only marker)');
      }
   }
   function undoOne(rec) {
      // A committed record has already released its rollback material: its child callbacks are no longer ours to
      // restore, so undoing it would be a guess. Only its own slots and marker are removed.
      var committed = !!(rec && rec.committed);
      try {
         if (rec.container._viewLookup === rec.viewMap) { delete rec.container._viewLookup; }
         if (rec.container._routeLookup === rec.routeMap) { delete rec.container._routeLookup; }
      } catch (e) {}
      if (!committed) {
         for (var i = 0; i < rec.children.length; i++) {
            var c = rec.children[i];
            try {
               if (c.child.childDestroyedCb && c.child.childDestroyedCb._aocV396) {
                  if (c.had) { c.child.childDestroyedCb = c.prior; } else { delete c.child.childDestroyedCb; }
               }
            } catch (e2) {}
         }
      }
      if (rec.self) {
         try {
            if (rec.container.destroy && rec.container.destroy._aocV396Self) {
               if (rec.self.had) { rec.container.destroy = rec.self.prior; } else { delete rec.container.destroy; }
            }
         } catch (e4) {}
         rec.self = null;
      }
      // the record holds this container's children; dropping it releases them with the container (G-944 point 3)
      rec.children.length = 0;
      try { delete rec.container[MARK]; } catch (e3) {}
   }
   // An owned container is one this page actually converted. Two own slots alone are NOT proof of AOC ownership
   // (G-943), and neither is an inherited marker (G-944): the marker must be this instance's OWN record.
   function isOwned(inst) {
      if (!inst || !hasOwn(inst, MARK)) { return false; }
      var rec = inst[MARK];
      return !!rec && rec.container === inst && hasOwn(inst, '_viewLookup') && hasOwn(inst, '_routeLookup');
   }
   // G-945: the children references in an undo record are ROLLBACK MATERIAL, not ownership state. They exist only
   // to restore prior callbacks if the install fails, so they must be held no longer than the transaction that
   // could still fail. Committing a record drops them, leaving only what ownership actually needs: the instance,
   // its two maps, and the destroy delegate. A destroyed child is then referenced by nothing of ours while its
   // parent lives. Commit is called after the LAST point at which the install could still roll back.
   function commitRecord(rec) {
      if (!rec || rec.committed) { return; }
      rec.children.length = 0;
      rec.committed = true;
   }
   // Release an owned container: drop its children references and its marker. Called from the destroy seam for
   // every owned container, whichever class's destroy actually runs (G-944 point 1).
   function releaseOwned(inst) {
      if (!isOwned(inst)) { return false; }
      var rec = inst[MARK];
      rec.children.length = 0;
      rec.self = null;
      try { delete inst[MARK]; } catch (e) { inst[MARK] = null; }
      counters.owned_destroyed++;
      return true;
   }

   // lazy adoption for instances created after install (their own init may never reach the reopened one)
   // G-944 point 2: late adoption is transactional. Its own undo record is registered before the first write and
   // applied if any later step throws, so a refusal never leaves the container with our maps installed.
   function adopt(inst, why) {
      if (isOwned(inst)) { return true; }
      if (inst._aocV396Refused) { return false; }
      var local = null;
      try {
         publishOne(proposeFor(inst), function (rec) { local = rec; });
         // late adoption is its own one-container transaction: past this point nothing can still roll it back,
         // so its rollback material is released immediately (G-945)
         commitRecord(local);
         counters.adopted_late++;
         return true;
      } catch (e) {
         if (local) { try { undoOne(local); } catch (e2) {} }
         try { inst._aocV396Refused = true; } catch (e3) {}
         counters.late_refused++;
         jslog(TAG + ' late adoption refused at ' + why + ' for ' + idOf(inst) + ' (stock tables kept for it): ' + (e && e.message));
         return false;
      }
   }

   // ---- the reopen (inert until armed) ---------------------------------------------------------------------
   function makeWrappers() {
      return {
         init: function () {
            var r = this._super.apply(this, arguments);
            if (armed) { counters.inits++; if (!adopt(this, 'init')) { counters.delegated_unowned++; } }
            return r;
         },
         // G-943: when adoption is refused (or was never proved), every wrapper delegates to the original with the
         // ORIGINAL arguments -- no options clone, no injected callback, no _lastViewName mutation. Two own slots
         // are not proof of AOC ownership, so isOwned() is the only admission test.
         addView: function (type, options, propagateClicks, insertIndex) {
            if (!armed) { return this._super(type, options, propagateClicks, insertIndex); }
            counters.addviews++;
            if (!adopt(this, 'addView')) {
               counters.delegated_unowned++;
               return this._super(type, options, propagateClicks, insertIndex);
            }
            var key = null;
            try { key = String(type); } catch (e) { key = null; }
            var opts = copyOf(options || {});
            opts.childDestroyedCb = makeCleanup(this, key, opts.childDestroyedCb);
            return this._super(type, opts, propagateClicks, insertIndex);
         },
         getView: function (type) {
            if (armed && !adopt(this, 'getView')) { counters.delegated_unowned++; }
            var found = this._super(type);
            // Debug Tools' console icon lives in the debug dock inside the debug view; the shared table answered it
            if (found === undefined && armed && dockLookup && window.App && type !== undefined && this === App.debugView
                  && App.debugDock && App.debugDock !== this && type === App.StonehearthLuaConsoleIcon) {
               var inDock = App.debugDock.getView(type);
               if (inDock !== undefined) {
                  counters.dock_icon++;
                  return inDock;
               }
            }
            return found;
         },
         addRoutes: function (routeLookup) {
            if (armed && !adopt(this, 'addRoutes')) { counters.delegated_unowned++; }
            return this._super(routeLookup);
         },
         handleRoute: function (route, options) {
            if (armed) {
               if (!adopt(this, 'handleRoute')) {
                  counters.delegated_unowned++;
                  return this._super(route, options);   // untouched: no stale-last-view repair on a stock container
               }
               if (this._lastViewName) {
                  var T = window.App ? App[this._lastViewName] : undefined;
                  var map = this._viewLookup;
                  var entry = (T !== undefined && map) ? map[String(T)] : undefined;
                  if (entry === undefined) {
                     delete this._lastViewName;   // stock would dereference getView(undefined).$()
                     counters.last_view_cleared++;
                  }
               }
            }
            return this._super(route, options);
         },
         // A second, belt-and-braces release for containers whose class DOES reach this reopened destroy. The
         // primary path is the instance's own childDestroyedCb (makeSelfRelease), which also reaches subclasses
         // that captured their _super before install (G-944 point 1). releaseOwned is idempotent.
         destroy: function () {
            if (armed) { try { releaseOwned(this); } catch (e) {} }
            return this._super.apply(this, arguments);
         }
      };
   }

   // ---- install: pins, proposals, publication (all-or-none) ---------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      if (!window.App || !App.ContainerView || !App.View || !App.gameView || !App.shellView) {
         return skip('App.ContainerView / roots not ready');
      }
      var C = App.ContainerView;
      if (typeof C.proto !== 'function' || typeof C.reopen !== 'function') { return skip('App.ContainerView is not an Ember class'); }
      var P = C.proto();
      var VP = App.View.proto();
      var names = ['addView', 'childDestroyed', 'getView', 'addRoutes', 'handleRoute'];
      for (var i = 0; i < names.length; i++) {
         if (!signatureMatches(names[i], P[names[i]])) {
            return skip('ContainerView.' + names[i] + ' body signature differs: read ' + describeBody(P[names[i]]));
         }
      }
      if (!signatureMatches('viewDestroy', VP.destroy)) {
         return skip('App.View.destroy body signature differs: read ' + describeBody(VP.destroy));
      }
      if (!plainWritableSlot(P, '_viewLookup') || !plainWritableSlot(P, '_routeLookup') || !isPlainObject(P._viewLookup) || !isPlainObject(P._routeLookup)) {
         return skip('the prototype lookup maps are not the shipped plain writable objects');
      }
      if (P._aocV396) { return skip('already applied on this page (prototype mark)'); }
      shared = { view: P._viewLookup, route: P._routeLookup };
      // Off-side proposals for every live container: any refusal keeps stock before a single write. G-943: the
      // descriptor preflight of EVERY proposal runs here too, so a refusal on the last container cannot leave the
      // first one already converted.
      var proposals = [];
      try {
         var live = liveContainers();
         for (var j = 0; j < live.length; j++) { proposals.push(proposeFor(live[j])); }
         for (var pf = 0; pf < proposals.length; pf++) { preflight(proposals[pf]); }
      } catch (e) {
         counters.rollback++;
         shared = null;
         return skip('retrofit refused before any write: ' + (e && e.message));
      }
      // publication: own maps + owned cleanups (undoable), then the reopen (its wrappers stay inert until `armed`)
      var records = [];
      try {
         // the sink registers each undo record with `records` BEFORE publishOne makes its first write (G-943)
         for (var k = 0; k < proposals.length; k++) { publishOne(proposals[k], function (rec) { records.push(rec); }); }
         wrappers = makeWrappers();
         C.reopen(wrappers);
         P = C.proto();
         var check = ['init', 'addView', 'getView', 'addRoutes', 'handleRoute', 'destroy'];
         for (var m = 0; m < check.length; m++) {
            if (!P[check[m]] || P[check[m]].wrappedFunction !== wrappers[check[m]]) {
               throw new Error('reopen did not land on ' + check[m]);
            }
         }
         P._aocV396 = true;
         armed = true;
      } catch (e2) {
         for (var r = records.length - 1; r >= 0; r--) { undoOne(records[r]); }
         armed = false;
         shared = null;
         counters.rollback++;
         return skip('publication fault, rolled back, wrappers inert: ' + (e2 && e2.message), 'rolled_back');
      }
      // The transaction is now past its last possible rollback: the reopen landed and `armed` is set. Release the
      // rollback material every record was holding, so no destroyed child stays referenced by us (G-945).
      for (var cm = 0; cm < records.length; cm++) { commitRecord(records[cm]); }
      counters.containers_retrofitted = proposals.length;
      counters.installed = 1;
      counters.install_state = 'installed';
      // The INSTALLED reason stays count-free (the installs baseline compares it byte-exact); the install-time
      // counts depend on how many containers exist at that moment and go to their own row.
      jslog(TAG + ' INSTALLED (per-container view/route lookup maps: live containers retrofitted off-side, '
         + 'registered children owned, unregistered keys left out, routes copied per instance; '
         + 'addView injects an exact-child cleanup with the prior callback preserved and newer same-type entries restored; '
         + 'handleRoute clears a stale last view only when its owned lookup is absent; later instances adopt on init or first use; '
         + 'kill switch mods.aoc.v396_fix=false)');
      jslog(TAG + ' RETROFIT containers=' + proposals.length + ' children_owned=' + counters.children_owned
         + ' unregistered_skipped=' + counters.unregistered_skipped);
      return true;
   }

   window._aocV396Install = install;   // exposed for the offline suite and the CEF fixture (one install per page)

   // ---- gate: master, then the fix flag (default ON, kill switch =false), fail-closed on a missing reply --------
   var attempts = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitRoots(cb, tries) {
      if (window.App && App.gameView && App.shellView && App.ContainerView) { cb(); return; }
      if (tries > 60) { jslog(TAG + ' SKIPPED (roots never ready)'); return; }
      setTimeout(function () { waitRoots(cb, tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)');
            return;
         }
         if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
         query('mods.aoc.v396_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)');
               return;
            }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v396_fix=false)'); return; }
            // the addendum's control bit; an unanswered reply keeps the addendum on
            query('mods.aoc.v396_dock_lookup', function (ok3, v3) { dockLookup = !(ok3 && v3 === false); });
            // Default ON (fix-closure path, valid fix/control pair 2026-09-14, G-951 GO_BUILD): an unset key installs,
            // mods.aoc.v396_fix=false is the kill switch, and an unanswered config reply still fails closed above.
            waitRoots(function () { try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + (e && e.message) + ')'); } }, 0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a8633d31 */
