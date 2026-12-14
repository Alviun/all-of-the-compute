(window._aocUiEntries = window._aocUiEntries || []).push('v066_shadow_shim');
// Compare the transient recipe store with the stock TeamCrafter model.
// Transport and rendered consumer state are measured separately.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v066_shadow_shim';
   var tries = 0;
   var MAX_TRIES = 60;

   var C = {
      snapshots: 0,
      storePayloads: 0,
      compares: 0,
      matches: 0,
      mismatches: 0,
      nilStore: 0,
      rpcFail: 0,
      traceErr: 0,
      snapshotErr: 0,
      retrofits: 0,
      awaitingRoot: 0,
      retrofitRoots: 0,
      teardowns: 0,
      observerPasses: 0,
      consumerDigests: 0,
      consumerErr: 0
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function summary() {
      try { jslog(TAG + ' SUMMARY ' + JSON.stringify(C)); } catch (e) {}
   }

   // Sort object keys so insertion order does not affect comparisons.
   function canonical(v) {
      // Keep null and undefined distinct in canonical comparisons.
      if (v === undefined) { return 'undef'; }
      if (v === null) { return 'null'; }
      if (typeof v !== 'object') { return JSON.stringify(v); }
      if (Object.prototype.toString.call(v) === '[object Array]') {
         var parts = [];
         for (var i = 0; i < v.length; i++) { parts.push(canonical(v[i])); }
         return '[' + parts.join(',') + ']';
      }
      var keys = [];
      for (var k in v) { if (v.hasOwnProperty(k)) { keys.push(k); } }
      keys.sort();
      var out = [];
      for (var j = 0; j < keys.length; j++) {
         out.push(JSON.stringify(keys[j]) + ':' + canonical(v[keys[j]]));
      }
      return '{' + out.join(',') + '}';
   }

   function hashString(s) {
      var h = 2166136261;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h += (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24);
      }
      return ('00000000' + (h >>> 0).toString(16)).slice(-8);
   }

   function diffPaths(a, b, path, out, limit) {
      if (out.length >= limit) { return; }
      var ta = Object.prototype.toString.call(a);
      var tb = Object.prototype.toString.call(b);
      if (ta !== tb) { out.push(path + ' TYP ' + ta + '<>' + tb); return; }
      if (typeof a !== 'object' || a === null) {
         if (a !== b) { out.push(path + ' ' + JSON.stringify(a) + '<>' + JSON.stringify(b)); }
         return;
      }
      var k;
      for (k in a) {
         if (!a.hasOwnProperty(k)) { continue; }
         if (out.length >= limit) { return; }
         if (!b || !b.hasOwnProperty(k)) { out.push(path + '.' + k + ' ROOT-ONLY'); }
         else { diffPaths(a[k], b[k], path + '.' + k, out, limit); }
      }
      for (k in b) {
         if (!b.hasOwnProperty(k)) { continue; }
         if (out.length >= limit) { return; }
         if (!a || !a.hasOwnProperty(k)) { out.push(path + '.' + k + ' STORE-ONLY'); }
      }
   }

   // Root and store progress may arrive in either order.
   function tryCompare(self) {
      if (!self._sperfRootDigest || !self._sperfStoreDigest) { return; }
      if (self._sperfRootEpoch !== self._sperfEpoch
            || self._sperfStoreEpoch !== self._sperfEpoch) { return; }
      C.compares++;
      var alias = self._sperfAlias || '?';
      if (self._sperfRootDigest === self._sperfStoreDigest) {
         C.matches++;
         jslog(TAG + ' DIGEST MATCH ' + alias + ' len=' + self._sperfRootDigest.length
            + ' rootSeq=' + self._sperfRootSeq);
      } else {
         C.mismatches++;
         jslog(TAG + ' DIGEST MISMATCH ' + alias + ' rootLen=' + self._sperfRootDigest.length
            + ' storeLen=' + self._sperfStoreDigest.length);
         try {
            var diffs = [];
            diffPaths(JSON.parse(self._sperfRootDigest), JSON.parse(self._sperfStoreDigest),
               'rl', diffs, 8);
            for (var di = 0; di < diffs.length; di++) {
               jslog(TAG + ' DIFF ' + alias + ' ' + diffs[di]);
            }
         } catch (e9) { jslog(TAG + ' diff error: ' + e9); }
      }
      summary();
   }

   function teardown(self) {
      if (self._sperfToreDown) { return; }
      self._sperfToreDown = true;
      self._sperfEpoch = (self._sperfEpoch || 0) + 1;
      if (self._sperfAwaitingRoot) {
         self._sperfAwaitingRoot = false;
         if (C.awaitingRoot > 0) { C.awaitingRoot--; }
      }
      if (self._sperfShadowTrace) {
         try { self._sperfShadowTrace.destroy(); } catch (e) {}
         self._sperfShadowTrace = null;
      }
      C.teardowns++;
   }

   function armStore(self) {
      if (self._sperfStoreReq || self._sperfShadowTrace || !self._sperfAlias) { return; }
      self._sperfStoreReq = true;
      self._sperfEpoch = self._sperfEpoch || 0;
      var epoch = self._sperfEpoch;
      var alias = self._sperfAlias;
      radiant.call('aoc:sperf_get_recipe_store', alias)
         .done(function (resp) {
            if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
            self._sperfStoreReq = false;
            if (!resp || !resp.store) {
               C.nilStore++;
               jslog(TAG + ' no store for ' + alias + ' (server probe may be disabled)');
               summary();
               return;
            }
            try {
               self._sperfShadowTrace = new RadiantTrace();
               var sperfChain = self._sperfShadowTrace.traceUri(resp.store,
                  { 'recipe_list': { '*': { 'recipes': { '*': { 'recipe': {} } } } } })
                  .progress(function (data) {
                     if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
                     var shadow = data && data.recipe_list;
                     if (!shadow) { return; }
                     try {
                        self._sperfStoreDigest = canonical(shadow);
                        self._sperfStoreEpoch = epoch;
                        C.storePayloads++;
                        tryCompare(self);
                     } catch (e5) {
                        C.traceErr++;
                        jslog(TAG + ' payload error: ' + e5);
                     }
                  });
               // The trace chain needs an asynchronous failure path. A dead
               // store address must clear state and report,
               // never hang the pair silently. Feature-detected because the
               // RadiantTrace chain API predates deferred conventions.
               if (sperfChain && typeof sperfChain.fail === 'function') {
                  sperfChain.fail(function (err) {
                     if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
                     self._sperfStoreDigest = null;
                     if (self._sperfShadowTrace) {
                        try { self._sperfShadowTrace.destroy(); } catch (e7) {}
                        self._sperfShadowTrace = null;
                     }
                     C.traceErr++;
                     jslog(TAG + ' async trace failure (' + alias + '): ' + err);
                     summary();
                  });
               }
            } catch (e) {
               if (self._sperfShadowTrace) {
                  try { self._sperfShadowTrace.destroy(); } catch (e6) {}
                  self._sperfShadowTrace = null;
               }
               C.traceErr++;
               jslog(TAG + ' trace error (' + alias + '): ' + e);
               summary();
            }
         })
         .fail(function () {
            if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
            self._sperfStoreReq = false;
            C.rpcFail++;
            jslog(TAG + ' RPC error for ' + alias + ' (shadow mode remains inert)');
            summary();
         });
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthTeamCrafterView;
      if (!View || !View.reopen || App._sperfFps1Applied !== true) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (view or FPS1 sentinel did not become available)'); }
         return;
      }

      View.reopen({
         // Freeze the transport payload before synchronous observers mutate it.
         _setModel: function (model) {
            var self = this;
            try {
               if (model && model.recipe_list) {
                  self._sperfEpoch = self._sperfEpoch || 0;
                  self._sperfAlias = model.alias || self._sperfAlias;
                  self._sperfRootSeq = (self._sperfRootSeq || 0) + 1;
                  self._sperfRootDigest = canonical(model.recipe_list);
                  self._sperfRootEpoch = self._sperfEpoch;
                  C.snapshots++;
                  if (self._sperfAwaitingRoot) {
                      self._sperfAwaitingRoot = false;
                      if (C.awaitingRoot > 0) { C.awaitingRoot--; }
                      C.retrofitRoots++;
                  }
               } else {
                  // A model without recipe_list must not
                  // keep the previous digest alive for a later compare.
                  if (self._sperfRootDigest) {
                     self._sperfRootDigest = null;
                     C.rootCleared = (C.rootCleared || 0) + 1;
                  }
               }
            } catch (e) {
               C.snapshotErr++;
               jslog(TAG + ' snapshot error: ' + e);
            }
            var r = this._super.apply(this, arguments);
            try { tryCompare(self); } catch (e2) {}
            try { armStore(self); } catch (e3) {}
            return r;
         },

         _buildRecipeArray: function () {
            C.observerPasses++;
            this._sperfRecipePasses = (this._sperfRecipePasses || 0) + 1;
            var r = this._super.apply(this, arguments);
            var self = this;
            if (!self._sperfConsumerPending) {
               self._sperfConsumerPending = true;
               var epoch = self._sperfEpoch || 0;
               Ember.run.scheduleOnce('afterRender', function () {
                  self._sperfConsumerPending = false;
                  if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
                  try {
                     var digest = canonical({
                        recipes: self.get('recipes') || null,
                        allRecipes: self.allRecipes || null,
                        allCategories: self.allCategories || null,
                        materialsToQuery: self._materialsToQuery || null,
                        recipeListInitialized: self._recipeListInitialized === true
                     });
                     C.consumerDigests++;
                     jslog(TAG + ' CONSUMER ' + (self._sperfAlias || '?')
                        + ' pass=' + self._sperfRecipePasses
                        + ' len=' + digest.length + ' hash=' + hashString(digest));
                  } catch (e4) {
                     C.consumerErr++;
                     jslog(TAG + ' consumer error: ' + e4);
                  }
               });
            }
            return r;
         }.observes('model.recipe_list'),

         willDestroyElement: function () {
            teardown(this);
            return this._super.apply(this, arguments);
         },

         destroy: function () {
            teardown(this);
            return this._super.apply(this, arguments);
         }
      });

      // Existing views need a new root progress before transport comparison.
      var swept = 0;
      try {
         var views = Ember.View.views || {};
         for (var vid in views) {
            if (!views.hasOwnProperty(vid)) { continue; }
            var v = views[vid];
            if (v instanceof App.StonehearthTeamCrafterView
                  && !v.isDestroying && !v.isDestroyed) {
               try {
                  v._sperfAlias = v.get('model.alias') || v._sperfAlias;
                  if (v._sperfAlias) {
                     v._sperfAwaitingRoot = true;
                     C.retrofits++;
                     C.awaitingRoot++;
                     armStore(v);
                     swept++;
                  }
               } catch (e8) {}
            }
         }
      } catch (e7) {}
      jslog(TAG + ' INSTALLED (two-stage digest; stock authoritative; retrofit=' + swept
         + ' awaiting_root=' + C.awaitingRoot + ')');
      summary();
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v066_shadow')
                  .done(function (o2) {
                     if (o2['mods.aoc.v066_shadow'] !== true) { return; }
                     apply();
                  });
            })
            .fail(function () { /* Leave shadow mode inactive when configuration is unavailable. */ });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 69bd8c6c */
