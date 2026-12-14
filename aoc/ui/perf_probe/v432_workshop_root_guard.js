(window._aocUiEntries = window._aocUiEntries || []).push('v432_workshop_root_guard');
(function () {
   'use strict';

   /*
      V-432 rootless workshop teardown. Default ON since v0.78.0 (G-752);
      an explicit mods.aoc.v432_fix=false is the kill switch.

      OPERATOR REPORT (2026-08-27, release-949 x64): closing the
      promote/crafter window raised

        Uncaught TypeError: Cannot read property 'find' of undefined
          at _destroyModifyOrderDiv (show_team_workshop.js:725)
          at _reactToVisibilityChanged (show_team_workshop.js:286)
          at closeAllModalsRecursively ...

      and left overlay elements covering part of the screen.

      THE DEFECT IS ACE's, at show_team_workshop.js:722-731:

         _destroyModifyOrderDiv: function() {
            var self = this;
            self._isModifyingOrder = false;
            var modifyDif = self.$().find('.modifyOrder');   // <- rootless
            ...

      `self.$()` returns undefined once the view has no element, so
      `.find` throws. ACE's own hidden branch (:286) calls it
      unconditionally, and the method has eight call sites in that file.
      Reachability therefore does not require AOC.

      WHY A SINGLE GUARD IS NOT ENOUGH (G-550). Ember 1.8's preRender
      state returns undefined from `$` EVEN WITH a selector
      (ember-1.8.1.js:40998-41000, 42543-42545). Guarding only
      _destroyModifyOrderDiv would move the same failure one line down,
      to ACE's `self.$('.tooltipstered').tooltipster('hide')` at :287.
      So two narrow guards compose:

        1. _destroyModifyOrderDiv -- protects all eight call sites.
        2. _reactToVisibilityChanged -- returns before BOTH of ACE's
           DOM cleanups, but only in the exact hidden-and-rootless case.

      The throw also explains the covered squares: it fires at :725,
      before `modifyDif.remove()` at :728, so teardown aborts midway and
      the overlay stays on screen.

      NOT R-399. That ID owns a stale `tooltipstered` class reaching
      ACE:287; this owns a rootless `self.$()` reaching ACE:725.
      Different preconditions, different failure sites.

      Nothing here swallows any other exception, and no ACE body is
      copied: the originals are still called, exactly once, whenever a
      root exists.
   */

   var TAG = '[aoc] PATCH v432_fix';

   var counters = {
      destroy_calls: 0, destroy_rootless: 0, destroy_delegated: 0,
      vis_calls: 0, vis_rootless: 0, vis_delegated: 0,
      install_state: 'ej installerad'
   };
   window._aocV432 = { counters: counters };

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   // Ember 1.8 hides a _super-calling body behind superWrapper; the
   // original sits on wrappedFunction (the V-399 lesson).
   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      try { return real ? real.toString() : null; } catch (e) { return null; }
   }

   function carries(src, tokens) {
      if (!src) { return false; }
      for (var i = 0; i < tokens.length; i++) {
         if (src.indexOf(tokens[i]) === -1) { return false; }
      }
      return true;
   }

   // The one question both guards ask. Kept in one place so the two
   // cannot drift apart, and defensive because $ itself may throw in a
   // destroyed view.
   function hasRoot(view) {
      try {
         var el = view.$();
         return !!(el && el.length);
      } catch (e) {
         return false;
      }
   }

   var DESTROY_TOKENS = [
      'self._isModifyingOrder = false',
      "self.$().find('.modifyOrder')",
      'modifyDif.remove()'
   ];
   // The default-on WORKSHOP_VISGUARD (workshop_visguard.js) reopens the same
   // method with an element-less no-op that delegates through _super; Ember's
   // superWrapper then hides ACE's body behind it. That chain is ours and
   // legitimate (the player-lane seam collision seen in session 2), so it is
   // accepted alongside the bare ACE body. Guard 1 stays semantically exact:
   // rootless -> flag + undefined, rooted -> the installed chain once.
   var DESTROY_TOKENS_VISGUARD = [
      'if (!this.$())',
      'this._isModifyingOrder = false',
      'this._super.apply(this, arguments)'
   ];
   // The visibility body must be ACE's, OR the V-399-wrapped chain that
   // ends up calling it. V-399 wraps this exact method, so both shapes
   // are legitimate here; anything else is foreign and we stay out.
   var VIS_TOKENS_ACE = [
      'self._destroyModifyOrderDiv()',
      "self.$('.tooltipstered').tooltipster('hide')"
   ];
   var VIS_TOKENS_V399 = [
      'scrubStale',
      '_super'
   ];

   function install() {
      if (typeof App === 'undefined' || !App.StonehearthTeamCrafterView) {
         return false;
      }
      var proto;
      try { proto = App.StonehearthTeamCrafterView.proto(); } catch (e) { return false; }
      if (!proto) { return false; }
      if (proto._aocV432) { return true; }

      if (typeof proto._destroyModifyOrderDiv !== 'function'
            || typeof proto._reactToVisibilityChanged !== 'function') {
         // ACE absent, or a replacement that does not carry these at
         // all: nothing to guard, stay out.
         counters.install_state = 'skipped: metoder saknas (ACE av eller frammande vy)';
         log('SKIPPED (metoder saknas -- ACE av eller frammande vy)');
         return true;
      }

      var desSrc = realBody(proto._destroyModifyOrderDiv);
      var desIsAce = carries(desSrc, DESTROY_TOKENS);
      var desIsVisguard = !desIsAce && carries(desSrc, DESTROY_TOKENS_VISGUARD);
      if (!desIsAce && !desIsVisguard) {
         counters.install_state = 'skipped: destroy-kropp driftad';
         log('SKIPPED (_destroyModifyOrderDiv-kroppen driftad -- stock behalls)');
         return true;
      }

      var visSrc = realBody(proto._reactToVisibilityChanged);
      var visIsAce = carries(visSrc, VIS_TOKENS_ACE);
      var visIsV399 = carries(visSrc, VIS_TOKENS_V399);
      if (!visIsAce && !visIsV399) {
         counters.install_state = 'skipped: visibility-kropp okand';
         log('SKIPPED (_reactToVisibilityChanged-kroppen okand -- frammande wrapper)');
         return true;
      }

      var origDestroy = proto._destroyModifyOrderDiv;
      var origVis = proto._reactToVisibilityChanged;

      App.StonehearthTeamCrafterView.reopen({
         _aocV432: true,
         // The unguarded original, so the cell can prove the rootless
         // input really does throw without it. A "no throw" result is
         // meaningless unless the same input throws unguarded.
         _aocV432OrigDestroy: origDestroy,

         // GUARD 1. Protects all eight ACE call sites. Stock's first
         // action is the flag, so it is performed either way; the
         // return value is preserved exactly (true when a div was
         // removed, undefined otherwise), because :222 branches on it.
         _destroyModifyOrderDiv: function () {
            counters.destroy_calls++;
            if (!hasRoot(this)) {
               counters.destroy_rootless++;
               // One bounded receipt per page at the first real delivery.
               if (counters.destroy_rootless === 1) { log('DELIVERED #1 rootless _destroyModifyOrderDiv guarded (stock would have thrown)'); }
               this._isModifyingOrder = false;
               return undefined;
            }
            counters.destroy_delegated++;
            return origDestroy.apply(this, arguments);
         },

         // GUARD 2. Only the hidden-and-rootless case returns early --
         // and it must, because ACE's hidden branch does TWO rootless
         // DOM operations (:286 and :287) and guarding just the first
         // moves the throw to the second. Every other state delegates
         // the existing chain exactly once. App.View has no work on the
         // hidden branch, so nothing of the base is lost.
         _reactToVisibilityChanged: function () {
            counters.vis_calls++;
            var hidden = false;
            try { hidden = !this.get('isVisible'); } catch (e) { hidden = false; }
            if (hidden && !hasRoot(this)) {
               counters.vis_rootless++;
               this._isModifyingOrder = false;
               return undefined;
            }
            counters.vis_delegated++;
            return origVis.apply(this, arguments);
         }.observes('isVisible')
      });
      App.StonehearthTeamCrafterView.proto();   // flush the lazy reopen

      counters.install_state = 'installerad (vis=' + (visIsAce ? 'ace' : 'v399') + ', destroy=' + (desIsAce ? 'ace' : 'visguard') + ')';
      log('INSTALLED (rotvakt for _destroyModifyOrderDiv + hidden-grenen; vis-kropp='
         + (visIsAce ? 'ACE' : 'V-399-kedja') + ', destroy-kropp=' + (desIsAce ? 'ACE' : 'visguard-kedja') + ')');
      return true;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               // Loud, classifiable skip rows (boot_check's intentional
               // categories) so a kill-switch or master-off boot leaves a
               // receipt instead of silence (R328 false leg, G-751). Only an
               // explicit false disables the fix; a missing key installs.
               if (cfg.patches_enabled === false) { log('SKIPPED (patches disabled -- baseline mode)'); return; }
               if (cfg.v432_fix === false) { log('SKIPPED (kill switch: v432_fix=false)'); return; }
               /*
                  DETERMINISTIC SEAM ORDER (the L3 lesson). This guard
                  accepts V-399's wrapped visibility body -- but V-399's
                  own exact-body guard does NOT accept ours. When both
                  are enabled and V-432 wins the install race, V-399
                  reads a drifted body and falls back to stock: enabling
                  V-432 silently disables a shipped fix. So when V-399
                  is expected, V-432 waits for its marker and installs
                  ON TOP of it (ACE -> V-399 -> V-432), which both
                  guards accept. A capped wait keeps a broken V-399 from
                  holding this guard hostage; the timeout case installs
                  anyway and says so.
               */
               var v399Expected = (cfg.v399_fix !== false);
               var tries = 0;
               (function poll() {
                  if (v399Expected && tries < 45) {
                     var v399Done = false;
                     try {
                        var p = App.StonehearthTeamCrafterView
                           && App.StonehearthTeamCrafterView.proto();
                        v399Done = !!(p && p._aocV399 === true);
                     } catch (e) {}
                     if (!v399Done) {
                        tries++;
                        setTimeout(poll, 1000);
                        return;
                     }
                  } else if (v399Expected && tries === 45) {
                     log('VARNING: v399 forvantad men ej installerad efter 45s -- installerar anda');
                  }
                  if (install()) { return; }
                  if (++tries < 90) { setTimeout(poll, 1000); }
                  else {
                     counters.install_state = 'skipped: vyn dok aldrig upp';
                     log('SKIPPED efter ' + tries + ' forsok (StonehearthTeamCrafterView saknas)');
                  }
               })();
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 594f8c3a */
