(window._aocUiEntries = window._aocUiEntries || []).push('v694_palette_search_tags');
// V-694 (CPU #34): ACE item_palette.js updateItems (:148-225) resets self._searchTags = {} on every update (:222) and
// _updateItems (:257-260) then calls _cacheSearchTags (:355-383) for the first included entry of each URI: a catalog
// read, i18n.t + toLowerCase of name and description, the crafter's job name, a material split/concat and a filter. A
// pure count update rebuilds identical tags for every URI, with or without an active search.
//
// Fix (gate mods.aoc.v694_fix, default on per C-720 / G-1050, kill switch mods.aoc.v694_fix=false; client page only, no server body, no
// save state): a memo prefilter on the prototype's _cacheSearchTags, bounded per palette instance.
//   * Catalog key: the entry's own display_name, description and materials (string, or a copy of a string array
//     compared element by element) and the job name of THIS call's item (the first included entry, as stock), as plain
//     data. The entry is read without invoking code (G1044): App.catalog.getCatalogData must resolve through data
//     properties to the pinned catalog.js body, and the reads that body makes (_catalogData, the entry) must be data
//     properties too. Any accessor, unpinned getter, inherited field or other value shape runs ACE's body without one
//     extra read or call, so stock's getter calls keep their order and count.
//   * Translation freshness (G1038): each translated token gets a state from the path ACE helpers.js i18n.t takes
//     (:54-162): its explicit namespace; that namespace's current-language bundle when hasResourceBundle says it has
//     values, else the module default_locale from App.getModuleData(), else the language chain. The module locale is
//     read like the catalog (G1044): the pinned app.js body over data properties _moduleData, moduleData[ns] and
//     default_locale, else the token is uncertified. The state is the resolved leaf string (own data properties only,
//     no getter is invoked) or a whole-chain miss proven by i18n.exists. A hit needs every token state to equal the one
//     recorded when ACE's body built the tags.
//   * A generation is one _searchTags object (one update). It takes at most one bundle snapshot per used namespace and
//     language (getResourceBundle: a shallow copy whose values are the live nodes) and resolves each leaf's parent node
//     once, so every used leaf is re-read every update: an in-place write, a replaced bundle or top node, a bundle that
//     appears or empties and a changed default_locale are all seen. The generation context binds i18n, the pinned
//     bodies of i18n.t (ACE, both backup-language variants), translate, exists, hasResourceBundle, getResourceBundle,
//     lng, isInitialized, toLanguages and parseMissingKey (ACE index.html), lng(), _debug_show_untranslated and the
//     option fields the path reads, all read as data properties; any change flushes the palette's memo.
//   * A module locale's first lookup in a generation asks i18n.exists with it first: stock's own sync load of a missing
//     locale chain (i18next :1625-1633) happens there and may replace store parts other namespaces were read from, so
//     the call's tokens are then resolved again on fresh snapshots. When a token stock translates earlier in the same
//     call reads a language of that chain, the token is uncertified instead, so ACE's body keeps stock's load order.
//   * Uncertifiable tokens run ACE's body and store nothing: a key or leaf holding the interpolation prefix, the reuse
//     prefix or "[name(" (replacement, nested reuse, the localizeEntityName postprocessor), a leaf equal to its key, an
//     accessor, inherited or non-string leaf, a miss under the backup-language translator, with sendMissing or an
//     unpinned parseMissingKey, a key found only in a later chain language, an unusable default_locale, and a
//     non-namespaced token that resolves.
//   * Foreign fallback (G1044): every call that runs ACE's body on an uncertified, uncacheable or faulted shape first
//     clears its generation's snapshots and token states and marks the context stale, since that body may run foreign
//     code that loads or replaces store parts, the locale or the options. The next call of the same update re-probes
//     the whole context before any hit and keeps the palette's memo only when the context is identical.
//   * A hit writes a fresh copy of the tags ACE's own body produced; a miss runs ACE's body once with the same
//     this/arguments and records its result only when it is a plain array of strings.
//   * Bound: entries used in the current or the previous generation only; the memo is an own property of the widget
//     instance and dies with it. No catalog, i18n or global patch; the probes use public i18next reads only
//     (hasResourceBundle and lng as stock calls them, getResourceBundle, exists, functions.toLanguages).
// Residual (declared): i18next's postProcessors map is private, so a later replacement of localizeEntityName is not
// observed (helpers.js registers it once; no other registrant in this composition). A store part replaced in the middle
// of one update by stock code outside _cacheSearchTags (a lazy locale load from another i18n.t) is seen from the next
// update. The pinned i18next reads inside the store (getResourceBundle's shallow copy, exists over the language chain)
// are plain reads of resource data; i18next and this composition create no accessor there.
// Install: ACE's raw _cacheSearchTags, updateItems and _updateItems (constructor._proto) must match their pins, the
// live _cacheSearchTags slot must be the jQuery UI 1.10.3 factory proxy and the translation path must be the pinned
// one; otherwise SKIPPED and ACE stays. V-680 owns _updateItems (its replica keeps the call site), V-681 owns _create.
// Bounded receipt: one `V694 DELIVERED #1` row the first time a natural update reuses tags. Cell traffic
// (window._aocV694.cell_active, or an own _aocV694Cell === true on the widget instance) is booked as reused_cell. ES5.
(function () {
   var TAG = '[aoc] PATCH v694_fix';
   var MAX_FAULT_ROWS = 3;
   var MEMO = '_aocV694Memo';
   var counters = { install_state: 'none', installed: 0, calls: 0, built: 0, reused: 0, reused_cell: 0, uncacheable: 0,
                    uncertified: 0, unrecorded: 0, generations: 0, flushes: 0, snapshots: 0, faults: 0, delivered: 0,
                    refreshes: 0, reloads: 0 };
   var api = window._aocV694 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null };
   var ORIGINAL = null;
   var OWNER = {};
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   var HOP = Object.prototype.hasOwnProperty;
   var GOPD = Object.getOwnPropertyDescriptor;
   var PROTO = Object.getPrototypeOf;
   function hasOwn(o, k) { return HOP.call(o, k); }
   function isObj(v) { return v !== null && (typeof v === 'object' || typeof v === 'function'); }

   // ---- full-body guard (normalized text, FNV-1a 32 + length) --------------------------------------------------------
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
   function signatureOf(fn) {
      if (typeof fn !== 'function') { return null; }
      var t = normText(Function.prototype.toString.call(fn));
      return fnv1a(t) + '/' + t.length;
   }
   function describe(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      var t = normText(Function.prototype.toString.call(fn));
      return fnv1a(t) + '/' + t.length + ' head="' + t.substring(0, 80) + '"';
   }
   var FACTORY_PROXIES = ['152efe48/151', '25076c8a/263'];   // jquery-ui-1.10.3.min.js as loaded, jquery-ui-1.10.3.js
   // ACE item_palette.js 163DD228C4D526A76A0E1AF4D451E59873BA17F7DD6B2CFD1B94ED45C224A394
   var ACE_CACHE = '90e8e91e/890';     // _cacheSearchTags :355-383
   var ACE_UPDATE = '77e4c40a/2002';   // updateItems :148-225 (new _searchTags per update)
   var ACE_INNER = '46eaa831/2293';    // _updateItems :227-310 (the call site :257-260)
   // the getters stock calls on the way (G1044): ACE catalog.js 4D257967... getCatalogData (:26-31, the same body as
   // stock catalog.js :24-29) and stock app.js 2BEFC530... getModuleData (:39-41); both are pure data reads
   var CATALOG_GET = 'e0216dd2/89';
   var MODULE_GET = '1f41c1a0/39';
   // the translation path: ACE helpers.js 20B45D3A..., i18next-1.10.1.js C0AD8D84..., ACE index.html init_i18n
   var I18N_PINS = {
      t_none: '6a658100/1715',            // helpers.js stonehearth_translate, backup language 'none' (:62-108)
      t_backup: '8d180c20/1884',          // helpers.js stonehearth_translate with a backup language (:111-159)
      translate: '959153c6/299',          // i18next translate (:1468-1477)
      exists: '2ada4c65/185',             // exists (:1459-1466)
      hasResourceBundle: '28f5b9ec/282',  // (:1033-1049)
      getResourceBundle: '59fb9dce/169',  // (:1051-1058)
      lng: '48980300/37',                 // (:1203-1205)
      isInitialized: '8f9d8f0b/48',       // (:999-1001)
      toLanguages: 'c61fb3b4/1198',       // f.toLanguages (:811-857)
      parseMissingKey: '8710ff29/108'     // ACE index.html init_i18n (:60-65)
   };
   var SLOTS = ['t', 'translate', 'exists', 'hasResourceBundle', 'getResourceBundle', 'lng', 'isInitialized', 'toLanguages'];

   // ---- data-only reads (no getter is ever invoked; HOP/GOPD inline keep the hit path monomorphic) ------------------
   var ABSENT = { absent: true };
   var BAD = {};
   var NOPE = {};
   function slot(o, k) {
      var d = GOPD(o, k);
      if (d) { return HOP.call(d, 'value') ? { value: d.value } : null; }
      return (k in o) ? null : ABSENT;
   }
   // what stock's plain read o[k] returns, found along the prototype chain without invoking code (undefined when no
   // object on the chain has k), or NOPE when the lookup meets an accessor or o is not an object
   function dget(o, k) {
      if (!isObj(o)) { return NOPE; }
      for (var p = o; p !== null; p = PROTO(p)) {
         var d = GOPD(p, k);
         if (d) { return HOP.call(d, 'value') ? d.value : NOPE; }
      }
      return undefined;
   }
   var sigCache = {};
   function pinnedAs(slotName, fn, pin) {   // the body signature of fn equals pin, cached per slot and function identity
      var c = sigCache[slotName];
      if (!c || c.fn !== fn) { c = sigCache[slotName] = { fn: fn, sig: signatureOf(fn) }; }
      return c.sig === pin;
   }
   // App (the global stock reads), or null
   function appObject() {
      var a = dget(window, 'App');
      return (a !== NOPE && isObj(a)) ? a : null;
   }
   // App.catalog.getCatalogData(uri) without invoking code: the entry, or NOPE (ACE's body must run)
   function catalogEntry(uri) {
      var A = appObject();
      if (!A) { return NOPE; }
      var c = dget(A, 'catalog');
      if (c === NOPE || !isObj(c)) { return NOPE; }
      var gf = dget(c, 'getCatalogData');
      if (typeof gf !== 'function' || !pinnedAs('catalog', gf, CATALOG_GET)) { return NOPE; }
      var cd = dget(c, '_catalogData');
      if (cd === NOPE) { return NOPE; }
      if (!cd) { return null; }   // the pinned body returns null
      return dget(cd, uri);
   }
   // helpers.js :84-88 without invoking code: the module's default_locale (or a falsy value), or NOPE (uncertified)
   function moduleLocale(ns) {
      var A = appObject();
      if (!A) { return NOPE; }
      var gm = dget(A, 'getModuleData');
      if (typeof gm !== 'function' || !pinnedAs('module', gm, MODULE_GET)) { return NOPE; }
      var md = dget(A, '_moduleData');
      if (md === NOPE) { return NOPE; }
      if (!md) { return null; }    // moduleData ? ... : null
      var mod = dget(md, ns);
      if (mod === NOPE) { return NOPE; }
      if (!mod) { return null; }   // mod && ...
      return dget(mod, 'default_locale');
   }
   // a catalog text field: the value (undefined when absent, null or a string), or BAD for an accessor, an inherited
   // field or another type
   function textOf(o, k) {
      var d = GOPD(o, k);
      if (d) {
         if (!HOP.call(d, 'value')) { return BAD; }
         var v = d.value;
         return (v === undefined || v === null || typeof v === 'string') ? v : BAD;
      }
      return (k in o) ? BAD : undefined;
   }
   // the catalog/crafter key of one call, or null when ACE's body must run
   function keyFor(uri, item) {
      if (typeof uri !== 'string') { return null; }
      var cd = catalogEntry(uri);
      if (cd === NOPE || !cd || typeof cd !== 'object') { return null; }
      var dn = textOf(cd, 'display_name');
      var ds = textOf(cd, 'description');
      if (dn === BAD || ds === BAD) { return null; }
      var md = GOPD(cd, 'materials');
      var m;
      if (md) { if (!HOP.call(md, 'value')) { return null; } m = md.value; }
      else if ('materials' in cd) { return null; }
      var mk = 'none';
      var mv = null;
      if (!m) { mk = 'none'; }
      else if (typeof m === 'string') { mk = 'str'; mv = m; }
      else if (Array.isArray(m)) {
         mk = 'arr';
         mv = [];
         for (var i = 0; i < m.length; i++) {
            var e = GOPD(m, i);
            if (!e || !HOP.call(e, 'value') || typeof e.value !== 'string') { return null; }
            mv.push(e.value);
         }
      } else { return null; }
      if (!item || typeof item !== 'object') { return null; }
      var job = null;
      var cbd = GOPD(item, 'craftedBy');
      var cbv;
      if (cbd) { if (!HOP.call(cbd, 'value')) { return null; } cbv = cbd.value; }
      else if ('craftedBy' in item) { return null; }
      if (cbv) {
         if (typeof cbv !== 'object') { return null; }
         var jd = GOPD(cbv, 'jobName');
         var jv;
         if (jd) { if (!HOP.call(jd, 'value')) { return null; } jv = jd.value; }
         else if ('jobName' in cbv) { return null; }
         if (jv) { if (typeof jv !== 'string') { return null; } job = jv; }   // stock translates only a truthy job name
      }
      return { dn: dn, ds: ds, mk: mk, mv: mv, job: job };
   }
   function sameKey(a, b) {
      if (a.dn !== b.dn || a.ds !== b.ds || a.mk !== b.mk || a.job !== b.job) { return false; }
      if (a.mk === 'arr') {
         if (a.mv.length !== b.mv.length) { return false; }
         for (var i = 0; i < a.mv.length; i++) { if (a.mv[i] !== b.mv[i]) { return false; } }
         return true;
      }
      return a.mv === b.mv;
   }
   function newMap() { return Object.create(null); }

   // ---- the translation context of one generation; ok=false runs ACE's body for the whole update ---------------------
   var pinCache = [];
   function pinOf(i, fn) {   // the I18N_PINS name the body matches, cached per slot and function identity
      var c = pinCache[i];
      if (c && c.fn === fn) { return c.name; }
      var s = signatureOf(fn);
      var name = '';
      for (var k in I18N_PINS) { if (hasOwn(I18N_PINS, k) && I18N_PINS[k] === s) { name = k; break; } }
      pinCache[i] = { fn: fn, name: name };
      return name;
   }
   function nonEmpty(s) { return typeof s === 'string' && s.length > 0; }
   function genProbe() {
      var g = { ok: false, why: '', i: null, f: null, fo: null, tv: '', lng: null, dbg: undefined,
                pmk: undefined, nss: null, kss: null, ip: null, rp: null, se: false, foe: false, miss: false,
                ns: newMap(), tok: newMap(), asked: newMap(), epoch: 0 };
      var bad = false;
      function rd(o, k) {   // a data read; an accessor anywhere makes the context uncertifiable
         if (bad) { return undefined; }
         var v = dget(o, k);
         if (v === NOPE) { bad = true; return undefined; }
         return v;
      }
      var I = rd(window, 'i18n');
      g.dbg = rd(window, '_debug_show_untranslated');
      if (bad) { g.why = 'an accessor on window.i18n or _debug_show_untranslated'; return g; }
      if (!isObj(I)) { g.why = 'no i18n object'; return g; }
      g.i = I;
      g.fo = rd(I, 'functions');
      g.f = [rd(I, 't'), rd(I, 'translate'), rd(I, 'exists'), rd(I, 'hasResourceBundle'), rd(I, 'getResourceBundle'),
             rd(I, 'lng'), rd(I, 'isInitialized'), isObj(g.fo) ? rd(g.fo, 'toLanguages') : undefined];
      if (bad) { g.why = 'an accessor on the i18n API'; return g; }
      for (var i = 0; i < g.f.length; i++) {
         var p = typeof g.f[i] === 'function' ? pinOf(i, g.f[i]) : '';
         if (i === 0) {
            if (p !== 't_none' && p !== 't_backup') { g.why = 'i18n.t is not the pinned ACE translator'; return g; }
            g.tv = p;
         } else if (p !== SLOTS[i]) { g.why = 'i18n ' + SLOTS[i] + ' body differs'; return g; }
      }
      if (g.f[6]() !== true) { g.why = 'i18n not initialized'; return g; }
      g.lng = g.f[5]();
      if (!nonEmpty(g.lng) || g.lng.toLowerCase() === 'cimode') { g.why = 'no current language'; return g; }
      var o = rd(I, 'options');
      if (bad) { g.why = 'an accessor on i18n.options'; return g; }
      if (!o || typeof o !== 'object') { g.why = 'no i18n options'; return g; }
      g.nss = rd(o, 'nsseparator'); g.kss = rd(o, 'keyseparator'); g.ip = rd(o, 'interpolationPrefix'); g.rp = rd(o, 'reusePrefix');
      var pp = rd(o, 'postProcess');
      var fdn = rd(o, 'fallbackToDefaultNS');
      var fns = rd(o, 'fallbackNS');
      var dv = rd(o, 'defaultVariables');
      var se = rd(o, 'showKeyIfEmpty');
      var foe = rd(o, 'fallbackOnEmpty');
      var sm = rd(o, 'sendMissing');
      g.pmk = rd(o, 'parseMissingKey');
      var fnl = isObj(fns) ? rd(fns, 'length') : undefined;
      if (bad) { g.why = 'an accessor in the i18n options'; return g; }
      if (!nonEmpty(g.nss) || !nonEmpty(g.kss) || !nonEmpty(g.ip) || !nonEmpty(g.rp)) { g.why = 'separator/prefix options'; return g; }
      if (pp !== undefined && pp !== '') { g.why = 'a global postProcess'; return g; }
      if (fdn === true || (fns && !(isObj(fns) && fnl === 0))) { g.why = 'fallback namespaces'; return g; }
      if (typeof dv === 'object') { g.why = 'defaultVariables'; return g; }
      g.se = !!se;
      g.foe = foe === true;
      // a miss returns parseMissingKey(key) only with the plain translator, no sendMissing and the pinned (or no) handler
      g.miss = g.tv === 't_none' && !sm
         && (!g.pmk || (typeof g.pmk === 'function' && pinOf(g.f.length, g.pmk) === 'parseMissingKey'));
      g.ok = true;
      return g;
   }
   function sameGen(a, b) {
      if (!a || !b || !a.ok || !b.ok || a.i !== b.i || a.fo !== b.fo) { return false; }
      for (var i = 0; i < a.f.length; i++) { if (a.f[i] !== b.f[i]) { return false; } }
      return a.lng === b.lng && a.dbg === b.dbg && a.pmk === b.pmk && a.nss === b.nss && a.kss === b.kss && a.ip === b.ip
         && a.rp === b.rp && a.se === b.se && a.foe === b.foe && a.miss === b.miss;
   }

   // ---- token states: the source helpers.js selects and the leaf it resolves ------------------------------------------
   var K_BAD = 0;
   var K_CUR = 1;
   var K_CHAIN = 2;
   var K_DL = 3;
   var MISS = {};
   // the namespace's effective source this generation, as stonehearth_translate chooses it
   function nsState(g, ns) {
      var s = g.ns[ns];
      if (s) { return s; }
      s = { kind: K_BAD, name: ns, l: null, dl: null, snap: null, par: null };
      if (g.f[3](g.lng, ns)) { s.kind = K_CUR; s.l = g.lng; }
      else {
         var dl = moduleLocale(ns);
         if (dl !== NOPE) {
            if (!dl) { s.kind = K_CHAIN; }
            else if (typeof dl === 'string') {
               var ls = g.f[7].call(g.fo, dl);
               if (ls && typeof ls[0] === 'string') { s.kind = K_DL; s.dl = dl; s.l = ls[0]; }
            }
         }
      }
      g.ns[ns] = s;
      return s;
   }
   // one step of _find's walk (:1720-1731): the next node, MISS, or null (an accessor, an inherited key, or a shape that
   // stock reads in another way)
   function stepInto(node, k) {
      if (typeof node === 'string') { return (node === '' || (k in Object(node))) ? null : MISS; }
      if (node === null || typeof node !== 'object') { return null; }
      var d = GOPD(node, k);
      if (!d) { return (k in node) ? null : MISS; }
      if (!HOP.call(d, 'value')) { return null; }
      return d.value === undefined ? MISS : d.value;
   }
   // the leaf string at sub in the namespace snapshot, MISS or null. A leaf's parent node is resolved once per generation
   // (entries share their entity and group nodes); a key with an empty segment ends stock's walk early (while (keys[x]))
   // and takes the plain walk.
   function walk(g, s, sub) {
      var node = s.snap;
      if (!node) { node = s.snap = g.f[4](s.l, s.name); counters.snapshots++; s.par = newMap(); }
      var keys = sub.split(g.kss);
      var last = keys.length - 1;
      var x = 0;
      for (var q = 0; q <= last; q++) { if (!keys[q]) { last = -1; break; } }
      if (last > 0) {
         var pk = sub.substring(0, sub.length - keys[last].length - g.kss.length);
         var par = s.par[pk];
         if (par === undefined) {
            par = node;
            for (x = 0; x < last && par !== null && par !== MISS; x++) { par = stepInto(par, keys[x]); }
            s.par[pk] = par;
         }
         if (par === null || par === MISS) { return par; }
         node = stepInto(par, keys[last]);
         if (node === null || node === MISS) { return node; }
         return typeof node === 'string' ? node : null;
      }
      for (x = 0; keys[x]; x++) {
         node = stepInto(node, keys[x]);
         if (node === null || node === MISS) { return node; }
      }
      return typeof node === 'string' ? node : null;
   }
   function leafState(g, s, sub, key, pre) {
      var v = walk(g, s, sub);
      if (v === null) { return null; }
      if (v !== MISS) {
         if (v.indexOf(g.ip) >= 0 || v.indexOf(g.rp) >= 0 || v.indexOf('[name(') >= 0 || v === key) { return null; }
         if ((g.foe && v.trim() === '') || (g.se && v === '')) { return null; }
         return pre + 'F' + v;
      }
      if (!g.miss) { return null; }
      return g.f[2](key, s.kind === K_DL ? { lng: s.dl } : undefined) ? null : pre + 'M';
   }
   // A module locale's first lookup may load its chain. Ahead of ACE's body that load moves before the translations
   // stock makes earlier in the same call (prior: their states), which is harmless only when they read none of the
   // chain's languages: a 'D' state reads its own locale's chain, any other state the current language's chain.
   function askable(g, dl, prior) {
      if (!prior || prior.length === 0) { return true; }
      var chain = g.f[7].call(g.fo, dl);
      for (var i = 0; i < prior.length; i++) {
         var st = prior[i];
         if (st === 'E') { continue; }   // not translated
         var langs = g.f[7].call(g.fo, st.charAt(0) === 'D' ? st.substring(1, st.indexOf('\u0001')) : g.lng);
         for (var j = 0; j < chain.length; j++) { if (langs.indexOf(chain[j]) >= 0) { return false; } }
      }
      return true;
   }
   // the state of one i18n.t argument, or null when it cannot be certified. A module locale's first lookup in this
   // generation advances g.epoch: its caller drops this generation's snapshots and token states and resolves again.
   function resolve(g, tok, prior) {
      var key = tok;
      if (key.indexOf('i18n(') == 0 && key.charAt(key.length - 1) == ')' && key.charAt(6) != '_') { key = key.substr(5, key.length - 6); }
      if (key.indexOf(g.ip) >= 0 || key.indexOf(g.rp) >= 0 || key.indexOf('[name(') >= 0) { return null; }
      if (key.indexOf(g.nss) < 0) {
         // no namespace: translate runs on the default namespace and the language chain; only a proven miss certifies
         return (g.miss && !g.f[2](key)) ? 'M' : null;
      }
      var parts = key.split(g.nss);
      var s = nsState(g, parts[0]);
      if (s.kind === K_CUR) { return leafState(g, s, parts[1], key, ''); }
      if (s.kind === K_CHAIN) { return (g.miss && !g.f[2](key)) ? 'M' : null; }
      if (s.kind === K_DL) {
         if (g.asked[s.dl] !== true) {
            // exists with the module locale first: stock's own sync load of a missing locale chain happens there, before
            // any snapshot of it is read; the load may replace store parts this generation already read
            if (!askable(g, s.dl, prior)) { return null; }
            g.asked[s.dl] = true;
            g.f[2](key, { lng: s.dl });
            g.epoch++;
            return null;
         }
         return leafState(g, s, parts[1], key, 'D' + s.dl + '\u0001');
      }
      return null;
   }
   function tokenState(g, tok, prior) {
      if (typeof tok !== 'string' || tok === '') { return 'E'; }   // i18n.t returns "" (or is not called for the job)
      var st = g.tok[tok];
      if (st === undefined) { st = resolve(g, tok, prior); g.tok[tok] = st; }
      return st;
   }
   // the three token states of one call in stock's order (name, description, job; the first two are not shared), or
   // null when one is uncertified; after a module locale's first lookup the call resolves again on fresh snapshots
   function statesOf(g, key) {
      for (var pass = 0; pass < 4; pass++) {
         var ep = g.epoch;
         var out = [];
         for (var i = 0; i < 3; i++) {
            var t = i === 0 ? key.dn : (i === 1 ? key.ds : key.job);
            var st = (typeof t !== 'string' || t === '') ? 'E' : (i < 2 ? resolve(g, t, out) : tokenState(g, t, out));
            if (g.epoch !== ep) { break; }
            if (st === null) { return null; }
            out.push(st);
         }
         if (g.epoch === ep) { return out; }
         counters.reloads++;
         g.ns = newMap();
         g.tok = newMap();
      }
      return null;
   }

   // ---- the palette memo --------------------------------------------------------------------------------------------
   function ownMemo(self) {
      try {
         var d = GOPD(self, MEMO);
         return (d && hasOwn(d, 'value') && d.value && d.value.owner === OWNER) ? d.value : null;
      } catch (e) { return null; }
   }
   // ACE's body is about to run on a shape this module does not certify; it may run foreign code that changes the store,
   // the locale or the options, so nothing of this generation's translation state survives it (a generation whose
   // context is not certifiable serves and records nothing and stays as it is)
   function taint(m) {
      if (!m || (m.gen && !m.gen.ok && !m.stale)) { return; }
      m.stale = true;
      if (m.gen) { m.gen.ns = newMap(); m.gen.tok = newMap(); }
   }
   // the palette's memo, advanced to the generation of its current _searchTags object (re-probed after a foreign
   // fallback); null when the instance shape is foreign
   function prepare(self) {
      var st = GOPD(self, '_searchTags');
      if (!st || !HOP.call(st, 'value') || !st.value || typeof st.value !== 'object') { return null; }
      var d = GOPD(self, MEMO);
      var m;
      if (d) {
         if (!hasOwn(d, 'value') || !d.value || d.value.owner !== OWNER) { return null; }
         m = d.value;
      } else {
         m = { owner: OWNER, tags: null, gen: null, stale: false, cur: newMap(), prev: newMap() };
         Object.defineProperty(self, MEMO, { value: m, writable: true, configurable: true, enumerable: false });
      }
      var g;
      if (m.tags !== st.value) {
         g = genProbe();
         counters.generations++;
         if (m.gen && sameGen(m.gen, g)) { m.prev = m.cur; }
         else { if (m.gen) { counters.flushes++; } m.prev = newMap(); }
         m.cur = newMap();
         m.gen = g;
         m.tags = st.value;
         m.stale = false;
      } else if (m.stale) {
         g = genProbe();
         counters.refreshes++;
         if (!sameGen(m.gen, g)) {
            if (m.gen && m.gen.ok) { counters.flushes++; }
            m.prev = newMap();
            m.cur = newMap();
         }
         m.gen = g;
         m.stale = false;
      }
      return m;
   }
   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function fault(e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault (ACE body used): ' + errText(e)); }
   }
   function booked(self, uri) {
      if (api.cell_active === true || ownTrue(self, '_aocV694Cell')) { counters.reused_cell++; return; }
      counters.reused++;
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V694 DELIVERED #1 an item palette update reused the search tags of ' + uri + ' (catalog text, materials, '
         + 'crafter, locale and i18n store unchanged; stock rebuilds and re-translates them on every update)');
   }
   // record ACE's result for this key and token states, only a plain array of strings
   function record(m, self, uri, key, s) {
      var st = slot(self._searchTags, uri);
      var tags = (st && st !== ABSENT) ? st.value : null;
      var ok = Array.isArray(tags);
      for (var i = 0; ok && i < tags.length; i++) { if (typeof tags[i] !== 'string') { ok = false; } }
      if (!ok) { delete m.cur[uri]; delete m.prev[uri]; counters.unrecorded++; return; }
      m.cur[uri] = { key: key, s0: s[0], s1: s[1], s2: s[2], tags: tags.slice() };
   }

   // the memo prefilter; a hit returns what ACE's body returns (undefined)
   var WRAP = function (uri, item) {
      counters.calls++;
      var self = this;
      var m = null;
      var key = null;
      var e = null;
      var s = null;
      try {
         m = prepare(self);
         if (m && m.gen.ok) { key = keyFor(uri, item); }
         if (key) {
            e = m.cur[uri] || m.prev[uri] || null;
            s = statesOf(m.gen, key);
         }
      } catch (ex) { fault(ex); key = null; }
      if (!key) {
         counters.uncacheable++;
         taint(m || ownMemo(self));
         return ORIGINAL.apply(this, arguments);
      }
      if (!s) {
         counters.uncertified++;
         delete m.cur[uri];
         delete m.prev[uri];
         taint(m);
         return ORIGINAL.apply(this, arguments);
      }
      if (e && sameKey(e.key, key) && e.s0 === s[0] && e.s1 === s[1] && e.s2 === s[2]) {
         m.cur[uri] = e;
         self._searchTags[uri] = e.tags.slice();
         try { booked(self, uri); } catch (ex2) { fault(ex2); }
         return;
      }
      var r = ORIGINAL.apply(this, arguments);
      counters.built++;
      try { record(m, self, uri, key, s); } catch (ex3) { fault(ex3); }
      return r;
   };

   api.wrapper = WRAP;
   api.signatureOf = signatureOf;
   api.memoOf = function (inst) { var d = inst && Object.getOwnPropertyDescriptor(inst, MEMO); return d ? d.value : null; };
   api.pins = { cache: ACE_CACHE, update: ACE_UPDATE, inner: ACE_INNER, proxies: FACTORY_PROXIES.slice(), i18n: JSON.parse(JSON.stringify(I18N_PINS)),
                catalogGet: CATALOG_GET, moduleGet: MODULE_GET };
   // read-only: the state each token would get now (null: uncertifiable), one fresh context for the list; the cell
   // selects its catalog entries with it
   api.tokenStates = function (list) {
      var g = genProbe();
      var out = [];
      for (var pass = 0; pass < 4; pass++) {
         var ep = g.epoch;
         out = [];
         for (var i = 0; i < list.length; i++) { out.push(g.ok ? tokenState(g, list[i]) : null); }
         if (g.epoch === ep) { return out; }
         g.ns = newMap();
         g.tok = newMap();
      }
      for (var k = 0; k < out.length; k++) { out[k] = null; }
      return out;
   };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var W = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette;
      if (typeof W !== 'function' || !W.prototype || !W._proto) { return skip('the item palette is not a jQuery UI widget class'); }
      var P = W.prototype;
      var live = P._cacheSearchTags;
      if (live === WRAP) { return skip('already applied (the prototype carries this prefilter)', 'installed'); }
      if (signatureOf(W._proto._cacheSearchTags) !== ACE_CACHE) { return skip('ACE _cacheSearchTags body signature differs: read ' + describe(W._proto._cacheSearchTags)); }
      if (signatureOf(W._proto.updateItems) !== ACE_UPDATE) { return skip('ACE updateItems body signature differs: read ' + describe(W._proto.updateItems)); }
      if (signatureOf(W._proto._updateItems) !== ACE_INNER) { return skip('ACE _updateItems body signature differs: read ' + describe(W._proto._updateItems)); }
      if (FACTORY_PROXIES.indexOf(signatureOf(live)) < 0) { return skip('the live _cacheSearchTags slot is not the widget factory proxy: read ' + describe(live)); }
      var d = Object.getOwnPropertyDescriptor(P, '_cacheSearchTags');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _cacheSearchTags slot is not a plain writable value'); }
      var g0 = genProbe();
      if (!g0.ok) { return skip('the i18n translation path is not certifiable: ' + g0.why); }
      try {
         ORIGINAL = live;
         P._cacheSearchTags = WRAP;
         if (W.prototype._cacheSearchTags !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._cacheSearchTags === WRAP) { P._cacheSearchTags = live; } } catch (e2) {}
         ORIGINAL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (memo prefilter on ACE _cacheSearchTags ' + ACE_CACHE + ': tags reused per palette while the '
         + 'catalog text, materials, crafter, the translation context and every used translation leaf are unchanged; '
         + 'current and previous update only; default on, kill switch mods.aoc.v694_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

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
   function waitReady(tries) {
      if (window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette && window.App && App.catalog && window.i18n && typeof i18n.lng === 'function' && i18n.lng()) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('item palette widget, catalog or i18n never became ready'); return; }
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
         query('mods.aoc.v694_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v694_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0329f741 */
