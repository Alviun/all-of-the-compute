(window._aocUiEntries = window._aocUiEntries || []).push('v1502_mp_members');
// V-1502 (gate mods.aoc.v1502_fix, default on, kill switch mods.aoc.v1502_fix=false; client UI). The multiplayer menu's
// presence callback (ui/game/multiplayer_menu/multiplayer_menu.js _initializeMenu, the game's and ACE's copy alike)
// rebuilds its client list only when the NUMBER of players changed. When one player is replaced by another in the same
// presence update (host+B to host+C), the count is equal, C is added next to B, the list holds three and _updateParty
// hides Invite until the next change of members or names (Codex G-1398; research/archived_offline_20261213/v1502.cjs).
// Fix: while _initializeMenu registers that one callback, it is wrapped so the list is reset when a player in it is
// missing from the presence data; offline players stay because the presence data still has them. Everything else is
// the menu's own code. A menu whose _initializeMenu is not the known shape is left alone. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1502_fix';
   var counters = { wrapped: 0, calls: 0, resets: 0, faults: 0 };
   var api = window._aocV1502 = { counters: counters };
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   // a player in the list that the presence data no longer has
   function stale(clients, presenceData) {
      if (!clients || !presenceData || typeof presenceData !== 'object') { return false; }
      for (var id in clients) {
         if (Object.prototype.hasOwnProperty.call(clients, id) && !Object.prototype.hasOwnProperty.call(presenceData, id)) {
            return true;
         }
      }
      return false;
   }
   api.stale = stale;
   function wrapCallback(view, cb) {
      counters.wrapped++;
      return function (presenceData) {
         counters.calls++;
         try {
            if (!(view.isDestroying || view.isDestroyed) && stale(view._clients, presenceData)) {
               view._clients = {};
               counters.resets++;
            }
         } catch (e) { counters.faults++; }
         return cb.apply(this, arguments);
      };
   }
   api.wrapCallback = wrapCallback;
   function shapeOk(View) {
      var fn = View && View.proto && View.proto()._initializeMenu;
      if (typeof fn !== 'function') { return 'no _initializeMenu'; }
      var src = String(fn);
      if (src.indexOf("addChangeCallback('multiplayer_menu'") < 0) { return 'no multiplayer_menu callback'; }
      if (src.indexOf('Object.keys(presenceData).length != Object.keys(self._clients).length') < 0) { return 'no count check'; }
      return null;
   }
   api.shapeOk = shapeOk;
   function install(View) {
      if (View._aocV1502) { return; }
      var why = shapeOk(View);
      if (why) { jslog(TAG + ' SKIPPED (unknown menu shape: ' + why + ')'); return; }
      View._aocV1502 = true;
      View.reopen({
         _initializeMenu: function () {
            var view = this;
            var pc = window.App && App.presenceClient;
            var add = pc && pc.addChangeCallback;
            if (view._initialized || typeof add !== 'function') { return this._super.apply(this, arguments); }
            pc.addChangeCallback = function (key, cb) {
               var args = Array.prototype.slice.call(arguments);
               if (key === 'multiplayer_menu' && typeof cb === 'function') { args[1] = wrapCallback(view, cb); }
               return add.apply(this, args);
            };
            try {
               return this._super.apply(this, arguments);
            } finally {
               pc.addChangeCallback = add;
            }
         }
      });
      jslog(TAG + ' INSTALLED (the multiplayer menu resets its list when a listed player left the presence data; default on, kill switch mods.aoc.v1502_fix=false)');
   }
   api.install = install;
   var tries = 0;
   function arm() {
      tries++;
      if (window.App && App.StonehearthMultiplayerMenuView && App.StonehearthMultiplayerMenuView.reopen) {
         try { install(App.StonehearthMultiplayerMenuView); } catch (e) { jslog(TAG + ' SKIPPED (' + e + ')'); }
         return;
      }
      if (tries < 60) { setTimeout(arm, 1000); } else { jslog(TAG + ' SKIPPED (no multiplayer menu view)'); }
   }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   var waits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++waits > 30) { return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1 || master === false) { jslog(TAG + ' SKIPPED (' + (ok1 ? 'patches_enabled=false' : 'master gate unanswered') + ')'); return; }
         query('mods.aoc.v1502_fix', function (ok2, val) {
            if (!ok2) { jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1502_fix=false)'); return; }
            arm();
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4b4e581c */
