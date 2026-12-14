(window._aocUiEntries = window._aocUiEntries || []).push('settings_guard');
// V-349: ACE's SettingsView fills self._settings only inside the .done of
// stonehearth_ace:get_all_client_gameplay_settings_command (settings.js:350-371). On a degraded boot the
// answer carries no `settings` field (client_state not ready: settings_call_handler.lua:6-8), and
// _updateGameplayTabPage then dereferences self._settings[mod] (settings.js:523) and throws.
//
// Two fixes, both installed only at the fresh-page readiness boundary (ui_page_gate.js, G-914) after a
// full-body preflight; drift, a foreign layer, a live SettingsView or a missed boundary keeps stock:
//   settings_guard (mods.aoc.settings_guard, default ON, admission for both): a missing _settings is
//     replaced by {} so the stock options keep working, plus the delivered one-shot values refetch.
//   v349_fix (mods.aoc.v349_fix, default ON after its fix/control cells; false is the kill switch): every SettingsView
//     created on this page owns the ACE mod-settings part of didInsertElement. The stock
//     radiant:get_all_mods request is answered with an inert promise, so ACE's private continuation
//     never runs; the owner issues the same request at the same moment and runs the same steps as
//     replicas with explicit ownership:
//       - one epoch per view: one attempt in flight, deadline armed before each RPC, one terminal per
//         RPC (answer/reject/throw/silence; duplicates and late answers are inert), retries 1/2/4/8/8/8 s;
//       - separate dirty state for mods/accordion skeleton, schema, rows, pairs, accordion refresh and
//         the config pass, so a retry repeats only unfinished work and never refetches a valid schema;
//       - the FIRST valid schema is kept for the epoch (a missing `settings` field is retried, an empty
//         map is valid); setting objects and their getValue/setValue closures are never replaced;
//       - every pair and every setting row has an owner record before its widget exists; a throwing row
//         builder has its bindings rolled back and is rebuilt alone; a pair is committed only when its
//         header and section sit adjacent in the accordion; a failed append re-attaches only the missing
//         node; a failed accordion init/refresh stays dirty;
//       - the config pass is the ACE success body run on the owned get_config('mods') answer; it is
//         terminal only when that body (including _updateMaxCitizensSlider) returned;
//       - while no valid schema has arrived, one best-effort config pass runs on the guard's {} so the
//         stock options are filled at once; the real pass repeats when the schema arrives;
//       - willDestroyElement retires the epoch first: timers cleared, late callbacks inert.
// The ACE row/pair/config replicas are pinned by the full normalised text of the bodies they replace.
// A view epoch never starts in the middle of a live view. Client-local, save-neutral; no MP claim.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH settings_guard';
   var FTAG = '[aoc] PATCH v349_fix';
   var GUARD_GATE = 'mods.aoc.settings_guard';
   var FIX_GATE = 'mods.aoc.v349_fix';
   var FIX_DEFAULT_ON = true;
   var RPC_MODS = 'radiant:get_all_mods';
   var RPC_SCHEMA = 'stonehearth_ace:get_all_client_gameplay_settings_command';
   var RETRY_MS = [1000, 2000, 4000, 8000, 8000, 8000];
   var DEADLINE_MS = 10000;
   var MAX_ROWS = 5;

   var C = {
      guards: 0, legacy_refetch: 0, owners: 0, rpcs: 0, answers: 0, rejects: 0, throws: 0, silences: 0,
      duplicates: 0, late: 0, stale: 0, placeholder_passes: 0, missing_schema: 0, invalid_schema: 0, invalid_mods: 0, row_faults: 0,
      append_faults: 0, refresh_faults: 0, config_faults: 0, dom_faults: 0, retries: 0, heals: 0,
      gave_up: 0, unsupported: 0, no_capture: 0, foreign_call_swap: 0, retired: 0, delivered: 0, cell_heals: 0, err: 0
   };
   // _cellActive: set only by a harness cell while it stages a fault; owners created meanwhile never take the receipt
   var M = { counters: C, owners: [], guard: false, fix: false, _cellActive: false };
   window._aocV349 = M;
   var rows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function row(msg) {
      if (rows >= MAX_ROWS) { return; }
      rows++;
      jslog(msg);
   }

   // ---- pins ------------------------------------------------------------------------------------
   // Normalised function text (ui_page_gate.normalise: whitespace and // comments dropped outside string
   // literals, literal text verbatim) -> djb2:fnv1a:length. Computed from the shipped sources by
   // tools/tests/v349_settings_owner.test.js; ACE bodies are read from the class's own mixin hash.
   var PINS = {
      ace: {
         init: 'a73b27a1:54fdbfa3:1286',
         didInsertElement: 'cb303dcd:df4d9f91:6354',
         willDestroyElement: 'b13bd27c:46a820:103',
         _updateGameplayTabPage: '4d2849f8:e75ef6a0:1954',
         _createGameplayDivForMod: '9c6c1b41:656e8cb3:1020',
         _createGameplaySettingElements: '3cdce10e:b62b5fc6:2224',
         _getNumberSettings: 'd2a98a8c:71807f8a:105',
         _updateMaxCitizensSlider: 'd6edac8d:8454f0b3:561',
         _compareNullablesAsc: 'df43ed3d:75efebbf:133',
         _compareAsc: '8577e0:4279923c:38'
      },
      // known AOC layers that may already sit on the class at the boundary (they install on their own):
      // settings_unstick.js (v192) and v166_settings_lazy.js
      layers: {
         didInsertElement: ['10d316ca:c2e29f78:1514', '938cea27:f57ee77:210'],   // v166 layer after its observer-suspended seed (2026-10-09)
         willDestroyElement: ['7740686a:b645834e:67', '8f9ddfff:749cb971:65']
      }
   };
   M.PINS = PINS;
   function h2(s) {
      var a = 5381, b = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         var c = s.charCodeAt(i);
         a = ((a << 5) + a + c) | 0;
         b = (b ^ c) >>> 0;
         b = (b + (b << 1) + (b << 4) + (b << 7) + (b << 8) + (b << 24)) >>> 0;
      }
      return (a >>> 0).toString(16) + ':' + b.toString(16) + ':' + s.length;
   }
   function realOf(fn) { return fn && (fn.wrappedFunction || fn); }
   function pinOf(fn) {
      if (typeof fn !== 'function') { return null; }
      return h2(window._aocPageGate.normalise(realOf(fn)));
   }
   M.pinOf = pinOf;
   // every own mixin hash of the class, in application order (the superclass chain excluded)
   function mixinsOf(Class) {
      var out = [];
      var stop = Class.superclass && Class.superclass.PrototypeMixin;
      (function walk(m) {
         if (!m || m === stop) { return; }
         if (m.properties) { out.push(m.properties); }
         var l = m.mixins || [];
         for (var i = 0; i < l.length; i++) { walk(l[i]); }
      })(Class.PrototypeMixin);
      return out;
   }
   function holders(Class, key) {
      var list = mixinsOf(Class), out = [];
      for (var i = 0; i < list.length; i++) {
         if (Object.prototype.hasOwnProperty.call(list[i], key)) { out.push(list[i][key]); }
      }
      return out;
   }
   function aceHash(Class) {
      var list = mixinsOf(Class);
      for (var i = 0; i < list.length; i++) {
         if (list[i].templateName === 'settings' && typeof list[i]._createGameplayDivForMod === 'function') { return list[i]; }
      }
      return null;
   }
   M._mixinsOf = mixinsOf;

   // ---- shared preflight ------------------------------------------------------------------------------
   function liveSettingsView(App) {
      var views = window.Ember && Ember.View && Ember.View.views;
      if (!views) { return false; }
      for (var k in views) {
         if (Object.prototype.hasOwnProperty.call(views, k) && views[k] instanceof App.SettingsView) { return true; }
      }
      return false;
   }
   // The live proto slot must be the top holder (no direct assignment beneath Ember's mixins) and every
   // holder must be ACE's pinned body or a known AOC layer.
   function slotClean(Class, proto, key, ace, layers) {
      var hs = holders(Class, key);
      if (!hs.length || hs[0] !== ace[key]) { return key + ' holder order'; }
      for (var i = 1; i < hs.length; i++) {
         var p = pinOf(hs[i]);
         if (!layers || layers.indexOf(p) < 0) { return 'foreign layer on ' + key + ' (' + p + ')'; }
      }
      if (realOf(proto[key]) !== hs[hs.length - 1]) { return key + ' slot was replaced outside the class mixins'; }
      return true;
   }
   function basePreflight(keys) {
      var gate = window._aocPageGate;
      if (!gate || typeof gate.normalise !== 'function') { return 'page gate normaliser missing'; }
      var App = window.App;
      if (!App || !App.SettingsView || typeof App.SettingsView.proto !== 'function' || !App.SettingsView.PrototypeMixin) { return 'SettingsView missing'; }
      if (typeof radiant === 'undefined' || typeof radiant.call !== 'function' || typeof radiant.each !== 'function' || typeof radiant.map_to_array !== 'function') { return 'radiant bridge missing'; }
      if (typeof $ !== 'function' || typeof $.Deferred !== 'function') { return 'jQuery missing'; }
      var ace = aceHash(App.SettingsView);
      if (!ace) { return 'ACE SettingsView hash not found'; }
      for (var i = 0; i < keys.length; i++) {
         var got = pinOf(ace[keys[i]]);
         if (got !== PINS.ace[keys[i]]) { return keys[i] + ' drifted (' + got + ')'; }
      }
      if (liveSettingsView(App)) { return 'a SettingsView is already live (no retrofit)'; }
      var proto = App.SettingsView.proto();
      return { App: App, ace: ace, proto: proto };
   }

   // ---- guard (admission, default on) ---------------------------------------------------------------
   var guardActive = false;
   function guardPreflight() {
      var b = basePreflight(['_updateGameplayTabPage']);
      if (typeof b === 'string') { return b; }
      var s = slotClean(b.App.SettingsView, b.proto, '_updateGameplayTabPage', b.ace, null);
      return s;
   }
   function guardInstall() {
      window.App.SettingsView.reopen({
         _updateGameplayTabPage: function () {
            if (!guardActive) { return this._super.apply(this, arguments); }
            var self = this;
            if (!self._settings) {
               C.guards++;
               if (C.guards === 1) { row(TAG + ' GUARDED: _settings missing (degraded boot) -- substituting {}'); }
               self._settings = {};
               // an owned epoch heals on its own; otherwise the delivered one-shot values refetch
               if (!self._aocV349Owner && !self._aocV349Refetched) {
                  self._aocV349Refetched = true;
                  C.legacy_refetch++;
                  try {
                     radiant.call(RPC_SCHEMA).done(function (response) {
                        if (self.isDestroyed || self.isDestroying) { return; }
                        if (response && response.settings) {
                           self._settings = response.settings;
                           row(TAG + ' HEAL: settings answer received late -- values resynced');
                           try { self._updateGameplayTabPage(); } catch (e) { row(TAG + ' heal: stock updater threw: ' + e.message); }
                        }
                     });
                  } catch (e2) { C.err++; }
               }
            }
            return this._super.apply(this, arguments);
         }
      });
      window.App.SettingsView.proto();
      guardActive = true;
      M.guard = true;
      jslog(TAG + ' INSTALLED (null guard on SettingsView._updateGameplayTabPage; kill switch ' + GUARD_GATE + '=false)');
   }
   function guardUninstall() { guardActive = false; M.guard = false; }

   // ---- v349_fix: the owned mod-settings part ----------------------------------------------------------
   var fixActive = false;
   var ownerSeq = 0;
   var delivered = 0;

   function Owner(view) {
      this.id = ++ownerSeq;
      this.view = view;
      this.cell = M._cellActive === true;
      this.alive = true;
      this.gen = 1;
      this.call = null;          // the one in-flight RPC token
      this.timer = null;         // the one retry timer
      this.retries = 0;
      this.failed = false;       // any failed attempt: a later completion is a recovery
      this.terminal = null;      // 'healed' | 'done' | 'gave_up' | 'unsupported' | 'retired'
      this.modsDirty = true;     // radiant:get_all_mods not yet answered validly
      this.mods = null;
      this.sh = null;            // the stonehearth pair (stock children moved into its section)
      this.moved = false;
      this.acc = null;           // #modSettingsAccordion
      this.accPlaced = false;
      this.schema = null;        // the FIRST valid settings map of this epoch
      this.schemaMisses = 0;
      this.placeholderDone = false;
      this.order = [];           // mods in schema order
      this.pairs = {};           // mod -> pair owner record
      this.refreshDirty = true;  // the accordion needs init (first) or refresh (after a later append)
      this.accReady = false;
      this.configDirty = true;
      this.why = '';
      C.owners++;
      M.owners.push(this);
   }
   function alive(o) {
      var v = o.view;
      return o.alive && !!v && !v.isDestroyed && !v.isDestroying;
   }
   function plainMap(x) {
      if (!x || typeof x !== 'object') { return false; }
      if (Object.prototype.toString.call(x) === '[object Array]') { return x.length === 0; }   // an empty Lua table
      var p = Object.getPrototypeOf(x);
      return p === Object.prototype || p === null;
   }
   function plainObject(x) {
      if (!x || typeof x !== 'object' || Object.prototype.toString.call(x) === '[object Array]') { return false; }
      var p = Object.getPrototypeOf(x);
      return p === Object.prototype || p === null;
   }
   var TYPES = { 'boolean': true, 'number': true, 'list': true };
   // Returns true or the first invalid path; validated before anything is built.
   function validSchema(s) {
      if (!plainMap(s)) { return 'settings'; }
      var bad = true;
      radiant.each(s, function (mod, modSettings) {
         if (bad !== true) { return; }
         if (modSettings === null || modSettings === undefined) { return; }
         if (!plainMap(modSettings)) { bad = mod; return; }
         radiant.each(modSettings, function (name, d) {
            if (bad !== true) { return; }
            if (!plainObject(d)) {
               // [stonehearth] overrides are empty descriptors (an empty Lua table may arrive as [])
               if (mod === 'stonehearth' && plainMap(d)) { return; }
               bad = mod + '.' + name;
               return;
            }
            if (mod === 'stonehearth') { return; }
            if (!TYPES[d.type]) { bad = mod + '.' + name + '.type'; return; }
            if (d.type === 'list' && !plainMap(d.values)) { bad = mod + '.' + name + '.values'; return; }
            if (d.type === 'number' && d.number_settings !== undefined && d.number_settings !== null && !plainObject(d.number_settings)) {
               bad = mod + '.' + name + '.number_settings';
            }
         });
      });
      return bad;
   }
   M._validSchema = validSchema;

   function retire(o, why) {
      if (!o.alive) { return; }
      o.alive = false;               // invalidate first
      o.gen++;
      if (o.timer !== null) { clearTimeout(o.timer); o.timer = null; }
      if (o.call) {
         if (o.call.timer !== null) { clearTimeout(o.call.timer); o.call.timer = null; }
         o.call = null;
      }
      if (!o.terminal) { o.terminal = 'retired'; }
      o.why = why;
      if (o.view && o.view._aocV349Owner === o) { o.view._aocV349Owner = null; }
      o.view = null;
      o.pairs = {};
      o.schema = null;
      o.acc = null;
      o.sh = null;
      C.retired++;
      var i = M.owners.indexOf(o);
      if (i >= 0) { M.owners.splice(i, 1); }
   }
   function finish(o, kind) {
      o.terminal = kind;
      if (o.timer !== null) { clearTimeout(o.timer); o.timer = null; }
      var i = M.owners.indexOf(o);
      if (i >= 0) { M.owners.splice(i, 1); }
   }

   // One owned RPC: the deadline is armed BEFORE the call; exactly one terminal settles it.
   function rpc(o, stage, args, onAnswer) {
      var token = { gen: o.gen, stage: stage, settled: false, kind: null, timer: null };
      o.call = token;
      C.rpcs++;
      token.timer = setTimeout(function () { token.timer = null; settle(o, token, 'silence', null, onAnswer); }, DEADLINE_MS);
      var d;
      try { d = radiant.call.apply(radiant, args); } catch (e) { settle(o, token, 'throw', e, onAnswer); return; }
      if (!d || typeof d.done !== 'function') { settle(o, token, 'throw', 'no deferred', onAnswer); return; }
      d.done(function (r) { settle(o, token, 'answer', r, onAnswer); });
      if (typeof d.fail === 'function') { d.fail(function (e) { settle(o, token, 'reject', e, onAnswer); }); }
   }
   function settle(o, token, kind, value, onAnswer) {
      if (token.settled) {
         if (token.kind === 'silence' && kind !== 'silence') { C.late++; } else { C.duplicates++; }
         return;
      }
      token.settled = true;
      token.kind = kind;
      if (token.timer !== null) { clearTimeout(token.timer); token.timer = null; }
      if (o.call === token) { o.call = null; }
      if (!alive(o) || token.gen !== o.gen || o.terminal) { C.stale++; return; }
      if (token.stage === 'placeholder') {
         // best effort, never retried: the stock options become usable while the schema is missing
         o.placeholderDone = true;
         if (kind === 'answer') {
            C.answers++;
            C.placeholder_passes++;
            try { configBody(o.view)(value); } catch (e) { C.config_faults++; }
         }
         scheduleRetry(o);
         return;
      }
      if (kind === 'answer') {
         C.answers++;
         var ok;
         try { ok = onAnswer(o, value); } catch (e) { C.err++; ok = token.stage + ' answer handler threw: ' + (e && e.message); }
         if (ok === true) { step(o); } else { fail(o, ok); }
         return;
      }
      if (kind === 'reject') { C.rejects++; }
      else if (kind === 'throw') { C.throws++; }
      else { C.silences++; }
      if (token.stage === 'schema') { o.schemaMisses++; }
      fail(o, token.stage + ' ' + kind);
   }
   function fail(o, why) {
      if (!alive(o) || o.terminal) { return; }
      o.failed = true;
      o.why = why;
      if (!o.schema && o.schemaMisses > 0 && !o.placeholderDone) {
         // no valid schema yet: the guard's {} lets the stock config pass run now; the retry follows it
         if (!o.view._settings) { o.view._settings = {}; }
         rpc(o, 'placeholder', ['radiant:get_config', 'mods'], null);
         return;
      }
      scheduleRetry(o);
   }
   function scheduleRetry(o) {
      if (!alive(o) || o.terminal) { return; }
      if (o.retries >= RETRY_MS.length) {
         C.gave_up++;
         finish(o, 'gave_up');
         row(FTAG + ' GAVE UP (' + o.why + ') after ' + RETRY_MS.length + ' retries -- stock options kept, mod sections incomplete');
         return;
      }
      C.retries++;
      var d = RETRY_MS[o.retries++];
      o.timer = setTimeout(function () { o.timer = null; step(o); }, d);
   }
   function unsupported(o, why) {
      C.unsupported++;
      finish(o, 'unsupported');
      row(FTAG + ' UNSUPPORTED answer (' + why + ') -- this view keeps the stock options only');
   }

   // ---- stages ----------------------------------------------------------------------------------------
   function onMods(o, mods) {
      if (!mods || typeof mods !== 'object') { C.invalid_mods++; return 'mods answer invalid'; }
      var _mods = {};
      var badEntry = false;
      radiant.each(mods, function (_, modData) {
         if (!modData || typeof modData !== 'object') { badEntry = true; return; }
         _mods[modData.name] = modData;
      });
      if (badEntry || !_mods.stonehearth) { C.invalid_mods++; return 'mods answer without stonehearth'; }
      o.mods = _mods;
      o.modsDirty = false;
      return true;
   }
   // settings.js:332-347 with each step owned: re-entry resumes at the first unfinished step.
   function skeleton(o) {
      var self = o.view;
      try {
         if (self._mods !== o.mods) { self._mods = o.mods; }
         var $gameplayTab = self.$('#gameplayTab');
         if (!$gameplayTab || !$gameplayTab.length) { return 'no #gameplayTab'; }
         if (!o.sh) {
            var newParent = self._createGameplayDivForMod('stonehearth');
            if (!newParent) { return 'unsupported'; }
            o.sh = newParent;
         }
         if (!o.moved) {
            o.sh.section.append($gameplayTab.children());
            o.moved = true;
         }
         if (!o.acc) {
            o.acc = $('<div>')
               .attr('id', 'modSettingsAccordion')
               .append(o.sh.header)
               .append(o.sh.section);
         }
         if (!o.accPlaced) {
            $gameplayTab.append(o.acc);
            o.accPlaced = true;
         }
         return true;
      } catch (e) {
         C.dom_faults++;
         return 'skeleton threw: ' + (e && e.message);
      }
   }
   function onSchema(o, response) {
      var s = response && response.settings;
      if (s === undefined || s === null) { C.missing_schema++; o.schemaMisses++; return 'schema missing (no settings field)'; }
      var v = validSchema(s);
      if (v !== true) { C.invalid_schema++; o.schemaMisses++; return 'schema invalid at ' + v; }
      o.schema = s;
      o.view._settings = s;          // settings.js:353; kept for the rest of the epoch
      radiant.each(s, function (mod) { if (mod !== 'stonehearth') { o.order.push(mod); } });
      return true;
   }
   function own(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   // settings.js:1177-1236 for one mod with an owner record per pair and per row.
   function buildPair(o, mod) {
      var self = o.view;
      var p = o.pairs[mod];
      if (!p) { p = o.pairs[mod] = { state: 'new', header: null, section: null, rows: null, i: 0, hasList: false, since: 0, total: 0, sized: false }; }
      if (p.state !== 'new') { return true; }
      var modData = self._mods && self._mods[mod];
      if (!modData) { p.state = 'none'; return true; }   // stock returns undefined and skips the mod
      if (!p.header) {
         var title = modData.title;
         p.header = $('<h3>')
            .addClass('modHeader')
            .html(title);
         p.section = $('<div>')
            .addClass('modSettings');
      }
      var settings = o.schema[mod];
      if (!p.rows) {
         var list = [];
         if (settings) {
            var isHost = self.get('isHostPlayer');
            var sortedSettings = radiant.map_to_array(settings, function (name, setting) {
               setting.name = name;
               setting.ordinal = setting.ordinal || 0;
            });
            sortedSettings.sort(function (a, b) { return a.ordinal - b.ordinal; });
            radiant.each(sortedSettings, function (i, setting) {
               if (isHost || !setting.host_only) { list.push({ setting: setting, state: 'new', el: null }); }
            });
         }
         p.rows = list;              // every row has its owner record before any widget exists
      }
      for (; p.i < p.rows.length; p.i++) {
         var r = p.rows[p.i];
         if (r.state === 'done') { continue; }
         var setting = r.setting;
         var before = { g: own(setting, 'getValue'), gv: setting.getValue, s: own(setting, 'setValue'), sv: setting.setValue };
         var element;
         try {
            element = self._createGameplaySettingElements(mod, setting);
            if (element) { p.section.append(element); }
         } catch (e) {
            // the partial widget never reached the section; its bindings are rolled back exactly
            if (before.g) { setting.getValue = before.gv; } else { delete setting.getValue; }
            if (before.s) { setting.setValue = before.sv; } else { delete setting.setValue; }
            r.state = 'failed';
            C.row_faults++;
            return 'row ' + mod + '.' + setting.name + ' threw: ' + (e && e.message);
         }
         if (element) {
            switch (setting.type) {
               case 'list':
                  p.hasList = true;
                  p.total += 74;
                  p.since = 0;
                  break;
               case 'boolean':
                  p.total += 48;
                  p.since += 48;
                  break;
               case 'number':
                  p.total += 88;
                  p.since += 88;
                  break;
            }
         }
         r.state = 'done';
         r.el = element || null;
      }
      if (!p.sized) {
         if (p.hasList && p.since < 200) {
            p.section.height(p.total + 200 - p.since);
         }
         p.sized = true;
      }
      p.state = 'built';
      return true;
   }
   // A pair is committed only when header and section sit adjacent in the accordion; only a missing node
   // is attached, the same nodes are always reused.
   function placePair(o, mod) {
      var p = o.pairs[mod];
      if (p.state !== 'built') { return true; }
      var acc = o.acc[0], h = p.header[0], s = p.section[0];
      try {
         if (h.parentNode !== acc) { o.acc.append(p.header); o.refreshDirty = true; }
         if (s.parentNode !== acc || h.nextSibling !== s) { p.header.after(p.section); o.refreshDirty = true; }
      } catch (e) {
         C.append_faults++;
         return 'append ' + mod + ' threw: ' + (e && e.message);
      }
      if (h.parentNode === acc && s.parentNode === acc && h.nextSibling === s) { p.state = 'committed'; return true; }
      C.append_faults++;
      return 'append ' + mod + ' not adjacent';
   }
   function accordionStep(o) {
      if (!o.refreshDirty) { return true; }
      try {
         if (o.acc.hasClass('ui-accordion')) { o.acc.accordion('refresh'); }
         else {
            o.acc.accordion({
               heightStyle: "content"
            });
         }
      } catch (e) {
         C.refresh_faults++;
         return 'accordion threw: ' + (e && e.message);   // stays dirty, even if the next attempt appends nothing
      }
      o.refreshDirty = false;
      o.accReady = true;
      return true;
   }
   // settings.js:520-572 verbatim: the success body of _updateGameplayTabPage's get_config('mods').
   function configBody(self) {
      return function(response) {
            var mods = response.mods || {};
            radiant.each(mods, function(mod, settings) {
               var _settings = self._settings[mod];
               if(_settings) {
                  radiant.each(settings, function(name, value) {
                     var _setting = _settings[name];
                     if(_setting) {
                        _setting.value = value;
                        if(mod != 'stonehearth' && _setting.setValue) {
                           _setting.setValue(value);
                        }
                     }
                  });
               }
            });

            // apply just the stonehearth settings here (original code)
            var stonehearthOptions = mods.stonehearth;
            if (stonehearthOptions) {
               self.set('showHearthlingPaths', stonehearthOptions.show_hearthling_paths);
               self.set('buildingAutoQueueCrafters', stonehearthOptions.building_auto_queue_crafters === false ? false : true);
               self.set('defaultStorageFilterNone', stonehearthOptions.default_storage_filter_none);
               self.set('defaultMiningZonesSuspended', stonehearthOptions.default_mining_zones_suspended);
               self.set('autoLoot', stonehearthOptions.auto_loot);
               self.set('autoRescue', stonehearthOptions.auto_rescue);
               self.set('enableSpeedThree', stonehearthOptions.enable_speed_three);
               self.set('maxCitizens', stonehearthOptions.max_citizens ? stonehearthOptions.max_citizens : App.constants.population.DEFAULT_MAX_CITIZENS);
               self.set('infiniteInventory', stonehearthOptions.infinite_inventory);

               self.set('oldGameplayOptions', {
                  show_hearthling_paths: stonehearthOptions.show_hearthling_paths,
                  building_auto_queue_crafters: stonehearthOptions.building_auto_queue_crafters,
                  default_storage_filter_none: stonehearthOptions.default_storage_filter_none,
                  default_mining_zones_suspended: stonehearthOptions.default_mining_zones_suspended,
                  auto_loot: stonehearthOptions.auto_loot,
                  auto_rescue: stonehearthOptions.auto_rescue,
                  enable_speed_three: stonehearthOptions.enable_speed_three,
                  max_citizens: stonehearthOptions.max_citizens,
                  infinite_inventory: stonehearthOptions.infinite_inventory,
               });
            } else {
               // Set everything to be default
               self.set('buildingAutoQueueCrafters', true);
               self.set('autoLoot', true);
               self.set('autoRescue', false);
               self.set('infiniteInventory', false);

               self.set('oldGameplayOptions', {});
            }

            self._updateMaxCitizensSlider();
         };
   }
   M._configBody = configBody;
   function onConfig(o, response) {
      try {
         configBody(o.view)(response);
      } catch (e) {
         C.config_faults++;
         return 'config pass threw: ' + (e && e.message);
      }
      o.configDirty = false;           // terminal only after the whole success body returned
      return true;
   }

   // Advances through the unfinished stages until an RPC is needed, a fault occurs or the epoch is done.
   function step(o) {
      if (!alive(o) || o.terminal || o.call || o.timer !== null) { return; }
      if (o.modsDirty) { rpc(o, 'mods', [RPC_MODS], onMods); return; }
      var sk = skeleton(o);
      if (sk === 'unsupported') { unsupported(o, 'no stonehearth mod data'); return; }
      if (sk !== true) { fail(o, sk); return; }
      if (!o.schema) { rpc(o, 'schema', [RPC_SCHEMA], onSchema); return; }
      for (var i = 0; i < o.order.length; i++) {
         var b = buildPair(o, o.order[i]);
         if (b !== true) { fail(o, b); return; }
         var a = placePair(o, o.order[i]);
         if (a !== true) { fail(o, a); return; }
      }
      var r = accordionStep(o);
      if (r !== true) { fail(o, r); return; }
      if (o.configDirty) { rpc(o, 'config', ['radiant:get_config', 'mods'], onConfig); return; }
      if (o.failed) {
         C.heals++;
         finish(o, 'healed');
         if (o.cell) {
            C.cell_heals++;
         } else if (delivered === 0) {
            delivered++;
            C.delivered++;
            jslog('[aoc] V349 DELIVERED #1 settings recovered after a failed attempt (' + o.why + '; sections=' + o.order.length +
               ' retries=' + o.retries + ' missing_schema=' + C.missing_schema + ')');
         }
      } else {
         finish(o, 'done');
      }
   }
   M._step = step;

   // ACE's didInsertElement runs whole; its radiant:get_all_mods request is answered with an inert promise
   // (its private continuation never runs) and the owner issues the same request at the same moment.
   function ownedDidInsert() {
      if (!fixActive) { return this._super.apply(this, arguments); }
      var self = this;
      if (self._aocV349Owner) { retire(self._aocV349Owner, 'reinserted'); }
      var real = radiant.call;
      var captured = 0;
      var hook = function (name) {
         if (name === RPC_MODS && captured === 0 && this === radiant) {
            captured = 1;
            var o = new Owner(self);
            self._aocV349Owner = o;
            step(o);
            return $.Deferred().promise();
         }
         return real.apply(this, arguments);
      };
      radiant.call = hook;
      try {
         return this._super.apply(this, arguments);
      } finally {
         if (radiant.call === hook) { radiant.call = real; }
         else { C.foreign_call_swap++; row(FTAG + ' radiant.call was replaced during didInsertElement; left in place'); }
         if (captured === 0) { C.no_capture++; }
      }
   }
   function ownedWillDestroy() {
      var o = this._aocV349Owner;
      if (o) { retire(o, 'destroyed'); }
      return this._super.apply(this, arguments);
   }

   var FIX_KEYS = ['init', 'didInsertElement', 'willDestroyElement', '_updateGameplayTabPage', '_createGameplayDivForMod',
      '_createGameplaySettingElements', '_getNumberSettings', '_updateMaxCitizensSlider', '_compareNullablesAsc', '_compareAsc'];
   function fixPreflight() {
      var st = window._aocPageGate && window._aocPageGate.state;
      var ans = st && st.config && st.config.answers;
      if (ans && ans[GUARD_GATE] === false) { return 'admission off (' + GUARD_GATE + '=false)'; }
      var b = basePreflight(FIX_KEYS);
      if (typeof b === 'string') { return b; }
      var Cls = b.App.SettingsView;
      var s1 = slotClean(Cls, b.proto, 'didInsertElement', b.ace, PINS.layers.didInsertElement);
      if (s1 !== true) { return s1; }
      var s2 = slotClean(Cls, b.proto, 'willDestroyElement', b.ace, PINS.layers.willDestroyElement);
      if (s2 !== true) { return s2; }
      var keep = ['_createGameplayDivForMod', '_createGameplaySettingElements', '_updateMaxCitizensSlider'];
      for (var i = 0; i < keep.length; i++) {
         if (holders(Cls, keep[i]).length !== 1 || realOf(b.proto[keep[i]]) !== b.ace[keep[i]]) { return 'foreign layer on ' + keep[i]; }
      }
      return true;
   }
   function fixInstall() {
      window.App.SettingsView.reopen({
         didInsertElement: function () { return ownedDidInsert.apply(this, arguments); },
         willDestroyElement: function () { return ownedWillDestroy.apply(this, arguments); }
      });
      window.App.SettingsView.proto();
      fixActive = true;
      M.fix = true;
      jslog(FTAG + ' INSTALLED (owned mod-settings part of SettingsView.didInsertElement: deadline-armed requests, first valid schema kept, ' +
         'row/pair owner records, dirty refresh, terminal config pass; kill switch ' + FIX_GATE + '=false)');
   }
   function fixUninstall() {
      fixActive = false;
      M.fix = false;
      var list = M.owners.slice();
      for (var i = 0; i < list.length; i++) { retire(list[i], 'rolled_back'); }
   }
   M._internals = { Owner: Owner, retire: retire, buildPair: buildPair, placePair: placePair, accordionStep: accordionStep,
      skeleton: skeleton, onSchema: onSchema, guardPreflight: guardPreflight, fixPreflight: fixPreflight,
      isFixActive: function () { return fixActive; }, isGuardActive: function () { return guardActive; } };

   var gate = window._aocPageGate;
   if (!gate || typeof gate.register !== 'function') {
      jslog(TAG + ' SKIPPED (page-generation coordinator missing; stock SettingsView)');
      return;
   }
   function skipped(name, key) {
      return function (why) {
         var text = why === 'gate_off' ? 'gate off; ' + key + '=true enables' : why;
         jslog('[aoc] PATCH ' + name + ' SKIPPED (' + text + '; stock SettingsView for this page)');
      };
   }
   var r1 = gate.register({ name: 'settings_guard', gate: GUARD_GATE, default_on: true, preflight: guardPreflight,
      install: guardInstall, uninstall: guardUninstall, skipped: skipped('settings_guard', GUARD_GATE) });
   if (!r1.accepted) { jslog(TAG + ' SKIPPED (' + r1.why + '; stock SettingsView for this page)'); }
   var r2 = gate.register({ name: 'v349_fix', gate: FIX_GATE, default_on: FIX_DEFAULT_ON, preflight: fixPreflight,
      install: fixInstall, uninstall: fixUninstall, skipped: skipped('v349_fix', FIX_GATE) });
   if (!r2.accepted) { jslog(FTAG + ' SKIPPED (' + r2.why + '; stock SettingsView for this page)'); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ebb54b8b */
