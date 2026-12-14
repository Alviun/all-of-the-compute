(window._aocUiEntries = window._aocUiEntries || []).push('v458_buildmode_handlers');
(function () {
   'use strict';

   /*
      V-458 ACE BuildMode deletes every other mode_changed listener
      (gate mods.aoc.v458_fix, default ON since R-458/FIX) -- an ALL-OR-NONE
      double repair since C-674/G-739.

      HALF 1 (BuildMode). ACE's build_mode.js didInsertElement (:27-63) first
      registers the inherited unconditional mode_changed callback (:40-42) and
      then runs an unqualified `$(top).off('mode_changed')` (:55) before
      registering its own conditional callback. ModeManager inserts ZonesMode
      before BuildMode, so ZonesMode's cleanup, BuildMode's own first handler
      and every earlier third-party handler are removed deterministically while
      the publisher keeps firing. Form (Codex blue form,
      CODEX_EVIDENCE_TIER_REVIEW_2026-09-01): for the exact ACE body only,
      replace didInsertElement with the same body minus the directly removed
      stock registration, registering exactly ONE view-owned, uniquely
      namespaced conditional handler with ACE's `prevMode == 'build' || mode ==
      'build'` semantics unchanged. destroy removes only that namespace before
      delegating to the installed chain.

      HALF 2 (Place Item). Preserving the listeners exposes a second ACE defect
      (R314-R319): the start menu enters the custom mode 'place_item'
      (start_menu.json:54-58, custom_game_modes.json:17-20) while
      StonehearthPlaceItemView._onStateChanged (place_item.js:263-268, same in
      stock :58-63) hides the view whenever the mode is not the legacy 'place'.
      Pure ACE only works because BuildMode's broad off killed that listener
      first. Form: for the exact stock/ACE body only, the state guard keeps the
      view for 'place' and ACE's placeItemTypeGameMode ('place_item') and
      otherwise delegates to the original body (which hides).

      ALL OR NONE: both classes and both exact bodies are verified before any
      mutation; if either is unknown, foreign, drifted or already marked, NO
      half installs and ACE is left as is. Never an unqualified off; never
      another handler touched; BuildMode's prev/current semantics preserved.
   */

   var TAG = '[aoc] PATCH v458_fix';

   var counters = {
      inserts: 0, handlers_registered: 0, handler_fires: 0, state_changes: 0,
      destroys: 0, namespaces_removed: 0,
      place_calls: 0, place_kept: 0, place_delegated: 0,
      install_state: 'ej installerad'
   };
   var api = { counters: counters };
   window._aocV458 = api;

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   // Ember 1.8 hides a _super-calling body behind superWrapper; the original
   // sits on wrappedFunction (the V-399 lesson). ACE's didInsertElement does
   // not call _super, but the check stays uniform.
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

   // Every statement of the ACE BuildMode body, in order, so a drifted body is refused.
   var ACE_TOKENS = [
      'this._brokenBuildingDesignerView = self.addView(App.StonehearthBuildingDesignerTools)',
      'self._buildingDesignerView = self.addView(App.StonehearthBuildingDesignerTools3)',
      'this._miningView = self.addView(App.StonehearthMiningView)',
      "$(top).on('selected_sub_part_changed'",
      'self._selectedSubPart = change.selected_sub_part',
      "$(top).on('mode_changed', function(_, mode) {",
      "$(top).on('stonehearth_building_designer', function() {",
      "self._showBrokenBuildingDesignerView('editor')",
      "$(top).on('stonehearth_building_designer_new', function() {",
      'self._toggleBuildingDesignerView()',
      'var prevMode;',
      "$(top).off('mode_changed').on('mode_changed', function(_, mode) {",
      "if (prevMode == 'build' || mode == 'build') {",
      'prevMode = mode;',
      'this.hideAllViews();'
   ];
   // The whole stock/ACE Place Item state guard, compared exactly after
   // whitespace removal: any added condition or statement is drift.
   var EXACT_PLACE_BODY = "function(){varself=this;if(App.getGameMode()!='place'){self.hide();}}";
   function normalized(src) { return String(src).replace(/\s+/g, ''); }
   // Anything we have already touched, or a wrapper around us, is refused too.
   var FOREIGN_TOKENS = ['aocV458', '_aocV458'];

   var seq = 0;

   function placeItemMode() {
      return (typeof placeItemTypeGameMode === 'string' && placeItemTypeGameMode) ? placeItemTypeGameMode : 'place_item';
   }

   // Verification surface for the CEF cell: how many mode_changed handlers
   // are bound on top and how many of them are ours.
   api.handlerCensus = function () {
      var out = { total: 0, ours: 0, error: null };
      try {
         var ev = $._data(top, 'events');
         var list = (ev && ev.mode_changed) || [];
         out.total = list.length;
         for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].namespace && list[i].namespace.indexOf('aocV458') === 0) { out.ours++; }
         }
      } catch (e) { out.error = String(e); }
      return out;
   };

   function skip(state, msg) {
      counters.install_state = state;
      log('SKIPPED (' + msg + ' -- ingen halva installeras, stock/ACE behalls)');
      return true;
   }

   // Returns false while a class is still missing (caller polls), true when
   // done (installed or skipped).
   function install() {
      if (typeof App === 'undefined' || !App.StonehearthBuildModeView || !App.StonehearthPlaceItemView) {
         return false;
      }
      var bmProto, piProto;
      try { bmProto = App.StonehearthBuildModeView.proto(); piProto = App.StonehearthPlaceItemView.proto(); } catch (e) { return false; }
      if (!bmProto || !piProto) { return false; }
      if (bmProto._aocV458 && piProto._aocV458Place) { return true; }
      if (bmProto._aocV458 || piProto._aocV458Place) {
         return skip('skipped: halv installation funnen', 'bara en halva bar markor');
      }

      // ---- preflight both halves before any mutation ----
      var bmSrc = realBody(bmProto.didInsertElement);
      if (!carries(bmSrc, ACE_TOKENS)) {
         // Stock (no unqualified off, nothing to fix), a newer ACE, or a foreign replacement.
         return skip('skipped: didInsertElement-kroppen ar inte ACE:s exakta', 'BuildMode didInsertElement ar inte ACE:s exakta kropp');
      }
      var piOrig = piProto._onStateChanged;
      var piSrc = realBody(piOrig);
      if (typeof piOrig !== 'function' || !piSrc) {
         return skip('skipped: _onStateChanged saknas', 'PlaceItemView._onStateChanged saknas');
      }
      var f;
      for (f = 0; f < FOREIGN_TOKENS.length; f++) {
         if (bmSrc.indexOf(FOREIGN_TOKENS[f]) !== -1 || piSrc.indexOf(FOREIGN_TOKENS[f]) !== -1) {
            return skip('skipped: redan wrappad', 'en kropp bar redan en V-458-markor');
         }
      }
      if (normalized(piSrc) !== EXACT_PLACE_BODY) {
         return skip('skipped: _onStateChanged-kroppen ar inte stock/ACE:s exakta', 'PlaceItemView._onStateChanged ar inte stock/ACE:s exakta kropp');
      }

      // ---- HALF 1: BuildMode ----
      App.StonehearthBuildModeView.reopen({
         _aocV458: true,

         // ACE's body verbatim, except: the inherited unconditional
         // registration (:40-42) that ACE removed on the next line is not
         // registered at all, and the unqualified off is replaced by ONE
         // namespaced handler owned by this view instance.
         didInsertElement: function () {
            var self = this;
            counters.inserts++;

            this._brokenBuildingDesignerView = self.addView(App.StonehearthBuildingDesignerTools);
            self._buildingDesignerView = self.addView(App.StonehearthBuildingDesignerTools3);
            this._miningView = self.addView(App.StonehearthMiningView);

            $(top).on('selected_sub_part_changed', function (_, change) {
               self._selectedSubPart = change.selected_sub_part;
               self._onStateChanged();
            });

            // show the custom building editor
            $(top).on('stonehearth_building_designer', function () {
               self._showBrokenBuildingDesignerView('editor');
            });

            $(top).on('stonehearth_building_designer_new', function () {
               self._toggleBuildingDesignerView();
            });

            // ACE semantics: react only when entering or leaving build mode.
            // prevMode starts undefined exactly like ACE's closure variable.
            var prevMode;
            var ns = 'aocV458_' + (++seq);
            self._aocV458Ns = ns;
            $(top).on('mode_changed.' + ns, function (_, mode) {
               counters.handler_fires++;
               if (prevMode == 'build' || mode == 'build') {
                  counters.state_changes++;
                  self._onStateChanged();
               }
               prevMode = mode;
            });
            counters.handlers_registered++;

            this.hideAllViews();
         },

         // Remove exactly this view's namespace, then the installed chain
         // (ACE's destroy: _destroyTrace + _super).
         destroy: function () {
            counters.destroys++;
            if (this._aocV458Ns) {
               try { $(top).off('mode_changed.' + this._aocV458Ns); } catch (e) {}
               this._aocV458Ns = null;
               counters.namespaces_removed++;
            }
            return this._super.apply(this, arguments);
         }
      });
      App.StonehearthBuildModeView.proto();   // flush the lazy reopen

      // ---- HALF 2: Place Item state guard ----
      App.StonehearthPlaceItemView.reopen({
         _aocV458Place: true,
         _onStateChanged: function () {
            counters.place_calls++;
            var mode;
            try { mode = App.getGameMode(); } catch (e) { mode = undefined; }
            if (mode === 'place' || mode === placeItemMode()) {
               // The view was just shown for this very mode: stay visible.
               counters.place_kept++;
               // One bounded receipt per page at the first real delivery.
               if (counters.place_kept === 1) { log("DELIVERED #1 Place Item view kept visible in mode '" + mode + "'"); }
               return;
            }
            counters.place_delegated++;
            return piOrig.apply(this, arguments);   // stock/ACE body: hide
         }
      });
      App.StonehearthPlaceItemView.proto();   // flush the lazy reopen

      counters.install_state = 'installerad (bada halvorna)';
      log("INSTALLED (BuildMode didInsertElement: en namespace-agd mode_changed-handler, ingen okvalificerad off; PlaceItemView._onStateChanged: 'place' och '"
         + placeItemMode() + "' behaller vyn, allt annat gommer via originalet)");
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
               if (cfg.patches_enabled === false) { return; }
               // Default ON since R-458/FIX (G-744): R321 + R324/R322 closed the
               // whole paired contract. Explicit v458_fix=false is the kill switch.
               if (cfg.v458_fix === false) { log('SKIPPED (kill switch)'); return; }
               // The classes must be reopened BEFORE ModeManager inserts the
               // views; the mode views are created on the game page's ready
               // path, so poll briefly for both classes and install at once.
               var tries = 0;
               (function poll() {
                  if (install()) { return; }
                  if (++tries < 90) { setTimeout(poll, 250); }
                  else {
                     counters.install_state = 'skipped: klasserna dok aldrig upp';
                     log('SKIPPED efter ' + tries + ' forsok (StonehearthBuildModeView eller StonehearthPlaceItemView saknas -- ingen halva installeras)');
                  }
               })();
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5692bfc9 */
