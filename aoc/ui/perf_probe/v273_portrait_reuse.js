(window._aocUiEntries = window._aocUiEntries || []).push('v273_portrait_reuse');
// V-273 (default on since its fix/control cells; kill switch mods.aoc.v273_fix=false): the visible Citizens selection orders a new
// headshot whenever a data delta reaches it. ACE's row _update (citizens.js :484-534) calls citizenChanged (:200-206)
// for every new row model; for the selected citizen that runs setSelectedCitizen(citizen, id, false) (:227-249), which
// writes a Math.random-busted /r/get_portrait URL into #selectedPortrait, and the client portrait service renders a
// fresh 128 px scene with a four-split shadow map for it (portrait_renderer_service.lua :22-31, :45-57; the pose is
// idle_breathe at time 0, ace_portrait_renderer_service.lua :34-36, so an unchanged appearance renders the same image).
// V-151 already owns the hidden-view case; this module only acts while the view is visible.
//
// Gates:
//   * mods.aoc.v273_fix         fix mode unless false (default on).
//   * mods.aoc.v273_probe=true  shadow mode (only with v273_fix=false): every decision is made and counted but stock
//                               always runs; a trigger-key census records which top-level citizen keys changed in
//                               content between successive data-driven calls. This is the observation the canon asks
//                               for before any fix verdict.
// Fix: a guarded prefilter on the prototype's citizenChanged. Only the data-driven, same-citizen path is examined; it
// is skipped -- `this.set('selected', citizen)` exactly as setSelectedCitizen ends for a non-click call, with no URL
// built and no portrait written -- only when all of these hold:
//   * the view is not destroying, its isVisible is true and its element is :visible;
//   * #selectedPortrait is one element whose inline background-image is the one recorded after the last portrait
//     request this module let through for the same citizen (a click or any other writer changes it -> stock runs);
//   * the appearance signature is unchanged since that request. The signature is the citizen's entity uri and
//     stonehearth:job.job_uri plus the content of render_info, stonehearth:equipment and stonehearth:customization,
//     read from one owned RadiantTrace of that citizen (the Citizens projection carries none of the three). A
//     pending, failed or unreadable trace means stock runs.
// Every other call (clicks, other callers, another citizen, hidden view, first request) is the original, unchanged.
// When an observed appearance key changes after a skip and the shown portrait is still the recorded one, one stock
// refresh runs through setSelectedCitizen(selected, id, false), so a real appearance change gets a new image and the
// module never requests more portraits than stock would have.
// Ownership: one appearance trace per view and citizen; replaced when the selected citizen changes and destroyed with
// its observers in the view's willDestroyElement (prefilter, then the original). No saved or remoted state.
// Install: citizenChanged and willDestroyElement must be ACE's pinned bodies (raw or inside Ember 1.8.1's
// superWrapper), setSelectedCitizen ACE's raw body or V-151's pinned wrapper, RadiantTrace's pinned methods present;
// otherwise SKIPPED and the page keeps the original.
// Bounded receipt: one `V273 DELIVERED #1` row the first time a natural skip kept the recorded portrait on a visible
// view. Cell traffic (window._aocV273.cell_active, or an own _aocV273Cell === true on the view) is booked as
// cell_skips and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v273_fix';
   var MAX_FAULT_ROWS = 3;
   var APPEARANCE = { 'render_info': {}, 'stonehearth:equipment': {}, 'stonehearth:customization': {} };
   var APPEARANCE_KEYS = ['render_info', 'stonehearth:equipment', 'stonehearth:customization'];
   var MAX_DEPTH = 6;
   var counters = { install_state: 'none', installed: 0, mode: 'off', calls: 0, other_citizen: 0, decisions: 0,
                    writes: 0, skips: 0, would_skip: 0, cell_skips: 0, refreshes: 0, reasons: {}, census: {},
                    census_calls: 0, traces_created: 0, traces_destroyed: 0, trace_failed: 0, faults: 0,
                    receipt_unconfirmed: 0, delivered: 0 };
   var api = window._aocV273 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null,
                                 mode: 'off' };
   var ORIGINAL = null;
   var ORIGINAL_WDE = null;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function fault(where, e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault in ' + where + ' (stock path kept): ' + errText(e)); }
   }
   function bump(map, k) { map[k] = (map[k] || 0) + 1; }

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

   // ACE citizens.js (stonehearth_ace/ui/game/citizens) and aoc/ui/perf_probe/v151_portrait_gate.js.
   var PINS = {
      citizenChanged: '2cb39f2a/228',          // :200-206
      setSelectedCitizen: 'efc6a298/853',      // :227-249
      v151SetSelected: 'b2bfcd44/347',         // V-151's reopened wrapper (its own capture is ACE's body)
      willDestroyElement: 'a8c74548/280',      // :80-94
      traceInit: '46e669b9/166', traceProgress: 'ba06e986/62', traceFail: '59b132e5/58', traceDestroy: 'a8156dd0/64',
      traceUri: 'fd42e032/171'                  // radiant/js/radiant/trace.js
   };

   // ---- appearance signature --------------------------------------------------------------------------------------------
   // Stable text of trace data (plain objects, Ember.Objects, arrays, primitives); null when deeper than MAX_DEPTH or
   // when a function/accessor is met, so an unknown shape can never prove "unchanged".
   function stable(v, depth) {
      if (v === null || v === undefined) { return v === null ? 'null' : 'undef'; }
      var t = typeof v;
      if (t === 'string' || t === 'number' || t === 'boolean') { return JSON.stringify(v); }
      if (t !== 'object' || depth > MAX_DEPTH) { return null; }
      var out;
      var i;
      if (Object.prototype.toString.call(v) === '[object Array]') {
         out = [];
         for (i = 0; i < v.length; i++) { var a = stable(v[i], depth + 1); if (a === null) { return null; } out.push(a); }
         return '[' + out.join(',') + ']';
      }
      var ember = isEmberObject(v);
      var keys = Object.keys(v).filter(function (k) { return k.indexOf('__ember') !== 0 && k !== '__nextSuper'; }).sort();
      out = [];
      for (i = 0; i < keys.length; i++) {
         var x;
         if (ember) { x = Ember.get(v, keys[i]); }
         else {
            var d = Object.getOwnPropertyDescriptor(v, keys[i]);
            if (!d || !hasOwn(d, 'value')) { return null; }
            x = d.value;
         }
         if (typeof x === 'function') { return null; }
         var s = stable(x, depth + 1);
         if (s === null) { return null; }
         out.push(JSON.stringify(keys[i]) + ':' + s);
      }
      return '{' + out.join(',') + '}';
   }
   // RadiantTrace builds Ember.Objects (trace.js :152); a watched key of one is read through Ember.get (the debug
   // build stores it behind an accessor, the shipped min build as a plain value). Other objects: own data only.
   function isEmberObject(o) { return !!(window.Ember && Ember.Object && o instanceof Ember.Object); }
   function dataOf(o, k) {
      if (!o || typeof o !== 'object') { return undefined; }
      if (isEmberObject(o)) { return Ember.get(o, k); }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return (d && hasOwn(d, 'value')) ? d.value : undefined;
   }
   function signature(st, citizen) {
      var tr = st.tr;
      if (!tr || tr.dead || !tr.ready || tr.failed || !tr.obj || tr.uri !== citizen.__self) { return null; }
      var job = dataOf(citizen, 'stonehearth:job');
      var parts = [JSON.stringify(String(citizen.__self)), JSON.stringify(String(dataOf(citizen, 'uri'))),
                   JSON.stringify(String(job && dataOf(job, 'job_uri')))];
      for (var i = 0; i < APPEARANCE_KEYS.length; i++) {
         var s = stable(dataOf(tr.obj, APPEARANCE_KEYS[i]), 0);
         if (s === null) { return null; }
         parts.push(s);
      }
      var text = parts.join('|');
      return fnv1a(text) + '/' + text.length;
   }

   // ---- per-view state and the owned appearance trace -------------------------------------------------------------------
   function state(view) {
      var st = view._aocV273;
      if (!st || typeof st !== 'object') {
         st = { uri: null, bg: null, sig: null, citizenId: undefined, skipsSinceWrite: 0, tr: null, last: null };
         try { Object.defineProperty(view, '_aocV273', { value: st, writable: true, configurable: true, enumerable: false }); }
         catch (e) { view._aocV273 = st; }
      }
      return st;
   }
   function retire(st) {
      var tr = st.tr;
      if (!tr) { return; }
      st.tr = null;
      tr.dead = true;
      detach(tr);
      try { tr.trace.destroy(); counters.traces_destroyed++; } catch (e) { fault('trace destroy', e); }
   }
   function detach(tr) {
      for (var i = 0; i < tr.observed.length; i++) {
         var o = tr.observed[i];
         try { Ember.removeObserver(o.obj, o.key, null, o.fn); } catch (e) { fault('observer removal', e); }
      }
      tr.observed = [];
   }
   function ensureTrace(view, st, uri) {
      if (st.tr && st.tr.uri === uri && !st.tr.dead) { return; }
      retire(st);
      var tr = { uri: uri, trace: null, obj: null, ready: false, failed: false, dead: false, observed: [] };
      st.tr = tr;
      try {
         tr.trace = new RadiantTrace(uri, APPEARANCE);
         counters.traces_created++;
         tr.trace.progress(function (eobj) {
            if (tr.dead) { return; }
            try { attach(view, tr, eobj); } catch (e) { tr.failed = true; fault('trace progress', e); }
         });
         tr.trace.fail(function () { if (!tr.dead) { tr.failed = true; counters.trace_failed++; } });
      } catch (e) {
         tr.failed = true;
         fault('trace create', e);
      }
   }
   function attach(view, tr, eobj) {
      if (tr.obj !== eobj) {
         detach(tr);
         tr.obj = eobj;
         if (eobj && typeof eobj === 'object') {
            for (var i = 0; i < APPEARANCE_KEYS.length; i++) {
               var key = APPEARANCE_KEYS[i];
               var fn = function () { onAppearance(view, tr); };
               Ember.addObserver(eobj, key, null, fn);
               tr.observed.push({ obj: eobj, key: key, fn: fn });
            }
         }
      }
      tr.ready = !!eobj;
   }
   // An appearance key changed: when a skip happened since the recorded request and the recorded portrait is still
   // shown, stock would already have asked for a new image, so one refresh runs through the normal path.
   function onAppearance(view, tr) {
      if (api.mode !== 'fix' || tr.dead) { return; }
      var st = view._aocV273;
      if (!st || st.tr !== tr || st.skipsSinceWrite === 0) { return; }
      var sel = view.get('selected');
      if (!sel || sel.__self !== tr.uri || st.uri !== tr.uri || !visible(view)) { return; }
      var $p = portrait(view);
      if (!$p || $p[0].style.backgroundImage !== st.bg) { return; }
      counters.refreshes++;
      var before = $p[0].style.backgroundImage;
      view.setSelectedCitizen(sel, st.citizenId, false);
      record(view, st, sel, before);
   }
   function portrait(view) {
      var $p = typeof view.$ === 'function' ? view.$('#selectedPortrait') : null;
      return ($p && $p.length === 1) ? $p : null;
   }
   function visible(view) {
      if (view.isDestroying || view.isDestroyed || view.get('isVisible') !== true) { return false; }
      var $el = view.$();
      return !!$el && $el.length === 1 && $el.is(':visible');
   }
   // After a call that may have written: remember the shown URL and the appearance it was requested for.
   function record(view, st, citizen, before) {
      var $p = portrait(view);
      if (!$p) { return; }
      var bg = $p[0].style.backgroundImage;
      if (bg === before) { return; }           // nothing was written (hidden view, V-151) -- keep the old record
      counters.writes++;
      st.uri = citizen.__self;
      st.bg = bg;
      st.sig = signature(st, citizen);
      st.skipsSinceWrite = 0;
   }
   function decide(view, st, citizen) {
      if (!visible(view)) { return 'hidden'; }
      var $p = portrait(view);
      if (!$p) { return 'no_portrait'; }
      ensureTrace(view, st, citizen.__self);
      if (st.uri !== citizen.__self) { return 'citizen_changed'; }
      var bg = $p[0].style.backgroundImage;
      if (!st.bg || bg !== st.bg) { return 'portrait_changed'; }
      var sig = signature(st, citizen);
      if (sig === null) { return 'appearance_unknown'; }
      if (sig !== st.sig) { return 'appearance_changed'; }
      return 'skip';
   }
   // probe: which top-level keys changed in content since the previous data-driven call for the same citizen
   function census(st, citizen) {
      counters.census_calls++;
      var now = {};
      var keys = Object.keys(citizen).filter(function (k) { return k.indexOf('__ember') !== 0 && k !== '__nextSuper'; });
      for (var i = 0; i < keys.length; i++) {
         var s = stable(dataOf(citizen, keys[i]), 0);
         now[keys[i]] = s === null ? '?' + i : fnv1a(s);
      }
      var prev = st.last;
      st.last = { uri: citizen.__self, keys: now };
      if (!prev || prev.uri !== citizen.__self) { bump(counters.census, '(first)'); return; }
      var changed = 0;
      var k;
      for (k in now) { if (hasOwn(now, k) && prev.keys[k] !== now[k]) { bump(counters.census, k); changed++; } }
      for (k in prev.keys) { if (hasOwn(prev.keys, k) && !hasOwn(now, k)) { bump(counters.census, '-' + k); changed++; } }
      if (changed === 0) { bump(counters.census, '(none)'); }
   }

   function ownTrue(o, k) {
      if (!o || (typeof o !== 'object' && typeof o !== 'function')) { return false; }
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   // The kept portrait is the changed outcome: stock would have requested a new headshot right here.
   function booked(view, st) {
      if (api.cell_active === true || ownTrue(view, '_aocV273Cell')) { counters.cell_skips++; return; }
      if (counters.delivered > 0) { return; }
      var $p = portrait(view);
      if (!$p || $p[0].style.backgroundImage !== st.bg || !visible(view)) { counters.receipt_unconfirmed++; return; }
      counters.delivered = 1;
      jslog('[aoc] V273 DELIVERED #1 a data-driven Citizens update kept the selected portrait (appearance unchanged since '
         + 'the last portrait request; stock would have requested a new headshot render)');
   }

   // The prefilter. Not strict: an unbound call sees the same `this` the original would.
   var WRAP = function (citizen, citizenId) {
      counters.calls++;
      var self = this;
      var existingSelected = self.get('selected');
      if (!(existingSelected && citizen && existingSelected.__self == citizen.__self)) {
         counters.other_citizen++;
         return ORIGINAL.apply(this, arguments);
      }
      var st;
      var verdict;
      var before = null;
      try {
         st = state(self);
         st.citizenId = citizenId;
         if (api.mode === 'probe') { census(st, citizen); }
         verdict = decide(self, st, citizen);
         counters.decisions++;
         bump(counters.reasons, verdict);
         var $p = portrait(self);
         before = $p ? $p[0].style.backgroundImage : null;
      } catch (e) {
         fault('decision', e);
         verdict = 'fault';
      }
      if (verdict === 'skip' && api.mode === 'fix') {
         counters.skips++;
         st.skipsSinceWrite++;
         self.set('selected', citizen);
         try { booked(self, st); } catch (e2) { fault('receipt', e2); }
         return;
      }
      if (verdict === 'skip') { counters.would_skip++; }
      var r = ORIGINAL.apply(this, arguments);
      if (st && verdict !== 'fault') {
         try { record(self, st, citizen, before); } catch (e3) { fault('record', e3); }
      }
      return r;
   };
   // willDestroyElement prefilter: the owned trace and its observers go first, then the original runs unchanged.
   var WDE = function () {
      try { var st = this._aocV273; if (st) { retire(st); st.uri = null; st.bg = null; st.sig = null; } } catch (e) { fault('teardown', e); }
      return ORIGINAL_WDE.apply(this, arguments);
   };

   api.wrapper = WRAP;
   api.teardown = WDE;
   api.signatureOf = signatureOf;
   api.stable = stable;
   api.pins = PINS;

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state0) {
      counters.install_state = state0 || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function plainSlot(P, k) {
      var d = Object.getOwnPropertyDescriptor(P, k);
      return !!d && hasOwn(d, 'value') && d.writable === true;
   }
   function install(mode) {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthCitizensView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthCitizensView is not an Ember class'); }
      if (typeof RadiantTrace !== 'function' || !RadiantTrace.prototype) { return skip('RadiantTrace missing'); }
      if (!window.Ember || typeof Ember.addObserver !== 'function' || typeof Ember.removeObserver !== 'function') { return skip('Ember observers missing'); }
      var tp = RadiantTrace.prototype;
      var tpins = [['init', PINS.traceInit], ['progress', PINS.traceProgress], ['fail', PINS.traceFail], ['destroy', PINS.traceDestroy], ['traceUri', PINS.traceUri]];
      for (var i = 0; i < tpins.length; i++) {
         if (signatureOf(tp[tpins[i][0]]) !== tpins[i][1]) { return skip('RadiantTrace.' + tpins[i][0] + ' differs: read ' + signatureOf(tp[tpins[i][0]])); }
      }
      var P = C.proto();
      var live = P.citizenChanged;
      if (live === WRAP) { return skip('already applied (the prototype carries this prefilter)', 'installed'); }
      if (signatureOf(live) !== PINS.citizenChanged) { return skip('citizenChanged body differs: read ' + signatureOf(live)); }
      var sel = signatureOf(P.setSelectedCitizen);
      if (sel !== PINS.setSelectedCitizen && sel !== PINS.v151SetSelected) { return skip('setSelectedCitizen is neither ACE\'s body nor V-151\'s wrapper: read ' + sel); }
      var wde = P.willDestroyElement;
      if (signatureOf(wde) !== PINS.willDestroyElement) { return skip('willDestroyElement body differs: read ' + signatureOf(wde)); }
      if (!plainSlot(P, 'citizenChanged') || !plainSlot(P, 'willDestroyElement')) { return skip('a prototype slot is not a plain writable value'); }
      try {
         ORIGINAL = live;
         ORIGINAL_WDE = wde;
         P.citizenChanged = WRAP;
         P.willDestroyElement = WDE;
         if (C.proto().citizenChanged !== WRAP || C.proto().willDestroyElement !== WDE) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P.citizenChanged === WRAP) { P.citizenChanged = live; } } catch (e2) {}
         try { if (P.willDestroyElement === WDE) { P.willDestroyElement = wde; } } catch (e3) {}
         ORIGINAL = null;
         ORIGINAL_WDE = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      api.mode = mode;
      counters.mode = mode;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (' + (mode === 'fix' ? 'visible Citizens selection keeps its portrait while the appearance is unchanged'
         : 'probe: decisions and trigger-key census only, stock always runs') + '; prefilter on citizenChanged ' + PINS.citizenChanged
         + ', setSelectedCitizen ' + (sel === PINS.v151SetSelected ? 'V-151 wrapper' : 'ACE body') + ', one owned appearance trace per '
         + 'view; default on, kill switch mods.aoc.v273_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default off), then the probe flag; fail-closed on a missing reply ----------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(mode, tries) {
      if (window.App && App.StonehearthCitizensView && window.Ember && typeof RadiantTrace === 'function') {
         try { install(mode); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('Citizens class never became ready'); return; }
      setTimeout(function () { waitReady(mode, tries + 1); }, 1000);
   }
   function retryOr(reason) {
      if (attempts < 3) { setTimeout(gate, 1000); return; }
      skip(reason);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { retryOr('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v273_fix', function (ok2, val) {
            if (!ok2) { retryOr('config reply missing -- fail-closed'); return; }
            if (val !== false) { waitReady('fix', 0); return; }
            query('mods.aoc.v273_probe', function (ok3, probe) {
               if (!ok3) { retryOr('config reply missing -- fail-closed'); return; }
               if (probe === true) { waitReady('probe', 0); return; }
               skip('kill switch mods.aoc.v273_fix=false');
            });
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f0345714 */
