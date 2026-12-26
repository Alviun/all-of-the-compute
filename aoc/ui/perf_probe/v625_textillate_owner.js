(window._aocUiEntries = window._aocUiEntries || []).push('v625_textillate_owner');
// V-625 (P13, blue contract G913): the stock jquery.textillate.js owns none of the work a start leaves behind.
// stopAllAnimations (:247-258) clears the pending token timeouts and calls the completion callback with true, but the
// animationend handlers of tokens already animating (:59-62), both initial-delay timeouts (:135-137, :214-237) and the
// min-display continuation (:229) survive, so a late CSS end can complete the cancelled run a second time. ACE's story
// view stops the CURRENT voice in that callback (select_game_story.js :147-152): skip A, start B, A's late end stops
// B's narration, re-shows the kingdom picker and nulls _currentTextillate.
//
// Fix (gate mods.aoc.v625_fix, default on since its fix/control cells of 2026-11-19, kill switch false; client-local,
// no server body, no save state):
//   * A private copy of the plugin (helpers verbatim, Textillate/animate/animateTokens/entry transformed). Every start
//     owns one generation: the captured completion callback, the init and start delays, token and min-display timers
//     (one later() owner) and exact end-handler records (one handler reference for all five vendor end names, one
//     done bit). in/out bind a phase; a timer callback drops its own record before it checks liveness; every
//     begin/end event and options callback is followed by another liveness check (reentrant cancel/start).
//   * Retire marks the generation terminal FIRST, then clears its timers and removes only its own handlers (and their
//     animated classes). Normal completion calls back with no argument, cancel exactly once with true, a view's death
//     is silent. A release that throws keeps its record in a retired ledger; a retry never completes again and never
//     touches a newer generation. The first error is rethrown or reported; nothing is called released that was not.
//   * Only two first-party creation calls are routed: ACE SelectGameStory._startTextillate and
//     DialogTreeBulletinDialog._animateText run as body replicas whose only change is `el.textillate(o)` ->
//     `ownedFor(self).call(el, o)`. The instance sits under the standard data('textillate') key, so the stock string
//     dispatch (`.textillate('stopAllAnimations')`) reaches it. Global $.fn.textillate and its defaults are untouched;
//     every other plugin user keeps the stock plugin.
//   * Each creator view keeps a ledger of its instances and an OWN willDestroyElement slot (the V-683 form) that
//     retires them silently and then delegates the existing chain exactly once. destroy itself is not wrapped, so
//     V-459's exact document-handler cleanup and ACE's trace teardown run untouched whichever module installs first.
//     A dead view (isDestroying/isDestroyed) gets no new animation work. A view that already carries a stock instance
//     (created before install, or foreign) stays wholly on ACE's bodies for its lifetime.
// Pins (normalized FNV-1a 32 + length; Ember 1.8.1 superWrapper in both builds): jQuery 2.1.4 on/off, the plugin
// entry and its defaults ABI, lettering, a detached probe instance's eight methods, the four story and three dialog
// methods, and the known destroy/didInsertElement/willDestroyElement compositions (ACE, or V-459's wrapper). Drift:
// SKIPPED, stock kept. The probe is one stock instance on a detached span (autoStart false), removed at once.
// Bounded receipt: one `V625 DELIVERED #1` row the first time a real (non-cell) cancel retires a run whose remaining
// tokens are all in flight (none pending) -- exactly the run the shipped plugin would have completed again on the late
// animationend. Cell traffic (window._aocV625.cell_active, or an own _aocV625Cell === true on the creator view) is
// booked as cell_stale and never emits it.
// ES5, except ACE's own arrow function inside the _animateText replica (it ships in the same CEF page).
(function () {
   var TAG = '[aoc] PATCH v625_fix';
   var SLOT = '_aocV625';              // own, non-enumerable: an owned instance's generation state
   var LEDGER = '_aocV625Ledger';      // own, non-enumerable: a creator view's ledger (or its sticky stock marker)
   var MARK = '_aocV625Slot';          // own: the view carries this module's willDestroyElement slot
   var CELL_MARK = '_aocV625Cell';     // own === true on a cell-made view: its traffic is cell traffic
   var NAMES = 'webkitAnimationEnd mozAnimationEnd MSAnimationEnd oanimationend animationend';
   var TOKEN = {};
   var MAX_FAULT_ROWS = 5;
   var counters = { install_state: 'none', installed: 0, story_calls: 0, story_owned: 0, dialog_calls: 0, dialog_owned: 0,
                    stock_args: 0, stock_class: 0, stock_data: 0, stock_view: 0, stock_ledger: 0, dead_blocked: 0,
                    views_owned: 0, views_stock: 0, created: 0, cell_created: 0, cancels: 0, completes: 0, silenced: 0,
                    cancelled_init: 0, cancelled_start: 0, cancelled_token: 0, cancelled_display: 0, late_ignored: 0,
                    stale_prevented: 0, cell_stale: 0, release_faults: 0, debts: 0, debts_retired: 0, delivered: 0,
                    cancel_ignored: 0 };
   var DEBTS = [];
   var api = window._aocV625 = { counters: counters, debts: DEBTS, cell_active: false, pins: null, install: null,
                                 inspect: null, isOwned: null, cell: null };
   var armed = false;
   var faultRows = 0;
   var FACTORY = null, STORY_CLS = null, DIALOG_CLS = null, STORY_ORIG = null, DIALOG_ORIG = null;
   var CELL_LEDGER = null;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function hasKeys(o) { for (var k in o) { if (hasOwn(o, k)) { return true; } } return false; }
   function dead(view) { return !view || !!view.isDestroying || !!view.isDestroyed; }
   function fault(where, e) {
      counters.release_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' release fault at ' + where + ' (kept as owned debt for retry): ' + errText(e)); }
   }

   // ---- full-body guard (the v684/v677 form: normalized text, FNV-1a 32 + length) --------------------------------------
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
   function matches(pin, fn) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function matchesAny(pins, fn) {
      for (var i = 0; i < pins.length; i++) { if (matches(pins[i], fn)) { return pins[i]; } }
      return null;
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
   function lands(fn, own) { return fn === own || (!!fn && fn.wrappedFunction === own && isEmberSuperWrapper(fn)); }

   // jquery.textillate.js 9E37D8C105FBD59F8758AC12D509CF4853D01CC415486D97C45BE93534A51D99, jquery.lettering.js,
   // jquery-2.1.4.min.js, ember-1.8.1.min.js, ACE select_game_story.js D174B778..., ACE dialog_tree_bulletin_dialog.js
   // 629A469D..., ACE view.js / base_bulletin_dialog.js and V-459 9A93D3D5...; tools/tests/v625_textillate_owner.test.js
   // recomputes every pin from the live objects of that composition.
   var PINS = {
      jqOn: { fnv: '53d2d72a', len: 428 },
      jqOff: { fnv: '1b688bc4', len: 364 },
      plugin: { fnv: '12ca5832', len: 443 },              // $.fn.textillate :264-278
      lettering: { fnv: 'c5635b1f', len: 376 },           // $.fn.lettering
      inst_init: { fnv: '62e72083', len: 627 },           // Textillate base.init :111-138
      inst_setOptions: { fnv: '32a8f0f5', len: 45 },
      inst_triggerEvent: { fnv: '1cf3c588', len: 87 },
      inst_in: { fnv: '29837aae', len: 1238 },
      inst_out: { fnv: 'dbc171a2', len: 534 },
      inst_start: { fnv: '9ff9add2', len: 499 },
      inst_stop: { fnv: '78ece09a', len: 95 },
      inst_stopAllAnimations: { fnv: 'be3a1c1b', len: 375 },
      storyStart: { fnv: 'd87a3ccd', len: 286 },          // _startTextillate :224-239
      storyCancel: { fnv: '498cb3dd', len: 121 },         // _cancelCurrentTextillate :241-246
      storyExists: { fnv: 'dd386c1b', len: 181 },         // _onTextillateAlreadyExists :248-252
      storyGoto: { fnv: '8cae07c5', len: 3193 },           // goToStoryStep :130-222 (the callbacks)
      storyDestroyAce: { fnv: 'b7c4ae6d', len: 281 },     // destroy :426-440
      storyDestroyV459: { fnv: '9443e693', len: 667 },    // V-459's destroy wrapper
      storyInsertAce: { fnv: 'ff772264', len: 567 },      // didInsertElement :103-128
      storyInsertV459: { fnv: '577d8f30', len: 718 },     // V-459's didInsertElement wrapper
      viewWde: { fnv: '6b04fcac', len: 37 },             // ACE App.View.willDestroyElement (the story inherits it)
      viewDestroy: { fnv: '61a33e1d', len: 644 },         // ACE App.View.destroy
      dialogAnimate: { fnv: '0c0eec22', len: 750 },       // _animateText :33-56
      dialogStop: { fnv: '682a65e7', len: 267 },          // _stopTextAnimation :58-66
      dialogMessage: { fnv: '6b06376a', len: 123 },       // _onMessageChanged :10-15
      dialogDestroy: { fnv: '58b85627', len: 99 },       // ACE base_bulletin_dialog destroy :50-55
      dialogWde: { fnv: 'a9173263', len: 395 },           // ACE base_bulletin_dialog willDestroyElement :138-151
      emberViewDestroy: { fnv: '1fd463e8', len: 128 },    // Ember.View destroy (reaches renderer.remove synchronously)
      emberViewTrigger: { fnv: '5c343e03', len: 180 }     // Ember.View trigger (calls the own willDestroyElement slot)
   };
   var INST_METHODS = ['init', 'setOptions', 'triggerEvent', 'in', 'out', 'start', 'stop', 'stopAllAnimations'];
   var INST_KEYS = '$current,$texts,in,init,options,out,setOptions,start,stop,stopAllAnimations,timeoutRun,triggerEvent';

   // ---- the private plugin -------------------------------------------------------------------------------------------
   // Built once at install with the page's jQuery. The helpers between the VERBATIM markers are the pinned file's text;
   // everything else is the file's code with the ownership statements added.
   function makeFactory($) {
      'use strict';
      /*V625:VERBATIM:BEGIN*/
  function isInEffect (effect) {
    return /In/.test(effect) || $.inArray(effect, $.fn.textillate.defaults.inEffects) >= 0;
  };

  function isOutEffect (effect) {
    return /Out/.test(effect) || $.inArray(effect, $.fn.textillate.defaults.outEffects) >= 0;
  };


  function stringToBoolean(str) {
    if (str !== "true" && str !== "false") return str;
    return (str === "true");
  };

  // custom get data api method
  function getData (node) {
    var attrs = node.attributes || []
      , data = {};

    if (!attrs.length) return data;

    $.each(attrs, function (i, attr) {
      var nodeName = attr.nodeName.replace(/delayscale/, 'delayScale');
      if (/^data-in-*/.test(nodeName)) {
        data.in = data.in || {};
        data.in[nodeName.replace(/data-in-/, '')] = stringToBoolean(attr.nodeValue);
      } else if (/^data-out-*/.test(nodeName)) {
        data.out = data.out || {};
        data.out[nodeName.replace(/data-out-/, '')] =stringToBoolean(attr.nodeValue);
      } else if (/^data-*/.test(nodeName)) {
        data[nodeName.replace(/data-/, '')] = stringToBoolean(attr.nodeValue);
      }
    })

    return data;
  }

  function shuffle (o) {
      for (var j, x, i = o.length; i; j = parseInt(Math.random() * i), x = o[--i], o[i] = o[j], o[j] = x);
      return o;
  }
      /*V625:VERBATIM:END*/

      // stock animate :54-63. One record per token: the same handler reference for all five vendor end names and a
      // done bit; it removes exactly itself, so a duplicate vendor end or a late end after retire is inert.
      function animate ($t, effect, cb, phase) {
         if (!phase.live()) { return; }
         $t.addClass('animated ' + effect)
           .css('visibility', 'visible')
           .show();

         var g = phase.g;
         var rec = { node: $t, effect: effect, phase: phase, done: false, fn: null };
         rec.fn = function () {
            if (rec.done) { counters.late_ignored++; return; }
            rec.done = true;
            var current = phase.live();
            $t.off(NAMES, rec.fn);
            var at = g.handlers.indexOf(rec);
            if (at >= 0) { g.handlers.splice(at, 1); }
            if (!current) { counters.late_ignored++; return; }
            $t.removeClass('animated ' + effect);
            cb && cb();
         };
         g.handlers.push(rec);
         $t.on(NAMES, rec.fn);
      }

      // stock animateTokens :65-105; the token timers belong to the phase's generation, complete() is phase-bound
      function animateTokens ($tokens, options, cb, animationTimeouts, phase) {
         var count = $tokens.length;

         if (!phase.live()) { return; }
         if (!count) {
            cb && cb();
            return;
         }

         if (options.shuffle) $tokens = shuffle($tokens);
         if (options.reverse) $tokens = $tokens.toArray().reverse();

         phase.left = count;
         $.each($tokens, function (i, t) {
            if (!phase.live()) { return; }
            var $token = $(t);

            function complete () {
               if (!phase.live()) { return; }
               if (isInEffect(options.effect)) {
                  $token.css('visibility', 'visible');
               } else if (isOutEffect(options.effect)) {
                  $token.css('visibility', 'hidden');
               }
               count -= 1;
               phase.left = count;
               if (!count && cb) cb();
            }

            var delay = options.sync ? options.delay : options.delay * i * options.delayScale;

            if ($token.text()) {
               var timeout = phase.later(function () {
                  delete animationTimeouts[timeout];
                  animate($token, options.effect, complete, phase);
               }, delay);
               if (timeout !== null && animationTimeouts) {
                  animationTimeouts[timeout] = timeout;
               }
            } else {
               complete();
            }
         });
      }

      // stock Textillate :107-262 with one generation per start
      var Textillate = function (element, options, ledger) {
         var base = this
           , $element = $(element);
         var st = { token: TOKEN, gen: null, retired: [], seq: 0, ledger: ledger || null, element: element };
         Object.defineProperty(base, SLOT, { value: st, enumerable: false, configurable: true, writable: false });

         function live(g) { return !!g && !g.terminal && st.gen === g; }
         // One owner for every timer of a generation: the callback drops its own record, then checks liveness.
         function later(g, kind, phaseId, fn, ms) {
            if (!live(g)) { return null; }
            var id = setTimeout(function () {
               delete g.timers[id];
               if (live(g)) { fn(); }
            }, ms);
            g.timers[id] = { id: id, kind: kind, phase: phaseId };
            return id;
         }
         function phaseFor(g) {
            var id = ++g.phase;
            var p = { id: id, g: g, left: 0,
                      live: function () { return live(g) && g.phase === id; },
                      later: function (fn, ms) { return later(g, 'token', id, fn, ms); } };
            g.cur = p;
            return p;
         }
         // A new generation captures the options callback; the previous one is retired silently (a release fault is
         // kept in its record and rethrown by the public start after the new generation is armed).
         function fresh() {
            var old = st.gen;
            var g = { id: ++st.seq, terminal: false, timers: {}, handlers: [], phase: 0, cur: null,
                      callback: base.options && base.options.callback, error: null };
            st.gen = g;
            if (old) {
               try { retire(old, 'silent'); }
               catch (e) { g.error = e; }
            }
            return g;
         }
         // The tail the shipped plugin would complete again: the current phase has started every token (no token
         // timer pending) and the tokens it still waits for are all animating.
         function staleTail(g) {
            var p = g.cur, k, flight = 0;
            if (!p || g.phase !== p.id || p.left <= 0) { return 0; }
            for (k in g.timers) {
               if (hasOwn(g.timers, k) && g.timers[k].kind === 'token' && g.timers[k].phase === p.id) { return 0; }
            }
            for (var i = 0; i < g.handlers.length; i++) {
               if (!g.handlers[i].done && g.handlers[i].phase === p) { flight++; }
            }
            return (flight > 0 && flight === p.left) ? flight : 0;
         }
         // Terminal first; then every timer and end handler of this generation is released, a failing release keeps
         // its record (and the generation in st.retired). Only the first retire completes: cancel calls back with
         // true, complete without an argument, silent never. The first release error is rethrown afterwards.
         function retire(g, mode) {
            if (!g) { return; }
            var first = !g.terminal, error = null, tail = 0, k;
            if (first && mode === 'cancel') { tail = staleTail(g); }
            g.terminal = true;
            for (k in g.timers) {
               if (hasOwn(g.timers, k)) {
                  var t = g.timers[k];
                  try {
                     clearTimeout(t.id);
                     delete g.timers[k];
                     if (first && mode === 'cancel') { counters['cancelled_' + t.kind]++; }
                  } catch (e) { error = error || e; }
               }
            }
            var kept = [];
            for (var i = 0; i < g.handlers.length; i++) {
               var h = g.handlers[i];
               h.done = true;
               try {
                  h.node.off(NAMES, h.fn);
                  h.node.removeClass('animated ' + h.effect);
               } catch (e2) { kept.push(h); error = error || e2; }
            }
            g.handlers = kept;
            var debt = kept.length > 0 || hasKeys(g.timers), at = st.retired.indexOf(g);
            if (debt && at < 0) { st.retired.push(g); }
            else if (!debt && at >= 0) { st.retired.splice(at, 1); }
            if (first && mode !== 'silent') {
               if (mode === 'cancel') {
                  // stock stopAllAnimations :248-257
                  if (base.animationTimeouts && hasKeys(base.animationTimeouts)) { base.animationTimeouts = null; }
                  var $tokens = base.$current.find('[class^="' + base.options.type + '"]');
                  $tokens.css('visibility', 'visible');
                  counters.cancels++;
                  if (tail > 0) { bookStale(st, g, tail); }
                  if (g.callback) { g.callback(true); } // true for cancelled
               } else {
                  // stock run :223-225
                  counters.completes++;
                  if (g.callback) { g.callback(); }
               }
               if (st.gen === g) { base.triggerEvent('end'); }
            }
            if (error) { throw error; }
         }
         function forget(id) {
            var list = st.retired.slice();
            if (st.gen) { list.push(st.gen); }
            for (var i = 0; i < list.length; i++) {
               var g = list[i];
               for (var k in g.timers) {
                  if (hasOwn(g.timers, k) && g.timers[k].id === id) {
                     delete g.timers[k];
                     if (g.terminal && !g.handlers.length && !hasKeys(g.timers)) {
                        var at = st.retired.indexOf(g);
                        if (at >= 0) { st.retired.splice(at, 1); }
                     }
                     return;
                  }
               }
            }
         }
         // view death: the current generation and every retired one, silently; the first error after all of them
         st.destroy = function () {
            var error = null, list = st.retired.slice();
            if (st.gen && list.indexOf(st.gen) < 0) { list.push(st.gen); }
            for (var i = 0; i < list.length; i++) {
               try { retire(list[i], 'silent'); } catch (e) { error = error || e; }
            }
            if (error) { throw error; }
         };
         // retry of retired generations only: a live generation is never touched, nothing completes again
         st.retry = function () {
            var error = null, list = st.retired.slice();
            for (var i = 0; i < list.length; i++) {
               if (!list[i].terminal) { continue; }
               try { retire(list[i], 'silent'); } catch (e) { error = error || e; }
            }
            if (error) { throw error; }
            return st.retired.length;
         };
         st.inspect = function () {
            var g = st.gen, timers = 0, handlers = 0, k;
            if (g) {
               for (k in g.timers) { if (hasOwn(g.timers, k)) { timers++; } }
               for (var i = 0; i < g.handlers.length; i++) { if (!g.handlers[i].done) { handlers++; } }
            }
            return { gen: g ? g.id : 0, live: live(g) ? 1 : 0, timers: timers, handlers: handlers,
                     left: (g && g.cur) ? g.cur.left : 0, retired: st.retired.length };
         };

         base.init = function () {
            base.$texts = $element.find(options.selector);

            if (!base.$texts.length) {
               base.$texts = $('<ul class="texts"><li>' + $element.html() + '</li></ul>');
               $element.html(base.$texts);
            }

            base.$texts.hide();

            base.$current = $('<span>')
               .html(base.$texts.find(':first-child').html())
               .prependTo($element);

            if (isInEffect(options.in.effect)) {
               base.$current.css('visibility', 'hidden');
            } else if (isOutEffect(options.out.effect)) {
               base.$current.css('visibility', 'visible');
            }

            base.setOptions(options);

            base.timeoutRun = null;

            var g = fresh();
            later(g, 'init', 0, function () {
               base.options.autoStart && base.start(undefined, g);
            }, base.options.initialDelay);
         };

         base.setOptions = function (options) {
            base.options = options;
         };

         base.triggerEvent = function (name) {
            var e = $.Event(name + '.tlt');
            $element.trigger(e, base);
            return e;
         };

         base.in = function (index, cb, g) {
            g = g || st.gen;
            if (!live(g)) { return; }
            var phase = phaseFor(g);
            index = index || 0;

            var $elem = base.$texts.find(':nth-child(' + ((index||0) + 1) + ')')
              , options = $.extend(true, {}, base.options, $elem.length ? getData($elem[0]) : {})
              , $tokens;

            $elem.addClass('current');

            base.triggerEvent('inAnimationBegin');
            if (!phase.live()) { return; }

            base.$current
               .html($elem.html())
               .lettering('words');

            // split words to individual characters if token type is set to 'char'
            if (base.options.type == "char") {
               base.$current.find('[class^="word"]')
                  .css({
                     'display': 'inline-block',
                     // fix for poor ios performance
                     '-webkit-transform': 'translate3d(0,0,0)',
                     '-moz-transform': 'translate3d(0,0,0)',
                     '-o-transform': 'translate3d(0,0,0)',
                     'transform': 'translate3d(0,0,0)'
                  })
                  .each(function () { $(this).lettering() });
            }

            $tokens = base.$current
               .find('[class^="' + base.options.type + '"]')
               .css('display', 'inline-block');

            if (isInEffect(options.in.effect)) {
               $tokens.css('visibility', 'hidden');
            } else if (isOutEffect(options.in.effect)) {
               $tokens.css('visibility', 'visible');
            }

            base.currentIndex = index;
            base.animationTimeouts = {};
            animateTokens($tokens, options.in, function () {
               if (!phase.live()) { return; }
               base.triggerEvent('inAnimationEnd');
               if (!phase.live()) { return; }
               if (options.in.callback) options.in.callback();
               if (phase.live() && cb) cb(base);
            }, base.animationTimeouts, phase);
         };

         base.out = function (cb, g) {
            g = g || st.gen;
            if (!live(g)) { return; }
            var phase = phaseFor(g);
            var $elem = base.$texts.find(':nth-child(' + ((base.currentIndex||0) + 1) + ')')
              , $tokens = base.$current.find('[class^="' + base.options.type + '"]')
              , options = $.extend(true, {}, base.options, $elem.length ? getData($elem[0]) : {})

            base.triggerEvent('outAnimationBegin');
            if (!phase.live()) { return; }
            base.animationTimeouts = {};
            animateTokens($tokens, options.out, function () {
               if (!phase.live()) { return; }
               $elem.removeClass('current');
               base.triggerEvent('outAnimationEnd');
               if (!phase.live()) { return; }
               if (options.out.callback) options.out.callback();
               if (phase.live() && cb) cb(base);
            }, base.animationTimeouts, phase);
         };

         base.start = function (index, g) {
            g = g || fresh();
            if (!live(g)) { return; }
            later(g, 'start', 0, function () {
               base.triggerEvent('start');
               if (!live(g)) { return; }

               (function run (index) {
                  if (!live(g)) { return; }
                  base.in(index, function () {
                     if (!live(g)) { return; }
                     var length = base.$texts.children().length;

                     index += 1;

                     if (!base.options.loop && index >= length) {
                        retire(g, 'complete');
                     } else {
                        index = index % length;

                        base.timeoutRun = later(g, 'display', 0, function () {
                           base.out(function () {
                              if (live(g)) { run(index); }
                           }, g);
                        }, base.options.minDisplayTime);
                     }
                  }, g);
               }(index || 0));
            }, base.options.initialDelay);
            if (g.error) { var e = g.error; g.error = null; throw e; }
         };

         // stock pause semantics; a cleared min-display timer also leaves its owner's ledger
         base.stop = function () {
            if (base.timeoutRun) {
               clearInterval(base.timeoutRun);
               forget(base.timeoutRun);
               base.timeoutRun = null;
            }
         };

         // stock stopAllAnimations acts only once a phase has set animationTimeouts (:248); before the first in() -- the
         // init and start delays, an inAnimationBegin listener -- it is a no-op and the run goes on to show its text.
         // Cancelling there would complete the story step with its text never shown (ACE cancels on every click/keyup,
         // select_game_story.js:115-121). The generation stays live; its timers stay owned for destroy and restart.
         base.stopAllAnimations = function() {
            if (!base.animationTimeouts) { counters.cancel_ignored++; return; }
            retire(st.gen, 'cancel');
         };

         base.init();
      };

      // stock $.fn.textillate :264-278 as a private function; ledger is the creator's record
      function ownedTextillate (settings, args, ledger) {
         return this.each(function () {
            var $this = $(this)
              , data = $this.data('textillate')
              , options = $.extend(true, {}, $.fn.textillate.defaults, getData(this), typeof settings == 'object' && settings);

            if (!data) {
               $this.data('textillate', (data = new Textillate(this, options, ledger)));
               enroll(ledger, data);
            } else if (typeof settings == 'string') {
               data[settings].apply(data, [].concat(args));
            } else {
               data.setOptions.call(data, options);
            }
         });
      }

      return { owned: ownedTextillate, Textillate: Textillate };
   }

   // ---- ownership records ----------------------------------------------------------------------------------------------
   function stateOf(inst) {
      if (!inst || typeof inst !== 'object') { return null; }
      var d = Object.getOwnPropertyDescriptor(inst, SLOT);
      return (d && hasOwn(d, 'value') && d.value && d.value.token === TOKEN) ? d.value : null;
   }
   function isOwned(inst) { return !!stateOf(inst); }
   function isCellView(view) {
      if (!view || typeof view !== 'object' || !hasOwn(view, CELL_MARK)) { return false; }
      var d = Object.getOwnPropertyDescriptor(view, CELL_MARK);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function describeRun(st) {
      var led = st.ledger, el = st.element, out = led ? led.kind : '?';
      try { out += ' #' + ((el && el.id) || '?'); } catch (e) {}
      try { if (led && led.kind === 'story' && led.view) { out += ' at step ' + String(led.view._currentStoryStep); } } catch (e2) {}
      return out;
   }
   function bookStale(st, g, tail) {
      var led = st.ledger;
      if (api.cell_active === true || !led || led.kind === 'cell' || isCellView(led.view)) { counters.cell_stale++; return; }
      counters.stale_prevented++;
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      try {
         jslog('[aoc] V625 DELIVERED #1 stale textillate completion prevented (' + describeRun(st) + ': the cancel retired a run '
            + 'with ' + tail + ' token animation(s) in flight and none pending; the shipped plugin would have run its '
            + 'completion callback again on their late animationend; generation ' + g.id + ')');
      } catch (e) {}
   }
   function enroll(ledger, inst) {
      if (!ledger) { return; }
      // finished runs without release debt leave the ledger, so a long-lived view does not retain them
      var keep = [];
      for (var i = 0; i < ledger.instances.length; i++) {
         var s = stateOf(ledger.instances[i]);
         if (s && ((s.gen && !s.gen.terminal) || s.retired.length)) { keep.push(ledger.instances[i]); }
      }
      ledger.instances = keep;
      ledger.instances.push(inst);
      if (ledger.kind === 'cell') { counters.cell_created++; } else { counters.created++; }
   }
   function addDebt(inst) {
      if (DEBTS.indexOf(inst) < 0) { DEBTS.push(inst); counters.debts++; }
   }
   // earlier debts only: a retired generation is released again, a live one never touched, nothing completes again
   function retryDebts() {
      for (var i = DEBTS.length - 1; i >= 0; i--) {
         var st = stateOf(DEBTS[i]), left = 0;
         try { left = st ? st.retry() : 0; }
         catch (e) { fault('retry', e); continue; }
         if (!left) { DEBTS.splice(i, 1); counters.debts_retired++; }
      }
   }
   // silent terminal for every instance of one creator; one failing instance never stops the rest
   function closeLedger(led, where) {
      var list = led.instances;
      led.instances = [];
      for (var i = 0; i < list.length; i++) {
         var st = stateOf(list[i]);
         if (!st) { continue; }
         try { st.destroy(); counters.silenced++; }
         catch (e) {
            if (st.retired.length) { addDebt(list[i]); }
            fault(where, e);
         }
      }
   }
   function ledgerRecord(view) {
      if (!view || typeof view !== 'object') { return null; }
      var d = Object.getOwnPropertyDescriptor(view, LEDGER);
      return (d && hasOwn(d, 'value') && d.value && d.value.token === TOKEN) ? d.value : null;
   }
   // An OWN willDestroyElement slot: reached whichever class chain the instance has, and delegating exactly once to
   // the slot it shadows (an earlier own slot, else the class chain read at call time).
   function installSlot(view) {
      var had = hasOwn(view, 'willDestroyElement');
      var prior = had ? view.willDestroyElement : null;
      var slot = function () {
         if (DEBTS.length) { retryDebts(); }   // earlier debts only; this view's own debt waits for a later event
         var led = ledgerRecord(this);
         if (led && !led.stock) {
            try { closeLedger(led, 'willDestroyElement'); }
            catch (e) { fault('willDestroyElement', e); }
         }
         if (had) { return prior.apply(this, arguments); }
         return Object.getPrototypeOf(this).willDestroyElement.apply(this, arguments);
      };
      slot.aocV625Slot = true;
      view.willDestroyElement = slot;
      Object.defineProperty(view, MARK, { value: true, enumerable: false, configurable: true, writable: false });
   }
   function writableSlot(obj, name) {
      var d = Object.getOwnPropertyDescriptor(obj, name);
      return !d || (hasOwn(d, 'value') && d.writable === true && d.configurable === true);
   }
   function nodesOf($x) {
      var out = [];
      if (!$x || typeof $x.length !== 'number') { return out; }
      for (var i = 0; i < $x.length; i++) { if ($x[i]) { out.push($x[i]); } }
      return out;
   }
   // a stock (non-owned) instance anywhere the view's consumers look: its element tree and its current handle
   function hasStockData(view) {
      var JQ = window.jQuery, nodes = [];
      try { if (view.$ && view.get('element')) { nodes = nodesOf(view.$('*')); } } catch (e) { return true; }
      nodes = nodes.concat(nodesOf(view._currentTextillate), nodesOf(view.currentTextAnimation));
      for (var i = 0; i < nodes.length; i++) {
         var inst = JQ.data(nodes[i], 'textillate');
         if (inst && !isOwned(inst)) { return true; }
      }
      return false;
   }
   // The view's sticky decision: owned (a ledger, the own slot) or stock for its lifetime. Preflighted before writes.
   function admitView(view, kind) {
      var d = Object.getOwnPropertyDescriptor(view, LEDGER);
      if (d) { return ledgerRecord(view); }
      if (!Object.isExtensible(view)) { return null; }
      var led = { token: TOKEN, kind: kind, view: view, stock: false, instances: [], bound: null };
      if (hasStockData(view)) { led.stock = true; }
      else if (!writableSlot(view, 'willDestroyElement') || hasOwn(view, MARK) || typeof view.willDestroyElement !== 'function') { led.stock = true; }
      Object.defineProperty(view, LEDGER, { value: led, enumerable: false, configurable: true, writable: false });
      if (led.stock) { counters.views_stock++; return led; }
      led.bound = function (settings, args) {
         if (dead(led.view)) { counters.dead_blocked++; return this; }
         if (DEBTS.length) { retryDebts(); }
         return FACTORY.owned.call(this, settings, args, led);
      };
      installSlot(view);
      counters.views_owned++;
      return led;
   }
   // the replicas only run for an owned view; a ledger removed by foreign code falls back to the stock plugin
   function ownedFor(view) {
      var led = ledgerRecord(view);
      if (!led || led.stock || !led.bound) { counters.stock_ledger++; return window.jQuery.fn.textillate; }
      return led.bound;
   }

   // ---- the two body replicas (ACE text; the one change is the creation call) ------------------------------------------
   var STORY_REPLICA = /*V625:STORY:BEGIN*/function(el, cb) {
      var self = this;
      if (self._currentTextillate != null) {
         self._onTextillateAlreadyExists();
      }

      self._currentTextillate = ownedFor(self).call(el, {
         callback: function (isCancelled) {
            if (cb) {
               cb(isCancelled);
            }
         }
      });

      console.log('current textillate running for ' + el.selector);
   }/*V625:STORY:END*/;

   var DIALOG_REPLICA = /*V625:DIALOG:BEGIN*/function () {
      if (!this.$('#content')) return;

      this.$('#buttons').addClass('unrevealed');

      var self = this;
      var textBlocks = self._findTextNodes(self.$('#content')[0]);
      var textBlockWrappers = $(textBlocks).wrap('<span class="unrevealed-text">').parent();
      textBlockWrappers = Array.prototype.slice.call(textBlockWrappers);

      function fadeInNextBlock() {
         if (textBlockWrappers.length && $(textBlockWrappers[0]).hasClass('unrevealed-text')) {
            self.currentTextAnimation = ownedFor(self).call($(textBlockWrappers.shift()), {
               'in': { 'effect': 'fadeIn', 'delay': 15 },
               'callback': fadeInNextBlock
            }).removeClass('unrevealed-text');
         } else {
            self.$('#buttons').removeClass('unrevealed');
         }
      }
      fadeInNextBlock();

      if (!this._aocV625Skip) {
         this._aocV625Skip = () => this._stopTextAnimation();
      }
      this.$('.window').off('click.aocV625Skip', this._aocV625Skip).on('click.aocV625Skip', this._aocV625Skip);
   }/*V625:DIALOG:END*/;

   // ---- the two prototype slots ----------------------------------------------------------------------------------------
   function elHasStockData(el) {
      for (var i = 0; i < el.length; i++) {
         var inst = window.jQuery(el[i]).data('textillate');
         if (inst && !isOwned(inst)) { return true; }
      }
      return false;
   }
   function admitCall(view, kind, cls) {
      if (!(view instanceof cls)) { return 'class'; }
      var led = admitView(view, kind);
      if (!led) { return 'ledger'; }
      if (led.stock) { return 'view'; }
      return null;
   }
   var STORY_WRAP = function (el, cb) {
      counters.story_calls++;
      if (!armed) { return STORY_ORIG.apply(this, arguments); }
      if (dead(this)) { counters.dead_blocked++; return; }
      var why = null;
      if (arguments.length !== 2 || !(el instanceof window.jQuery)) { why = 'args'; }
      else if (elHasStockData(el)) { why = 'data'; }
      else { why = admitCall(this, 'story', STORY_CLS); }
      if (why !== null) { counters['stock_' + why]++; return STORY_ORIG.apply(this, arguments); }
      counters.story_owned++;
      return STORY_REPLICA.apply(this, arguments);
   };
   var DIALOG_WRAP = function () {
      counters.dialog_calls++;
      if (!armed) { return DIALOG_ORIG.apply(this, arguments); }
      if (dead(this)) { counters.dead_blocked++; return; }
      var why = arguments.length !== 0 ? 'args' : admitCall(this, 'dialog', DIALOG_CLS);
      if (why !== null) { counters['stock_' + why]++; return DIALOG_ORIG.apply(this, arguments); }
      counters.dialog_owned++;
      return DIALOG_REPLICA.apply(this, arguments);
   };

   // ---- read-only views for the offline suite and the CEF cell; cell-only factory access ------------------------------
   api.isOwned = isOwned;
   // a view -> its ledger totals; a jQuery element or an instance -> that instance's generation state (null if stock)
   api.inspect = function (x) {
      var led = ledgerRecord(x);
      var isView = !!led || (!!x && typeof x === 'object' && !x.jquery && typeof x.trigger === 'function' && ('isDestroying' in x));
      if (isView) {
         var out = { ledger: led ? (led.stock ? 'stock' : 'owned') : 'none', instances: 0, live: 0, timers: 0, handlers: 0, retired: 0, slot: hasOwn(x, MARK) ? 1 : 0 };
         if (led && !led.stock) {
            out.instances = led.instances.length;
            for (var i = 0; i < led.instances.length; i++) {
               var s = stateOf(led.instances[i]).inspect();
               out.live += s.live; out.timers += s.timers; out.handlers += s.handlers; out.retired += s.retired;
            }
         }
         return out;
      }
      var inst = (x && x.jquery) ? x.data('textillate') : x;
      var st = stateOf(inst);
      return st ? st.inspect() : null;
   };
   // The CEF cell's factory edges (initial delays, loop, reentrancy, faults) run only while the cell flag is up; their
   // instances live in a module cell ledger and every stale tail they retire is cell traffic.
   api.cell = {
      create: function ($el, settings) {
         if (!armed || api.cell_active !== true) { return null; }
         if (!CELL_LEDGER) { CELL_LEDGER = { token: TOKEN, kind: 'cell', view: null, stock: false, instances: [], bound: null }; }
         FACTORY.owned.call($el, settings, undefined, CELL_LEDGER);
         return $el.data('textillate');
      },
      close: function () {
         if (CELL_LEDGER) { closeLedger(CELL_LEDGER, 'cell close'); }
         if (DEBTS.length) { retryDebts(); }
         return DEBTS.length;
      }
   };

   // ---- install --------------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   var DEFAULTS_ABI = { selector: 'string', loop: 'boolean', minDisplayTime: 'number', initialDelay: 'number', 'in': 'phase',
                        out: 'phase', autoStart: 'boolean', inEffects: 'array', outEffects: 'array', callback: 'function',
                        type: 'string' };
   var PHASE_ABI = { effect: 'string', delayScale: 'number', delay: 'number', sync: 'boolean', reverse: 'boolean',
                     shuffle: 'boolean', callback: 'function' };
   function abiOf(o, shape, path) {
      if (!o || typeof o !== 'object' || Object.getPrototypeOf(o) !== Object.prototype) { return path + ' is not a plain object'; }
      var keys = Object.keys(o).sort().join(','), want = Object.keys(shape).sort().join(',');
      if (keys !== want) { return path + ' keys ' + keys; }
      for (var k in shape) {
         if (!hasOwn(shape, k)) { continue; }
         var d = Object.getOwnPropertyDescriptor(o, k);
         if (!d || !hasOwn(d, 'value')) { return path + '.' + k + ' is an accessor'; }
         var v = d.value, t = shape[k];
         if (t === 'phase') { var r = abiOf(v, PHASE_ABI, path + '.' + k); if (r) { return r; } }
         else if (t === 'array') { if (!Array.isArray(v)) { return path + '.' + k + ' is not an array'; } }
         else if (typeof v !== t) { return path + '.' + k + ' is ' + typeof v; }
      }
      return null;
   }
   // one stock instance on a detached span (autoStart false: its init timer does nothing), read, then removed
   function probeInstance(JQ) {
      var $p = null, reason = null;
      try {
         $p = JQ('<span></span>');
         $p.textillate({ autoStart: false });
         var inst = $p.data('textillate');
         if (!inst || typeof inst !== 'object') { reason = 'probe instance missing'; }
         else if (Object.keys(inst).sort().join(',') !== INST_KEYS) { reason = 'probe instance keys ' + Object.keys(inst).sort().join(','); }
         else {
            for (var i = 0; i < INST_METHODS.length; i++) {
               var m = INST_METHODS[i];
               if (!matches(PINS['inst_' + m], inst[m])) { reason = 'Textillate.' + m + ' body signature differs: read ' + describeBody(inst[m]); break; }
            }
         }
      } catch (e) { reason = 'probe fault: ' + errText(e); }
      try { if ($p) { $p.removeData('textillate'); $p.remove(); } } catch (e2) {}
      return reason;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var JQ = window.jQuery, E = window.Ember, A = window.App;
      if (typeof JQ !== 'function' || !JQ.fn || JQ.fn.jquery !== '2.1.4') { return skip('jQuery is not 2.1.4'); }
      if (typeof JQ.data !== 'function' || !matches(PINS.jqOn, JQ.fn.on) || !matches(PINS.jqOff, JQ.fn.off)) {
         return skip('jQuery on/off body signature differs: read ' + describeBody(JQ.fn.on) + ' / ' + describeBody(JQ.fn.off));
      }
      var T = JQ.fn.textillate;
      if (!matches(PINS.plugin, T)) { return skip('$.fn.textillate body signature differs: read ' + describeBody(T)); }
      var abi = abiOf(T.defaults, DEFAULTS_ABI, 'defaults');
      if (abi) { return skip('textillate defaults ABI differs: ' + abi); }
      if (!matches(PINS.lettering, JQ.fn.lettering)) { return skip('$.fn.lettering body signature differs: read ' + describeBody(JQ.fn.lettering)); }
      if (!E || typeof E.View !== 'function' || typeof E.View.proto !== 'function') { return skip('Ember.View missing'); }
      var EP = E.View.proto();
      if (!matches(PINS.emberViewDestroy, EP.destroy)) { return skip('Ember.View.destroy body signature differs: read ' + describeBody(EP.destroy)); }
      if (!matches(PINS.emberViewTrigger, EP.trigger)) { return skip('Ember.View.trigger body signature differs: read ' + describeBody(EP.trigger)); }
      var SC = A && A.StonehearthSelectGameStoryView, DC = A && A.StonehearthDialogTreeBulletinDialog, VC = A && A.View;
      if (!SC || typeof SC.proto !== 'function' || !DC || typeof DC.proto !== 'function' || !VC || typeof VC.proto !== 'function') {
         return skip('story/dialog/App.View classes are not Ember classes');
      }
      var SP = SC.proto(), DP = DC.proto(), VP = VC.proto();
      if (SP._startTextillate === STORY_WRAP || lands(SP._startTextillate, STORY_WRAP)) { return skip('already applied (the story prototype carries this wrapper)', 'installed'); }
      var checks = [
         ['story _startTextillate', PINS.storyStart, SP._startTextillate],
         ['story _cancelCurrentTextillate', PINS.storyCancel, SP._cancelCurrentTextillate],
         ['story _onTextillateAlreadyExists', PINS.storyExists, SP._onTextillateAlreadyExists],
         ['story goToStoryStep', PINS.storyGoto, SP.goToStoryStep],
         ['App.View.willDestroyElement', PINS.viewWde, SP.willDestroyElement],
         ['App.View.destroy', PINS.viewDestroy, VP.destroy],
         ['dialog _animateText', PINS.dialogAnimate, DP._animateText],
         ['dialog _stopTextAnimation', PINS.dialogStop, DP._stopTextAnimation],
         ['dialog _onMessageChanged', PINS.dialogMessage, DP._onMessageChanged],
         ['dialog destroy', PINS.dialogDestroy, DP.destroy],
         ['dialog willDestroyElement', PINS.dialogWde, DP.willDestroyElement]
      ];
      for (var i = 0; i < checks.length; i++) {
         if (!matches(checks[i][1], checks[i][2])) { return skip(checks[i][0] + ' body signature differs: read ' + describeBody(checks[i][2])); }
      }
      // the known story compositions: ACE alone, or V-459's exact wrappers over it
      var dPin = matchesAny([PINS.storyDestroyAce, PINS.storyDestroyV459], SP.destroy);
      if (!dPin) { return skip('story destroy composition unknown: read ' + describeBody(SP.destroy)); }
      var iPin = matchesAny([PINS.storyInsertAce, PINS.storyInsertV459], SP.didInsertElement);
      if (!iPin) { return skip('story didInsertElement composition unknown: read ' + describeBody(SP.didInsertElement)); }
      if (VP.willDestroyElement !== SP.willDestroyElement) { return skip('the story class overrides willDestroyElement'); }
      var probe = probeInstance(JQ);
      if (probe) { return skip(probe); }
      try {
         FACTORY = makeFactory(JQ);
         STORY_CLS = SC; DIALOG_CLS = DC;
         STORY_ORIG = SP._startTextillate; DIALOG_ORIG = DP._animateText;
         SC.reopen({ _startTextillate: STORY_WRAP });
         DC.reopen({ _animateText: DIALOG_WRAP });
         if (!lands(SC.proto()._startTextillate, STORY_WRAP) || !lands(DC.proto()._animateText, DIALOG_WRAP)) { throw new Error('reopen did not land'); }
      } catch (e) {
         armed = false;
         return skip('install fault, wrappers disarmed (they delegate to the captured ACE bodies): ' + errText(e), 'rolled_back');
      }
      armed = true;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (private textillate copy with one generation per start for ACE story _startTextillate '
         + PINS.storyStart.fnv + '/' + PINS.storyStart.len + ' and dialog _animateText ' + PINS.dialogAnimate.fnv + '/'
         + PINS.dialogAnimate.len + '; plugin ' + PINS.plugin.fnv + '/' + PINS.plugin.len + ' and its probe pinned, global '
         + 'plugin untouched; story destroy composition ' + (dPin === PINS.storyDestroyV459 ? 'V-459' : 'ACE') + ', own '
         + 'willDestroyElement retire; default on, kill switch mods.aoc.v625_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page
   api.pins = {};
   for (var pk in PINS) { if (hasOwn(PINS, pk)) { api.pins[pk] = PINS[pk].fnv + '/' + PINS[pk].len; } }

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply ---------------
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
      var A = window.App, JQ = window.jQuery;
      if (window.Ember && A && A.View && A.StonehearthSelectGameStoryView && A.StonehearthDialogTreeBulletinDialog &&
          JQ && JQ.fn && JQ.fn.textillate) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('story/dialog classes or the textillate plugin never became ready'); return; }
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
         query('mods.aoc.v625_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v625_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7700dd07 */
