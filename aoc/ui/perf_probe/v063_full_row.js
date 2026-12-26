(window._aocUiEntries = window._aocUiEntries || []).push('v063_full_row');
// V-063 full-row owner (G-914 contract; default ON since 2026-09-28 (G-987 after the C-900/C-902 cells), kill switch
// mods.aoc.v063_full_broker=false; master patches_enabled).
// ACE's Citizens manager traces every citizen through its own population projection, and every row of it
// (App.StonehearthCitizenTasksRowView, uri = the citizen) builds a second complete entity trace through
// App.View._updatedUri plus a third mood pipe (get_mood_datastore + RadiantTrace). The manager lives hidden for
// the whole session (showCitizenManager(hideOnCreate)), so all three exist all game long.
//
// Owned rows are served from the manager's own expanded entry instead:
//  - rows are created by the manager's container with an owner token; the row's _updatedUri binds the parent
//    entry and builds NO trace; its _update is ACE's body without the mood RPC (mood comes from an immutable
//    snapshot of the parent's happiness projection) and without the per-row initial selection RPC (the manager
//    asks once per generation: the world's selected member wins, else the first row); one namespaced selection
//    listener per manager replaces the per-row listeners;
//  - child progress inside the parent graph is silent at its ancestors (RadiantTrace notifies a parent once;
//    entity re-expansion replaces the member in place), so every expansion of the manager's own trace is tapped
//    BEFORE traceUri and queues ONE coalesced flush that rebinds replaced members and, for the same member,
//    compares an immutable digest of every consumed field and a mood snapshot (new object on a change). A child that
//    progressed was written with Ember set into the SHARED entry, which the row's model chains already observe; only
//    a failed child deletes its key silently, so notifyPropertyChange('model') runs only after such a failure. A
//    digest commits only after its publication returned. With V-1060 routing (mods.aoc.v1060_route) a flush digests
//    only the members whose expansions reported progress; failures, unrouted progress, reveal and retries digest all;
//  - a hidden manager caches; show() reconciles before the original show reveals the view;
//  - a row the owner cannot serve returns to the stock path for good (own trace, stock mood, stock listener);
//  - the manager's replaced/destroyed parent graph is fenced (old top deferred silent, old taps inert) and, when
//    the graph has R295's node shape, every node's destroy is confirmed by its _dead flag with a bounded retry
//    over the union of the captured nodes and the live registry; an unknown shape keeps stock destroy semantics.
// Installs only at the fresh-page readiness boundary (ui_page_gate.js) after a full-body preflight of every
// function it wraps or replicates; any drift or foreign wrapper is SKIP with stock untouched. Client-local and
// save-neutral; no multiplayer parity or performance claim. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v063_full_row';
   var GATE = 'mods.aoc.v063_full_broker';
   var RETRY_MS = [1000, 2000, 4000, 8000, 8000, 8000];

   var active = false;          // package installed (wrappers delegate to stock while false)
   var ownerSeq = 0;
   var delivered = 0;
   var errRows = 0;
   var C = {
      managers: 0, owned_rows: 0, bound: 0, rebinds: 0, digest_notify: 0, digest_shared: 0, mood_set: 0, flushes: 0,
      flush_hidden: 0, queued: 0, taps: 0, silent_taps: 0, stale_taps: 0, reveal_flushes: 0, selection_rpc: 0, selection_applied: 0,
      selection_stale: 0, selection_events: 0, fallback_rows: 0, row_traces_stock: 0, unregistered: 0, put_back: 0,
      retire_owned: 0, retire_stock_shape: 0, retire_confirmed: 0, retire_debt: 0, retire_failed: 0, err: 0,
      route_taps_member: 0, route_taps_all: 0, route_full_flushes: 0, route_checked: 0, route_skipped: 0,
      route_would_skip: 0, route_changed: 0, route_missed: 0,
      route_all_ctx: 0, route_all_no_node: 0, route_all_node_all: 0, route_all_node_unrouted: 0, route_self_hits: 0
   };
   var allSamples = 0;
   // V-1060 per-member routing: fix (mods.aoc.v1060_route=true) digests only rows whose member reported progress;
   // census (mods.aoc.v1060_census=true) digests every row and counts a change outside the routed set.
   var ROUTE = { fix: false, census: false };
   var ALL = { all: true };
   var M = { counters: C, owners: [], route: ROUTE };
   window._aocV063 = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function errRow(what, e) {
      C.err++;
      if (errRows < 5) { errRows++; jslog(TAG + ' ERROR ' + what + ': ' + (e && e.message ? e.message : e)); }
   }

   // ---- pins ------------------------------------------------------------------------------------
   // Normalised function text (ui_page_gate.normalise) -> djb2 hash:length. Computed from the loaded sources by
   // tools/tests/v063_full_row.test.js; ACE row/manager/container bodies are read from the class's OWN mixin (the
   // extend() hash), so an earlier reopen by another module cannot hide a drifted ACE body.
   var PINS = {
      view: {
         _updatedUri: '8ee1251b:218', _setRootTrace: '4d97f772:187',
         _setModel: '2ea1a224:262', _destroyRadiantTrace: '5b901388:89'
      },
      addView: 'd99664c:603',
      row: {
         _update: '3e541a7c:1041', didInsertElement: 'c43a8576:648',
         willDestroyElement: '35346553:397', _onEntitySelected: '44f9c873:83',
         _selectRow: 'b7faf4aa:299', _isFirstRow: 'd834145:211', updateRow: '45bae7e9:148'
      },
      citizens: { init: 'a4181bd6:233', show: '1d8bc8cb:64', _updateCitizensArray: 'ee0ac5ed:159' },
      container: { constructRowViewArgs: '8d8e6dc8:106', updateRows: 'cbb5c232:263', removeRow: '8b78e0d5:274' },
      base: { addRow: '9b35ea9a:65', getRowChanges: 'eee99a77:473', updateRows: 'ea93585c:421' },
      trace: { _expand_object: '53f38326:316', traceUri: 'c97397f2:153', destroy: 'b845937a:58', _destroyAllTraces: 'bb3321e:109' },
      z24_update: '65c5d188:661'
   };
   M.PINS = PINS;
   var ROW_COMPONENTS = {
      'stonehearth:buffs': {}, 'stonehearth:unit_info': {}, 'stonehearth:commands': {}, 'stonehearth:ai': { 'status_text_data': {} },
      'stonehearth:job': { 'curr_job_controller': {} }, 'stonehearth:crafter': { 'workshop': {} }, 'stonehearth:attributes': {},
      'stonehearth:work_order': {}, 'stonehearth:traits': { 'traits': { '*': {} } }, 'stonehearth:expendable_resources': {},
      'stonehearth:incapacitation': { 'sm': {} }
   };
   var PARENT_STAR = {
      'stonehearth:buffs': {}, 'stonehearth:unit_info': {}, 'stonehearth:commands': {}, 'stonehearth:ai': { 'status_text_data': {} },
      'stonehearth:job': { 'curr_job_controller': {} }, 'stonehearth:crafter': { 'workshop': {} }, 'stonehearth:attributes': {},
      'stonehearth:work_order': {}, 'stonehearth:happiness': {}, 'stonehearth:traits': { 'traits': { '*': {} } },
      'stonehearth:expendable_resources': {}, 'stonehearth:incapacitation': { 'sm': {} }
   };
   M.ROW_COMPONENTS = ROW_COMPONENTS;
   M.PARENT_STAR = PARENT_STAR;

   function h32(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) { h = ((h << 5) + h + s.charCodeAt(i)) | 0; }
      return (h >>> 0).toString(16) + ':' + s.length;
   }
   function norm(fn) { return window._aocPageGate.normalise(fn); }
   function pinOf(fn) { return typeof fn === 'function' ? h32(norm(fn)) : null; }
   M.pinOf = function (fn) { return pinOf(fn); };
   function sameShape(a, b) {
      if (!a || !b || typeof a !== 'object' || typeof b !== 'object') { return false; }
      var ka = Object.keys(a).sort(), kb = Object.keys(b).sort();
      if (ka.join('|') !== kb.join('|')) { return false; }
      for (var i = 0; i < ka.length; i++) { if (!sameShape(a[ka[i]], b[ka[i]])) { return false; } }
      return true;
   }
   M.sameShape = sameShape;
   // the class's own extend() hash and every mixin that defines `key`
   function mixinsOf(Class) {
      var pm = Class && Class.PrototypeMixin;
      var out = [];
      (function walk(m) {
         if (!m) { return; }
         if (m.properties) { out.push(m.properties); }
         var l = m.mixins || [];
         for (var i = 0; i < l.length; i++) { if (l[i] && l[i] !== (Class.superclass && Class.superclass.PrototypeMixin)) { walk(l[i]); } }
      })(pm);
      return out;
   }
   function ownHash(Class, marker) {
      var list = mixinsOf(Class);
      for (var i = 0; i < list.length; i++) { if (marker(list[i])) { return list[i]; } }
      return null;
   }
   function holders(Class, key) {
      var list = mixinsOf(Class), n = [];
      for (var i = 0; i < list.length; i++) { if (Object.prototype.hasOwnProperty.call(list[i], key)) { n.push(list[i][key]); } }
      return n;
   }
   M._mixinsOf = mixinsOf;

   // ---- consumed fields ------------------------------------------------------------------------------------
   function at(o, path) {
      for (var i = 0; i < path.length; i++) { if (o === null || o === undefined) { return o; } o = o[path[i]]; }
      return o;
   }
   // Plain, bounded, cycle-safe copy for digest text (Ember objects keep their state in own enumerable props).
   function plain(v, depth, seen) {
      if (v === null || v === undefined || typeof v !== 'object') { return typeof v === 'function' ? '<fn>' : v; }
      if (depth > 5) { return '<deep>'; }
      if (seen.indexOf(v) >= 0) { return '<cycle>'; }
      seen.push(v);
      var out;
      if (Array.isArray(v)) {
         out = [];
         for (var i = 0; i < v.length; i++) { out.push(plain(v[i], depth + 1, seen)); }
      } else {
         out = {};
         var keys = Object.keys(v).sort();
         for (var k = 0; k < keys.length; k++) {
            if (keys[k].indexOf('__ember') === 0 || keys[k] === 'toString') { continue; }
            out[keys[k]] = plain(v[keys[k]], depth + 1, seen);
         }
      }
      seen.pop();
      return out;
   }
   var ATTRS = ['mind', 'body', 'spirit', 'max_guts', 'max_health', 'effective_max_health_percent'];
   var SCALARS = [
      ['__self'], ['uri'], ['player_id'],
      ['stonehearth:job', 'class_icon'], ['stonehearth:job', 'curr_job_name'], ['stonehearth:job', 'job_uri'], ['stonehearth:job', 'job_index'],
      ['stonehearth:job', 'curr_job_controller', 'is_combat_class'],
      ['stonehearth:unit_info', 'display_name'], ['stonehearth:unit_info', 'custom_name'], ['stonehearth:unit_info', 'description'],
      ['stonehearth:expendable_resources', 'resources', 'health'], ['stonehearth:expendable_resources', 'resources', 'guts'],
      ['stonehearth:incapacitation', 'sm', 'current_state'], ['stonehearth:ai', 'status_text_key'],
      ['stonehearth:work_order', 'working_for'], ['stonehearth:happiness', 'current_happiness'], ['stonehearth:happiness', 'mood']
   ];
   // Every field the pinned row template, row observers, computed properties and the manager's sort read.
   function digest(entry) {
      var d = [];
      for (var i = 0; i < SCALARS.length; i++) { var v = at(entry, SCALARS[i]); d.push(v === undefined ? '<u>' : v); }
      for (var a = 0; a < ATTRS.length; a++) {
         var attr = at(entry, ['stonehearth:attributes', 'attributes', ATTRS[a]]);
         d.push(attr === undefined ? '<u>' : attr === null ? null : [attr.effective_value === undefined ? '<u>' : attr.effective_value,
            attr.user_visible_value === undefined ? '<u>' : attr.user_visible_value]);
      }
      d.push(plain(at(entry, ['stonehearth:ai', 'status_text_data']), 0, []));
      d.push(plain(at(entry, ['stonehearth:work_order', 'work_order_statuses']), 0, []));
      d.push(plain(at(entry, ['stonehearth:work_order', 'work_order_refs']), 0, []));
      var poison = at(entry, ['stonehearth:buffs', 'buffs_by_category', 'poison']);
      d.push(poison && typeof poison === 'object' ? Object.keys(poison).sort() : poison === undefined ? '<u>' : poison);
      return JSON.stringify(d);
   }
   M.digest = digest;
   function buffExpanded(b) { return !!(b && typeof b === 'object' && (b.icon !== undefined || b.display_name !== undefined)); }
   // Immutable mood snapshot: the stock row read the same happiness datastore through its own mood trace.
   function moodSnap(h) {
      if (!h || typeof h !== 'object' || !buffExpanded(h.current_mood_buff)) { return null; }
      var o = {};
      var keys = Object.keys(h);
      for (var i = 0; i < keys.length; i++) {
         var v = h[keys[i]];
         if (keys[i].indexOf('__ember') === 0) { continue; }
         if (v === null || typeof v !== 'object') { if (typeof v !== 'function') { o[keys[i]] = v; } }
      }
      var b = h.current_mood_buff, bo = {};
      var bk = Object.keys(b);
      for (var j = 0; j < bk.length; j++) {
         var bv = b[bk[j]];
         if (bk[j].indexOf('__ember') === 0) { continue; }
         if (bv === null || typeof bv !== 'object') { if (typeof bv !== 'function') { bo[bk[j]] = bv; } }
      }
      o.current_mood_buff = bo;
      // the key holds only what the row consumes (template icon, _updateMoodTooltip mood/display_name/description);
      // the object carries every scalar for whoever reads it after the set
      return { obj: o, key: JSON.stringify([o.mood, bo.icon, bo.display_name, bo.description]) };
   }
   M.moodSnap = moodSnap;
   // Codex G-1405 (addendum, rule 9): the snapshot's key from the four shown fields alone, with the snapshot's own
   // semantics (own enumerable keys, scalars only, JSON), so a refresh with an unchanged mood builds no snapshot
   // (100 work status changes: 100 snapshots and 200 key walks before, none now)
   var ownEnum = Object.prototype.propertyIsEnumerable;
   function scal(o, k) {
      if (!ownEnum.call(o, k)) { return undefined; }
      var v = o[k];
      return (v === null || typeof v !== 'object') && typeof v !== 'function' ? v : undefined;
   }
   function moodKey(h) {
      if (!h || typeof h !== 'object' || !buffExpanded(h.current_mood_buff)) { return null; }
      var b = h.current_mood_buff;
      return JSON.stringify([scal(h, 'mood'), scal(b, 'icon'), scal(b, 'display_name'), scal(b, 'description')]);
   }
   M.moodKey = moodKey;
   // the snapshot when the row has none or another key, else null (the row's own stays)
   function moodFor(row, h) {
      var k = moodKey(h);
      if (k === null || (row._aocMood && row._aocMood.key === k)) { return null; }
      return moodSnap(h);
   }

   // ---- the owner (one per manager view) -------------------------------------------------------------------
   function Owner(tv) {
      this.id = ++ownerSeq;
      this.tv = tv;
      this.alive = true;
      this.rt = null;            // the manager's current tapped RadiantTrace
      this.rows = {};            // citizenId -> row view
      this.queued = false;
      this.silent = false;       // a failed child deleted a key since the last published flush
      this.dirtyHidden = false;
      this.dirty = {};           // member uri -> progress reported since the last published flush (V-1060)
      this.allDirty = true;      // an unrouted progress, failure or retry: the next flush digests every row
      this.members = {};         // member uris the routing has seen (a row outside it is always digested)
      this.sel = { gen: 1, rev: 0, pending: null };
      this.debt = [];            // retired graphs whose nodes are not confirmed dead
      this.ns = 'radiant_selection_changed.aocV063m' + this.id;
      C.managers++;
      M.owners.push(this);
      var self = this;
      try {
         $(top).on(this.ns, function (_, e) { self.onSelection(e); });
      } catch (e) { errRow('selection listener', e); }
   }
   Owner.prototype.citizens = function () {
      var m = this.tv._model;
      return m && m.citizens;
   };
   Owner.prototype.visible = function () {
      try { return !!this.tv.get('isVisible'); } catch (e) { return true; }
   };
   // the progress tap on every expansion of the manager's own graph (installed BEFORE traceUri). A progressed child
   // is written into its parent with Ember set, which the rows' model chains observe on the shared entry by
   // themselves; a FAILED child deletes its key without any notification (trace.js update_property(undefined)),
   // so a failure also marks the flush silent: only then does a changed digest notify the rows' model chains.
   // V-1060: every expansion carries a route -- the member uri it lies under, or ALL. A member expansion is the call
   // with the manager's citizens['*'] projection; a synchronous child inherits its caller's route; an asynchronous
   // re-expansion takes the route stored on the R295 node being re-expanded (each occurrence of a shared leaf is its
   // own node, so a shared mood leaf reports to every member holding it). A re-expansion without such a node (a graph
   // built before R295 installed keeps the stock closures) takes the union of the routes under which its own address
   // (__self) was expanded; an address ever expanded under ALL, or never seen, is ALL.
   function unionRoute(prev, route) {
      if (prev === undefined) { return route; }
      if (prev === ALL || route === ALL) { return ALL; }
      if (prev === route) { return prev; }
      var s = (typeof prev === 'object') ? prev : { m: {} };
      if (typeof prev === 'string') { s.m[prev] = true; }
      if (typeof route === 'string') { s.m[route] = true; } else { for (var k in route.m) { s.m[k] = true; } }
      return s;
   }
   Owner.prototype.tap = function (rt, star) {
      var self = this;
      var orig = rt._expand_object;
      var ctx = [];
      var byUri = {};            // expanded address -> union of its occurrences' routes
      this.allDirty = true;
      var onChangeFor = function (route) {
         return function () {
            if (!self.alive || self.rt !== rt) { C.stale_taps++; return; }
            C.taps++;
            self.mark(route);
            self.queue();
         };
      };
      var onFail = function () {
         if (!self.alive || self.rt !== rt) { C.stale_taps++; return; }
         C.silent_taps++;
         self.silent = true;
         self.allDirty = true;
         self.queue();
      };
      rt._expand_object = function (obj, properties) {
         var route;
         if (star && properties === star && typeof obj === 'string') {
            route = obj;
            self.members[obj] = true;
         } else if (ctx.length) {
            route = ctx[ctx.length - 1];
            if (route === ALL && ROUTE.census) { C.route_all_ctx++; }
         } else {
            var node = this._aocExpandingNode;
            route = node && node._aocRoute;
            if (!route && !node && obj && typeof obj === 'object' && typeof obj.__self === 'string' &&
                Object.prototype.hasOwnProperty.call(byUri, obj.__self)) {
               route = byUri[obj.__self];
               if (route !== ALL) { C.route_self_hits++; }
            }
            route = route || ALL;
            if (route === ALL && ROUTE.census) {
               var why = !node ? 'no_node' : (node._aocRoute === ALL ? 'node_all' : 'node_unrouted');
               C['route_all_' + why]++;
               if (allSamples < 12) {
                  allSamples++;
                  var keys = '';
                  try { keys = Object.keys(properties || {}).slice(0, 4).join('|'); } catch (e) { keys = '?'; }
                  var stack = '';
                  try { stack = String(new Error().stack).split('\n').slice(2, 7).map(function (s) { return s.trim(); }).join(' < '); } catch (e2) { stack = '?'; }
                  jslog(TAG + ' V-1060 ALL sample ' + why + ' self=' + String(obj && obj.__self) + ' type=' + (Array.isArray(obj) ? 'array' : typeof obj) + ' props=' + keys +
                     ' own_uri=' + Object.prototype.hasOwnProperty.call(this, '_expand_uri') + ' v295=' + !!this._sperf_v295 + ' stack=' + stack);
               }
            }
         }
         ctx.push(route);
         var out;
         try {
            out = orig.apply(this, arguments);
         } finally {
            ctx.pop();
         }
         try {
            var nodes = out && out[1];
            if (typeof obj === 'string') {
               byUri[obj] = unionRoute(byUri[obj], route);
               if (nodes && nodes.length === 1 && nodes[0] && Array.isArray(nodes[0]._children) && typeof nodes[0]._dead === 'boolean') {
                  nodes[0]._aocRoute = route;   // R295 node: its later re-expansions keep this occurrence's route
               }
            }
            if (out && out[0] && typeof out[0].progress === 'function') {
               out[0].progress(onChangeFor(route));
               if (typeof out[0].fail === 'function') { out[0].fail(onFail); }
            }
         } catch (e) { errRow('tap', e); }
         return out;
      };
      this.rt = rt;
   };
   Owner.prototype.mark = function (route) {
      if (route === ALL) { this.allDirty = true; C.route_taps_all++; return; }
      if (typeof route === 'string') {
         this.dirty[route] = true;
      } else {
         for (var k in route.m) { this.dirty[k] = true; }
      }
      C.route_taps_member++;
   };
   Owner.prototype.queue = function () {
      if (!this.alive || this.queued) { return; }
      this.queued = true;
      C.queued++;
      try {
         Ember.run.scheduleOnce('actions', this, this.flush);
      } catch (e) {
         this.queued = false;
         errRow('schedule', e);
      }
   };
   Owner.prototype.flush = function (why) {
      this.queued = false;
      if (!this.alive) { return; }
      if (why !== 'reveal' && !this.visible()) { this.dirtyHidden = true; C.flush_hidden++; return; }
      this.dirtyHidden = false;
      var silent = this.silent;
      this.silent = false;
      C.flushes++;
      var cz = this.citizens();
      if (!cz) { this.allDirty = true; return; }
      var full = silent || this.allDirty || why === 'reveal';
      var dirty = this.dirty;
      this.dirty = {};
      this.allDirty = false;
      if (full) { C.route_full_flushes++; }
      var ids = Object.keys(this.rows);
      for (var i = 0; i < ids.length; i++) {
         var row = this.rows[ids[i]];
         if (!row || row.isDestroying || row.isDestroyed) { delete this.rows[ids[i]]; continue; }
         if (row._aocFailOpen) { delete this.rows[ids[i]]; continue; }
         var entry = cz[ids[i]];
         if (!entry) { continue; }   // removal belongs to the container's own updateRows
         var u = row.get('uri');
         var routed = full || dirty[u] === true || !this.members[u];
         if (ROUTE.census) {
            C.route_checked++;
            if (!routed) { C.route_would_skip++; }
            if (this.wouldChange(row, entry)) {
               C.route_changed++;
               if (!routed) { C.route_missed++; }
            }
         } else if (ROUTE.fix && !routed) {
            C.route_skipped++;
            continue;
         }
         try {
            this.publish(row, entry, silent);
         } catch (e) {
            errRow('publish row ' + ids[i], e);   // the digest stayed uncommitted: the next flush retries
            if (silent) { this.silent = true; }
            this.dirty[u] = true;
         }
      }
   };
   // what publish would change for this row (census only)
   Owner.prototype.wouldChange = function (row, entry) {
      if (entry.__self !== row.get('uri') || row.get('model') !== entry) { return true; }
      if (digest(entry) !== row._aocDigest) { return true; }
      return !!moodFor(row, entry['stonehearth:happiness']);
   };
   Owner.prototype.publish = function (row, entry, silent) {
      if (entry.__self !== row.get('uri')) { this.failOpen(row, 'member uri changed'); return; }
      var d = digest(entry);
      var m = moodFor(row, entry['stonehearth:happiness']);
      var sameIdentity = row.get('model') === entry;
      var changed = false;
      if (!sameIdentity) {
         row._model = entry;
         row.set('model', entry);
         C.rebinds++;
      } else if (d !== row._aocDigest) {
         if (silent) {
            row.notifyPropertyChange('model');   // a silent deletion: nothing else tells the row's chains
            C.digest_notify++;
         } else {
            C.digest_shared++;                   // already delivered by Ember set on the shared entry
         }
         changed = true;
      }
      if (m && (!row._aocMood || row._aocMood.key !== m.key)) {
         var first = !row._aocMood;
         row.set('moodData', m.obj);
         C.mood_set++;
         if (!first && sameIdentity) { changed = true; }
      }
      row._aocDigest = d;
      if (m) { row._aocMood = m; }
      if (changed) { this.receipt(row, entry); }
   };
   Owner.prototype.receipt = function (row, entry) {
      if (delivered > 0) { return; }
      delivered++;
      var n = Object.keys(this.rows).length;
      jslog('[aoc] V063 DELIVERED #1 a same-entry deep change reached an owned row without its own trace (' +
         String(entry.__self) + '; owned_rows=' + n + ' stock_row_traces_avoided=' + C.bound + ' mood_pipes_avoided=' + C.bound +
         ' digest_shared=' + C.digest_shared + ' digest_notify=' + C.digest_notify + ' mood_set=' + C.mood_set + ')');
   };
   Owner.prototype.reveal = function () {
      if (!this.alive) { return; }
      C.reveal_flushes++;
      this.flush('reveal');
   };
   Owner.prototype.bind = function (row) {
      if (!this.alive) { return false; }
      var id = row.get('citizenId');
      var cz = this.citizens();
      var entry = cz && cz[id];
      if (!entry || typeof entry !== 'object' || entry.__self !== row.get('uri')) { return false; }
      this.rows[id] = row;
      row._aocBoundOwner = this;
      row._model = entry;
      row.set('model', entry);
      row._aocDigest = digest(entry);
      var m = moodSnap(entry['stonehearth:happiness']);
      if (m) { row.set('moodData', m.obj); row._aocMood = m; }
      C.bound++;
      C.owned_rows = Object.keys(this.rows).length;
      this.sel.gen++;   // membership generation: an older selection answer is stale
      return true;
   };
   Owner.prototype.unregister = function (row) {
      var id = row.get('citizenId');
      if (this.rows[id] === row) { delete this.rows[id]; C.unregistered++; this.sel.gen++; }
      C.owned_rows = Object.keys(this.rows).length;
   };
   // A row the owner cannot serve returns to the stock path for good: stock trace, stock mood, stock listener.
   Owner.prototype.failOpen = function (row, why) {
      if (row._aocFailOpen) { return; }
      row._aocFailOpen = true;
      C.fallback_rows++;
      var id = row.get('citizenId');
      if (this.rows[id] === row) { delete this.rows[id]; }
      C.owned_rows = Object.keys(this.rows).length;
      jslog(TAG + ' ROW FALLBACK (' + why + '; citizen ' + id + ' returns to its stock trace and mood)');
      row._spFailOpen = true;
      row._spOwner = 'fallback';
      row._uri = null;
      row._aocDigest = null;
      row._aocMood = null;
      try {
         STOCK.updatedUri.call(row);
         C.row_traces_stock++;
      } catch (e) { errRow('fallback trace', e); }
      if (row._aocListenerRemoved && row.$ && row.$()) {
         try {
            row.selection_event_func = function (_, e) { row._onEntitySelected(e); };
            $(top).on('radiant_selection_changed', row.selection_event_func);
            row._aocListenerRemoved = false;
         } catch (e2) { errRow('fallback listener', e2); }
      }
   };
   // one initial selection request per generation; world-selected member wins, else the first row
   Owner.prototype.requestSelection = function () {
      var s = this.sel;
      if (!this.alive || s.pending) { return; }
      var token = { gen: s.gen, rev: s.rev };
      s.pending = token;
      C.selection_rpc++;
      var self = this;
      var d;
      try { d = radiant.call_obj('stonehearth.selection', 'get_selected_command'); } catch (e) { s.pending = null; errRow('selection rpc', e); return; }
      d.done(function (o) {
         if (s.pending !== token) { return; }
         s.pending = null;
         if (!self.alive) { return; }
         if (self.tv.get('selected')) { return; }
         if (token.gen !== s.gen || token.rev !== s.rev) {
            C.selection_stale++;
            self.requestSelection();   // the membership or a real event moved on: ask again under the new generation
            return;
         }
         self.applySelection(o && o.selected_entity);
      });
      if (typeof d.fail === 'function') {
         d.fail(function () { if (s.pending === token) { s.pending = null; } });
      }
   };
   Owner.prototype.rowByUri = function (uri) {
      var ids = Object.keys(this.rows);
      for (var i = 0; i < ids.length; i++) {
         var r = this.rows[ids[i]];
         if (r && !r.isDestroying && !r.isDestroyed && r.get('uri') === uri) { return r; }
      }
      return null;
   };
   Owner.prototype.firstRow = function () {
      var cv = this.tv._containerView;
      if (!cv) { return null; }
      var el = null;
      try { el = cv.$() && cv.$().children()[0]; } catch (e) { el = null; }
      var id = el && el.getAttribute('data-citizen-id');
      var hit = null;
      cv.forEach(function (r) { if (!hit && r && !r.isDestroying && !r.isDestroyed && String(r.get('citizenId')) === String(id)) { hit = r; } });
      return hit;
   };
   Owner.prototype.applySelection = function (selectedUri) {
      var target = (selectedUri && this.rowByUri(selectedUri)) || this.firstRow();
      if (target && target.$ && target.$()) {
         target._selectRow();
         C.selection_applied++;
      }
   };
   Owner.prototype.onSelection = function (e) {
      if (!this.alive) { return; }
      C.selection_events++;
      this.sel.rev++;
      var row = e && this.rowByUri(e.selected_entity);
      if (row) { try { row._selectRow(false); } catch (x) { errRow('selection event', x); } }
   };
   // ---- retirement of the manager's own graph --------------------------------------------------------------
   function r295Shape(nodes) {
      if (!nodes.length) { return true; }
      for (var i = 0; i < nodes.length; i++) {
         var n = nodes[i];
         if (!n || typeof n.destroy !== 'function' || typeof n._dead !== 'boolean' || !Array.isArray(n._children) || !n._t) { return false; }
      }
      return true;
   }
   function valuesOf(map) {
      var out = [];
      var keys = Object.keys(map || {});
      for (var i = 0; i < keys.length; i++) { out.push(map[keys[i]]); }
      return out;
   }
   // Fence and capture BEFORE the public destroy; the stock destroy runs; the captured nodes are then confirmed.
   Owner.prototype.retireAndDestroy = function (view) {
      var rt = view._radiantTrace;
      if (!rt) { view._destroyRadiantTrace(); return; }
      var nodes = valuesOf(rt._traces);
      var top = rt._top_deferred;
      if (this.rt === rt) { this.rt = null; }   // its taps are inert from here
      if (top) {
         top.notify = function () { return this; };
         top.notifyWith = function () { return this; };
      }
      if (!r295Shape(nodes)) {
         C.retire_stock_shape++;
         view._destroyRadiantTrace();   // unknown node shape: stock semantics, no claim
         return;
      }
      C.retire_owned++;
      var threw = null;
      try { view._destroyRadiantTrace(); } catch (e) { threw = e; }
      if (view._radiantTrace === rt) { view._radiantTrace = null; }
      var rec = { rt: rt, nodes: nodes, tries: 0, timer: null };
      this.confirm(rec);
      if (threw) { errRow('parent graph destroy', threw); }
   };
   Owner.prototype.confirm = function (rec) {
      // union: nodes captured before destroy plus any late descendant a still-live root added since
      var live = valuesOf(rec.rt._traces);
      for (var i = 0; i < live.length; i++) { if (rec.nodes.indexOf(live[i]) < 0) { rec.nodes.push(live[i]); } }
      var left = [];
      for (var j = 0; j < rec.nodes.length; j++) {
         var n = rec.nodes[j];
         if (n._dead !== true) {
            try { n.destroy(); } catch (e) { }
            if (n._dead !== true) { left.push(n); }
         }
      }
      rec.nodes = left;
      var k = this.debt.indexOf(rec);
      if (left.length === 0) {
         if (k >= 0) { this.debt.splice(k, 1); }
         C.retire_confirmed++;
         C.retire_debt = this.debt.length;
         this.release();
         return;
      }
      if (k < 0) { this.debt.push(rec); }
      C.retire_debt = this.debt.length;
      if (rec.tries >= RETRY_MS.length) {
         C.retire_failed++;
         jslog(TAG + ' RETIREMENT FAILED (' + left.length + ' node(s) of a retired Citizens graph not confirmed dead after ' + rec.tries + ' retries; kept as debt)');
         return;
      }
      var self = this;
      rec.timer = setTimeout(function () { rec.timer = null; rec.tries++; self.confirm(rec); }, RETRY_MS[rec.tries]);
   };
   Owner.prototype.kill = function () {
      if (!this.alive) { return; }
      this.alive = false;
      this.sel.pending = null;
      try { $(top).off(this.ns); } catch (e) { }
      var ids = Object.keys(this.rows);
      for (var i = 0; i < ids.length; i++) { var r = this.rows[ids[i]]; if (r) { r._aocBoundOwner = null; } }
      this.rows = {};
      C.owned_rows = 0;
   };
   // After the manager's destroy: the dead owner never holds the destroyed view or its population model, and it
   // leaves the registry as soon as no retired graph still needs a retry (a permanent failure keeps only its debt
   // records -- the graph and nodes a retry or a diagnosis needs -- registered).
   Owner.prototype.detach = function () {
      this.tv = null;
      this.release();
   };
   Owner.prototype.release = function () {
      if (this.alive || this.debt.length > 0) { return; }
      var i = M.owners.indexOf(this);
      if (i >= 0) { M.owners.splice(i, 1); }
   };

   // ---- the wrapped class members ------------------------------------------------------------------------
   var STOCK = {};                 // captured App.View._updatedUri (the fallback path)
   var NOOP_SEL = function () { };
   var projectionRecord = null;
   function ownerOfRow(row) {
      if (!active || row._aocFailOpen) { return null; }
      var o = row._aocOwner;
      return o && o.alive ? o : null;
   }

   function rowUpdatedUri() {
      var o = ownerOfRow(this);
      if (o) {
         if (o.bind(this)) { return; }
         o.failOpen(this, 'no parent entry for the row');
         return;
      }
      return this._super.apply(this, arguments);
   }
   // ACE row _update (citizens.js:484-534) for an owned row: mood from the owner snapshot instead of the mood RPC
   // and its private trace; the initial selection asked once by the manager instead of once per row.
   function rowUpdate() {
      var o = ownerOfRow(this);
      if (!o) { return this._super.apply(this, arguments); }
      var self = this;
      var citizenData = self.get('model');
      if (self.$() && citizenData) {
         var uri = citizenData.__self;
         if (uri && uri != self._uri) {
            self._uri = uri;
         }
         if (!self.$().hasClass('selected')) {
            var existingSelected = self.taskView.get('selected');
            if (!existingSelected) {
               o.requestSelection();
            } else {
               if (self.get('uri') == existingSelected.__self) {
                  self._selectRow();
               }
            }
         }
      }
      self.taskView.citizenChanged(self.get('model'), self.get('citizenId'));
   }
   function rowDidInsert() {
      var r = this._super.apply(this, arguments);
      var o = ownerOfRow(this);
      if (o) {
         // the manager's namespaced listener serves owned rows; drop the per-row one ACE just added
         try { $(top).off('radiant_selection_changed', this.selection_event_func); } catch (e) { errRow('row listener', e); }
         this.selection_event_func = NOOP_SEL;
         this._aocListenerRemoved = true;
         // ACE puts a changed list back in order with setObjects (resetChildren: two or more citizens came or left, or
         // one did after a click on a column title): every row leaves the page, which lets it go (rowWillDestroy), and
         // the same row comes back without a new _updatedUri. It is bound again here, or it would show its last text,
         // health and job for the rest of the session.
         if (!this._aocBoundOwner) {
            if (o.bind(this)) { C.put_back++; } else { o.failOpen(this, 'no parent entry for a row put back'); }
         }
      }
      return r;
   }
   function rowWillDestroy() {
      var o = this._aocBoundOwner;
      if (o) { o.unregister(this); this._aocBoundOwner = null; }
      return this._super.apply(this, arguments);
   }
   function containerArgs(citizenId, entry) {
      var args = this._super.apply(this, arguments);
      var tv = this.containerParentView;
      var o = active && tv && tv._aocV063;
      if (o && o.alive && args && entry && typeof entry === 'object' && entry.__self) {
         args._aocOwner = o;
         args._uri = entry.__self;         // ACE's mood RPC and z24's broker both skip a row whose _uri is set
         args._spOwner = 'v063';           // z24 never migrates or sweeps a row that already has an owner
      }
      return args;
   }
   // App.View._updatedUri (view.js:179-192) for the manager: the previous graph is fenced, destroyed and confirmed,
   // and the new graph is tapped BEFORE traceUri so every expansion reports progress to the owner.
   function managerUpdatedUri() {
      if (!active || this.isDestroying || this.isDestroyed) { return this._super.apply(this, arguments); }
      var o = this._aocV063;
      if (!o) {
         o = this._aocV063 = new Owner(this);
      }
      if (!o.alive) { return this._super.apply(this, arguments); }
      o.retireAndDestroy(this);
      var trace = null;
      if (this.uri) {
         this._radiantTrace = new RadiantTrace();
         var comps = this.components;
         o.tap(this._radiantTrace, comps && comps.citizens && comps.citizens['*']);
         trace = this._radiantTrace.traceUri(this.uri, this.components);
      }
      if (this._rootTrace || trace) {
         this._setRootTrace(trace);
      }
   }
   function managerShow() {
      var o = active && this._aocV063;
      if (o && o.alive && o.dirtyHidden) {
         try { o.reveal(); } catch (e) { errRow('reveal', e); }
      }
      return this._super.apply(this, arguments);
   }
   function managerDestroy() {
      var o = this._aocV063;
      if (o && o.alive) {
         o.kill();
         try { o.retireAndDestroy(this); } catch (e) { errRow('manager destroy', e); }
         o.detach();
         this._aocV063 = null;
      }
      return this._super.apply(this, arguments);
   }

   // ---- preflight / install ------------------------------------------------------------------------------
   function preflight() {
      if (!window._aocPageGate || typeof window._aocPageGate.normalise !== 'function') { return 'page gate normaliser missing'; }
      if (typeof Ember === 'undefined' || !Ember.run || typeof Ember.run.scheduleOnce !== 'function') { return 'Ember run loop missing'; }
      if (typeof RadiantTrace === 'undefined' || !RadiantTrace.prototype) { return 'RadiantTrace missing'; }
      var A = window.App;
      var Row = A && A.StonehearthCitizenTasksRowView, Cit = A && A.StonehearthCitizensView;
      var Con = A && A.StonehearthCitizenTasksContainerView, Base = A && A.StonehearthCitizenRowContainerView;
      if (!A || !A.View || !Row || !Cit || !Con || !Base || !A.ContainerView) { return 'citizens classes missing'; }
      var vp = ownHash(A.View, function (p) { return typeof p._updatedUri === 'function' && typeof p._setRootTrace === 'function'; });
      if (!vp) { return 'App.View hash not found'; }
      var k;
      for (k in PINS.view) { if (pinOf(vp[k]) !== PINS.view[k]) { return 'App.View.' + k + ' drifted (' + pinOf(vp[k]) + ')'; } }
      var cvp = ownHash(A.ContainerView, function (p) { return typeof p.addView === 'function'; });
      if (!cvp || pinOf(cvp.addView) !== PINS.addView) { return 'App.ContainerView.addView drifted'; }
      var rp = ownHash(Row, function (p) { return p.templateName === 'citizenTasksRow'; });
      if (!rp) { return 'ACE row hash not found'; }
      for (k in PINS.row) { if (pinOf(rp[k]) !== PINS.row[k]) { return 'row.' + k + ' drifted (' + pinOf(rp[k]) + ')'; } }
      if (!sameShape(rp.components, ROW_COMPONENTS) || rp.uriProperty !== 'model') { return 'row projection drifted'; }
      var cp = ownHash(Cit, function (p) { return p.templateName === 'citizens'; });
      if (!cp) { return 'ACE Citizens hash not found'; }
      for (k in PINS.citizens) { if (pinOf(cp[k]) !== PINS.citizens[k]) { return 'citizens.' + k + ' drifted (' + pinOf(cp[k]) + ')'; } }
      var star = cp.components && cp.components.citizens && cp.components.citizens['*'];
      var happ = star && star['stonehearth:happiness'];
      if (!star || !happ || typeof happ !== 'object') { return 'parent projection missing'; }
      var hk = Object.keys(happ);
      var happOk = hk.length === 0 || (hk.length === 1 && hk[0] === 'current_mood_buff' && sameShape(happ.current_mood_buff, {}));
      var starCopy = {};
      Object.keys(star).forEach(function (key) { starCopy[key] = key === 'stonehearth:happiness' ? {} : star[key]; });
      if (!happOk || !sameShape(starCopy, PARENT_STAR) || cp.uriProperty !== 'model') { return 'parent projection drifted'; }
      var conp = ownHash(Con, function (p) { return p.templateName === 'citizenTasksContainer'; });
      if (!conp) { return 'ACE container hash not found'; }
      for (k in PINS.container) { if (pinOf(conp[k]) !== PINS.container[k]) { return 'container.' + k + ' drifted (' + pinOf(conp[k]) + ')'; } }
      var bp = ownHash(Base, function (p) { return typeof p.processRowChanges === 'function'; });
      if (!bp) { return 'row container base hash not found'; }
      for (k in PINS.base) { if (pinOf(bp[k]) !== PINS.base[k]) { return 'base.' + k + ' drifted (' + pinOf(bp[k]) + ')'; } }
      var tp = RadiantTrace.prototype;
      for (k in PINS.trace) { if (pinOf(tp[k]) !== PINS.trace[k]) { return 'RadiantTrace.' + k + ' drifted (' + pinOf(tp[k]) + ')'; } }
      // foreign layers on the members this module wraps: only ACE's own body (+ z24's known _update wrapper)
      var upd = holders(Row, '_update');
      for (var u = 0; u < upd.length; u++) {
         if (upd[u] !== rp._update && pinOf(upd[u]) !== PINS.z24_update) { return 'foreign row _update layer'; }
      }
      var guarded = [[Row, '_updatedUri', 0], [Row, 'didInsertElement', 1], [Row, 'willDestroyElement', 1], [Con, 'constructRowViewArgs', 1],
         [Cit, '_updatedUri', 0], [Cit, 'show', 1], [Cit, 'destroy', 0]];
      for (var g = 0; g < guarded.length; g++) {
         if (holders(guarded[g][0], guarded[g][1]).length !== guarded[g][2]) { return 'foreign layer on ' + guarded[g][1]; }
      }
      return true;
   }
   M.preflight = preflight;

   function install() {
      var A = window.App;
      var vp = ownHash(A.View, function (p) { return typeof p._updatedUri === 'function' && typeof p._setRootTrace === 'function'; });
      STOCK.updatedUri = vp._updatedUri;
      // the parent projection must carry the expanded mood buff (z24 performs the same idempotent mutation)
      var cp = ownHash(A.StonehearthCitizensView, function (p) { return p.templateName === 'citizens'; });
      var star = cp.components.citizens['*'];
      if (Object.keys(star['stonehearth:happiness']).length === 0) {
         var prior = star['stonehearth:happiness'];
         star['stonehearth:happiness'] = { 'current_mood_buff': {} };
         projectionRecord = { star: star, prior: prior, mine: star['stonehearth:happiness'] };
      }
      A.StonehearthCitizenTasksRowView.reopen({
         _updatedUri: function () { return rowUpdatedUri.apply(this, arguments); }.observes('uri').on('init'),
         _update: function () { return rowUpdate.apply(this, arguments); }.observes('model'),
         didInsertElement: function () { return rowDidInsert.apply(this, arguments); },
         willDestroyElement: function () { return rowWillDestroy.apply(this, arguments); }
      });
      A.StonehearthCitizenTasksContainerView.reopen({
         constructRowViewArgs: function () { return containerArgs.apply(this, arguments); }
      });
      A.StonehearthCitizensView.reopen({
         _updatedUri: function () { return managerUpdatedUri.apply(this, arguments); }.observes('uri').on('init'),
         show: function () { return managerShow.apply(this, arguments); },
         destroy: function () { return managerDestroy.apply(this, arguments); }
      });
      A.StonehearthCitizenTasksRowView.proto();
      A.StonehearthCitizenTasksContainerView.proto();
      A.StonehearthCitizensView.proto();
      active = true;
      jslog(TAG + ' INSTALLED (owned Citizens rows: no row entity trace, no row mood pipe, one selection owner per manager; kill switch ' + GATE + '=false)');
      try {
         // V-1060 routing is on by default (fix and control cells CR-346); quiet unless the census runs or it is switched off
         var answers = 0;
         var routeLog = function () {
            answers++;
            if (answers === 2 && (ROUTE.census || !ROUTE.fix)) { jslog('[aoc] V1060 routing fix=' + ROUTE.fix + ' census=' + ROUTE.census); }
         };
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1060_route').done(function (o) {
            ROUTE.fix = !(o && o['mods.aoc.v1060_route'] === false);
            routeLog();
         });
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1060_census').done(function (o) {
            ROUTE.census = !!(o && o['mods.aoc.v1060_census'] === true);
            routeLog();
         });
      } catch (e) { errRow('route config', e); }
   }
   function uninstall() {
      // the reopened members stay but delegate to stock while inactive; the projection returns to the prior object
      active = false;
      if (projectionRecord && projectionRecord.star['stonehearth:happiness'] === projectionRecord.mine) {
         projectionRecord.star['stonehearth:happiness'] = projectionRecord.prior;
      }
      projectionRecord = null;
   }
   // true while V-063 owns the Citizens rows and the parent projection carries its mood entry: z24's broker
   // (citizens_mood_broker.js) reads this to stand by as the reserve instead of reporting an unexpected change
   M.ownsRows = function () {
      if (!active) { return false; }
      try {
         var cp = ownHash(window.App.StonehearthCitizensView, function (p) { return p.templateName === 'citizens'; });
         var h = cp.components.citizens['*']['stonehearth:happiness'];
         if (!h || typeof h !== 'object' || !h.current_mood_buff) { return false; }
         return !projectionRecord || h === projectionRecord.mine;
      } catch (e) { return false; }
   };
   M._internals = { Owner: Owner, rowUpdatedUri: rowUpdatedUri, rowUpdate: rowUpdate, rowDidInsert: rowDidInsert,
      rowWillDestroy: rowWillDestroy, containerArgs: containerArgs, managerUpdatedUri: managerUpdatedUri,
      managerShow: managerShow, managerDestroy: managerDestroy, install: install, uninstall: uninstall, STOCK: STOCK,
      setActive: function (v) { active = v; }, isActive: function () { return active; } };

   if (!window._aocPageGate || typeof window._aocPageGate.register !== 'function') {
      jslog(TAG + ' SKIPPED (page gate unavailable; stock untouched)');
      return;
   }
   var reg = window._aocPageGate.register({
      name: 'v063_full_row', gate: GATE, default_on: true,
      preflight: preflight, install: install, uninstall: uninstall,
      skipped: function (why) { jslog(TAG + ' SKIPPED (' + why + '; stock untouched)'); }
   });
   if (!reg.accepted) { jslog(TAG + ' SKIPPED (' + reg.why + '; stock untouched)'); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 29701756 */
