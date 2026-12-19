(window._aocUiEntries = window._aocUiEntries || []).push('v1625_deferred_property');
// V-1625 (gate mods.aoc.v1625_fix, default on, kill switch mods.aoc.v1625_fix=false; client page only, no save state).
// Ember 1.8.1 extends Function.prototype with property, observes, observesImmediately, observesBefore and on, as
// plain (enumerable) assignments (ember-1.8.1.js:29265-29400). jQuery 2.1.4's Callbacks.add takes every function it
// finds in its arguments and walks any other argument with a length through jQuery.each, which for an object that is
// not array-like is a for...in that also yields inherited enumerable properties (jquery-2.1.4.js:3120-3137). So an
// argument shaped like that, or a helper passed by mistake, puts one of Ember's helpers into a Deferred's list. When
// the list fires, Function.prototype.property runs with an object as `this`, Radiant's computed() answers undefined
// (ember-1.8.1.js:12850) and `ret.property` throws "Cannot read property 'property' of undefined"; jQuery's fire loop
// then stops, the rest of the list and every later done never run, and parts of the UI stay unloaded (a player's
// report 2026-12-18; the same five frames in a 2026-08-11 log and a 2020 Steam thread). The registrant is not known.
//
// Fix: jQuery.Callbacks hands out lists whose add takes exactly what jQuery's own add would take (the same jQuery.each
// walk, the same unique and memory handling by the original add) except these five helpers, which are never a
// callback. A call whose arguments are only other functions goes straight to the original add. Each time a helper is
// left out, its registration (the helper, how it was reached, the container's kind and the caller's stack, paths cut
// to the mod) is the receipt: up to three distinct ones per page as 'V1625 DELIVERED' rows, and through AOC's
// diagnostics for a player who said yes. No catch, no error hidden: any other error raises as before. Pinned to
// jQuery 2.1.4 and to Ember's helpers on Function.prototype. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1625_fix';
   var NAMES = ['property', 'observes', 'observesImmediately', 'observesBefore', 'on'];
   var MAX_ROWS = 3;
   var counters = { install_state: 'none', adds: 0, walked: 0, dropped: 0, registrations: 0, rows: 0, cell_registrations: 0 };
   var api = window._aocV1625 = { on: false, counters: counters, cell: false, last: null, helpers: [] };
   var seen = {};

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function skip(reason) {
      api.on = false;
      counters.install_state = 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
   }
   function isHelper(fn) {
      for (var i = 0; i < api.helpers.length; i++) { if (api.helpers[i] === fn) { return true; } }
      return false;
   }
   function helperName(fn) {
      for (var i = 0; i < NAMES.length; i++) { if (Function.prototype[NAMES[i]] === fn) { return NAMES[i]; } }
      return '?';
   }
   // the container a helper came through, without names of entities or paths: an Ember object's toString gives
   // '<App.SomeView:ember123>', kept as '<App.SomeView>'
   function kindOf(arg) {
      var k = Object.prototype.toString.call(arg).slice(8, -1);
      var s = '';
      try { s = String(arg); } catch (e) { s = ''; }
      var m = /^<([\w.$]+)(?::[^>]*)?>$/.exec(s);
      return m ? k + ' ' + '<' + m[1] + '>' : k;
   }
   // the caller's frames, this file's own left out, each cut to the part from the mod folder on
   function stackNow() {
      var raw = '';
      try { raw = String(new Error().stack || ''); } catch (e) { raw = ''; }
      var out = [];
      raw.split('\n').forEach(function (line) {
         line = line.replace(/^\s+/, '');
         if (!/^at /.test(line) || line.indexOf('v1625_deferred_property') >= 0) { return; }
         line = line.replace(/https?:\/\/radiant\//g, '').replace(/\(([A-Za-z]:)?[^()]*[\\\/](stonehearth[^\\\/]*|aoc|radiant)[\\\/]/g, '($2/');
         if (out.length < 8) { out.push(line.substring(0, 160)); }
      });
      return out;
   }
   function record(found) {
      var f = found[0];
      var stack = stackNow();
      var info = { fn: helperName(f.fn), via: f.depth === 0 ? 'direct' : 'nested', container: f.container, stack: stack };
      api.last = info;
      if (api.cell) { counters.cell_registrations++; } else { counters.registrations++; }
      var sig = info.fn + '|' + info.via + '|' + info.container + '|' + (stack[0] || '');
      if (seen[sig]) { return; }
      seen[sig] = true;
      if (counters.rows < MAX_ROWS) {
         counters.rows++;
         jslog('[aoc] V1625 DELIVERED #' + counters.rows + ' ' + (api.cell ? '(cell) ' : '') + 'left Ember\'s Function.prototype.' + info.fn
            + ' out of a jQuery callback list (' + info.via + ', through ' + info.container + '); stack=' + stack.join(' | '));
      }
      if (!api.cell) {
         try {
            var d = window._aocDiag;
            if (d && typeof d.note === 'function') {
               d.note('js', { summary: 'V-1625: Ember\'s Function.prototype.' + info.fn + ' registered as a jQuery callback (' + info.via
                  + ', through ' + info.container + ')', backtrace: stack.join('\n') });
            }
         } catch (e) {}
      }
   }
   // jQuery 2.1.4's add walk (jquery-2.1.4.js:3120-3137), with the helpers set apart
   function collect(args, flat, found, depth, container) {
      jQuery.each(args, function (_, arg) {
         var type = jQuery.type(arg);
         if (type === 'function') {
            if (isHelper(arg)) { found.push({ fn: arg, depth: depth, container: container }); } else { flat.push(arg); }
         } else if (arg && arg.length && type !== 'string') {
            counters.walked++;
            collect(arg, flat, found, depth + 1, depth === 0 ? kindOf(arg) : container);
         }
      });
   }
   function wrapAdd(add) {
      return function () {
         var args = arguments;
         counters.adds++;
         for (var i = 0; i < args.length; i++) {
            if (typeof args[i] !== 'function' || isHelper(args[i])) {
               var flat = [], found = [];
               collect(args, flat, found, 0, '-');
               if (!found.length) { return add.apply(this, args); }
               counters.dropped += found.length;
               record(found);
               return add.apply(this, flat);
            }
         }
         return add.apply(this, args);
      };
   }
   api.wrapAdd = wrapAdd;

   function install() {
      if (typeof jQuery === 'undefined' || typeof jQuery.Callbacks !== 'function' || typeof jQuery.each !== 'function' || typeof jQuery.type !== 'function') {
         skip('jQuery.Callbacks missing -- unexpected shape'); return;
      }
      var ver = jQuery.fn && jQuery.fn.jquery;
      if (ver !== '2.1.4') { skip('jQuery ' + ver + ', not the pinned 2.1.4'); return; }
      if (jQuery.Callbacks._aocV1625) { skip('already installed'); return; }
      var helpers = [];
      NAMES.forEach(function (n) {
         var f = Function.prototype[n];
         if (typeof f === 'function' && Object.prototype.propertyIsEnumerable.call(Function.prototype, n)) { helpers.push(f); }
      });
      if (typeof Function.prototype.property !== 'function' || helpers.length !== NAMES.length) {
         skip('Ember\'s prototype extensions on Function are not the expected five (' + helpers.length + ')'); return;
      }
      api.helpers = helpers;
      var orig = jQuery.Callbacks;
      var wrapped = function () {
         var self = orig.apply(this, arguments);
         if (self && typeof self.add === 'function') { self.add = wrapAdd(self.add); }
         return self;
      };
      wrapped._aocV1625 = true;
      wrapped._aocOrig = orig;
      jQuery.Callbacks = wrapped;
      api.on = true;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (jQuery callback lists leave Ember\'s five Function.prototype helpers out; kill switch mods.aoc.v1625_fix=false)');
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1625_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1625_fix=false'); return; }
            install();
         });
      });
   }
   api.gate = gate;
   gate();
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f63ea87e */
