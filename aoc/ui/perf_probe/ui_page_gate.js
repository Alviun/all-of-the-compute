(window._aocUiEntries = window._aocUiEntries || []).push('ui_page_gate');
// Shared page-generation readiness coordinator for the UI fixes whose contracts require a
// fresh-page installation boundary (G-914: V-063 / V-349 / V-538). One inert coordinator,
// registered synchronously while this manifest script evaluates -- App._loadModules is still
// waiting for the module scripts, so App._readinessDeferrals >= 1 and no root/game/shell view
// exists yet. It holds ONLY the last readiness release (the decrement that would take
// _readinessDeferrals from 1 to 0, whichever of Ember's two release sources -- _initialize or
// _loadModules' Promise.all -- comes last), waits for the config answers that were started at
// DOM-ready with a deadline armed before the RPC, preflights every registered fix without any
// mutation, installs the whole package synchronously, restores its own readiness slot and calls
// the captured original exactly once. Off / master off / reject / silence / timeout / body drift:
// no target mutation, one SKIP row per fix, timer cleanup and the same stock release. A foreign
// wrapper that appears on the slot after ours: nothing is installed, only our held decrement is
// released, the foreign slot is never overwritten. MISSED_BOUNDARY (the app already ready or a
// live root/game/shell view at evaluation): stock, untouched; a new page (F5) is the only retry.
// This does not fix V-096's script evaluation order. Client-local; nothing of this is MP parity.
//
// Fixes register with window._aocPageGate.register({ name, gate, preflight, install, uninstall }):
//   gate       the mods.aoc config key of the fix (master mods.aoc.patches_enabled always applies)
//   preflight  function() -> true | 'reason'   (no mutation; runs at the boundary, after config)
//   install    function() -> undefined         (synchronous, may throw: the package is rolled back)
//   uninstall  function()                      (undo of install, used only when a later install threw)
//   hold       function(done, isOpen) (optional): after a successful install the release waits until every
//              installed fix with a hold has called done() once, or HOLD_DEADLINE_MS; isOpen() turns false at the
//              release, so a late hold stops working on a rendered page. A throwing hold counts as done.
// A fix that registers after the boundary passed is told so (register returns the state) and stays stock.
// ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH ui_page_gate';
   var CONFIG_DEADLINE_MS = 8000;
   var HOLD_DEADLINE_MS = 20000;
   var state = { phase: 'evaluating', deferrals: null, held: false, config: null, installed: [], skipped: [], missed: null, fixes: [], released: 0, timer: null, generation: 1, foreign: 0, rollback_debt: [] };
   window._aocPageGate = { state: state };

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   // Whitespace and // comments dropped outside string literals; string content preserved.
   function normalise(src) {
      src = String(src);
      var out = '', inStr = null;
      for (var i = 0; i < src.length; i++) {
         var c = src.charAt(i);
         if (inStr) {
            out += c;
            if (c === '\\') { i++; out += src.charAt(i); continue; }
            if (c === inStr) { inStr = null; }
            continue;
         }
         if (c === '"' || c === "'" || c === '`') { inStr = c; out += c; continue; }
         if (c === '/' && src.charAt(i + 1) === '/') { while (i < src.length && src.charAt(i) !== '\n') { i++; } continue; }
         if (/\s/.test(c)) { continue; }
         out += c;
      }
      return out;
   }
   window._aocPageGate.normalise = normalise;
   // Ember 1.8.1 (giveMethodSuper) wraps every override that has a super function, whether or not it calls _super,
   // so a reopened replacement lands on a superWrapper's wrappedFunction. Only the two known wrapper texts count:
   // ember-1.8.1.min.js as the game loads it, and ember-1.8.1.js.
   var EMBER_SUPERWRAPPERS = [
      'functionr(){for(varr,n=this&&this.__nextSuper,i=newArray(arguments.length),a=0,s=i.length;s>a;a++)i[a]=arguments[a];returnthis&&(this.__nextSuper=t),r=_(this,e,i),this&&(this.__nextSuper=n),r}',
      'functionsuperWrapper(){varret;varsup=this&&this.__nextSuper;varargs=newArray(arguments.length);for(vari=0,l=args.length;i<l;i++){args[i]=arguments[i];}if(this){this.__nextSuper=superFunc;}ret=apply(this,func,args);if(this){this.__nextSuper=sup;}returnret;}'
   ];
   // True when the prototype slot holds exactly fn, directly or inside a known Ember superWrapper.
   window._aocPageGate.published = function (slot, fn) {
      if (typeof fn !== 'function') { return false; }
      if (slot === fn) { return true; }
      if (typeof slot !== 'function' || slot.wrappedFunction !== fn) { return false; }
      return EMBER_SUPERWRAPPERS.indexOf(normalise(slot)) >= 0;
   };
   // The normalised body a fix may certify for a target slot, or null: a plain function, or one of the two known
   // Ember 1.8.1 superWrappers around a function. Any other outer wrapper is unknown, even one that exposes a known
   // body as wrappedFunction.
   window._aocPageGate.certifiedBody = function (fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction == null) { return normalise(fn); }
      if (typeof fn.wrappedFunction !== 'function' || EMBER_SUPERWRAPPERS.indexOf(normalise(fn)) < 0) { return null; }
      return normalise(fn.wrappedFunction);
   };
   // Known bodies (function text as toString() renders it, normalised): ember-1.8.1.min.js and
   // ember-1.8.1.js for the two readiness bodies; stonehearth/ui/root/js/app.js for _loadModules.
   var KNOWN = {
      deferReadiness: [
         'function(){I.assert("You must call deferReadiness on an instance of Ember.Application",thisinstanceofoe),I.assert("You cannot defer readiness since the `ready()` hook has already been called.",this._readinessDeferrals>0),this._readinessDeferrals++}',
         'function(){Ember.assert("You must call deferReadiness on an instance of Ember.Application",thisinstanceofApplication);Ember.assert("You cannot defer readiness since the `ready()` hook has already been called.",this._readinessDeferrals>0);this._readinessDeferrals++;}'
      ],
      advanceReadiness: [
         'function(){I.assert("You must call advanceReadiness on an instance of Ember.Application",thisinstanceofoe),this._readinessDeferrals--,0===this._readinessDeferrals&&F.once(this,this.didBecomeReady)}',
         'function(){Ember.assert("You must call advanceReadiness on an instance of Ember.Application",thisinstanceofApplication);this._readinessDeferrals--;if(this._readinessDeferrals===0){run.once(this,this.didBecomeReady);}}'
      ],
      _loadModules: [
         "function(){varself=this;vardeferreds=[];radiant.call('radiant:get_modules').done(function(data){self._moduleData=data;});radiant.call('radiant:get_loaded_manifests').done(function(data){deferreds=deferreds.concat(self._loadConstants());deferreds=deferreds.concat(self._loadUiConstants());deferreds=deferreds.concat(self._loadJavaScripts(data));deferreds=deferreds.concat(self._loadCsss(data));deferreds=deferreds.concat(self._loadTemplates(data));deferreds=deferreds.concat(self._loadLocales(data));Promise.all(deferreds).then(function(){self._loadGameServices();self.advanceReadiness();});}).fail(function(e){radiant.report_error('call to radiant.get_modules failed',e);});}"
      ]
   };
   window._aocPageGate.KNOWN = KNOWN;
   function matches(name, fn) {
      if (typeof fn !== 'function') { return false; }
      var n = normalise(fn.wrappedFunction || fn);
      for (var i = 0; i < KNOWN[name].length; i++) { if (KNOWN[name][i] === n) { return true; } }
      return false;
   }

   // A skipped fix keeps its own PATCH row: its optional `skipped(why)` hook is told once; a
   // throwing hook changes nothing here.
   function skip(name, why) {
      state.skipped.push(name + ':' + why);
      for (var i = 0; i < state.fixes.length; i++) {
         var fx = state.fixes[i];
         if (fx.name === name && typeof fx.skipped === 'function') {
            try { fx.skipped(why); } catch (e) { jslog(TAG + ' skipped hook of ' + name + ' threw: ' + e); }
            break;
         }
      }
   }
   function finish(kind, detail) {
      state.phase = kind;
      jslog(TAG + ' ' + kind + ' (' + detail + ')');
   }

   // ---- the boundary -------------------------------------------------------------------------
   var App = window.App;
   var proto = App && Object.getPrototypeOf(App);
   var original = null;      // Ember's advanceReadiness as found on the prototype chain
   var wrapper = null;
   var releasedOnce = false;

   function releaseStock(why) {
      // Restore our slot (only if it is still ours) and call the captured original exactly once.
      if (releasedOnce) { return; }
      releasedOnce = true;
      state.released = 1;
      var own = Object.getOwnPropertyDescriptor(App, 'advanceReadiness');
      if (own && own.value === wrapper) { delete App.advanceReadiness; }
      if (state.timer !== null) { clearTimeout(state.timer); state.timer = null; }
      jslog(TAG + ' RELEASED (' + why + '; deferrals=' + App._readinessDeferrals + ')');
      original.call(App);
   }

   function evaluate() {
      if (!App || !proto || typeof App.advanceReadiness !== 'function') {
         state.missed = 'no_app';
         finish('SKIPPED', 'MISSED_BOUNDARY: App missing at evaluation');
         return false;
      }
      var own = Object.getOwnPropertyDescriptor(App, 'advanceReadiness');
      if (own) { state.missed = 'foreign_wrapper'; finish('SKIPPED', 'MISSED_BOUNDARY: a foreign advanceReadiness wrapper is already on the instance'); return false; }
      original = App.advanceReadiness;
      state.deferrals = App._readinessDeferrals;
      if (!(App._readinessDeferrals > 0)) { state.missed = 'ready'; finish('SKIPPED', 'MISSED_BOUNDARY: the app is already ready (deferrals=' + App._readinessDeferrals + ')'); return false; }
      // App.gameView/App.shellView are set by RootView.init after readiness (root_view.js:60-61);
      // App.stonehearthClient is NOT a readiness signal: stonehearth_client.js:1133 creates it at
      // script load, inside the same _loadJavaScripts pass that loads this file (batch159 v159a).
      if (App.gameView || App.shellView) { state.missed = 'live_views'; finish('SKIPPED', 'MISSED_BOUNDARY: live root/game/shell views exist at evaluation'); return false; }
      if (!matches('deferReadiness', App.deferReadiness) || !matches('advanceReadiness', original)) { state.missed = 'ember_drift'; finish('SKIPPED', 'Ember readiness bodies drifted; stock untouched'); return false; }
      if (!matches('_loadModules', App._loadModules)) { state.missed = 'loadmodules_drift'; finish('SKIPPED', 'App._loadModules drifted; stock untouched'); return false; }
      wrapper = function () {
         if (this !== App) { return original.apply(this, arguments); }
         if (App._readinessDeferrals > 1) {
            return original.apply(this, arguments);   // a non-final decrement passes through
         }
         // the last release: hold it until config and preflight decide
         var ownNow = Object.getOwnPropertyDescriptor(App, 'advanceReadiness');
         state.held = true;
         if (!ownNow || ownNow.value !== wrapper) {
            // someone re-wrapped after us: preserve their slot, install nothing, release ours
            state.foreign = 1;
            for (var i = 0; i < state.fixes.length; i++) { skip(state.fixes[i].name, 'foreign_wrapper'); }
            finish('SKIPPED', 'a foreign wrapper appeared on advanceReadiness before the boundary; nothing installed');
            releaseStock('foreign wrapper');
            return;
         }
         jslog(TAG + ' HELD (last readiness release; config=' + (state.config ? state.config.kind : 'pending') + ' fixes=' + state.fixes.length + ')');
         tryInstall();
      };
      App.advanceReadiness = wrapper;
      state.phase = 'armed';
      jslog(TAG + ' ARMED (deferrals=' + state.deferrals + '; Ember and _loadModules bodies certified)');
      return true;
   }

   // ---- config at DOM-ready ---------------------------------------------------------------------
   // The master key is asked at DOM-ready with the deadline armed first; every fix that registers
   // (before or after that moment) gets its own gate asked under the same token and deadline. The
   // decision waits for every outstanding answer; timeout, reject or a bridge error settle at once.
   var cfg = { started: false, terminal: false, token: null, outstanding: 0, asked: {}, answers: {} };
   function settle(kind, why) {
      if (cfg.terminal) { return; }
      cfg.terminal = true;
      if (state.timer !== null) { clearTimeout(state.timer); state.timer = null; }
      state.config = { kind: kind, why: why || '', answers: cfg.answers };
      tryInstall();
   }
   function ask(key) {
      if (cfg.terminal || cfg.asked[key]) { return; }
      cfg.asked[key] = true;
      var token = cfg.token;
      // the deadline is armed BEFORE the RPC (one timer while answers are outstanding), so a
      // synchronous completion can cancel it; every outstanding answer in shares it
      if (state.timer === null) {
         state.timer = setTimeout(function () {
            state.timer = null;
            if (cfg.outstanding > 0) { settle('timeout', 'no config answer within ' + CONFIG_DEADLINE_MS + ' ms'); }
         }, CONFIG_DEADLINE_MS);
      }
      var d;
      try { d = (window._aocConfig || radiant).call('radiant:get_config', key); } catch (e) { settle('error', 'get_config threw: ' + e); return; }
      if (!d || typeof d.done !== 'function') { settle('error', 'get_config returned no deferred'); return; }
      cfg.outstanding++;
      d.done(function (o) {
         if (cfg.terminal || cfg.token !== token) { return; }
         cfg.answers[key] = o ? o[key] : undefined;
         cfg.outstanding--;
         if (cfg.outstanding === 0) {
            if (state.timer !== null) { clearTimeout(state.timer); state.timer = null; }
            state.config = { kind: 'answered', why: '', answers: cfg.answers };
         }
         tryInstall();
      }).fail(function () { settle('rejected', 'get_config rejected for ' + key); });
   }
   function startConfig() {
      if (state.missed || cfg.started) { return; }
      cfg.started = true;
      cfg.token = { gen: state.generation };
      ask('mods.aoc.patches_enabled');
      ask('mods.aoc.ui_page_gate');   // the coordinator's own kill switch: false installs nothing and releases stock
      for (var i = 0; i < state.fixes.length; i++) { ask(state.fixes[i].gate); }
   }

   // ---- the install decision ------------------------------------------------------------------
   var decided = false;
   function tryInstall() {
      if (decided || !state.held) { return; }
      if (!cfg.terminal) {
         if (!cfg.started || cfg.outstanding > 0) { return; }   // answers still on their way (the deadline settles them)
         cfg.terminal = true;
         if (state.timer !== null) { clearTimeout(state.timer); state.timer = null; }
         state.config = { kind: 'answered', why: '', answers: cfg.answers };
      }
      decided = true;
      var cfgDecision = state.config;
      var eligible = [];
      if (cfgDecision.kind !== 'answered') {
         for (var i = 0; i < state.fixes.length; i++) { skip(state.fixes[i].name, 'config_' + cfgDecision.kind); }
         finish('SKIPPED', 'config ' + cfgDecision.kind + (cfgDecision.why ? ': ' + cfgDecision.why : '') + '; nothing installed');
         releaseStock('config ' + cfgDecision.kind);
         return;
      }
      if (cfgDecision.answers['mods.aoc.patches_enabled'] === false) {
         for (var m = 0; m < state.fixes.length; m++) { skip(state.fixes[m].name, 'master_off'); }
         finish('SKIPPED', 'master off; nothing installed');
         releaseStock('master off');
         return;
      }
      if (cfgDecision.answers['mods.aoc.ui_page_gate'] === false) {
         for (var k = 0; k < state.fixes.length; k++) { skip(state.fixes[k].name, 'coordinator_off'); }
         finish('SKIPPED', 'kill switch mods.aoc.ui_page_gate=false; nothing installed');
         releaseStock('coordinator off');
         return;
      }
      for (var f = 0; f < state.fixes.length; f++) {
         var fix = state.fixes[f];
         // a fix registered with default_on installs when its key is unset (kill switch = explicit
         // false); without default_on only an explicit true opens the gate (batch160: a delivered
         // default-on guard must not turn itself off because the key was never written)
         var ans = cfgDecision.answers[fix.gate];
         var open = ans === true || (ans === undefined && fix.default_on === true);
         if (!open) { skip(fix.name, 'gate_off'); continue; }
         var pre;
         try { pre = fix.preflight(); } catch (e) { pre = 'preflight threw: ' + e; }
         if (pre !== true) { skip(fix.name, 'preflight:' + pre); continue; }
         eligible.push(fix);
      }
      // the package: every eligible fix installs synchronously; a throw rolls the installed ones back
      // rollback owners are registered BEFORE each install runs (G-922): a module that mutates and then
      // throws is undone too, then the earlier ones backwards; a throwing uninstall is named debt and
      // the row never claims a full rollback
      var installedNames = [];
      var failed = null, failedName = null;
      for (var e2 = 0; e2 < eligible.length; e2++) {
         installedNames.push(eligible[e2].name);
         try {
            eligible[e2].install();
         } catch (err) {
            failed = eligible[e2].name + ': ' + err;
            failedName = eligible[e2].name;
            break;
         }
      }
      if (failed) {
         var debt = [];
         for (var u = installedNames.length - 1; u >= 0; u--) {
            var fx = null;
            for (var q = 0; q < eligible.length; q++) { if (eligible[q].name === installedNames[u]) { fx = eligible[q]; } }
            try { if (fx && fx.uninstall) { fx.uninstall(); } } catch (e3) { debt.push(installedNames[u]); jslog(TAG + ' uninstall of ' + installedNames[u] + ' threw: ' + e3); }
            skip(installedNames[u], installedNames[u] === failedName ? 'install_threw' : 'rolled_back');
         }
         state.rollback_debt = debt;
         installedNames = [];
         if (debt.length > 0) {
            finish('SKIPPED', 'install threw (' + failed + '); rollback INCOMPLETE, unconfirmed: [' + debt.join(',') + ']');
         } else {
            finish('SKIPPED', 'install threw (' + failed + '); the package was rolled back');
         }
      } else {
         state.installed = installedNames;
         state.phase = 'installed';
         // sorted copies: registration order varies between boots and the installs baseline compares the reason byte-exact
         jslog(TAG + ' INSTALLED (fixes=[' + installedNames.slice().sort().join(',') + '] skipped=[' + state.skipped.slice().sort().join(' ') + '])');
      }
      if (failed) { releaseStock('after rollback'); return; }
      var holders = [];
      for (var h = 0; h < eligible.length; h++) { if (typeof eligible[h].hold === 'function') { holders.push(eligible[h]); } }
      if (holders.length === 0) { releaseStock('after install'); return; }
      holdThenRelease(holders);
   }

   // The release waits for the installed fixes that hold it (V-764: the language files before the first view),
   // bounded by one deadline; each hold learns when the release happened so it stops on a rendered page.
   function holdThenRelease(holders) {
      var pending = {}, left = holders.length, ended = false, timer = null, names = [];
      for (var i = 0; i < holders.length; i++) { pending[holders[i].name] = true; names.push(holders[i].name); }
      state.holding = names.slice();
      function isOpen() { return !ended; }
      function end(why) {
         if (ended) { return; }
         ended = true;
         if (timer !== null) { clearTimeout(timer); timer = null; }
         var still = [];
         for (var k in pending) { if (pending[k]) { still.push(k); } }
         state.hold = { why: why, pending: still };
         releaseStock(why);
      }
      jslog(TAG + ' HOLDING (holds=[' + names.slice().sort().join(',') + '])');
      timer = setTimeout(function () { timer = null; end('hold deadline ' + HOLD_DEADLINE_MS + ' ms'); }, HOLD_DEADLINE_MS);
      for (var j = 0; j < holders.length && !ended; j++) {
         (function (fx) {
            var once = false;
            var done = function () {
               if (once) { return; }
               once = true;
               pending[fx.name] = false;
               left--;
               if (left === 0) { end('after hold'); }
            };
            try { fx.hold(done, isOpen); } catch (e) { jslog(TAG + ' hold of ' + fx.name + ' threw: ' + e); done(); }
         })(holders[j]);
      }
   }

   // ---- registration API ----------------------------------------------------------------------
   window._aocPageGate.register = function (fix) {
      if (!fix || typeof fix.name !== 'string' || typeof fix.gate !== 'string' || typeof fix.preflight !== 'function' || typeof fix.install !== 'function'
         || (fix.default_on !== undefined && typeof fix.default_on !== 'boolean')) {
         return { accepted: false, why: 'bad registration' };
      }
      if (state.missed) { return { accepted: false, why: 'MISSED_BOUNDARY:' + state.missed }; }
      if (decided || state.held) { skip(fix.name, 'late_registration'); return { accepted: false, why: 'boundary already passed' }; }
      state.fixes.push(fix);
      if (cfg.started) { ask(fix.gate); }   // registered after DOM-ready: its gate joins the same token and deadline
      return { accepted: true };
   };

   // F5 / unload: old continuations are inert.
   try { window.addEventListener('unload', function () { state.generation++; cfg.token = null; }); } catch (e) { }

   if (evaluate()) {
      // config at DOM-ready, independent of Ember's root: RadiantObject's poll is already running.
      var startConfigOnce = function () { startConfig(); };
      if (typeof $ === 'function' && $(document) && typeof $(document).ready === 'function') {
         $(document).ready(startConfigOnce);
      } else if (document.readyState === 'loading') {
         document.addEventListener('DOMContentLoaded', startConfigOnce);
      } else {
         startConfigOnce();
      }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8fe66606 */
