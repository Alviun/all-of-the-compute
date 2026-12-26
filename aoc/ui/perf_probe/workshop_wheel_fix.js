(window._aocUiEntries = window._aocUiEntries || []).push('workshop_wheel_fix');
// V-182: the ACE Team Workshop craft queues (#orderList/#secondaryOrderList
// .orders) have overflow-y scroll with the scrollbar width set to zero and no
// wheel/mousewheel consumer -- only the arrow buttons move the list
// (show_team_workshop.less:1222-1229, show_team_workshop.js:2942-3011).
// Every _buildOrderList call also stacks one more anonymous scroll handler
// on the same element without .off (js:3007-3010).
//
// Fix (gate mods.aoc.v182_fix, default ON per G-472; explicit false is
// the kill switch, unreadable config stays fail-closed):
// wrap App.StonehearthTeamCrafterView.proto()._buildOrderList so each rebuild
//   1. clears the element's stacked scroll handlers before ACE re-adds
//      exactly one (closes the accumulation residual), and
//   2. binds one namespaced wheel handler translating wheel deltas into
//      scrollTop. The native scroll event that follows drives ACE's own
//      listener, so the arrow buttons stay correct through the stock path.
// The class is patched at document.ready, before any workshop view exists
// (the view is created on demand -- M12 safe). All bridge work happens
// after ready (M13).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v182_workshop_wheel';
   var V1393 = false;   // set by gateFix before the install

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // G-406: exact supported-body fingerprint for ACE's _buildOrderList
   // (show_team_workshop.js:2942-3011). All four tokens must be present
   // and the body must register EXACTLY ONE scroll handler.
   function isSupportedBody(fn) {
      var src;
      try { src = String(fn); } catch (e) { return false; }
      if (src.indexOf('makeSortable(orderList.find(".orders, .garbageList")') < 0) { return false; }
      if (src.indexOf('data-previndex') < 0) { return false; }
      if (src.indexOf('_scrollOrderList(orderList, null)') < 0) { return false; }
      var scrollBinds = src.split(".on('scroll'").length - 1;
      return scrollBinds === 1;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthTeamCrafterView
            || typeof App.StonehearthTeamCrafterView.proto !== 'function') {
         return false;
      }
      var proto = App.StonehearthTeamCrafterView.proto();
      var orig = proto._buildOrderList;
      if (typeof orig !== 'function') {
         jslog(TAG + ' SKIPPED (_buildOrderList missing -- foreign shape)');
         return true;
      }
      if (orig._sperfV182) {
         return true;
      }
      // G-406 supported-body guard: wrap ONLY the exact ACE body we
      // path-traced (show_team_workshop.js:2942-3011). An unknown or
      // 3P-overridden original is never wrapped -- fail-open to stock
      // behavior instead of deduping against a body whose handler
      // registration pattern we have not verified.
      if (!isSupportedBody(orig)) {
         jslog(TAG + ' SKIPPED (okand _buildOrderList-kropp -- 3P/driftad; fail-open till stock)');
         return true;
      }
      // G-403: TRUE owner identity, no string matching. Every rebuild
      // we (1) remove exactly the handler REFERENCE the previous stock
      // rebuild registered (remembered on the element), (2) let the
      // stock body run, (3) diff the handler list and remember the
      // newly appeared reference(s) as the stock registration. A
      // foreign wrapper that legitimately mentions _scrollOrderList in
      // its source is never touched -- identity is by reference.
      var snapshotScrollHandlers = function (el) {
         var out = [];
         var ev = $._data(el, 'events');
         var list = ev && ev.scroll;
         if (list) {
            for (var i = 0; i < list.length; i++) {
               if (list[i] && list[i].handler) { out.push(list[i].handler); }
            }
         }
         return out;
      };
      var removeKnown = function (el) {
         var known = el._sperfV182StockHandlers;
         var removed = 0;
         if (known && known.length) {
            for (var i = 0; i < known.length; i++) {
               $(el).off('scroll', known[i]);
               removed = removed + 1;
            }
         }
         el._sperfV182StockHandlers = null;
         return removed;
      };
      var rememberNew = function (el, before) {
         var after = snapshotScrollHandlers(el);
         var fresh = [];
         for (var i = 0; i < after.length; i++) {
            var seen = false;
            for (var j = 0; j < before.length; j++) {
               if (after[i] === before[j]) { seen = true; break; }
            }
            if (!seen) { fresh.push(after[i]); }
         }
         // G-405 fail-open: the stock body registers EXACTLY ONE scroll
         // handler. If zero or several appeared during the orig chain
         // (a 3P wrapper bound its own in the same call), remember
         // NOTHING -- the next rebuild then removes nothing rather
         // than risk stealing a foreign handler.
         if (fresh.length === 1) {
            el._sperfV182StockHandlers = fresh;
            return 1;
         }
         el._sperfV182StockHandlers = null;
         return fresh.length;
      };
      window._aocV182 = {
         snapshot: snapshotScrollHandlers,
         removeKnown: removeKnown,
         rememberNew: rememberNew,
         isSupportedBody: isSupportedBody
      };
      // G-468 blue binding form, applied per element ONLY after the
      // original returned and exactly one fresh stock handler was
      // committed: bind no AOC handler before commit.
      // One token per view: the document handlers below are named by view AND queue. Named by queue alone, one
      // view's teardown removed the middle-drag handlers of every other open view with the same queue id.
      var seq = 0;
      var viewToken = function (view) {
         if (!view) { return 'x'; }
         if (!view._sperfV182Token) { seq = seq + 1; view._sperfV182Token = 'v' + seq; }
         return view._sperfV182Token;
      };
      // V-1393 (gate mods.aoc.v1393_fix, default on; needs v182_fix): ACE 0.9.6.22's _buildOrderList binds
      // $(document).on('mouseup.aceScrollHold', ...) for every queue it builds (show_team_workshop.js:3052) and no
      // teardown removes it, so every built queue leaves one document listener that holds its view. The handler
      // ACE added in this call is found by reference (a diff of the document's own list) and owned per view and
      // queue: a rebuild of the same queue replaces it, and the view's teardown removes it and stops a running
      // scroll hold. Never a global off('.aceScrollHold'): other views keep theirs. A hidden view is not torn down.
      var C1393 = { owned: 0, replaced: 0, released: 0, delivered: 0 };
      function buttons(q) {
         var out = [];
         q.find('.orderListUpBtn,.orderListDownBtn').each(function () {
            out.push({ el: this, before: buttonFns(this) });
         });
         return out;
      }
      function buttonFns(el) {
         var ev = $._data(el, 'events'), a = ev && ev.mousedown || [], out = [];
         for (var i = 0; i < a.length; i++) {
            if (a[i].namespace === 'aceScrollHold' && typeof a[i].handler === 'function') { out.push(a[i].handler); }
         }
         return out;
      }
      // Same V-1393 scope. Rebuilds can reuse all four button elements.
      // Remember only the handler created here. Never touch another mod's
      // handler, even in ACE's namespace or when one jQuery guid is shared.
      var knownButtons = typeof WeakMap === 'function' ? new WeakMap() : null;
      function commitButton(s) {
         var el = s.el, list = buttonFns(el), fresh = [], prev = knownButtons.get(el), i;
         for (i = 0; i < list.length; i++) {
            if (s.before.indexOf(list[i]) < 0) { fresh.push(list[i]); }
         }
         if (fresh.length !== 1 || !/^function\(e\)\{e\.preventDefault\(\);self\._startScrollHold\(orderList,-?1\);\}$/.test(
               String(fresh[0]).replace(/\s/g, ''))) { return; }
         if (prev && s.before.indexOf(prev) >= 0 && list.indexOf(prev) >= 0 && prev.guid) {
            var count = 0, all = $._data(el, 'events').mousedown;
            for (i = 0; i < all.length; i++) { if (all[i].guid === prev.guid) { count++; } }
            if (count === 1) { $(el).off('mousedown.aceScrollHold', prev); }
         }
         knownButtons.set(el, fresh[0]);
      }
      var snapshotHold = function () {
         var out = [];
         var ev = $._data(document, 'events');
         var list = ev && ev.mouseup;
         if (list) {
            for (var i = 0; i < list.length; i++) {
               if (list[i] && list[i].namespace === 'aceScrollHold' && list[i].handler) { out.push(list[i].handler); }
            }
         }
         return out;
      };
      var ownHold = function (view, orderList, before) {
         var after = snapshotHold();
         var fresh = [];
         for (var i = 0; i < after.length; i++) {
            var seen = false;
            for (var j = 0; j < before.length; j++) {
               if (after[i] === before[j]) { seen = true; break; }
            }
            if (!seen) { fresh.push(after[i]); }
         }
         // ACE's body adds exactly one; none or several is not the body this was written for: own nothing
         if (fresh.length !== 1) { return; }
         var key = (orderList && orderList.attr && orderList.attr('id')) || 'q';
         var mine = view._aocV1393 || (view._aocV1393 = {});
         if (mine[key] && mine[key] !== fresh[0]) {
            $(document).off('mouseup.aceScrollHold', mine[key]);
            C1393.replaced = C1393.replaced + 1;
         }
         mine[key] = fresh[0];
         C1393.owned = C1393.owned + 1;
      };
      var releaseHold = function (view) {
         var mine = view && view._aocV1393;
         if (!mine) { return; }
         var n = 0;
         for (var k in mine) {
            if (mine.hasOwnProperty(k) && mine[k]) {
               $(document).off('mouseup.aceScrollHold', mine[k]);
               n = n + 1;
            }
         }
         view._aocV1393 = null;
         C1393.released = C1393.released + n;
         // a hold that was running when the view closed: ACE's own stop clears its timer and animation frame
         if (typeof view._stopScrollHold === 'function') { view._stopScrollHold(); }
         if (n > 0 && !C1393.delivered) {
            C1393.delivered = 1;
            jslog('[aoc] V1393 DELIVERED #1 a closed workshop view released its ' + n + ' document listeners for the queue scroll buttons');
         }
      };
      window._aocV1393 = { counters: C1393, snapshot: snapshotHold };
      var bindAoc = function (el, $el, orderList, token) {
                  // Live-leg lessons (Alviun 2026-08-22): bind ONLY
                  // 'wheel' -- Chromium fires BOTH wheel and legacy
                  // mousewheel for one physical tick, so binding both
                  // doubled the distance. And ACE queues a 100 ms
                  // scrollTop animate per order update
                  // (_updateButtonStates -> _scrollOrderList(list, 0),
                  // show_team_workshop.js:3022/:3048) with the target
                  // captured at QUEUE time; wheel scrolling makes those
                  // stale targets visible as the list replaying old
                  // positions after input stops. Kill the fx queue
                  // before applying the delta.
                  var onWheel = function (e) {
                     var oe = e.originalEvent || e;
                     var dy = oe.deltaY || 0;
                     if (oe.deltaMode === 1) { dy = dy * 26; }   // line mode -> px
                     if (dy === 0) { return; }
                     try { $el.stop(true, false); } catch (eS) {}
                     var before = el.scrollTop;
                     el.scrollTop = before + dy;
                     if (el.scrollTop !== before) {
                        e.preventDefault();
                     }
                  };
                  $el.off('wheel.sperfV182 mousewheel.sperfV182');
                  // Live-leg lesson 2 (Alviun): the gaps between queue
                  // entries sit OUTSIDE .orders, so a wheel there used
                  // to bubble straight to the game camera. Capture on
                  // the whole queue panel and drive the inner list;
                  // at the list edges the event still bubbles like
                  // stock (camera zoom preserved there).
                  orderList.off('wheel.sperfV182')
                     .on('wheel.sperfV182', onWheel);
                  // Middle-button drag scroll (player request): CEF has
                  // no native autoscroll, so implement drag-to-scroll --
                  // hold the wheel button and move to pan the queue.
                  // Document-level move/up handlers so the drag keeps
                  // working when the cursor leaves the panel; both are
                  // namespaced and re-bound per rebuild.
                  var drag = null;
                  // Per-list document namespace: .orders has no id, and
                  // a shared namespace would let the second list's bind
                  // .off the first list's document handlers.
                  var ns = '.sperfV182' + token + (orderList.attr('id') || 'q');
                  orderList.off('mousedown.sperfV182')
                     .on('mousedown.sperfV182', function (e) {
                        if (e.which !== 2) { return; }
                        drag = { y: e.pageY, top: el.scrollTop };
                        try { $el.stop(true, false); } catch (eS2) {}
                        e.preventDefault();
                     });
                  $(document).off('mousemove' + ns)
                     .on('mousemove' + ns, function (e) {
                        if (!drag) { return; }
                        el.scrollTop = drag.top - (e.pageY - drag.y);
                        e.preventDefault();
                     });
                  $(document).off('mouseup' + ns)
                     .on('mouseup' + ns, function (e) {
                        if (drag && e.which === 2) { drag = null; }
                     });
      };

      var wrapped = function (orderList, enableTrash) {
         // G-468 binding form: (1) pre-snapshot only -- the OLD stock
         // handler stays bound until the original has returned; (2) a
         // throw in the original propagates with NOTHING mutated; (3)
         // commit happens per element only when EXACTLY ONE fresh
         // stock handler appeared: remove exactly the old remembered
         // reference, remember the new one, then bind the AOC wheel/
         // drag handlers. On 0/N candidates nothing is mutated.
         var preSnapshots = [];
         try {
            var orders = orderList && orderList.find && orderList.find('.orders');
            if (orders && orders.length) {
               orders.each(function () {
                  preSnapshots.push({ el: this, before: snapshotScrollHandlers(this) });
               });
            }
         } catch (eP) {}
         var view = this;
         var token = viewToken(view);
         var down = [];
         if (V1393 && view && knownButtons) { try { down = buttons(orderList); } catch (ignore) {} }
         var holdBefore = null;
         if (V1393 && view) { try { holdBefore = snapshotHold(); } catch (eH) { holdBefore = null; } }
         var ret = orig.apply(this, arguments);
         try { down.forEach(commitButton); } catch (ignore) {}
         if (holdBefore) { try { ownHold(view, orderList, holdBefore); } catch (eO) {} }
         try {
            for (var p = 0; p < preSnapshots.length; p++) {
               var el = preSnapshots[p].el;
               var after = snapshotScrollHandlers(el);
               var fresh = [];
               for (var i = 0; i < after.length; i++) {
                  var seen = false;
                  for (var j = 0; j < preSnapshots[p].before.length; j++) {
                     if (after[i] === preSnapshots[p].before[j]) { seen = true; break; }
                  }
                  if (!seen) { fresh.push(after[i]); }
               }
               if (fresh.length === 1) {
                  removeKnown(el);
                  el._sperfV182StockHandlers = fresh;
                  try { bindAoc(el, $(el), orderList, token); } catch (eB) {}
               }
               // 0 or N fresh: mutate nothing -- the old reference
               // stays remembered AND bound (G-405 fail-open kept).
            }
         } catch (eR) {}
         return ret;
      };
      wrapped._sperfV182 = true;
      proto._buildOrderList = wrapped;
      // Stop an abandoned ACE hold on a hidden queue. Only the matching
      // ACE bodies, only V1393. Don't touch click suppression on mouseup.
      var spin = proto._scrollContinuously, stop = proto._stopScrollHold;
      function exact(fn, signature) {
         return typeof fn === 'function' && Function.prototype.toString.call(fn).replace(/\s/g, '') === signature;
      }
      if (V1393 && exact(spin, 'function(){varself=this;if(!self._scrollHoldList||!self._scrollHoldDirection){return;}self._scrollOrderList(self._scrollHoldList,self._scrollHoldDirection*8);self._scrollHoldFrame=requestAnimationFrame(function(){self._scrollContinuously();});}') &&
            exact(stop, 'function(){varself=this;if(self._scrollHoldTimer){clearTimeout(self._scrollHoldTimer);self._scrollHoldTimer=null;}if(self._scrollHoldFrame){cancelAnimationFrame(self._scrollHoldFrame);self._scrollHoldFrame=null;}self._scrollHoldDirection=0;self._scrollHoldList=null;}')) {
         proto._scrollContinuously = function () {
            if (this && this._stopScrollHold === stop && this.isVisible === false) {
               return stop.call(this);
            }
            return spin.apply(this, arguments);
         };
      }
      // G-402 owned close-teardown: the middle-drag document handlers
      // must die with the view (ACE's close path never removes them).
      // F5 wipes window entirely; this covers close/rebuild.
      var origDestroy = proto.willDestroyElement;
      var destroyWrap = function () {
         try {
            // this view's own handlers only: another open view keeps its middle-drag
            var tk = this && this._sperfV182Token;
            if (tk) {
               $(document).off('mousemove.sperfV182' + tk + 'orderList mouseup.sperfV182' + tk + 'orderList');
               $(document).off('mousemove.sperfV182' + tk + 'secondaryOrderList mouseup.sperfV182' + tk + 'secondaryOrderList');
               $(document).off('mousemove.sperfV182' + tk + 'q mouseup.sperfV182' + tk + 'q');
            }
         } catch (eT) {}
         if (V1393) { try { releaseHold(this); } catch (eR2) {} }
         if (typeof origDestroy === 'function') {
            return origDestroy.apply(this, arguments);
         }
      };
      destroyWrap._sperfV182 = true;
      // Cooperation marker: later AOC wrappers (v399's exact
      // bodyguard) must be able to verify the REAL underlying body
      // even when this wrapper won the install race.
      destroyWrap._aocOrigDestroy = origDestroy;
      proto._aocV182OrigDestroy = origDestroy;
      proto.willDestroyElement = destroyWrap;
      // Live-leg lesson 3 (Alviun): the gaps between queue entries are
      // fully transparent pixels (rgba(0,0,0,0) verified live), and
      // Stonehearth's CEF hit-testing routes input to the GAME wherever
      // the page is transparent -- no DOM handler can ever see those
      // events. A near-invisible alpha keeps the pointer on the page.
      try {
         if (!document.getElementById('sperfV182Style')) {
            $('<style id="sperfV182Style">#orderList .orders, #secondaryOrderList .orders { background-color: rgba(0,0,0,0.02); }</style>')
               .appendTo('head');
         }
      } catch (eC) {}
      jslog(TAG + ' INSTALLED (wheel scroll + scroll-handler dedup pa craft-koerna)');
      jslog('[aoc] PATCH v1393_fix ' + (V1393
         ? 'INSTALLED (a workshop view owns the document listener ACE adds for each queue\'s scroll buttons and removes it when it closes)'
         : 'SKIPPED (kill switch mods.aoc.v1393_fix=false)'));
      runCellIfWanted();
      return true;
   }

   // G-402 negative-control cell (gate mods.aoc.v182_cell): the dedupe
   // must remove an ACE-shaped handler and must NEVER touch a foreign
   // one; both directions proven on a detached element.
   function runCellIfWanted() {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v182_cell')
         .done(function (o) {
            if (!o || o['mods.aoc.v182_cell'] !== true) { return; }
            try {
               // G-403 form: identity by REFERENCE. The foreign control
               // COLLIDES on the old string marker (_scrollOrderList in
               // its source) and must still never be removed.
               var el = document.createElement('div');
               var stockFired = 0, collideFired = 0, plainFired = 0;
               var before = window._aocV182.snapshot(el);
               var stockH = function () { stockFired++; };
               $(el).on('scroll', stockH);
               var remembered = window._aocV182.rememberNew(el, before);
               var collideH = function () { collideFired++; var s = '_scrollOrderList'; return s; };
               var plainH = function () { plainFired++; };
               $(el).on('scroll', collideH).on('scroll', plainH);
               var removed = window._aocV182.removeKnown(el);
               $(el).trigger('scroll');
               var pass = (remembered === 1 && removed === 1
                  && stockFired === 0 && collideFired === 1 && plainFired === 1);
               // G-405 arm: stock AND a foreign wrapper register inside
               // the SAME orig chain -> the diff sees two new handlers
               // and must fail-open (remember nothing, remove nothing).
               var el2 = document.createElement('div');
               var s2Fired = 0, f2Fired = 0;
               var before2 = window._aocV182.snapshot(el2);
               $(el2).on('scroll', function () { s2Fired++; })
                     .on('scroll', function () { f2Fired++; });
               var remembered2 = window._aocV182.rememberNew(el2, before2);
               var removed2 = window._aocV182.removeKnown(el2);
               $(el2).trigger('scroll');
               var failOpenPass = (remembered2 === 2 && removed2 === 0
                  && s2Fired === 1 && f2Fired === 1);
               $(el2).off('scroll');
               pass = pass && failOpenPass;
               // G-406 arm: the supported-body guard accepts EXACTLY
               // the ACE fingerprint and refuses unknown/3P bodies,
               // including one that registers two scroll handlers.
               var okBody = function (orderList) {
                  var x = 'makeSortable(orderList.find(".orders, .garbageList")';
                  var y = 'data-previndex';
                  orderList.find('.orders').on('scroll', function () {
                     self._scrollOrderList(orderList, null);
                  });
                  return x + y;
               };
               var badPlain = function () { return 1; };
               var badTwoBinds = function (orderList) {
                  var x = 'makeSortable(orderList.find(".orders, .garbageList")';
                  var y = 'data-previndex';
                  orderList.find('.orders').on('scroll', function () {
                     self._scrollOrderList(orderList, null);
                  });
                  orderList.find('.orders').on('scroll', function () {});
                  return x + y;
               };
               var guardPass = (window._aocV182.isSupportedBody(okBody) === true
                  && window._aocV182.isSupportedBody(badPlain) === false
                  && window._aocV182.isSupportedBody(badTwoBinds) === false
                  && window._aocV182.isSupportedBody(null) === false);
               pass = pass && guardPass;
               jslog('[aoc] V182CELL ' + (pass ? 'PASS' : 'FAIL')
                  + ' guard=[ok:' + window._aocV182.isSupportedBody(okBody)
                  + ' plain:' + window._aocV182.isSupportedBody(badPlain)
                  + ' twobinds:' + window._aocV182.isSupportedBody(badTwoBinds) + ']'
                  + ' remembered=' + remembered + ' removed=' + removed
                  + ' stock_fired=' + stockFired
                  + ' collide_fired=' + collideFired
                  + ' plain_fired=' + plainFired
                  + ' | failopen: remembered=' + remembered2
                  + ' removed=' + removed2
                  + ' fired=' + s2Fired + '/' + f2Fired
                  + ' (tva nya i samma orig-kedja -> ingen rors)');
               $(el).off('scroll');
            } catch (eC) {
               jslog('[aoc] V182CELL FAIL err=' + eC);
            }
         });
   }

   $(document).ready(function () {
      // Master gate first (G-446 debt): patches_enabled=false must
      // silence this fix too, so the NoPatches baseline stays clean.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (m) {
            if (m && m['mods.aoc.patches_enabled'] === false) {
               jslog(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            gateFix();
         })
         .fail(function () {
            jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
         });
   });
   function gateFix() {
      // Default ON after the G-472 verdict: a VALID config answer with
      // the key absent installs; only explicit false is the kill
      // switch. A missing/failed config answer stays fail-closed.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v182_fix')
         .done(function (o) {
            if (!o) {
               jslog(TAG + ' SKIPPED (no config reply -- fail-closed)');
               return;
            }
            if (o['mods.aoc.v182_fix'] === false) {
               jslog(TAG + ' SKIPPED (kill switch)');
               jslog('[aoc] PATCH v1393_fix SKIPPED (needs v182_fix, which is off)');
               return;
            }
            var go = function () {
               if (tryInstall()) { return; }
               var tries = 0;
               var iv = setInterval(function () {
                  tries = tries + 1;
                  if (tryInstall() || tries > 60) {
                     clearInterval(iv);
                     if (tries > 60) {
                        jslog(TAG + ' GAVE UP (App.StonehearthTeamCrafterView never became available)');
                     }
                  }
               }, 1000);
            };
            // V-1393's own switch: only explicit false turns it off; an unanswered read leaves it off too
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1393_fix')
               .done(function (h) { V1393 = !!h && h['mods.aoc.v1393_fix'] !== false; go(); })
               .fail(function () { V1393 = false; go(); });
         })
         .fail(function () {
            jslog(TAG + ' gate RPC fail -- fail-closed, patch NOT applied');
         });
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 81356a98 */
