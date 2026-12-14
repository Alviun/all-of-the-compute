(window._aocUiEntries = window._aocUiEntries || []).push('v1434_hidden_palettes');
// V-1434: ACE's Craft & Place view (place_item.js) walks every recipe of every job on each job-controller update,
// also while it is hidden, where ACE then publishes nothing; the Fence tool (fence_mode.js) does the same after its
// first opening. While a view is hidden the walk is deferred behind a flag and run once, from the job controller's
// current data, when the view is shown. The walks read only that data, the job constants and the catalog, so the
// shown contents and the publications are the game's own. The fence walk overwrites every segment it finds and ACE
// never removes a recipe from a job's list (ace_job_info_controller.lua:273), so one deferred walk leaves the same
// segment values. Exact ACE bodies only (FNV-1a of the whitespace-free source); kill switches v1434_fix (Craft &
// Place) and v1434_fence (Fence); client-local. ES5 for Chromium 55.
// V-1586 (kill switch v1586_fix, its own part below, installed after the Craft & Place part): while the view is shown
// on its Place tab, the Craft & Place list's walks and publications wait for the Craft & Place tab.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1434';
   var C = {
      deferred: 0, shown_walks: 0, visible_walks: 0,
      fence_deferred: 0, fence_shown_walks: 0, fence_visible_walks: 0,
      place_state: 'not installed', fence_state: 'not installed',
      craft_deferred: 0, craft_reveals_deferred: 0, craft_flushes: 0, craft_state: 'not installed'
   };
   var api = { counters: C, cell_active: false };
   window._aocV1434 = api;

   var PIN_PLACE_UPDATE = '3adb5378:1692';
   var PIN_PLACE_REVEAL = '79aedb35:203';
   var PIN_FENCE_UPDATE = '49b12e97:1442';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   // Ember 1.8 keeps a _super-calling body on wrappedFunction.
   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      try { return real ? real.toString() : null; } catch (e) { return null; }
   }
   function pin(fn) {
      var s = String(realBody(fn)).replace(/\s+/g, '');
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h = Math.imul(h ^ s.charCodeAt(i), 16777619) >>> 0;
      }
      return h.toString(16) + ':' + s.length;
   }
   api.pin = pin;

   // One bounded row per page, and only for a deferred walk that would have visited recipes (a crafter with members).
   var booked = false;
   function receipt(what) {
      if (booked) { return; }
      var d, any = false;
      try { d = App.jobController.getJobControllerData(); } catch (e) { d = null; }
      if (d && d.jobs) {
         for (var k in d.jobs) {
            if (d.jobs.hasOwnProperty(k) && d.jobs[k] && d.jobs[k].recipe_list && d.jobs[k].num_members > 0) { any = true; break; }
         }
      }
      if (!any) { return; }
      booked = true;
      log('V1434 DELIVERED #1 the hidden ' + what + ' did not walk the recipes of a job update');
   }

   function installPlace() {
      var P = App.StonehearthPlaceItemView;
      var proto;
      try { proto = P.proto(); } catch (e) { return 'skipped: no prototype'; }
      if (proto._aocV1434) { return 'already installed'; }
      var walk = proto._updateCraftableItems, reveal = proto._reactToVisibilityChanged;
      if (typeof walk !== 'function' || typeof reveal !== 'function') { return 'skipped: a method is missing'; }
      if (pin(walk) !== PIN_PLACE_UPDATE || pin(reveal) !== PIN_PLACE_REVEAL) { return 'skipped: not the pinned ACE bodies'; }
      P.reopen({
         _aocV1434: true,
         _updateCraftableItems: function () {
            if (!this.get('isVisible')) {
               // ACE publishes nothing while hidden; the walk waits for the next show
               this._aocV1434Dirty = true;
               C.deferred++;
               receipt('Craft & Place palette');
               return;
            }
            this._aocV1434Dirty = false;
            C.visible_walks++;
            return this._super.apply(this, arguments);
         },
         _reactToVisibilityChanged: function () {
            if (this._aocV1434Dirty && this.get('isVisible')) {
               // ACE's observer publishes both palettes; the craft list comes from the deferred walk, which publishes
               // it itself because the view is visible now. A walk that found no job data keeps the old list, which
               // ACE's observer would still have published.
               this._aocV1434Dirty = false;
               C.shown_walks++;
               this._palette.stonehearthItemPalette('updateItems', this._placeableItems);
               var before = this._craftableItems;
               walk.call(this);
               if (this._craftableItems === before) {
                  this._craftPalette.stonehearthItemPalette('updateItems', this._craftableItems);
               }
               return;
            }
            return this._super.apply(this, arguments);
         }.observes('isVisible')
      });
      P.proto();   // flush the lazy reopen
      return 'installed';
   }

   function installFence() {
      var F = App.AceBuildFenceModeView;
      var proto;
      try { proto = F.proto(); } catch (e) { return 'skipped: no prototype'; }
      if (proto._aocV1434Fence) { return 'already installed'; }
      var walk = proto._updateAvailability;
      if (typeof walk !== 'function') { return 'skipped: _updateAvailability is missing'; }
      if (pin(walk) !== PIN_FENCE_UPDATE) { return 'skipped: not the pinned ACE body'; }
      F.reopen({
         _aocV1434Fence: true,
         _updateAvailability: function () {
            // before the first opening ACE's walk returns at once (no segments yet): left to it
            if (this._segments && !this.get('isVisible')) {
               this._aocV1434FenceDirty = true;
               C.fence_deferred++;
               receipt('Fence tool');
               return;
            }
            this._aocV1434FenceDirty = false;
            C.fence_visible_walks++;
            return this._super.apply(this, arguments);
         },
         _aocV1434FenceShown: function () {
            if (this._aocV1434FenceDirty && this.get('isVisible')) {
               C.fence_shown_walks++;
               this._updateAvailability();
            }
         }.observes('isVisible')
      });
      F.proto();
      return 'installed';
   }

   function log1586(msg) {
      try { console.log('[aoc] ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', '[aoc] ' + msg); } catch (e2) {}
   }

   // ---- V-1586 (kill switch v1586_fix): the Craft & Place list waits for its own tab ---------------------------------
   // ACE builds the Craft & Place list whenever the view is shown and walks every recipe of every job on each job
   // update, also while the view stands on its Place (storage) tab, where the list is not shown. While the view is
   // shown on another tab, a job update's walk and the reveal's publication of the list wait behind a flag; the
   // Place list is published as ACE does. Clicking the Craft & Place tab runs the walk once from the job controller's
   // current data and publishes it (ACE's own walk through the reopened chain, so V-1434's flag is cleared too). On
   // the Craft & Place tab and while the view is hidden (V-1434's part) everything is as before.
   var CRAFT_TAB = 'craftAndPlaceItemTab';
   function craftTabShown() {
      return typeof lastPlaceItemTabPage !== 'undefined' && lastPlaceItemTabPage === CRAFT_TAB;
   }
   var craftBooked = false;
   function craftReceipt() {
      if (craftBooked || api.cell_active) { return; }
      var d, any = false;
      try { d = App.jobController.getJobControllerData(); } catch (e) { d = null; }
      if (d && d.jobs) {
         for (var k in d.jobs) {
            if (d.jobs.hasOwnProperty(k) && d.jobs[k] && d.jobs[k].recipe_list && d.jobs[k].num_members > 0) { any = true; break; }
         }
      }
      if (!any) { return; }
      craftBooked = true;
      log1586('V1586 DELIVERED #1 the Craft & Place list waited for its tab');
   }
   function installCraftTab(placeInstalled) {
      var P = App.StonehearthPlaceItemView;
      var proto;
      try { proto = P.proto(); } catch (e) { return 'skipped: no prototype'; }
      if (proto._aocV1586) { return 'already installed'; }
      if (typeof proto.didInsertElement !== 'function' || typeof proto._updateCraftableItems !== 'function' || typeof proto._reactToVisibilityChanged !== 'function') { return 'skipped: a method is missing'; }
      // over V-1434's part the ACE bodies were pinned there; alone, pin them here
      if (!placeInstalled && (pin(proto._updateCraftableItems) !== PIN_PLACE_UPDATE || pin(proto._reactToVisibilityChanged) !== PIN_PLACE_REVEAL)) { return 'skipped: not the pinned ACE bodies'; }
      P.reopen({
         _aocV1586: true,
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            var self = this;
            try {
               this.$('.tab[tabPage="' + CRAFT_TAB + '"]').on('click.aocV1586', function () { self._aocV1586Flush(); });
            } catch (e) {}
            return r;
         },
         _aocV1586Flush: function () {
            if (this._aocV1586Dirty && this.get('isVisible') && craftTabShown()) {
               this._aocV1586Dirty = false;
               C.craft_flushes++;
               this._updateCraftableItems();
            }
         },
         _updateCraftableItems: function () {
            if (this.get('isVisible') && !craftTabShown()) {
               this._aocV1586Dirty = true;
               C.craft_deferred++;
               craftReceipt();
               return;
            }
            return this._super.apply(this, arguments);
         },
         _reactToVisibilityChanged: function () {
            if (this.get('isVisible') && !craftTabShown()) {
               // the Place list as ACE publishes it; the Craft & Place list waits for its tab
               this._aocV1586Dirty = true;
               C.craft_reveals_deferred++;
               craftReceipt();
               this._palette.stonehearthItemPalette('updateItems', this._placeableItems);
               return;
            }
            var r = this._super.apply(this, arguments);
            if (this._aocV1586Dirty && this.get('isVisible')) { this._aocV1586Flush(); }
            return r;
         }.observes('isVisible')
      });
      P.proto();
      return 'installed';
   }

   function start(cfg) {
      var wantPlace = cfg.v1434_fix !== false, wantFence = cfg.v1434_fence !== false, wantCraft = cfg.v1586_fix !== false;
      if (!wantPlace) { C.place_state = 'skipped: kill switch'; log('SKIPPED Craft & Place (kill switch v1434_fix)'); }
      if (!wantCraft) { C.craft_state = 'skipped: kill switch'; log1586('PATCH v1586_fix SKIPPED (kill switch mods.aoc.v1586_fix=false)'); }
      if (!wantFence) { C.fence_state = 'skipped: kill switch'; log('SKIPPED Fence (kill switch v1434_fence)'); }
      var tries = 0;
      // ACE's mode views are created after the game has loaded (mode_manager.js addCustomMode), long after this
      (function poll() {
         if (typeof App !== 'undefined') {
            if (wantPlace && App.StonehearthPlaceItemView && App.StonehearthPlaceItemView.reopen) {
               wantPlace = false;
               C.place_state = installPlace();
               log((C.place_state === 'installed' ? 'INSTALLED' : 'SKIPPED') + ' Craft & Place (' + C.place_state + ')');
            }
            // after the Craft & Place part (it pins ACE's bodies and is reopened first)
            if (wantCraft && !wantPlace && App.StonehearthPlaceItemView && App.StonehearthPlaceItemView.reopen) {
               wantCraft = false;
               try { C.craft_state = installCraftTab(C.place_state === 'installed'); } catch (eC) { C.craft_state = 'skipped: install fault ' + eC; }
               log1586('PATCH v1586_fix ' + (C.craft_state === 'installed' ? 'INSTALLED (the Craft & Place list waits for its own tab while the view shows its Place tab; default on, kill switch mods.aoc.v1586_fix=false)' : 'SKIPPED (' + C.craft_state + ')'));
            }
            if (wantFence && App.AceBuildFenceModeView && App.AceBuildFenceModeView.reopen) {
               wantFence = false;
               C.fence_state = installFence();
               log((C.fence_state === 'installed' ? 'INSTALLED' : 'SKIPPED') + ' Fence (' + C.fence_state + ')');
            }
         }
         if (!wantPlace && !wantFence && !wantCraft) { return; }
         if (++tries < 90) { setTimeout(poll, 250); return; }
         if (wantPlace) { C.place_state = 'skipped: no ACE view'; log('SKIPPED Craft & Place (no ACE StonehearthPlaceItemView)'); }
         if (wantFence) { C.fence_state = 'skipped: no ACE view'; log('SKIPPED Fence (no ACE AceBuildFenceModeView)'); }
         if (wantCraft) { C.craft_state = 'skipped: no ACE view'; log1586('PATCH v1586_fix SKIPPED (no ACE StonehearthPlaceItemView)'); }
      })();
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
               start(cfg);
            })
            .fail(function () { });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9af16fdd */
