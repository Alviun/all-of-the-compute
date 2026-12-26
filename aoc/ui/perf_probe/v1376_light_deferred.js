(window._aocUiEntries = window._aocUiEntries || []).push('v1376_light_deferred');
// V-1376 (Memory/lifecycle; kill switch mods.aoc.v1376_fix=false, default on; client UI only). radiant's trace layer
// gives every trace, every tracer and every expanded node its own jQuery Deferred: three jQuery.Callbacks of about forty
// closures each, about 6 KB per Deferred. In a town of 105 the 11 195 outermost of them held 72 MB of the UI's 318 MB
// (heap snapshot, 2026-11-26), and every trace update that re-expands an object makes new ones.
//
// Fix: a Deferred with jQuery 2.1.4's own algorithm (Callbacks :3066-3228 and Deferred :3233-3317, line for line: the
// fire loop, the stack of nested fires, memory, once, lock/disable, add during a fire, and the list left locked when a
// callback throws), with its state in fields and its methods shared, about 0.6 KB. jQuery's three internal callbacks
// of a done/fail list (set the state, disable the other list, lock progress) are markers at the same list positions.
// resolve/reject/notify stay closures, because stock calls them unbound (object.js forward_fn: f(o.data)).
// Used only inside the trace layer:
//  - radiant.trace: jQuery.Deferred is swapped for the stock call's synchronous duration only. That call makes the
//    tracer's Deferred (first trace of a uri) and the Trace's own, and runs no subscriber code (a new Deferred has no
//    callbacks); at most two Deferreds are made light per call, any further one is jQuery's.
//  - V-295's _expand_uri (v295_trace_teardown.js) uses make() for inner nodes only (a numeric level). The Deferred
//    traceUri hands to consumers (data_trace.js, $.when in object_tooltip, V-063's _top_deferred) stays jQuery's.
//  - stock _expand_object_properties / _expand_array_properties (trace.js:147-282) make their Deferred in their first
//    statement and hand it only to the expansion that called them; a one-shot swap, restored by the first Deferred
//    made, covers that statement alone. Each is wrapped only when its text starts with exactly that statement.
// Bounded receipt: one `V1376 DELIVERED #1` once 100 light Deferreds were made outside a cell. ES5 for Chromium 55.
(function () {
   var TAG = '[aoc] PATCH v1376_fix';
   var RECEIPT_AT = 100;
   // jQuery's internal callbacks of a done/fail list, in its order: set the state, disable the other list, lock progress
   var S_STATE = { m: 'state' }, S_OTHER = { m: 'other' }, S_LOCK = { m: 'lock' };
   var counters = { install_state: 'none', made: 0, windows: 0, light_in_window: 0, real_in_window: 0, expander_light: 0,
                    expanders: 0, delivered: 0 };
   var api = window._aocV1376 = { on: false, counters: counters, cell_active: false, make: null, Light: null, List: null };
   var realDeferred = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   // jQuery.Callbacks("once memory") or ("memory"), the parts a Deferred uses
   var EMPTY = Object.freeze([]), START = Object.freeze([S_STATE, S_OTHER, S_LOCK]);
   function List(owner, once, st) {
      this.d = owner;
      this.st = st;   // 'resolved' | 'rejected' for done/fail; undefined for progress
      this.list = st ? START : EMPTY;
      this.stack = !once && EMPTY;
      this.memory = undefined;
      this.fired = undefined;
      this.firing = undefined;
      this.firingStart = undefined;
      this.firingLength = undefined;
      this.firingIndex = undefined;
   }
   List.prototype.fire = function (data) {
      this.memory = data;   // options.memory && data: every Deferred list has memory
      this.fired = true;
      this.firingIndex = this.firingStart || 0;
      this.firingStart = 0;
      this.firingLength = this.list.length;
      this.firing = true;
      for (; this.list && this.firingIndex < this.firingLength; this.firingIndex++) {
         var fn = this.list[this.firingIndex];
         if (fn === S_STATE) {
            this.d._state = this.st;
         } else if (fn === S_OTHER) {
            (this.st === 'resolved' ? this.d._f : this.d._d).disable();
         } else if (fn === S_LOCK) {
            this.d._p.lock();
         } else {
            fn.apply(data[0], data[1]);   // no try/finally, as jQuery: a throw leaves the list firing
         }
      }
      this.firing = false;
      if (this.list) {
         if (this.stack) {
            if (this.stack.length) {
               this.fire(this.stack.shift());
            }
         } else if (this.memory) {
            this.list = EMPTY;
         } else {
            this.disable();
         }
      }
   };
   List.prototype.push = function (args) {
      var self = this;
      jQuery.each(args, function (_, arg) {
         var type = jQuery.type(arg);
         if (type === 'function') {
            if (self.list === START) {
               self.list = [S_STATE, S_OTHER, S_LOCK, arg];
            } else if (self.list === EMPTY) {
               self.list = [arg];
            } else {
               self.list.push(arg);
            }
         } else if (arg && arg.length && type !== 'string') {
            self.push(arg);
         }
      });
   };
   // add(...): args is the caller's arguments object
   List.prototype.add = function (args) {
      if (this.list) {
         var start = this.list.length;
         this.push(args);
         if (this.firing) {
            this.firingLength = this.list.length;
         } else if (this.memory) {
            this.firingStart = start;
            this.fire(this.memory);
         }
      }
   };
   List.prototype.disable = function () {
      this.list = this.stack = this.memory = undefined;
   };
   List.prototype.lock = function () {
      this.stack = undefined;
      if (!this.memory) {
         this.disable();
      }
   };
   List.prototype.fireWith = function (context, args) {
      if (this.list && (!this.fired || this.stack)) {
         args = args || [];
         args = [context, args.slice ? args.slice() : args];
         if (this.firing) {
            if (this.stack === EMPTY) { this.stack = []; }
            this.stack.push(args);
         } else {
            this.fire(args);
         }
      }
   };

   function LightPromise(d) { this._dd = d; }
   LightPromise.prototype.state = function () { return this._dd._state; };
   LightPromise.prototype.done = function () { this._dd._d.add(arguments); return this; };
   LightPromise.prototype.fail = function () { this._dd._f.add(arguments); return this; };
   LightPromise.prototype.progress = function () { this._dd._p.add(arguments); return this; };
   LightPromise.prototype.always = function () { var d = this._dd; d._d.add([arguments]); d._f.add([arguments]); return this; };
   LightPromise.prototype.then = function () { return Light.prototype.then.apply(this._dd, arguments); };
   LightPromise.prototype.pipe = LightPromise.prototype.then;
   LightPromise.prototype.promise = function (obj) { return this._dd.promise(obj); };

   function Light() {
      var d = this;
      this._state = 'pending';
      this._d = new List(this, true, 'resolved');
      this._f = new List(this, true, 'rejected');
      this._p = new List(this, false);
      this._pr = null;
      this.resolve = function () { d._d.fireWith(this === d ? d.promise() : this, arguments); return this; };
      this.reject = function () { d._f.fireWith(this === d ? d.promise() : this, arguments); return this; };
      this.notify = function () { d._p.fireWith(this === d ? d.promise() : this, arguments); return this; };
   }
   Light.prototype.state = function () { return this._state; };
   Light.prototype.done = function () { this._d.add(arguments); return this; };
   Light.prototype.fail = function () { this._f.add(arguments); return this; };
   Light.prototype.progress = function () { this._p.add(arguments); return this; };
   // jQuery: deferred.done( arguments ).fail( arguments )
   Light.prototype.always = function () { this._d.add([arguments]); this._f.add([arguments]); return this; };
   Light.prototype.resolveWith = function (c, a) { this._d.fireWith(c, a); return this; };
   Light.prototype.rejectWith = function (c, a) { this._f.fireWith(c, a); return this; };
   Light.prototype.notifyWith = function (c, a) { this._p.fireWith(c, a); return this; };
   Light.prototype.promise = function (obj) {
      var d = this;
      var p = this._pr || (this._pr = new LightPromise(this));
      if (obj == null) { return p; }
      // jQuery.extend( obj, promise ): the promise's methods on obj, each returning obj where jQuery's returns this
      obj.state = function () { return d._state; };
      obj.always = function () { d._d.add([arguments]); d._f.add([arguments]); return this; };
      obj.then = function () { return Light.prototype.then.apply(d, arguments); };
      obj.promise = function (o) { return d.promise(o); };
      obj.pipe = obj.then;
      obj.done = function () { d._d.add(arguments); return this; };
      obj.fail = function () { d._f.add(arguments); return this; };
      obj.progress = function () { d._p.add(arguments); return this; };
      return obj;
   };
   // jQuery 2.1.4 promise.then (:3249-3269); the new Deferred is jQuery's own
   var TUPLES = [['resolve', 'done'], ['reject', 'fail'], ['notify', 'progress']];
   Light.prototype.then = function () {
      var fns = arguments, d = this, promise = this.promise();
      return (realDeferred || jQuery.Deferred)(function (newDefer) {
         jQuery.each(TUPLES, function (i, tuple) {
            var fn = jQuery.isFunction(fns[i]) && fns[i];
            d[tuple[1]](function () {
               var returned = fn && fn.apply(this, arguments);
               if (returned && jQuery.isFunction(returned.promise)) {
                  returned.promise()
                     .done(newDefer.resolve)
                     .fail(newDefer.reject)
                     .progress(newDefer.notify);
               } else {
                  newDefer[tuple[0] + 'With'](this === promise ? newDefer.promise() : this, fn ? [returned] : arguments);
               }
            });
         });
         fns = null;
      }).promise();
   };
   Light.prototype.pipe = Light.prototype.then;

   function make(func) {
      var d = new Light();
      counters.made++;
      if (counters.made >= RECEIPT_AT && counters.delivered === 0 && api.cell_active !== true) {
         counters.delivered = 1;
         jslog('[aoc] V1376 DELIVERED #1 ' + RECEIPT_AT + ' trace Deferreds were made light (about 0.6 instead of 6 KB each)');
      }
      if (func) { func.call(d, d); }
      return d;
   }
   api.make = make;
   api.Light = Light;
   api.List = List;

   // radiant.trace: light Deferreds for the stock call's own duration, at most two per call
   var left = 0;
   function windowFactory(func) {
      if (left > 0) {
         left--;
         counters.light_in_window++;
         return make(func);
      }
      counters.real_in_window++;
      return realDeferred.apply(jQuery, arguments);
   }
   // the stock expanders' first statement (whitespace folded); any other text is left alone
   var EXPANDERS = {
      _expand_object_properties: 'function (obj, properties, level) { var deferred = $.Deferred();',
      _expand_array_properties: 'function (arr, properties, level) { var deferred = $.Deferred();'
   };
   function expanderWrap(orig) {
      var w = function () {
         if (!api.on) { return orig.apply(this, arguments); }
         var prev = jQuery.Deferred;
         var shot = function (func) {
            jQuery.Deferred = prev;
            counters.expander_light++;
            return make(func);
         };
         jQuery.Deferred = shot;
         try {
            return orig.apply(this, arguments);
         } finally {
            if (jQuery.Deferred === shot) { jQuery.Deferred = prev; }
         }
      };
      w._aocV1376 = true;
      w._aocV1376Stock = orig;
      return w;
   }
   // returns the names it wrapped
   function wrapExpanders() {
      var proto = window.RadiantTrace && RadiantTrace.prototype;
      var done = [];
      if (!proto) { return done; }
      for (var name in EXPANDERS) {
         if (!EXPANDERS.hasOwnProperty(name)) { continue; }
         var orig = proto[name];
         if (typeof orig !== 'function' || orig._aocV1376) { continue; }
         if (String(orig).replace(/\s+/g, ' ').indexOf(EXPANDERS[name]) !== 0) {
            jslog(TAG + ' ' + name + ' left alone (its text differs from stock)');
            continue;
         }
         proto[name] = expanderWrap(orig);
         done.push(name);
      }
      counters.expanders = done.length;
      return done;
   }
   api.wrapExpanders = wrapExpanders;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      if (!window.jQuery || typeof jQuery.Deferred !== 'function' || typeof jQuery.each !== 'function' || typeof jQuery.type !== 'function') {
         return skip('jQuery Deferred missing');
      }
      if (!window.radiant || typeof radiant.trace !== 'function') { return skip('radiant.trace missing'); }
      var stockTrace = radiant.trace;
      if (stockTrace._aocV1376) { return skip('radiant.trace already wrapped', 'installed'); }
      realDeferred = jQuery.Deferred;
      try {
         var wrapped = function () {
            if (!api.on) { return stockTrace.apply(this, arguments); }
            var prev = jQuery.Deferred, prevLeft = left;
            jQuery.Deferred = windowFactory;
            left = 2;
            counters.windows++;
            try {
               return stockTrace.apply(this, arguments);
            } finally {
               jQuery.Deferred = prev;
               left = prevLeft;
            }
         };
         wrapped._aocV1376 = true;
         wrapped._aocV1376Stock = stockTrace;
         radiant.trace = wrapped;
      } catch (e) {
         return skip('install fault: ' + errText(e), 'faulted');
      }
      var wrappedExp = [];
      try { wrappedExp = wrapExpanders(); } catch (e2) { jslog(TAG + ' expanders not wrapped: ' + errText(e2)); }
      api.on = true;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (trace Deferreds with jQuery 2.1.4\'s algorithm and shared methods: radiant.trace, V-295\'s inner '
         + 'nodes and ' + wrappedExp.length + ' of 2 stock expanders; default on, kill switch mods.aoc.v1376_fix=false)');
      return true;
   }
   api.install = install;

   // gate: master, then the fix flag (default ON: only false skips), fail-closed on a missing reply
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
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
         query('mods.aoc.v1376_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1376_fix=false'); return; }
            try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 10fc8fe8 */
