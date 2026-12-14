(window._aocUiEntries = window._aocUiEntries || []).push('v459_story_handlers');
// V-459 (blue D, G-723/research/V457_V459_EVIDENCE_PROMOTION_2026-09-03.md):
// SelectGameStory's didInsertElement binds one anonymous keyup and one
// anonymous click handler directly on `document` (select_game_story.js:
// 115-121, stock and ACE byte-identical at this slice); destroy tears down
// only the three traces (:426-440). The handlers keep the dead view alive
// for the rest of the CEF document and call _cancelCurrentTextillate on it.
//
// Form (the shipped R-385 ownership technique, direct handlers instead of
// delegated body clicks):
//   - FAIL-CLOSED introspection of jQuery's registry ($._data(document,
//     'events')): unreadable -> loud skip, no reopen;
//   - ordered multi-token guards on the exact didInsertElement input block
//     and the three-trace destroy body (stock and ACE both accepted);
//   - around _super() in didInsertElement, snapshot the keyup and click
//     entries; own the pair ONLY when the all-or-none diff is exactly one
//     new DIRECT (no selector, no namespace) handler per type whose source
//     carries _cancelCurrentTextillate; anything else stays foreign;
//   - destroy calls $(document).off(type, exactFunction) for those two
//     references only, before _super, then rereads the registry: removal
//     is counted only when the exact reference is gone; failures stay on
//     the instance ledger and are never reported as cleaned.
// ES5. Kill switch: mods.aoc.v459_fix=false (fail-closed master+gate).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v459_fix';
   var counters = { owned_pairs: 0, removed: 0, remove_failed: 0, foreign_kept: 0,
                    partial_skipped: 0, introspect_fail: 0, dead_calls_blocked: 0 };
   window._aocV459 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // FAIL-CLOSED introspection: null on ANY error.
   function docHandlers(type) {
      try {
         var ev = $._data(document, 'events');
         if (!ev) { return []; }
         return ev[type] ? ev[type].slice() : [];
      } catch (e) {
         counters.introspect_fail++;
         return null;
      }
   }

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }

   // Ordered token guard: every token must appear after the previous one.
   function orderedTokens(src, tokens) {
      if (!src) { return false; }
      var pos = 0;
      for (var i = 0; i < tokens.length; i++) {
         var at = src.indexOf(tokens[i], pos);
         if (at === -1) { return false; }
         pos = at + tokens[i].length;
      }
      return true;
   }

   // Exactly one NEW direct handler of `type` carrying the stock body token.
   function newDirectHandler(before, after) {
      var found = null, n = 0;
      for (var i = 0; i < after.length; i++) {
         var h = after[i];
         if (!h || before.indexOf(h) !== -1) { continue; }
         if (h.selector || (h.namespace && h.namespace.length)) { counters.foreign_kept++; continue; }
         var src = h.handler ? String(h.handler) : '';
         if (src.indexOf('_cancelCurrentTextillate') === -1) { counters.foreign_kept++; continue; }
         found = h.handler; n++;
      }
      return n === 1 ? found : null;
   }

   function stillRegistered(type, fn) {
      var now = docHandlers(type);
      if (now === null) { return true; }   // unreadable: never claim removal
      for (var i = 0; i < now.length; i++) {
         if (now[i] && now[i].handler === fn && !now[i].selector) { return true; }
      }
      return false;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthSelectGameStoryView) {
         return false;
      }
      var proto = App.StonehearthSelectGameStoryView.proto();
      if (proto._aocV459) { return true; }
      if (docHandlers('keyup') === null || docHandlers('click') === null) {
         jslog(TAG + ' SKIPPED (jQuery registry unreadable -- fail-closed, no reopen)');
         return true;
      }
      var insSrc = realBody(proto.didInsertElement);
      var desSrc = realBody(proto.destroy);
      if (!orderedTokens(insSrc, ['goToStoryStep("kingdomStart")', '$(document).keyup(', '_cancelCurrentTextillate',
                                  '$(document).click(', '_cancelCurrentTextillate', "'.storyPicker'"])) {
         jslog(TAG + ' SKIPPED (didInsertElement body drifted -- stock kept)');
         return true;
      }
      if (!orderedTokens(desSrc, ['_kingdomTrace', 'destroy()', '_biomeTrace', 'destroy()', '_gameModeTrace', 'destroy()', '_super()'])) {
         jslog(TAG + ' SKIPPED (destroy body drifted -- stock kept)');
         return true;
      }
      App.StonehearthSelectGameStoryView.reopen({
         _aocV459: true,
         didInsertElement: function () {
            var bk = docHandlers('keyup'), bc = docHandlers('click');
            var r = this._super();
            var ak = docHandlers('keyup'), ac = docHandlers('click');
            if (bk === null || bc === null || ak === null || ac === null) {
               this._aocV459Owned = null;
               jslog(TAG + ' introspection failed at didInsert -- owns no handlers');
               return r;
            }
            var k = newDirectHandler(bk, ak), c = newDirectHandler(bc, ac);
            if (k && c) {
               this._aocV459Owned = { keyup: k, click: c };
               counters.owned_pairs++;
            } else {
               // All-or-none: a partial or extra pair is left foreign.
               this._aocV459Owned = null;
               counters.partial_skipped++;
               jslog(TAG + ' owns nothing: the handler diff was not exactly one pair (keyup=' + !!k + ' click=' + !!c + ')');
            }
            return r;
         },
         destroy: function () {
            try {
               var own = this._aocV459Owned;
               if (own) {
                  var still = {};
                  var any = false;
                  var types = ['keyup', 'click'];
                  for (var i = 0; i < types.length; i++) {
                     var t = types[i], fn = own[t];
                     if (!fn) { continue; }
                     try { $(document).off(t, fn); } catch (eOff) {}
                     if (stillRegistered(t, fn)) {
                        counters.remove_failed++;
                        still[t] = fn; any = true;
                     } else {
                        counters.removed++;
                        // One bounded receipt per page generation at the first real delivery.
                        if (counters.removed === 1) { jslog(TAG + ' DELIVERED #1 owned story keyup/click handler removed at destroy (stock leaked it)'); }
                     }
                  }
                  this._aocV459Owned = any ? still : null;
               }
            } catch (e) {}
            return this._super();
         }
      });
      App.StonehearthSelectGameStoryView.proto();   // M12: flush lazy reopen
      jslog(TAG + ' INSTALLED (exakt ett keyup+click-par per storyvy, verifierad borttagning vid destroy)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 1000);
      }
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v459_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch: v459_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 836f9918 */
