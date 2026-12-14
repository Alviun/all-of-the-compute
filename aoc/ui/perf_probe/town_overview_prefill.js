(window._aocUiEntries = window._aocUiEntries || []).push('town_overview_prefill');
// The town overview fetches its immigration goals and default-storage list
// with per-open RPC round trips, so those fields fill visibly later than the
// rest of the page. This keeps a page-lifetime cache of the last known values
// per pipeline and prefills a newly opened view immediately; the stock
// fetches still run on every open and overwrite the prefill with fresh data.
// A one-shot seed at game load makes even the first open instant. The two
// pipelines are cached and refreshed independently and never expire on time;
// a cache miss leaves the stock flow untouched.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH town_prefill';

   var CACHE = {
      immigration: null,   // { food, net_worth }
      town: null           // last _townDataChanged payload
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function protoOf(View) {
      try {
         if (typeof View.proto === 'function') { return View.proto(); }
      } catch (e) {}
      return View.prototype;
   }

   function src(fn) {
      try { return Function.prototype.toString.call(fn); } catch (e) { return ''; }
   }

   function install() {
      var View = App.StonehearthTownView;
      var p = protoOf(View);
      // Source-check only the method this patch wraps. init is left alone
      // (and may already be wrapped by other patches of ours), so it is not
      // a valid sentinel target.
      var tsrc = src(p._townDataChanged);
      if (tsrc.indexOf('data.town_bonuses') < 0 || tsrc.indexOf('data.default_storage') < 0) {
         throw '_townDataChanged body is not the expected stock shape';
      }

      View.reopen({
         // Every payload, stock or prefill, refreshes the cache.
         _townDataChanged: function (data) {
            if (data) { CACHE.town = data; }
            return this._super.apply(this, arguments);
         },
         // The stock RPC sets these; mirror them into the cache when they
         // change. Observers run synchronously inside set() and fire once
         // per property, so merge field by field: a defined value may never
         // be overwritten by an undefined read of the not-yet-set sibling.
         _sperfCacheImmigration: function () {
            var food = this.get('foodImmigrationRequirement');
            var netWorth = this.get('netWorthImmigrationRequirement');
            var entry = CACHE.immigration || {};
            if (food !== undefined) { entry.food = food; }
            if (netWorth !== undefined) { entry.net_worth = netWorth; }
            if (entry.food !== undefined || entry.net_worth !== undefined) {
               CACHE.immigration = entry;
            }
         }.observes('foodImmigrationRequirement', 'netWorthImmigrationRequirement'),
         didInsertElement: function () {
            var ret = this._super.apply(this, arguments);
            // Prefill only fields the stock fetches have not filled yet, so
            // fresh data is never overwritten by older cache.
            try {
               // Copy the cached values to locals BEFORE the first set():
               // the mirroring observer runs synchronously inside set() and
               // rewrites CACHE.immigration between these two lines.
               var imm = CACHE.immigration;
               if (imm && this.get('foodImmigrationRequirement') === undefined) {
                  var immFood = imm.food;
                  var immNetWorth = imm.net_worth;
                  this.set('foodImmigrationRequirement', immFood);
                  this.set('netWorthImmigrationRequirement', immNetWorth);
               }
               if (CACHE.town && this._defaultStorage === undefined) {
                  this._townDataChanged(CACHE.town);
               }
            } catch (e) {
               jslog(TAG + ' prefill error: ' + e);
            }
            return ret;
         }
      });

      // One-shot seed so the first open is also prefilled. Each pipeline
      // seeds independently; failures leave the stock flow untouched.
      setTimeout(function () {
         try {
            if (!CACHE.immigration) {
               radiant.call('stonehearth:get_current_immigration_requirements')
                  .done(function (response) {
                     if (response && !CACHE.immigration) {
                        CACHE.immigration = { food: response.food, net_worth: response.net_worth };
                     }
                  });
            }
            if (!CACHE.town) {
               radiant.call('stonehearth:get_town')
                  .done(function (response) {
                     if (!response || !response.result || CACHE.town) { return; }
                     var seedTrace = new StonehearthDataTrace(response.result,
                        { 'town_bonuses': { '*': {} }, 'default_storage': { '*': {} } });
                     seedTrace.progress(function (data) {
                        if (!CACHE.town && data) {
                           CACHE.town = data;
                        }
                        try { seedTrace.destroy(); } catch (e) {}
                     });
                  });
            }
         } catch (e2) {}
      }, 10000);
   }

   var tries = 0;
   function arm() {
      var View = typeof App !== 'undefined' && App.StonehearthTownView;
      if (!View || !View.reopen || typeof Ember === 'undefined'
            || typeof StonehearthDataTrace === 'undefined') {
         tries++;
         if (tries < 60) { setTimeout(arm, 1000); }
         else { jslog(TAG + ' SKIPPED (town view class did not become available)'); }
         return;
      }
      try {
         install();
         jslog(TAG + ' INSTALLED (per-pipeline cache + one-shot seed)');
      } catch (err) {
         jslog(TAG + ' SKIPPED (' + err + ')');
      }
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o && o['mods.aoc.patches_enabled'] === false) {
               jslog(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            arm();
         })
         .fail(function () {
            jslog(TAG + ' gate RPC fail, fail-closed, patch NOT applied');
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c6aa7fef */
