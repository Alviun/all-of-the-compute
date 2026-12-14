(window._aocUiEntries = window._aocUiEntries || []).push('v682_material_index');
// V-682 (CPU; default on per C-720, Codex G-1050; kill switch mods.aoc.v682_fix=false; client-local, no
// server body, no save state): ACE show_team_workshop.js _updateUsableResources (:2097-2140) runs on every visible
// itemsChanged (:318-324) and crosses every usable URI with every _materialsToQuery key (:2130-2134) through
// radiant.isMaterial (object.js:528-557), which already caches its answer per (material key, query). For an unchanged
// catalog material the U x M loop only repeats cache lookups.
//
// Fix: a replica that executes ACE's statements in ACE's order (URI order, the gold stack sum through radiant.each, the
// canonical-uri addition, live counts, one catalog call per URI, the two assignments) and replaces only the inner
// material loop by a per-view index: material key -> the query keys it matches, in the query object's for-in order.
//   * The index is used only while no foreign code can have run since the query keys were enumerated. Each call is
//     certified first, through property descriptors only (no getter runs): Object.prototype holds no accessor except
//     the native __proto__ pair, no symbol key and no function value with own conversion hooks; the natives that ACE's
//     statements and radiant.isMaterial reach are the values seen at install; radiant.isMaterial and
//     App.catalog.getCatalogData are the pinned functions (catalog.js :24-29, ACE :26-31); the catalog's
//     _catalogData, the tracker map and _materialsToQuery are data properties. A failed certification runs ACE's
//     original before anything is read.
//   * Per URI a descriptor probe precedes each read it guards (tracker entry, count, canonical_uri, catalog entry,
//     materials); probes walk any prototype chain, so the trace's Ember.Object tracker (radiant trace.js :152-178),
//     whose for-in also yields Ember's inherited members, stays certified. The gold step is proven when radiant.each
//     and jQuery each/type/isWindow match their pins and the item tree is data. A step that may run foreign code (an
//     accessor, an object count or canonical uri, an unproven gold step, ACE's own loop for a foreign material form)
//     still runs exactly once, as in ACE, and marks the call:
//     before the next index use the certification and the for-in enumeration run again, and a changed sequence
//     resets the index. If that recheck fails the rest of the call runs ACE's statements. Nothing runs twice.
//   * The index path needs a primitive count and a data-property materials value that is a string or a plain array
//     of own data-property strings without own toString/join/valueOf/@@toPrimitive. Its key is the string, or the
//     array's join(','), which is the property key radiant.isMaterial's own cache uses. A key naming an
//     Object.prototype property, any other form, an accessor and a key beyond the cap take ACE's loop for that URI.
//   * radiant.isMaterial's per-material cache is a plain object, so for a query key that resolves on Object.prototype
//     it can return the inherited value without storing it; stock then re-reads the prototype on every call. No entry
//     is built while any query key does (ACE's loop for that URI). Every pair of a built entry has an own cache value,
//     which stock never rewrites, so a built entry stays valid whatever Object.prototype holds later.
//   * State is one non-enumerable own slot per view built from null-prototype objects (cap 2048 keys).
// Residual: a Proxy cannot be told from a plain object in this runtime; the certified path assumes trace JSON.
// Install: ACE's _updateUsableResources (plain or inside Ember 1.8.1's superWrapper), radiant.isMaterial and
// App.catalog.getCatalogData must match their pins; otherwise SKIPPED and ACE stays as is. No other module owns this
// slot (V-066 only copies its outputs).
// Bounded receipt: one `V682 DELIVERED #1` the first time a fully certified natural update on a visible workshop
// served at least one URI from the index AND ACE's original, run once on a shadow of the same view, produced identical
// uris/materials (key order included). A mismatch keeps ACE's values, disables the index for the session and logs one
// row. Cell traffic (window._aocV682.cell_active, or an own _aocV682Cell === true on the view) books cell_* and never
// emits. ES5, one variable per var statement.
(function () {
   var TAG = '[aoc] PATCH v682_fix';
   var STATE_KEY = '_aocV682State';
   var MAX_KEYS = 2048;
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, calls: 0, delegated: 0, index_hits: 0, index_builds: 0,
                    built_calls: 0, foreign_materials: 0, hazard_keys: 0, cap_misses: 0, inherited_queries: 0,
                    resets: 0, string_keys: 0, array_keys: 0, unproven_steps: 0, rechecks: 0, stock_tails: 0,
                    gold_proven: 0, cell_calls: 0, receipt_checks: 0, receipt_mismatch: 0, delivered: 0, disabled: 0 };
   var api = window._aocV682 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null,
                                 disabled: false, lastQueries: 0, environment: 'none', goldProvable: 0 };
   // Reflection captured at load: the module's own probes never look a method up at call time.
   var OP = Object.prototype;
   var GOPD = Object.getOwnPropertyDescriptor;
   var GOPN = Object.getOwnPropertyNames;
   var GOPS = typeof Object.getOwnPropertySymbols === 'function' ? Object.getOwnPropertySymbols : null;
   var GPO = Object.getPrototypeOf;
   var OBJ_CREATE = Object.create;
   var DEFINE = Object.defineProperty;
   var IS_ARRAY = Array.isArray;
   var ARRAY_PROTO = Array.prototype;
   var HAS_OWN = Function.prototype.call.bind(Object.prototype.hasOwnProperty);
   var APPLY = Function.prototype.call.bind(Function.prototype.apply);
   var CALL = Function.prototype.call.bind(Function.prototype.call);
   var HAS_SYMBOL = typeof Symbol === 'function';
   var SYM_TP = (HAS_SYMBOL && typeof Symbol.toPrimitive === 'symbol') ? Symbol.toPrimitive : null;
   var SYM_REPLACE = (HAS_SYMBOL && typeof Symbol.replace === 'symbol') ? Symbol.replace : null;
   var SYM_SPLIT = (HAS_SYMBOL && typeof Symbol.split === 'symbol') ? Symbol.split : null;
   var SYM_TAG = (HAS_SYMBOL && typeof Symbol.toStringTag === 'symbol') ? Symbol.toStringTag : null;
   var NO = OBJ_CREATE(null);         // dataOf: an accessor sits on the lookup path
   var CAP_MISS = OBJ_CREATE(null);   // matchesFor: over the cap; ACE's loop for that URI stays certified
   var PROTO_QUERY = OBJ_CREATE(null);   // matchesFor: a query key resolves on Object.prototype; as CAP_MISS
   var ORIGINAL = null;
   var ISMAT = null;
   var CATALOG_GET = null;
   var RAD_EACH = null;
   var JQ = null;
   var JQ_EACH = null;
   var JQ_TYPE = null;
   var JQ_ISWINDOW = null;
   var PINNED = [];
   var PROTO_GET = null;
   var PROTO_SET = null;
   var OP_HAS_OWN = null;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   // ---- full-body guard (the v683/v684 form: normalized text, FNV-1a 32 + length) ---------------------------------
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
   // Ember 1.8.1's superWrapper in both shipped forms (min as loaded: 67af46d8/196; ember-1.8.1.js: ee49ae14/308).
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
   function matches(pin, fn) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function matchesAny(pins, fn) {
      for (var i = 0; i < pins.length; i++) { if (matches(pins[i], fn)) { return true; } }
      return false;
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

   // ACE 0.9.6.22 show_team_workshop.js 65BD76690720BFE84E022724CFF53E847E7E848142040B354163A9231D0B9D1F;
   // radiant object.js 5334FF82E59A1B7365266C100BEC67204BADC30F886EFA0AA2F6FD9C655D1D86;
   // ACE ui/game/traces/catalog.js 4D257967246967CD1E3D34F04800796CABD94847D54FF4D5699CEBA07DC3DEF5 (stock 055E54E5... same getter);
   // jquery-2.1.4.min.js DF34524351C5FABC921A89183B5DA5667AEBD7B9E9A1C52255C76FF722935EA3 (as loaded by index.html),
   // jquery-2.1.4.js 0A7F216533D52B6C9A1D969B3CD64B4534C351AA0BBCAF3F3A4CA368369AD1A3.
   var ACE_UUR = { fnv: '27460260', len: 1189 };   // _updateUsableResources :2097-2140
   var RADIANT_ISMAT = { fnv: '40cad16a', len: 901 };  // radiant.isMaterial :528-557
   var CATALOG_PIN = { fnv: 'e0216dd2', len: 89 };  // StonehearthCatalog.getCatalogData
   var RADIANT_EACH_PIN = { fnv: 'cc6e06d6', len: 232 };  // radiant.each :348-362
   var JQ_EACH_PINS = [{ fnv: 'c645a197', len: 278 }, { fnv: 'd5b89c4f', len: 672 }];   // min, full :345
   var JQ_TYPE_PINS = [{ fnv: 'f2455dfe', len: 105 }, { fnv: '85753f6b', len: 232 }];   // min, full :300
   var JQ_ISWINDOW_PINS = [{ fnv: '9cd06d9c', len: 41 }, { fnv: 'a0e13375', len: 61 }];  // min, full :261

   // ---- descriptor-only probes ------------------------------------------------------------------------------------
   function isPrim(x) {
      var t = typeof x;
      return x === null || t === 'undefined' || t === 'string' || t === 'number' || t === 'boolean';
   }
   function isPlainObject(o) {
      if (o === null || typeof o !== 'object') { return false; }
      var p = GPO(o);
      return p === OP || p === null;
   }
   // The value a plain read of o[k] returns, found through descriptors only; NO when an accessor sits on the path.
   function dataOf(o, k) {
      var p = o;
      while (p !== null && p !== undefined) {
         var d = GOPD(p, k);
         if (d !== undefined) { return ('get' in d) ? NO : d.value; }
         p = GPO(p);
      }
      return undefined;
   }
   // True when a plain read of o[k] could run an accessor (o not null/undefined; a primitive reads through its wrapper
   // prototype). Object.prototype is certified per call.
   function accessorAt(o, k) {
      var p = (typeof o === 'object' || typeof o === 'function') ? o : GPO(o);
      for (;;) {
         var d = GOPD(p, k);
         if (d !== undefined) { return 'get' in d; }
         p = GPO(p);
         if (p === null || p === OP) { return false; }
      }
   }
   function plainFn(f) {
      return GOPD(f, 'valueOf') === undefined && GOPD(f, 'toString') === undefined
         && (SYM_TP === null || GOPD(f, SYM_TP) === undefined);
   }
   // The slots ACE's statements, radiant.isMaterial, radiant.each and jQuery reach implicitly; pinned at install.
   function pinSlots() {
      var SP = String.prototype;
      var RP = RegExp.prototype;
      var FP = Function.prototype;
      var list = [[OP, 'hasOwnProperty'], [OP, 'toString'], [OP, 'valueOf'], [OP.toString, 'call'],
                  [FP, 'call'], [FP, 'apply'], [FP, 'toString'], [FP, 'valueOf'], [FP, SYM_TP],
                  [Array, 'isArray'], [ARRAY_PROTO, 'join'], [ARRAY_PROTO, 'toString'], [ARRAY_PROTO, SYM_TP],
                  [SP, 'replace'], [SP, 'split'], [SP, 'indexOf'], [SP, SYM_SPLIT], [SP, SYM_REPLACE],
                  [RP, 'exec'], [RP, 'global'], [RP, 'ignoreCase'], [RP, 'multiline'], [RP, 'unicode'], [RP, 'sticky'],
                  [RP, 'flags'], [RP, 'source'], [RP, SYM_REPLACE], [window, 'Array']];
      var out = [];
      for (var i = 0; i < list.length; i++) {
         var h = list[i][0];
         var k = list[i][1];
         if (k === null) { continue; }
         var d = GOPD(h, k);
         if (d === undefined) { out.push({ h: h, k: k, kind: 0, v: null, s: null }); }
         else if ('get' in d) { out.push({ h: h, k: k, kind: 2, v: d.get, s: d.set }); }
         else { out.push({ h: h, k: k, kind: 1, v: d.value, s: null }); }
      }
      return out;
   }
   // Object.prototype: no accessor but the native __proto__ pair, no symbol key, function values without own
   // conversion hooks (a plain lookup on a plain object then runs no foreign code, and ToPrimitive of an inherited
   // value reaches only pinned natives); every pinned slot unchanged since install.
   function protoClean() {
      var names = GOPN(OP);
      for (var i = 0; i < names.length; i++) {
         var d = GOPD(OP, names[i]);
         if ('get' in d) {
            if (names[i] !== '__proto__' || d.get !== PROTO_GET || d.set !== PROTO_SET) { return false; }
         } else if (!isPrim(d.value) && (typeof d.value !== 'function' || !plainFn(d.value))) {
            return false;
         }
      }
      if (GOPS !== null && GOPS(OP).length !== 0) { return false; }
      for (var j = 0; j < PINNED.length; j++) {
         var p = PINNED[j];
         var c = GOPD(p.h, p.k);
         if (p.kind === 0) {
            if (c !== undefined) { return false; }
         } else if (c === undefined || ('get' in c) !== (p.kind === 2)) {
            return false;
         } else if (p.kind === 1 ? c.value !== p.v : (c.get !== p.v || c.set !== p.s)) {
            return false;
         }
      }
      return true;
   }
   // The per-call certificate, or null (ACE's original runs). Reads descriptors only.
   function certify(view) {
      if (api.disabled || !protoClean()) { return null; }
      var rad = dataOf(window, 'radiant');
      if (rad === NO || rad === null || typeof rad !== 'object' || dataOf(rad, 'isMaterial') !== ISMAT) { return null; }
      var app = dataOf(window, 'App');
      if (app === NO || app === null || typeof app !== 'object') { return null; }
      var wm = dataOf(app, 'workshopManager');
      if (wm === NO || wm === null || typeof wm !== 'object') { return null; }
      var td = dataOf(wm, 'usableItemTrackerData');
      if (td === NO || (td !== null && td !== undefined && typeof td !== 'object')) { return null; }
      var cat = dataOf(app, 'catalog');
      if (cat === NO || cat === null || typeof cat !== 'object' || dataOf(cat, 'getCatalogData') !== CATALOG_GET) { return null; }
      var cd = dataOf(cat, '_catalogData');
      if (cd === NO || (cd && typeof cd !== 'object')) { return null; }
      var q = dataOf(view, '_materialsToQuery');
      if (q === NO || !isPlainObject(q)) { return null; }
      var gold = false;
      if (RAD_EACH !== null && JQ !== null) {
         gold = dataOf(rad, 'each') === RAD_EACH && dataOf(window, '$') === JQ && dataOf(window, 'jQuery') === JQ
            && dataOf(JQ, 'each') === JQ_EACH && dataOf(JQ, 'type') === JQ_TYPE && dataOf(JQ, 'isWindow') === JQ_ISWINDOW;
      }
      return { catData: cd, q: q, gold: gold, st: null };
   }
   // ACE's gold step on v reads only data and calls only pinned functions (radiant.each -> jQuery each/isArraylike/
   // type/isWindow -> the stack-sum callback). Plain JSON and the trace's Ember objects (radiant trace.js :152-178,
   // whose for-in also yields Ember's inherited members) both qualify. Called only on a certified call.
   function goldPure(v) {
      if (accessorAt(v, 'items')) { return false; }
      var items = v.items;
      if (!items) { return true; }
      if (typeof items !== 'object' || IS_ARRAY(items)) { return false; }
      if (dataOf(items, 'length') !== undefined || dataOf(items, 'hasOwnProperty') !== OP_HAS_OWN
          || accessorAt(items, 'window') || accessorAt(items, 'nodeType')
          || (SYM_TAG !== null && accessorAt(items, SYM_TAG))) { return false; }
      var up = GPO(items);
      for (var key in items) {
         // jQuery's each reads every enumerated key; radiant.each's hasOwnProperty test then skips inherited ones
         var own = GOPD(items, key);
         if (own === undefined) {
            if (up !== null && accessorAt(up, key)) { return false; }
            continue;
         }
         if ('get' in own) { return false; }
         if (key.length >= 2 && key[0] === '_' && key[1] === '_') { continue; }   // radiant.each skips '__' keys
         var item = own.value;
         if (item === null || typeof item !== 'object' || accessorAt(item, 'stonehearth:stacks')) { return false; }
         var sc = item['stonehearth:stacks'];
         if (sc && (typeof sc !== 'object' || accessorAt(sc, 'stacks') || !isPrim(sc.stacks))) { return false; }
      }
      return true;
   }

   // ---- the index -------------------------------------------------------------------------------------------------
   // The view's own index slot; null when the view cannot carry one (ACE's original then runs).
   function stateOf(view) {
      var d = GOPD(view, STATE_KEY);
      if (d !== undefined) {
         if ('get' in d) { return null; }
         var s = d.value;
         if (s === null || typeof s !== 'object' || GPO(s) !== null) { return null; }
         var o = GOPD(s, 'owner');
         return (o !== undefined && !('get' in o) && o.value === api) ? s : null;
      }
      var st = OBJ_CREATE(null);
      st.owner = api;
      st.q = OBJ_CREATE(null);
      st.n = 0;
      st.map = OBJ_CREATE(null);
      st.size = 0;
      st.fn = null;
      var desc = OBJ_CREATE(null);
      desc.value = st;
      desc.writable = true;
      desc.configurable = true;
      desc.enumerable = false;
      try {
         DEFINE(view, STATE_KEY, desc);
      } catch (e) {
         return null;
      }
      return st;
   }
   // Enumerates the query object now (for-in order, inherited enumerable keys included, as ACE's loop) and resets
   // the index when the sequence or radiant.isMaterial differs from the one it was built for.
   function snapshotInto(st, q) {
      var buf = OBJ_CREATE(null);
      var n = 0;
      for (var k in q) {
         buf[n] = k;
         n++;
      }
      var same = n === st.n;
      for (var i = 0; same && i < n; i++) {
         if (buf[i] !== st.q[i]) { same = false; }
      }
      if (!same || st.fn !== ISMAT) {
         if (st.fn !== null) { counters.resets++; }
         st.q = buf;
         st.n = n;
         st.map = OBJ_CREATE(null);
         st.size = 0;
         st.fn = ISMAT;
      }
   }
   // The per-call certificate with the view's index state, or null (ACE's original runs).
   function admit(view) {
      var env = certify(view);
      if (env === null) { return null; }
      var st = stateOf(view);
      if (st === null) { return null; }
      snapshotInto(st, env.q);
      env.st = st;
      return env;
   }
   // The property key radiant.isMaterial's cache uses, for the two admitted forms; null for anything else.
   function keyOf(m) {
      if (typeof m === 'string') { counters.string_keys++; return m; }
      if (m === null || typeof m !== 'object' || !IS_ARRAY(m) || GPO(m) !== ARRAY_PROTO) { return null; }
      if (GOPD(m, 'toString') !== undefined || GOPD(m, 'join') !== undefined || GOPD(m, 'valueOf') !== undefined
          || (SYM_TP !== null && GOPD(m, SYM_TP) !== undefined)) { return null; }
      var n = m.length;
      for (var i = 0; i < n; i++) {
         var d = GOPD(m, i);
         if (d === undefined || ('get' in d) || typeof d.value !== 'string') { return null; }
      }
      counters.array_keys++;
      return m.join(',');
   }
   // The matching query keys (null-prototype list with .n, shared, read-only); CAP_MISS when the key is over the cap;
   // PROTO_QUERY when a query key resolves on Object.prototype; null when ACE's own loop must run for this URI and may
   // reach foreign code.
   function matchesFor(st, m) {
      var key = keyOf(m);
      if (key === null) { counters.foreign_materials++; return null; }
      if (key in OP) { counters.hazard_keys++; return null; }   // radiant.isMaterial's cache would read an inherited value
      var hit = st.map[key];
      if (hit !== undefined) { counters.index_hits++; return hit; }
      if (st.size >= MAX_KEYS) { counters.cap_misses++; return CAP_MISS; }
      // checked before any build call, so ACE's loop that then runs for this URI repeats nothing
      for (var j = 0; j < st.n; j++) {
         if (st.q[j] in OP) { counters.inherited_queries++; return PROTO_QUERY; }
      }
      var list = OBJ_CREATE(null);
      var n = 0;
      for (var i = 0; i < st.n; i++) {
         counters.built_calls++;
         if (radiant.isMaterial(m, st.q[i])) {
            list[n] = st.q[i];
            n++;
         }
      }
      list.n = n;
      st.map[key] = list;
      st.size++;
      counters.index_builds++;
      return list;
   }

   // ---- provenance and the bounded receipt -----------------------------------------------------------------------
   function isCellView(view) {
      if (!view || typeof view !== 'object' || !HAS_OWN(view, '_aocV682Cell')) { return false; }
      var d = GOPD(view, '_aocV682Cell');
      return !!d && HAS_OWN(d, 'value') && d.value === true;
   }
   function isLiveView(view) {
      var C = window.App && App.StonehearthTeamCrafterView;
      return !!C && typeof C === 'function' && view instanceof C && !view.isDestroying && !view.isDestroyed;
   }
   // Once per session: ACE's original on a shadow of the same view must give the same values, key order included.
   function confirm(view, served) {
      counters.receipt_checks++;
      var shadow = OBJ_CREATE(view);
      CALL(ORIGINAL, shadow);
      var same = JSON.stringify(shadow._usableUris) === JSON.stringify(view._usableUris)
         && JSON.stringify(shadow._usableMaterials) === JSON.stringify(view._usableMaterials);
      if (!same) {
         counters.receipt_mismatch++;
         api.disabled = true;
         counters.disabled = 1;
         view._usableUris = shadow._usableUris;
         view._usableMaterials = shadow._usableMaterials;
         jslog('[aoc] V682 PARITY MISMATCH: the indexed update differed from ACE on its first natural use; ACE values kept, index disabled for the session');
         return;
      }
      counters.delivered = 1;
      var alias = '?';
      try { alias = String(view.get('model.alias')); } catch (e) {}
      jslog('[aoc] V682 DELIVERED #1 usable materials of ' + alias + ' updated from the index (' + served + ' URIs served, '
         + api.lastQueries + ' queries; ACE would have re-run radiant.isMaterial for each pair); ACE\'s original on a shadow view agreed');
   }
   // clean: every step of the call was certified, so the shadow run repeats no foreign code.
   function booked(view, served, clean) {
      if (api.cell_active === true || isCellView(view)) { counters.cell_calls++; return; }
      if (!clean || counters.delivered > 0 || counters.receipt_checks > 0 || served === 0) { return; }
      if (!isLiveView(view)) { return; }
      var visible = false;
      try { visible = !!view.get('isVisible'); } catch (e) {}
      if (!visible) { return; }
      try { confirm(view, served); }
      catch (e2) {
         if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' receipt check fault: ' + errText(e2)); }
      }
   }

   // ---- the replica: ACE :2097-2140 with the inner material loop read from the index --------------------------------
   var WRAP = function () {
      var self = this;
      counters.calls++;
      var env = admit(self);
      if (env === null) {
         counters.delegated++;
         return APPLY(ORIGINAL, this, arguments);
      }
      var st = env.st;
      var live = true;     // false after a failed recheck: ACE's statements for the rest of the call
      var dirty = false;   // foreign code may have run since the last certification
      var unproven = 0;
      api.lastQueries = st.n;
      var hits0 = counters.index_hits;
      var usableUris = {};
      var usableMaterials = {};

      var trackerData = App.workshopManager.usableItemTrackerData;

      for (var uri in trackerData) {
         if (live && !dirty && accessorAt(trackerData, uri)) { dirty = true; unproven++; }
         var v = trackerData[uri];
         if (live && !dirty && (v === null || v === undefined || accessorAt(v, 'count'))) { dirty = true; unproven++; }
         var num = v.count;

         if (uri == 'stonehearth:loot:gold') {
            if (live && !dirty) {
               if (env.gold && goldPure(v)) { counters.gold_proven++; } else { dirty = true; unproven++; }
            }
            num = 0;
            radiant.each(v.items, function (_, item) {
               var stacksComp = item['stonehearth:stacks'];
               if (stacksComp) {
                  num += stacksComp.stacks;
               }
            });
         }
         var plainNum = isPrim(num);
         if (live && !dirty && !plainNum) { dirty = true; unproven++; }

         // Update usableUris.
         usableUris[uri] = (usableUris[uri] || 0) + num;
         if (live && !dirty && accessorAt(v, 'canonical_uri')) { dirty = true; unproven++; }
         var canonicalUri = v.canonical_uri;
         if (live && !dirty && !isPrim(canonicalUri)) { dirty = true; unproven++; }
         if (canonicalUri && canonicalUri != uri) {
            usableUris[canonicalUri] = (usableUris[canonicalUri] || 0) + num;
         }

         // Update usableMaterials.
         var inverseTranformedUri = uri.replace(/&#46;/g, '.');
         if (live && !dirty && env.catData && accessorAt(env.catData, inverseTranformedUri)) { dirty = true; unproven++; }
         var catalogData = App.catalog.getCatalogData(inverseTranformedUri);
         var indexable = live && plainNum;
         if (indexable && catalogData && accessorAt(catalogData, 'materials')) {
            indexable = false;
            dirty = true;
            unproven++;
         }
         if (catalogData && catalogData.materials) {
            var hits = null;
            if (indexable) {
               if (dirty) {
                  counters.rechecks++;
                  var again = certify(self);
                  if (again === null) {
                     live = false;
                     counters.stock_tails++;
                  } else {
                     env = again;
                     snapshotInto(st, env.q);
                     dirty = false;
                  }
               }
               if (live) { hits = matchesFor(st, catalogData.materials); }
            }
            if (hits === null || hits === CAP_MISS || hits === PROTO_QUERY) {
               for (var material in self._materialsToQuery) {
                  if (radiant.isMaterial(catalogData.materials, material)) {
                     usableMaterials[material] = (usableMaterials[material] || 0) + num;
                  }
               }
               if (live && hits === null) { dirty = true; unproven++; }
            } else {
               for (var i = 0; i < hits.n; i++) {
                  var hitKey = hits[i];
                  usableMaterials[hitKey] = (usableMaterials[hitKey] || 0) + num;
               }
            }
         }
      }

      self._usableUris = usableUris;
      self._usableMaterials = usableMaterials;
      counters.unproven_steps += unproven;
      // URIs answered by a warm entry in this call: the isMaterial work ACE would have repeated
      booked(self, counters.index_hits - hits0, live && unproven === 0);
   };

   api.wrapper = WRAP;
   api.pins = { update: ACE_UUR.fnv + '/' + ACE_UUR.len, isMaterial: RADIANT_ISMAT.fnv + '/' + RADIANT_ISMAT.len,
                catalog: CATALOG_PIN.fnv + '/' + CATALOG_PIN.len, each: RADIANT_EACH_PIN.fnv + '/' + RADIANT_EACH_PIN.len };
   api.stateOf = function (view) {
      var d = GOPD(view, STATE_KEY);
      return (d && HAS_OWN(d, 'value')) ? d.value : null;
   };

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
      var live = P._updateUsableResources;
      if (live === WRAP) { return skip('already applied (the prototype carries this replica)', 'installed'); }
      if (!matches(ACE_UUR, live)) { return skip('_updateUsableResources body signature differs: read ' + describeBody(live)); }
      if (!window.radiant || !matches(RADIANT_ISMAT, radiant.isMaterial)) {
         return skip('radiant.isMaterial body signature differs: read ' + describeBody(window.radiant && radiant.isMaterial));
      }
      var cat = dataOf(App, 'catalog');
      var getter = (cat !== NO && cat !== null && typeof cat === 'object') ? dataOf(cat, 'getCatalogData') : undefined;
      if (!matches(CATALOG_PIN, getter)) { return skip('App.catalog.getCatalogData body signature differs: read ' + describeBody(getter)); }
      if (!isPlainObject(App.workshopManager)) { return skip('App.workshopManager is not the plain ACE manager object'); }
      var d = GOPD(P, '_updateUsableResources');
      if (!d || !HAS_OWN(d, 'value') || d.writable !== true) { return skip('the prototype _updateUsableResources slot is not a plain writable value'); }
      var each = dataOf(radiant, 'each');
      var jq = dataOf(window, '$');
      var goldPins = matches(RADIANT_EACH_PIN, each) && jq !== NO && jq !== null && jq !== undefined
         && dataOf(window, 'jQuery') === jq && matchesAny(JQ_EACH_PINS, dataOf(jq, 'each'))
         && matchesAny(JQ_TYPE_PINS, dataOf(jq, 'type')) && matchesAny(JQ_ISWINDOW_PINS, dataOf(jq, 'isWindow'));
      var envNote = '';
      try {
         ORIGINAL = live;
         ISMAT = radiant.isMaterial;
         CATALOG_GET = getter;
         RAD_EACH = goldPins ? each : null;
         JQ = goldPins ? jq : null;
         JQ_EACH = goldPins ? dataOf(jq, 'each') : null;
         JQ_TYPE = goldPins ? dataOf(jq, 'type') : null;
         JQ_ISWINDOW = goldPins ? dataOf(jq, 'isWindow') : null;
         var pd = GOPD(OP, '__proto__');
         PROTO_GET = (pd !== undefined && ('get' in pd)) ? pd.get : null;
         PROTO_SET = (pd !== undefined && ('get' in pd)) ? pd.set : null;
         OP_HAS_OWN = dataOf(OP, 'hasOwnProperty');
         PINNED = pinSlots();
         envNote = protoClean() ? 'certifiable' : 'NOT certifiable (every call runs ACE)';
         P._updateUsableResources = WRAP;
         if (C.proto()._updateUsableResources !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._updateUsableResources === WRAP) { P._updateUsableResources = live; } } catch (e2) {}
         ORIGINAL = null;
         ISMAT = null;
         CATALOG_GET = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      api.environment = envNote;
      api.goldProvable = goldPins ? 1 : 0;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (replica of ACE _updateUsableResources ' + ACE_UUR.fnv + '/' + ACE_UUR.len + ' ('
         + (live.wrappedFunction ? 'ember-wrapped' : 'plain') + ') with a per-view material-key index over radiant.isMaterial '
         + RADIANT_ISMAT.fnv + '/' + RADIANT_ISMAT.len + '; catalog getter ' + CATALOG_PIN.fnv + '/' + CATALOG_PIN.len
         + '; gold step ' + (goldPins ? 'provable' : 'unproven (recheck per call)') + '; environment ' + envNote
         + '; cap ' + MAX_KEYS + ' keys; default on; kill switch mods.aoc.v682_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply ------------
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
      if (window.App && App.StonehearthTeamCrafterView && App.workshopManager && App.catalog && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('workshop class never became ready'); return; }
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
         query('mods.aoc.v682_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v682_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9827a019 */
