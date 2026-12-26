(window._aocUiEntries = window._aocUiEntries || []).push('v161_score_projection');
// V-161 (blue D, G-807 contract): ACE's CharacterSheet projection expands
// 'stonehearth:score' (citizen_character_sheet.js:38) although its only
// consumer, _updateMorale (:933-942), writes four score_* properties that the
// complete ACE template never reads; visible morale comes from happiness.
// Omitting the key leaves the raw score URI in the model (radiant/trace.js
// :174-179), so the four unused properties become NaN -- the only allowed
// metadata delta. Fix: for a NEW exact-class instance, clone the POD
// projection instance-locally without that one key BEFORE the original init
// runs exactly once (Ember fires the init event, and App.View's
// _updatedUri.on('init') builds the first trace, after the init method). The
// shared prototype is never mutated; existing instances and subclasses stay
// stock. Bounded DELIVERED when an optimized instance receives a complete
// model whose score is still the raw URI -- through a receipt hook that
// delegates the existing _setModel exactly once and writes no model.
// Gate mods.aoc.v161_score_projection_fix (default ON since 2026-09-05; an
// explicit false is the kill switch); master mods.aoc.patches_enabled.
// Client-local; no server state, RNG, save or MP parity is touched.
// ES5 for the embedded browser.
//
// Addendum 2026-12-11 (load order; Alviun: "fixa startordningen i 161"): the
// fix never installed. Its compile hook was armed only after the gates (3 s
// after document ready) and the view class, while the page compiles every
// template as its file arrives, so the template was always compiled first
// ('missed'), also in AOC's own default boot. Now the hook is armed when this
// script runs; it is passive (the same compile result, the same function in
// the slot) and is handed back exactly when a gate says no. A template still
// compiled before this script ran is accepted when its compile input is known
// all the same: the pinned file is the only template file of the page that
// defines this name (every ui.html of the loaded manifests is read with the
// loader's own extraction; one unreadable file keeps it stock). Residual: a
// script that assigned Ember.TEMPLATES.citizenCharacterSheet directly before
// this script ran is not seen on that path (no mod on the test PC does).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v161_score_projection';
   var tries = 0;
   var MAX_TRIES = 30;
   var COUNTS = { optimized: 0, stock_instances: 0, delivered: 0, cell_deliveries: 0, guard_faults: 0 };
   window._aocV161Counts = COUNTS;
   var IN_CELL = false;   // provenance: a synthetic cell model never consumes the real receipt

   var EXPECTED_KEYS = ['stonehearth:unit_info', 'stonehearth:buffs', 'stonehearth:traits', 'stonehearth:equipment',
      'stonehearth:attributes', 'stonehearth:expendable_resources', 'stonehearth:personality', 'stonehearth:score',
      'stonehearth:happiness', 'stonehearth:job', 'stonehearth:storage', 'stonehearth:appeal', 'stonehearth:teleportation',
      'stonehearth_ace:titles'];

   // Compile provenance (G-812): the raw file pin is not the live compiled
   // identity. app.js _loadTemplate (:181-183) does
   //    Ember.TEMPLATES[name] = Ember.Handlebars.compile($(script).html())
   // so the compiled function object is bound HERE to the exact string it was
   // compiled from: the compiler is wrapped to remember its last input, and
   // the TEMPLATES slot becomes an accessor that pairs the assigned function
   // with that input. Scripts and templates load concurrently (app.js:57,59);
   // a template compiled before this script ran is 'missed' and the patch
   // stays stock for that page -- never guessed from a recompile.
   var TEMPLATE_NAME = 'citizenCharacterSheet';
   var PROV = { state: 'pending', fn: null, source: null, why: '' };
   // The hook's own slots, so they can be handed back exactly (G-814: nothing
   // is mutated before the master + fix gates said yes, and a SKIP, an
   // install or a missed capture leaves no hook residue).
   var HOOK = { armed: false, EH: null, orig: null, wrapped: null, accessor: false, stored: undefined, table: null, getter: null, setter: null };
   function hookCompileProvenance() {
      if (HOOK.armed) { return; }
      HOOK.armed = true;
      try {
         var EH = (typeof Ember !== 'undefined') && Ember.Handlebars;
         if (!EH || typeof EH.compile !== 'function' || !Ember.TEMPLATES) {
            PROV.state = 'no_compiler'; PROV.why = 'Ember.Handlebars.compile or Ember.TEMPLATES unavailable'; return;
         }
         if (Object.prototype.hasOwnProperty.call(Ember.TEMPLATES, TEMPLATE_NAME)) {
            PROV.state = 'missed'; PROV.why = 'template compiled before this script ran'; return;
         }
         var origCompile = EH.compile;
         var last = null;
         var wrappedCompile = function (string) {
            var fn = origCompile.apply(this, arguments);
            last = { string: string, fn: fn };
            return fn;
         };
         HOOK.EH = EH; HOOK.orig = origCompile; HOOK.wrapped = wrappedCompile;
         EH.compile = wrappedCompile;
         // Own accessor pair and table object, so unhook can prove the slot is
         // still exactly ours (G-815): a foreign descriptor is never touched.
         HOOK.table = Ember.TEMPLATES;
         HOOK.getter = function () { return HOOK.stored; };
         HOOK.setter = function (v) {
               HOOK.stored = v;
               if (PROV.state === 'pending') {
                  if (last && last.fn === v && typeof last.string === 'string') {
                     PROV.state = 'captured'; PROV.fn = v; PROV.source = last.string;
                  } else {
                     PROV.state = 'unbound'; PROV.why = 'template assigned from something other than the last compile';
                  }
                  if (EH.compile === wrappedCompile) { EH.compile = origCompile; }   // the compiler is handed back
               } else if (PROV.state === 'captured' && v !== PROV.fn) {
                  PROV.state = 'overridden'; PROV.why = 'template reassigned after capture';
               }
         };
         Object.defineProperty(Ember.TEMPLATES, TEMPLATE_NAME, { configurable: true, enumerable: true, get: HOOK.getter, set: HOOK.setter });
         HOOK.accessor = true;
      } catch (e) { PROV.state = 'hook_fault'; PROV.why = 'provenance hook threw ' + e; }
   }
   // Hands back exactly the hook's own slots: the compiler if it is still ours,
   // and the TEMPLATES slot as a plain data property holding whatever was
   // assigned (same function object). Stock and foreign state are untouched.
   function unhookProvenance() {
      try {
         if (HOOK.EH && HOOK.EH.compile === HOOK.wrapped) { HOOK.EH.compile = HOOK.orig; }
         if (HOOK.accessor && typeof Ember !== 'undefined' && Ember.TEMPLATES === HOOK.table) {
            var d = Object.getOwnPropertyDescriptor(HOOK.table, TEMPLATE_NAME);
            // Only the exact descriptor pair we installed is ours to hand back;
            // anything else (a foreign accessor, a replaced table) stays as is.
            if (d && d.get === HOOK.getter && d.set === HOOK.setter) {
               if (HOOK.stored === undefined) { delete HOOK.table[TEMPLATE_NAME]; }
               else { Object.defineProperty(HOOK.table, TEMPLATE_NAME, { value: HOOK.stored, writable: true, configurable: true, enumerable: true }); }
            }
            HOOK.accessor = false;
         }
      } catch (e) {}
   }

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function src(fn) {
      try { return Function.prototype.toString.call(fn && fn.wrappedFunction ? fn.wrappedFunction : fn); } catch (e) { return ''; }
   }

   // Template identity (G-809): a compiled Handlebars 1.3 template hides its
   // bindings in a closure, so the RAW template file is bound as well -- the
   // ACE CharacterSheet HTML pinned by SHA-256 (release-949 + ACE 0.9.6.22).
   // Its script body, extracted exactly as the loader does, must equal the
   // captured compile input (G-812).
   var TEMPLATE_URL = '/stonehearth/ui/game/character_sheets/citizen_character_sheet/citizen_character_sheet.html';
   var TEMPLATE_SHA256 = '215930d3345be66a9d5f0a7988636b900a4996632a0d6aea271f2c442527afc8';
   var templateState = { checked: false, ok: false, why: '', compiled: null };
   var K256 = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2];
   function sha256Hex(str) {
      var bytes = unescape(encodeURIComponent(String(str)));
      var l = bytes.length;
      var n = ((((l + 8) >>> 6) + 1) << 4);
      var words = new Array(n);
      var i;
      for (i = 0; i < n; i++) { words[i] = 0; }
      for (i = 0; i < l; i++) { words[i >>> 2] |= bytes.charCodeAt(i) << (24 - (i % 4) * 8); }
      words[l >>> 2] |= 0x80 << (24 - (l % 4) * 8);
      words[n - 1] = (l * 8) | 0;
      words[n - 2] = Math.floor(l / 0x20000000);
      function rotr(x, r) { return (x >>> r) | (x << (32 - r)); }
      var H = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
      var w = new Array(64);
      for (var j = 0; j < n; j += 16) {
         var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
         for (var t = 0; t < 64; t++) {
            if (t < 16) { w[t] = words[j + t] | 0; }
            else {
               var s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >>> 3);
               var s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >>> 10);
               w[t] = (w[t - 16] + s0 + w[t - 7] + s1) | 0;
            }
            var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
            var ch = (e & f) ^ (~e & g);
            var t1 = (h + S1 + ch + K256[t] + w[t]) | 0;
            var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
            var maj = (a & b) ^ (a & c) ^ (b & c);
            var t2 = (S0 + maj) | 0;
            h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
         }
         H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0; H[3] = (H[3] + d) | 0;
         H[4] = (H[4] + e) | 0; H[5] = (H[5] + f) | 0; H[6] = (H[6] + g) | 0; H[7] = (H[7] + h) | 0;
      }
      var out = '';
      for (i = 0; i < 8; i++) { out += ('00000000' + (H[i] >>> 0).toString(16)).slice(-8); }
      return out;
   }
   // The loader's own extraction (app.js:181-183): the named script's inner HTML.
   function loaderInput(text) {
      var inner = null;
      $(text).filter('script[type="text/x-handlebars"]').each(function () {
         if ($(this).attr('data-template-name') === TEMPLATE_NAME) { inner = $(this).html(); }
      });
      return inner;
   }
   function checkTemplate(cb) {
      if (templateState.checked) { cb(); return; }
      function finish(ok, why) { templateState.checked = true; templateState.ok = ok; templateState.why = why || ''; cb(); }
      try {
         $.ajax({ url: TEMPLATE_URL, dataType: 'text', cache: true })
            .done(function (text) {
               var h = sha256Hex(text);
               if (h !== TEMPLATE_SHA256) { finish(false, 'template identity ' + h.slice(0, 8) + ' != pinned ' + TEMPLATE_SHA256.slice(0, 8)); return; }
               var inner = null;
               try { inner = loaderInput(text); } catch (e) { inner = null; }
               if (typeof inner !== 'string') { finish(false, 'template script ' + TEMPLATE_NAME + ' not found in the raw file'); return; }
               templateState.compiled = inner;
               finish(true, '');
            })
            .fail(function () { finish(false, 'template fetch failed'); });
      } catch (e) { finish(false, 'template fetch threw ' + e); }
   }

   // A template compiled before this script ran ('missed'): its compile input is still known when the pinned file is
   // the only template file of the page that defines this name. app.js compiles every
   // <script type="text/x-handlebars"> of every manifest's ui.html once, by data-template-name (app.js:161-186); the
   // same list and extraction are read here. A list or file that cannot be read keeps the provenance missed.
   function sameUrl(a, b) { return String(a).replace(/^\/+/, '').toLowerCase() === String(b).replace(/^\/+/, '').toLowerCase(); }
   function proveSingleSource(cb) {
      if (PROV.state !== 'missed' || !templateState.ok) { cb(); return; }
      var finished = false;
      function finish(state, why) {
         if (finished) { return; }
         finished = true;
         if (state) { PROV.state = state; }
         PROV.why = why;
         cb();
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_loaded_manifests')
            .done(function (manifests) {
               var urls = [];
               for (var path in (manifests || {})) {
                  if (!Object.prototype.hasOwnProperty.call(manifests, path)) { continue; }
                  var data = manifests[path];
                  if (data && data.ui && data.ui.html && data.ui.html.length) {
                     for (var hi = 0; hi < data.ui.html.length; hi++) { urls.push(String(data.ui.html[hi])); }
                  }
               }
               if (!urls.length) { finish(null, 'template compiled before this script ran; no template list'); return; }
               var left = urls.length, failed = 0, definers = [];
               var judge = function () {
                  if (failed) { finish(null, 'template compiled before this script ran; ' + failed + ' of ' + urls.length + ' template files unreadable'); return; }
                  if (definers.length === 1 && sameUrl(definers[0], TEMPLATE_URL)) {
                     PROV.fn = (typeof Ember !== 'undefined' && Ember.TEMPLATES) ? Ember.TEMPLATES[TEMPLATE_NAME] : null;
                     PROV.source = templateState.compiled;
                     finish('single_source', 'compiled before this script ran from the pinned file, the only one of ' + urls.length + ' template files that defines it');
                     return;
                  }
                  finish(null, 'template compiled before this script ran; defined by ' + definers.length + ' template files');
               };
               urls.forEach(function (u) {
                  $.ajax({ url: u, dataType: 'text', cache: true })
                     .done(function (text) {
                        var hit = false;
                        try {
                           $(text).filter('script[type="text/x-handlebars"]').each(function () {
                              if ($(this).attr('data-template-name') === TEMPLATE_NAME) { hit = true; }
                           });
                        } catch (e) { failed++; }
                        if (hit) { definers.push(u); }
                     })
                     .fail(function () { failed++; })
                     .always(function () { left--; if (left === 0) { judge(); } });
               });
            })
            .fail(function () { finish(null, 'template compiled before this script ran; manifest list unavailable'); });
      } catch (e) { finish(null, 'template compiled before this script ran; ' + e); }
   }

   // Source guards: the exact ACE class, its full projection, the score
   // consumer and the App.View model setter. Any drift -> whole patch SKIPPED.
   function guard(V) {
      var proto = V.proto();
      if (proto.templateName !== TEMPLATE_NAME || proto.uriProperty !== 'model') {
         return 'class shape (templateName/uriProperty)';
      }
      var comps = proto.components;
      if (!comps || typeof comps !== 'object') { return 'components missing'; }
      var keys = Object.keys(comps);
      if (keys.length !== EXPECTED_KEYS.length) { return 'projection has ' + keys.length + ' branches, expected ' + EXPECTED_KEYS.length; }
      for (var i = 0; i < EXPECTED_KEYS.length; i++) {
         if (!comps.hasOwnProperty(EXPECTED_KEYS[i])) { return 'projection lacks ' + EXPECTED_KEYS[i]; }
      }
      var score = comps['stonehearth:score'];
      if (!score || typeof score !== 'object' || Object.keys(score).length !== 0) { return 'score branch is not the empty POD'; }
      var um = src(proto._updateMorale);
      if (um.indexOf("model.stonehearth:score.scores.") < 0 || um.indexOf("'score_' + score_name") < 0
            || um.indexOf("['happiness', 'food', 'shelter', 'safety']") < 0) {
         return '_updateMorale body is not the ACE consumer';
      }
      // V-1651 may stand outside the shipped init; it only sets the instance's template afterwards and names what it wraps
      var start = proto.init, inner = start && (start.wrappedFunction || start)._aocWraps;
      var init = src(inner || start);
      if (init.indexOf('_createJobDataArray') < 0 || init.indexOf('_createMoodBarTooltipTemplate') < 0) {
         return 'init body is not the ACE constructor';
      }
      // App.View._setModel: the stock setter, or the known AOC composition
      // (view_skip_invisible_fix reopens it and marks App._sperfFps1Applied).
      var sm = App.View && App.View.proto && App.View.proto()._setModel;
      var sms = src(sm);
      var stockSetter = typeof sm === 'function' && sms.indexOf('self._model = model') >= 0 && sms.indexOf('var firstUpdate = true') >= 0;
      var fps1Setter = typeof sm === 'function' && App._sperfFps1Applied === true && sms.indexOf('_spHadFirstModelUpdate') >= 0 && sms.indexOf('self._model = model') >= 0;
      if (!stockSetter && !fps1Setter) { return 'App.View._setModel is neither the stock setter nor the known AOC composition'; }
      // Raw template identity (G-809): pinned SHA-256 of the ACE HTML; anything
      // else (drift, fetch failure) is an unknown consumer -> stock.
      if (!templateState.ok) { return templateState.why || 'template identity not verified'; }
      // Compile provenance (G-812): the live compiled function must be the one
      // captured at compile time, and its compile input must be exactly the
      // pinned raw file's script body. Anything else is an unknown consumer.
      var tpl = (typeof Ember !== 'undefined') && Ember.TEMPLATES && Ember.TEMPLATES[proto.templateName];
      if (typeof tpl !== 'function') { return 'compiled template ' + proto.templateName + ' not found'; }
      if (PROV.state !== 'captured' && PROV.state !== 'single_source') {
         // missed/overridden/unbound are the designed stock outcomes of the
         // loader race (boot_check category); a missing compiler or a hook
         // fault stays an unplanned skip.
         var designed = (PROV.state === 'missed' || PROV.state === 'overridden' || PROV.state === 'unbound');
         return (designed ? 'unsupported shape, fail-open by design: ' : '') + 'compile provenance ' + PROV.state + (PROV.why ? ' (' + PROV.why + ')' : '');
      }
      if (tpl !== PROV.fn) { return 'compiled template is not the captured compile'; }
      if (PROV.source !== templateState.compiled) { return 'captured compile input differs from the pinned raw template'; }
      // Observer guard: _updateMorale must be the ONLY observer of the score
      // branch on the class; any other score observer is an unknown consumer.
      for (var key in proto) {
         var fn = proto[key];
         var obs = fn && (fn.__ember_observes__ || (fn.wrappedFunction && fn.wrappedFunction.__ember_observes__));
         if (obs && obs.length) {
            for (var oi = 0; oi < obs.length; oi++) {
               if (String(obs[oi]).indexOf('stonehearth:score') >= 0 && key !== '_updateMorale') { return 'unknown score observer ' + key; }
            }
         }
      }
      return null;
   }

   // A complete live citizen root: produced by this view's own radiant trace and
   // carrying the other projected branches as objects; only then is a raw score
   // URI the fix's real delivery (G-808: a bare fake URI is not).
   function completeLiveRoot(view, model) {
      if (!model || typeof model !== 'object') { return false; }
      if (!view._radiantTrace) { return false; }
      if (typeof model['stonehearth:score'] !== 'string') { return false; }
      var need = ['stonehearth:unit_info', 'stonehearth:attributes', 'stonehearth:happiness', 'stonehearth:job'];
      for (var i = 0; i < need.length; i++) {
         if (!model[need[i]] || typeof model[need[i]] !== 'object') { return false; }
      }
      return true;
   }

   function apply() {
      var V = (typeof App !== 'undefined') && App.StonehearthCitizenCharacterSheetView;
      if (!V || typeof V.reopen !== 'function' || typeof V.proto !== 'function') {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); } else { unhookProvenance(); jslog(TAG + ' SKIPPED (CharacterSheet view never appeared)'); }
         return;
      }
      if (V._sperfV161) { return; }
      // The hook was armed when this script ran (no-op here when it was); the
      // gates have said yes and the class is present.
      hookCompileProvenance();
      checkTemplate(function () { proveSingleSource(function () { applyGuarded(V); }); });
   }

   function applyGuarded(V) {
      if (V._sperfV161) { return; }
      var why = guard(V);
      // Either way the hook's slots go back: the provenance record is kept, the
      // page carries no compiler wrapper or accessor after this point.
      unhookProvenance();
      if (why) {
         jslog(TAG + ' SKIPPED (' + why + ' -> stock)');
         return;
      }
      V._sperfV161 = true;

      // Instance-local projection clone for a NEW exact-class instance; the
      // prototype keeps all 14 branches. Pure, so the cell can drive it on a
      // fake instance without creating a real view.
      function cloneFor(view) {
         if (view.constructor !== V) { COUNTS.stock_instances++; return false; }   // subclass: stock
         var base = view.components;
         if (!base || typeof base !== 'object' || !base.hasOwnProperty('stonehearth:score')) { COUNTS.stock_instances++; return false; }
         var clone = {};
         for (var k in base) {
            if (base.hasOwnProperty(k) && k !== 'stonehearth:score') { clone[k] = base[k]; }
         }
         view.components = clone;
         view._sperfV161Optimized = true;
         COUNTS.optimized++;
         return true;
      }
      window._aocV161 = { cloneFor: cloneFor, completeLiveRoot: completeLiveRoot, sha256Hex: sha256Hex, templateState: templateState, provenance: PROV, hook: HOOK };

      V.reopen({
         init: function () {
            // Guard/clone faults go stock BEFORE the original; the original runs
            // exactly once and its errors propagate untouched.
            try {
               cloneFor(this);
            } catch (e) {
               COUNTS.guard_faults++;
               jslog(TAG + ' clone fault -> stock: ' + e);
            }
            return this._super.apply(this, arguments);
         },
         _setModel: function (model) {
            var r = this._super.apply(this, arguments);   // existing setter exactly once; return and errors preserved
            try {
               if (this._sperfV161Optimized && !this._sperfV161Receipt && completeLiveRoot(this, model)) {
                  this._sperfV161Receipt = true;
                  if (IN_CELL) {
                     COUNTS.cell_deliveries++;   // synthetic: never the real receipt
                  } else {
                     COUNTS.delivered++;
                     if (COUNTS.delivered === 1) {
                        jslog(TAG + ' DELIVERED #1 character sheet model complete with the score URI unexpanded (stock expanded a branch nothing reads)');
                     }
                  }
               }
            } catch (e2) {}
            return r;
         }
      });
      jslog(TAG + ' INSTALLED (new exact-class instances project 13 branches; score URI stays raw; prototype untouched; template ' + TEMPLATE_SHA256.slice(0, 8) + ' verified; compile provenance ' + PROV.state + ')');
   }

   // V161CELL (gate mods.aoc.v161_cell): the installed clone/receipt layer on
   // fake instances (a real Ember view cannot be created outside the DOM: the
   // batch51 attempt raised in Ember's init). The init chain itself is covered
   // by the offline node cell; here: 13 branches on an exact-class instance,
   // prototype intact, other branches identical, subclass stock, receipt only
   // for a complete live root, exactly once, cell provenance.
   function runCell() {
      var fails = [];
      function check(cond, name) { if (!cond) { fails.push(name); } }
      var V = App.StonehearthCitizenCharacterSheetView;
      var H = window._aocV161;
      IN_CELL = true;
      var d0 = COUNTS.delivered;
      function fake(cls) {
         var o = Object.create(V.proto());
         o.constructor = cls;
         o._props = {};
         o.get = function (k) { return this._props[k]; };
         o.set = function (k, v) { this._props[k] = v; };
         return o;
      }
      try {
         var a = fake(V);
         H.cloneFor(a);
         var ak = Object.keys(a.components);
         check(ak.length === 13 && !a.components.hasOwnProperty('stonehearth:score') && a._sperfV161Optimized === true, 'arm1: exakt-klass-instans projicerar 13 grenar utan score');
         check(Object.keys(V.proto().components).length === 14 && V.proto().components.hasOwnProperty('stonehearth:score'), 'arm2: prototypen orord (14 grenar)');
         var same = true;
         for (var i = 0; i < EXPECTED_KEYS.length; i++) {
            var key = EXPECTED_KEYS[i];
            if (key !== 'stonehearth:score' && a.components[key] !== V.proto().components[key]) { same = false; }
         }
         check(same, 'arm3: ovriga 13 grenar identiska med prototypen');
         var Sub = V.extend({});
         var b = fake(Sub);
         H.cloneFor(b);
         check(Object.keys(b.components).length === 14 && b._sperfV161Optimized !== true, 'arm4: subklassinstans gar stock');
         var full = { 'stonehearth:score': 'object://game/12345', 'stonehearth:unit_info': {}, 'stonehearth:attributes': {}, 'stonehearth:happiness': {}, 'stonehearth:job': {} };
         var c0 = COUNTS.cell_deliveries;
         V.proto()._setModel.call(a, { 'stonehearth:score': 'object://game/12345' });
         check(a._sperfV161Receipt !== true && COUNTS.cell_deliveries === c0, 'arm5: bar score-URI utan roottrace ger inget kvitto');
         a._radiantTrace = { live: true };
         V.proto()._setModel.call(a, full);
         check(a._sperfV161Receipt === true && COUNTS.cell_deliveries === c0 + 1 && COUNTS.delivered === d0 && a._model === full && a.get('model') === full, 'arm6: komplett live-root med ra score-URI -> kvitto exakt en gang (cellprovenans), modellen skriven en gang');
         V.proto()._setModel.call(a, full);
         check(COUNTS.cell_deliveries === c0 + 1, 'arm7: andra modellen ger inget nytt kvitto');
         b._radiantTrace = { live: true };
         V.proto()._setModel.call(b, full);
         check(b._sperfV161Receipt !== true && COUNTS.cell_deliveries === c0 + 1, 'arm8: stockinstans ger inget kvitto');
         var c = fake(V);
         H.cloneFor(c);
         check(c._sperfV161Optimized === true && c.components !== a.components, 'arm9: varje instans far sin egen klon');
      } catch (e) {
         fails.push('kast: ' + e);
      }
      IN_CELL = false;
      check(COUNTS.delivered === d0, 'arm10: cellen konsumerade inget riktigt DELIVERED');
      jslog('[aoc] V161CELL ' + (fails.length === 0 ? 'PASS' : 'FAIL') + ' arms=10 optimized=' + COUNTS.optimized + ' stock=' + COUNTS.stock_instances
         + ' delivered=' + COUNTS.delivered + ' cell_deliveries=' + COUNTS.cell_deliveries + ' provenance=' + PROV.state + (fails.length ? ' fails=[' + fails.join('; ') + ']' : ''));
   }

   // Armed now, before the page's loader compiles the template (passive: the
   // same compile result and function; handed back exactly on every "no").
   hookCompileProvenance();

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) { unhookProvenance(); jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v161_score_projection_fix')
                  .done(function (o2) {
                     if (o2['mods.aoc.v161_score_projection_fix'] === false) {
                        unhookProvenance();
                        jslog(TAG + ' SKIPPED (kill switch: v161_score_projection_fix=false)');
                        return;
                     }
                     apply();
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v161_cell')
                        .done(function (o3) {
                           if (o3['mods.aoc.v161_cell'] !== true) { return; }
                           setTimeout(function () {
                              var V = (typeof App !== 'undefined') && App.StonehearthCitizenCharacterSheetView;
                              if (!V || V._sperfV161 !== true) { jslog('[aoc] V161CELL FAIL arms=10 fails=[fix not installed: ' + (templateState.why || ('provenance ' + PROV.state + ' ' + PROV.why)) + ']'); return; }
                              runCell();
                           }, 15000);
                        });
                  })
                  .fail(function () { unhookProvenance(); jslog(TAG + ' SKIPPED (config request failed; fail-closed)'); });
            })
            .fail(function () { unhookProvenance(); try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c697c3ff */
