(window._aocUiEntries = window._aocUiEntries || []).push('v1185_errorecho');
// V-1185 (mods.aoc.v1185_fix, default on): the game's error window counts one script error twice.
//
// When a Lua error is raised in a function the engine called itself (a trace callback, a component's activate, a
// listener run from native code), the engine reports it twice: the Lua error with its stack, and then a native
// "c++ exception: lua runtime error" with no stack at all. The second is the echo of the first: in 400 archived game
// logs every one of the 411 native "lua runtime error" blocks comes directly after a Lua error block, 410 of them
// within 20 ms. The error window (stonehearth/ui/debug/error_browser/error_browser.js) lists both, so the player
// sees "2 errors" for one fault, and the second entry says nothing.
//
// Fix: a wrapper on the window's pinned _compileData (:15-41). For the length of that one call the view's _results
// are replaced by a copy without the echoes; the body then counts and lists what is left. An entry is an echo only
// when its text is exactly "c++ exception: lua runtime error", it has no stack frame and no file, and the entry
// directly before it in the same list (server or client) is not such an entry itself. An echo that carries frames
// (an outer call site) is kept. The engine's own lists and the game log are not changed.
// Seam: _compileData is looked up by name on the instance at every trace update (self._compileData(), :53), so the
// class prototype slot is the only seam: the window that already exists sees the wrapper at its next update.
// Install: the live slot must be a plain writable value holding the pinned body (normalized text, FNV-1a 32 + length),
// plain or inside Ember 1.8.1's own superWrapper; anything else is SKIPPED and the method is left as it is.
// Bounded receipt: one `V1185 DELIVERED #1` row the first time an echo is left out. Cell traffic
// (window._aocV1185.cell_active) never emits it. ES5.
//
// V-1259 (mods.aoc.v1259_fix, default on; a second rule in the same wrapper): the engine hands every non-empty shader
// info log to the error window, so a graphics driver's WARNING about a shader that compiled reaches the player as an
// "Engine Error" (0.97.5: NVIDIA's "warning C7533: global variable gl_FragData is deprecated" at every start, 46 times
// at 13 installs in four hours; the picture was right). Such an entry is left out of the window's list and count: its
// file is a .shader, it has no stack frame, and its text starts with "warning" (after the driver's ": ") and does not
// say "error". A shader that fails to compile says error and is listed as before. The engine's own lists, the game
// log and AOC's diagnostics still carry the warning. One `V1259 DELIVERED #1` row the first time one is left out.
(function () {
   var counters = { install_state: 'none', installed: 0, calls: 0, folded_calls: 0, folded_last: 0, check_faults: 0, delivered: 0,
                    warnings_last: 0, warnings_total: 0, delivered_warning: 0 };
   // rules: which entries the wrapper leaves out (echo: V-1185, warning: V-1259); each has its own switch
   var rules = { echo: true, warning: true };
   var api = window._aocV1185 = { counters: counters, cell_active: false, original: null, rules: rules };
   var TAG = '[aoc] PATCH v1185_fix';
   var TAG2 = '[aoc] PATCH v1259_fix';
   var KEY = 'mods.aoc.v1185_fix';
   var KEY2 = 'mods.aoc.v1259_fix';
   var CLS = 'StonehearthErrorBrowserView';
   var METHOD = '_compileData';
   // stock error_browser.js E114C1B5812ED512... :15-41 (ACE does not replace the file)
   var PINS = [{ fnv: 'e7884695', len: 675 }];
   var ECHO_TEXT = 'c++ exception: lua runtime error';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- which entries are echoes ------------------------------------------------------------------------------------
   function hasFrames(bt) {
      var lines = String(bt === undefined || bt === null ? '' : bt).split(/\r?\n/);
      for (var i = 0; i < lines.length; i++) {
         var line = lines[i].replace(/^\s+|\s+$/g, '');
         if (line && !/^stack traceback:?$/i.test(line)) { return true; }
      }
      return false;
   }
   function echoShaped(entry) {
      if (!entry || typeof entry !== 'object') { return false; }
      var text = String(entry.summary === undefined || entry.summary === null ? '' : entry.summary).replace(/^\s+|\s+$/g, '');
      return text === ECHO_TEXT && !hasFrames(entry.backtrace) && !entry.filename;
   }
   // V-1259: a graphics driver's warning about a shader that compiled (NVIDIA " : warning C7533: ...", Mesa
   // "warning: ...", "WARNING: ..."): a .shader file, no stack frame, text that starts with "warning" and names no error
   function warningShaped(entry) {
      if (!entry || typeof entry !== 'object') { return false; }
      var file = String(entry.filename === undefined || entry.filename === null ? '' : entry.filename).replace(/^\s+|\s+$/g, '');
      if (!/\.shader$/i.test(file) || hasFrames(entry.backtrace)) { return false; }
      var text = String(entry.summary === undefined || entry.summary === null ? '' : entry.summary);
      return /^[\s:]*warning\b/i.test(text) && !/\berror\b/i.test(text);
   }
   // The entries of one list without its echoes and shader warnings (as the rules say), or the list itself when
   // nothing is left out. tally.warnings counts the warnings left out.
   function withoutEchoes(entries, tally) {
      if (!entries || typeof entries.length !== 'number') { return entries; }
      var out = null, prevEcho = true;   // the first entry of a list follows nothing
      for (var i = 0; i < entries.length; i++) {
         var isEcho = echoShaped(entries[i]);
         var isWarning = rules.warning && warningShaped(entries[i]);
         if ((rules.echo && isEcho && !prevEcho) || isWarning) {
            if (!out) { out = Array.prototype.slice.call(entries, 0, i); }
            if (isWarning && tally) { tally.warnings++; }
         } else if (out) {
            out.push(entries[i]);
         }
         prevEcho = isEcho;
      }
      return out || entries;
   }
   // { results, folded, warnings }: results is the same object when nothing was left out
   function fold(results) {
      var shown = null, folded = 0, tally = { warnings: 0 };
      if (!results || typeof results !== 'object') { return { results: results, folded: 0, warnings: 0 }; }
      for (var name in results) {
         if (!hasOwn(results, name)) { continue; }
         var r = results[name];
         var entries = r && r.entries;
         var kept = withoutEchoes(entries, tally);
         if (kept !== entries) {
            if (!shown) {
               shown = {};
               for (var n2 in results) { if (hasOwn(results, n2)) { shown[n2] = results[n2]; } }
            }
            var copy = {};
            for (var k in r) { if (hasOwn(r, k)) { copy[k] = r[k]; } }
            copy.entries = kept;
            shown[name] = copy;
            folded += entries.length - kept.length;
         }
      }
      return { results: shown || results, folded: folded, warnings: tally.warnings };
   }
   api.fold = fold;
   api.echoShaped = echoShaped;
   api.warningShaped = warningShaped;

   function wrapper() {
      counters.calls++;
      var real = this._results, f = null;
      // a fault in the test itself keeps the shipped path
      try { f = fold(real); } catch (e) { counters.check_faults++; f = null; }
      if (!f || f.results === real) {
         counters.folded_last = 0;
         counters.warnings_last = 0;
         return api.original.apply(this, arguments);
      }
      counters.folded_calls++;
      counters.folded_last = f.folded;
      counters.warnings_last = f.warnings;
      if (f.warnings > counters.warnings_total) { counters.warnings_total = f.warnings; }
      if (api.cell_active !== true && counters.delivered === 0 && f.folded > f.warnings) {
         counters.delivered = 1;
         jslog('[aoc] V1185 DELIVERED #1 the error window lists a script error once: its native echo ("' + ECHO_TEXT + '" without a stack) is left out of the count');
      }
      if (api.cell_active !== true && counters.delivered_warning === 0 && f.warnings > 0) {
         counters.delivered_warning = 1;
         jslog('[aoc] V1259 DELIVERED #1 the error window leaves out a graphics driver\'s warning about a shader that compiled');
      }
      this._results = f.results;
      try { return api.original.apply(this, arguments); }
      finally { this._results = real; }
   }
   api.wrapper = wrapper;

   // ---- full-body guard (the v1149_viewguards form: normalized text, FNV-1a 32 + length) ----------------------------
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
   var EMBER_SUPERWRAPPERS = [{ fnv: '67af46d8', len: 196 }, { fnv: 'ee49ae14', len: 308 }];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         if (outer.length === EMBER_SUPERWRAPPERS[i].len && fnv1a(outer) === EMBER_SUPERWRAPPERS[i].fnv) { return true; }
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
      return body === null ? 'unreadable' : fnv1a(body) + '/' + body.length;
   }
   function pinned(fn) {
      var body = normBody(fn);
      if (body === null) { return false; }
      for (var i = 0; i < PINS.length; i++) {
         if (body.length === PINS[i].len && fnv1a(body) === PINS[i].fnv) { return true; }
      }
      return false;
   }
   api.signatureOf = signatureOf;

   // ---- install -----------------------------------------------------------------------------------------------------
   // V-1259's own row: one a page, whichever path writes it first
   var row2 = false;
   function log2(text) {
      if (row2) { return; }
      row2 = true;
      jslog(TAG2 + ' ' + text);
   }
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      if (state !== 'installed') { log2('SKIPPED (' + reason + ')'); }
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App[CLS];
      if (!C || typeof C.proto !== 'function') { return skip('App.' + CLS + ' is not an Ember class'); }
      var P = C.proto();
      var live = P[METHOD];
      if (live === wrapper) { return skip('already applied (the prototype carries this wrapper)', 'installed'); }
      if (!pinned(live)) { return skip(METHOD + ' body signature differs: read ' + signatureOf(live) + ', pinned ' + PINS[0].fnv + '/' + PINS[0].len + ' -- shipped method kept'); }
      var d = Object.getOwnPropertyDescriptor(P, METHOD);
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype ' + METHOD + ' slot is not a plain writable value'); }
      try {
         api.original = live;
         P[METHOD] = wrapper;
         if (C.proto()[METHOD] !== wrapper) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P[METHOD] === wrapper) { P[METHOD] = live; } } catch (e2) {}
         api.original = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      if (rules.echo) {
         jslog(TAG + ' INSTALLED (the error window lists a script error once: the native echo "' + ECHO_TEXT + '" without a stack is left out; '
            + METHOD + ' ' + signatureOf(live) + ' (' + (live.wrappedFunction ? 'ember-wrapped' : 'plain') + ') on the App.' + CLS
            + ' prototype; default on, kill switch ' + KEY + '=false)');
      }
      if (rules.warning) {
         log2('INSTALLED (the error window leaves out a graphics driver\'s warning about a shader that compiled; a shader error is listed as before; '
            + 'in v1185_fix\'s wrapper on ' + METHOD + '; default on, kill switch ' + KEY2 + '=false)');
      }
      return true;
   }
   api.install = install;

   // ---- gate: master, then the fix's own flag (default on: only false skips), fail-closed on a missing reply ---------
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
   function waitReady(tries) {
      if (window.App && App[CLS] && typeof App[CLS].proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('App.' + CLS + ' never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      ask('mods.aoc.patches_enabled', 1, function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         ask(KEY, 1, function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            ask(KEY2, 1, function (ok3, val2) {
               rules.echo = val !== false;
               rules.warning = ok3 && val2 !== false;
               if (!rules.warning) { log2('SKIPPED (' + (ok3 ? 'kill switch ' + KEY2 + '=false' : 'config reply missing -- fail-closed') + ')'); }
               if (!rules.echo) {
                  if (!rules.warning) { skip('kill switch ' + KEY + '=false'); return; }
                  jslog(TAG + ' SKIPPED (kill switch ' + KEY + '=false)');
               }
               waitReady(0);
            });
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9012833a */
