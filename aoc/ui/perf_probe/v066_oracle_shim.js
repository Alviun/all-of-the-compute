(window._aocUiEntries = window._aocUiEntries || []).push('v066_oracle_shim');
// Client-side recipe projection oracles with a two-level comparison contract.
// P0 (primary pass oracle): two clean headless consumer passes, one from
// the stock store tree and one from the candidate store tree, with the same
// raw code and identical context snapshots. The live view is never the
// verdict side; it remains only an integration census.
// record the ordered key sequence per revision; the same keys are replayed
// with the raw method on both headless sides and compared per access.
// P2 (queue-derived): _updateAlreadyQueuedRecipes runs on both sides with
// one shared orders snapshot; _orderRecipeMap + is_already_queued compared.
// P3 (workshop-derived): _updateSelectedWorkshopEntity runs on both sides
// with the same selected entity; is_workshop_selected compared.
// Only reserved Ember metadata (__nextSuper, __ember*) is ignored, and it
// is counted separately as a framework census. No broad whitelist: any
// other A/B-only field is a mismatch. Pre-transport client oracles are
// unchanged from the first form (same-language digests, revision-paired).
// Do not enable this with mods.aoc.v066_shadow because its reopen wrapper
// would alter the raw method captures.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v066_oracle_shim';
   var tries = 0;
   var MAX_TRIES = 60;
   var ACCESS_LOG_CAP = 512;

   var C = {
      rootSnapshots: 0,
      rootCleared: 0,
      stockPayloads: 0,
      candPayloads: 0,
      transportRootCompares: 0,
      transportRootMatches: 0,
      transportRootMismatches: 0,
      transportCandCompares: 0,
      transportCandMatches: 0,
      transportCandMismatches: 0,
      staleRevision: 0,
      p0Runs: 0,
      p0Matches: 0,
      p0Mismatches: 0,
      p0TieGroups: 0,
      p0TieAsymmetric: 0,
      p1Replays: 0,
      p1KeyCompares: 0,
      p1Mismatches: 0,
      p1MissedKeys: 0,
      p2Runs: 0,
      p2Matches: 0,
      p2Mismatches: 0,
      p3Runs: 0,
      p3Matches: 0,
      p3Mismatches: 0,
      accessesLogged: 0,
      accessLogOverflow: 0,
      emberMetaSkipped: 0,
      liveCensus: 0,
      consumerPasses: 0,
      initEvents: 0,
      oracleErr: 0,
      nilStore: 0,
      rpcFail: 0,
      traceErr: 0,
      snapshotErr: 0,
      teardowns: 0,
      autoOpens: 0,
      autoOpenErr: 0
   };

   var RAW_BUILD = null;
   var RAW_MATERIALS = null;
   var RAW_GETCALC = null;
   var RAW_QUEUED = null;
   var RAW_SELWS = null;
   var RAW_CMP = null;

   // Only hidden removed-recipe placeholders may be order-canonicalized;
   // they are identical by construction.
   var REMOVED_NAME =
      'i18n(stonehearth_ace:jobs.common.recipes.removed_recipe.recipe_name)';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function summary() {
      try { jslog(TAG + ' SUMMARY ' + JSON.stringify(C)); } catch (e) {}
   }

   function isEmberMetaKey(k) {
      return k === '__nextSuper' || k.indexOf('__ember') === 0;
   }

   // Sort keys for stable comparisons while keeping null distinct from undefined.
   // Skip and count reserved Ember metadata.
   function canonical(v) {
      if (v === undefined) { return 'undef'; }
      if (v === null) { return 'null'; }
      if (typeof v !== 'object') { return JSON.stringify(v); }
      if (Object.prototype.toString.call(v) === '[object Array]') {
         var parts = [];
         for (var i = 0; i < v.length; i++) { parts.push(canonical(v[i])); }
         return '[' + parts.join(',') + ']';
      }
      var keys = [];
      for (var k in v) {
         if (!v.hasOwnProperty(k)) { continue; }
         if (isEmberMetaKey(k)) { C.emberMetaSkipped++; continue; }
         keys.push(k);
      }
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
         if (!a.hasOwnProperty(k) || isEmberMetaKey(k)) { continue; }
         if (out.length >= limit) { return; }
         if (!b || !b.hasOwnProperty(k)) { out.push(path + '.' + k + ' A-ONLY'); }
         else { diffPaths(a[k], b[k], path + '.' + k, out, limit); }
      }
      for (k in b) {
         if (!b.hasOwnProperty(k) || isEmberMetaKey(k)) { continue; }
         if (out.length >= limit) { return; }
         if (!a || !a.hasOwnProperty(k)) { out.push(path + '.' + k + ' B-ONLY'); }
      }
   }

   function deepCopy(v) {
      return JSON.parse(JSON.stringify(v));
   }

   function logDiffs(kind, alias, aObj, bObj) {
      try {
         var diffs = [];
         diffPaths(aObj, bObj, kind.toLowerCase(), diffs, 12);
         for (var di = 0; di < diffs.length; di++) {
            jslog(TAG + ' ' + kind + 'DIFF ' + alias + ' ' + diffs[di]);
         }
      } catch (eDf) { jslog(TAG + ' ' + kind + ' diff error: ' + eDf); }
   }

   // Client precheck A: the model path and datastore path must deliver the
   // same bytes for the same revision.
   function tryTransportRoot(self) {
      if (!self._sperfRootDigest || !self._sperfStock) { return; }
      if (self._sperfRootRevision !== self._sperfStock.revision) {
         C.staleRevision++;
         return;
      }
      if (self._sperfRootComparedSeq === self._sperfRootSeq) { return; }
      self._sperfRootComparedSeq = self._sperfRootSeq;
      C.transportRootCompares++;
      var alias = self._sperfAlias || '?';
      if (self._sperfRootDigest === self._sperfStock.digest) {
         C.transportRootMatches++;
         jslog(TAG + ' TRANSPORT ROOT MATCH ' + alias + ' rev=' + self._sperfStock.revision
            + ' len=' + self._sperfRootDigest.length);
      } else {
         C.transportRootMismatches++;
         jslog(TAG + ' TRANSPORT ROOT MISMATCH ' + alias + ' rev=' + self._sperfStock.revision
            + ' rootLen=' + self._sperfRootDigest.length
            + ' storeLen=' + self._sperfStock.digest.length);
      }
      summary();
   }

   // Client precheck B: compare candidate and stock transport at the same revision.
   function tryTransportCand(self) {
      if (!self._sperfStock || !self._sperfCand) { return; }
      if (self._sperfStock.revision !== self._sperfCand.revision) {
         C.staleRevision++;
         return;
      }
      if (self._sperfCandComparedRev === self._sperfCand.revision) { return; }
      self._sperfCandComparedRev = self._sperfCand.revision;
      C.transportCandCompares++;
      var alias = self._sperfAlias || '?';
      if (self._sperfStock.digest === self._sperfCand.digest) {
         C.transportCandMatches++;
         jslog(TAG + ' TRANSPORT CAND MATCH ' + alias + ' rev=' + self._sperfCand.revision
            + ' len=' + self._sperfCand.digest.length);
      } else {
         C.transportCandMismatches++;
         jslog(TAG + ' TRANSPORT CAND MISMATCH ' + alias + ' rev=' + self._sperfCand.revision);
         logDiffs('TC', alias, self._sperfStock.tree, self._sperfCand.tree);
      }
      summary();
   }

   function makeStub(self, tree, memberSnap) {
      return Ember.Object.create({
         isDestroying: false,
         isDestroyed: false,
         model: {
            recipe_list: tree,
            manually_unlocked: self.get('model.manually_unlocked'),
            highest_level: self.get('model.highest_level')
         },
         _memberArray: memberSnap,
         workshopData: self.workshopData,
         _usableUris: self._usableUris,
         _usableMaterials: self._usableMaterials,
         currentRecipe: null,
         _recipeListInitialized: false,
         allRecipes: {},
         allCategories: {},
         _areRequirementsMet: self._areRequirementsMet,
         _findUsableCount: self._findUsableCount,
         _compareByLevelAndAlphabetical: self._compareByLevelAndAlphabetical,
         _compareByOrdinal: self._compareByOrdinal
      });
   }

   function consumerState(o) {
      return {
         recipes: o.get('recipes') || null,
         allRecipes: o.allRecipes || null,
         allCategories: o.allCategories || null,
         materialsToQuery: o._materialsToQuery || null,
         recipeListInitialized: o._recipeListInitialized === true
      };
   }

   function isRemovedPlaceholder(r) {
      return !!r && r.is_hidden === true && r.manual_unlock === true
         && r.level_requirement === 99 && r.recipe_name === REMOVED_NAME;
   }

   // Apply narrow canonicalization only to the comparison copy:
   // maximal contiguous groups of hidden removed-placeholders whose pairwise
   // comparator result is 0 in BOTH directions are sorted on recipe_key.
   // Everything else stays byte-faithful; the live arrays are never touched.
   function normalizeTieGroups(stateCopy, alias, side) {
      var lists = [];
      var cats = stateCopy.recipes || [];
      for (var i = 0; i < cats.length; i++) {
         if (cats[i] && cats[i].recipes) {
            lists.push({ id: cats[i].category_id, arr: cats[i].recipes });
         }
      }
      var ac = stateCopy.allCategories || {};
      for (var k in ac) {
         if (ac.hasOwnProperty(k) && ac[k] && ac[k].recipes) {
            lists.push({ id: k, arr: ac[k].recipes });
         }
      }
      for (var li = 0; li < lists.length; li++) {
         var arr = lists[li].arr;
         var s = 0;
         while (s < arr.length) {
            if (!isRemovedPlaceholder(arr[s])) { s++; continue; }
            var e = s;
            while (e + 1 < arr.length && isRemovedPlaceholder(arr[e + 1])) { e++; }
            if (e > s) {
               var symmetric = true;
               for (var x = s; x <= e && symmetric; x++) {
                  for (var y = x + 1; y <= e; y++) {
                     if (RAW_CMP(arr[x], arr[y]) !== 0 || RAW_CMP(arr[y], arr[x]) !== 0) {
                        symmetric = false;
                        break;
                     }
                  }
               }
               if (symmetric) {
                  var keys = [];
                  for (var g = s; g <= e; g++) { keys.push(arr[g].recipe_key); }
                  C.p0TieGroups++;
                  jslog(TAG + ' P0TIE ' + alias + ' ' + side + ' cat=' + lists[li].id
                     + ' span=' + s + '-' + e + ' orig=[' + keys.join(',') + ']');
                  var slice = arr.slice(s, e + 1);
                  slice.sort(function (a, b) {
                     return a.recipe_key < b.recipe_key ? -1
                        : (a.recipe_key > b.recipe_key ? 1 : 0);
                  });
                  for (var h = 0; h < slice.length; h++) { arr[s + h] = slice[h]; }
               } else {
                  C.p0TieAsymmetric++;
                  jslog(TAG + ' P0TIE ASYMMETRIC ' + alias + ' ' + side
                     + ' cat=' + lists[li].id + ' (no normalization)');
               }
            }
            s = e + 1;
         }
      }
      return stateCopy;
   }

   function flagMap(o, field) {
      var map = {};
      var cats = o.get('recipes') || [];
      for (var i = 0; i < cats.length; i++) {
         var rs = cats[i].recipes || [];
         for (var j = 0; j < rs.length; j++) {
            map[rs[j].recipe_key] = rs[j][field] === true || rs[j][field] === 1
               ? true : (rs[j][field] || false);
         }
      }
      return map;
   }

   // Run P0 through P3 on two fresh headless sides per invocation. This keeps
   // the comparison deterministic and independent of previous state.
   function runOracles(self) {
      var alias = self._sperfAlias || '?';
      if (!self._sperfStock || !self._sperfCand
            || self._sperfStock.revision !== self._sperfCand.revision) {
         return;
      }
      var rev = self._sperfStock.revision;
      try {
         // --- P0: pure consumer pass ---
         var memberSrc = deepCopy(self._memberArray || []);
         var a0 = makeStub(self, deepCopy(self._sperfStock.tree), deepCopy(memberSrc));
         var b0 = makeStub(self, deepCopy(self._sperfCand.tree), deepCopy(memberSrc));
         RAW_BUILD.call(a0);
         RAW_MATERIALS.call(a0);
         RAW_BUILD.call(b0);
         RAW_MATERIALS.call(b0);
         C.p0Runs++;
         var aState = consumerState(a0);
         var bState = consumerState(b0);
         // Verdict digests come from tie-normalized copies; the
         // original states stay untouched for forensics below.
         var aNorm = normalizeTieGroups(deepCopy(aState), alias, 'A');
         var bNorm = normalizeTieGroups(deepCopy(bState), alias, 'B');
         var aDig = canonical(aNorm);
         var bDig = canonical(bNorm);
         var ctx = ' rev=' + rev + ' accesses=' + (self._sperfAccessLog || []).length;
         if (aDig === bDig) {
            C.p0Matches++;
            jslog(TAG + ' P0 MATCH ' + alias + ctx + ' len=' + aDig.length
               + ' hash=' + hashString(aDig));
         } else {
            C.p0Mismatches++;
            jslog(TAG + ' P0 MISMATCH ' + alias + ctx
               + ' aLen=' + aDig.length + ' bLen=' + bDig.length);
            logDiffs('P0', alias, aNorm, bNorm);
            // Order forensics: when a category's recipe_key sequence
            // differs, log both sequences with the comparator's tie fields
            // (level:ordinal:display_name-type) -- an invalid strict weak
            // order makes the sort input-order-dependent, and these lines
            // identify the offending element.
            try {
               var aCats = aState.recipes || [];
               var bCats = bState.recipes || [];
               var seq = function (cat) {
                  var out2 = [];
                  var rs2 = (cat && cat.recipes) || [];
                  for (var s = 0; s < rs2.length; s++) {
                     var r2 = rs2[s];
                     out2.push(r2.recipe_key + ':' + r2.level_requirement
                        + ':' + (r2.ordinal === undefined ? 'u' : r2.ordinal)
                        + ':' + (typeof r2.display_name)
                        + (r2.is_auto_craft ? ':ac' : ''));
                  }
                  return out2.join(',');
               };
               for (var ci = 0; ci < Math.max(aCats.length, bCats.length); ci++) {
                  var sa = seq(aCats[ci]);
                  var sb = seq(bCats[ci]);
                  if (sa !== sb) {
                     var catId = (aCats[ci] && aCats[ci].category_id)
                        || (bCats[ci] && bCats[ci].category_id) || ci;
                     jslog(TAG + ' P0ORDER ' + alias + ' cat=' + catId + ' A=[' + sa + ']');
                     jslog(TAG + ' P0ORDER ' + alias + ' cat=' + catId + ' B=[' + sb + ']');
                  }
               }
            } catch (eOr) { jslog(TAG + ' p0order error: ' + eOr); }
         }

         var log1 = self._sperfAccessLog || [];
         if (log1.length > 0) {
            C.p1Replays++;
            var p1Bad = 0;
            for (var i = 0; i < log1.length; i++) {
               var key = log1[i];
               var aHas = a0.allRecipes && a0.allRecipes[key];
               var bHas = b0.allRecipes && b0.allRecipes[key];
               if (!aHas || !bHas) {
                  C.p1MissedKeys++;
                  jslog(TAG + ' P1 MISSED KEY ' + alias + ' ' + key
                     + ' a=' + !!aHas + ' b=' + !!bHas);
                  continue;
               }
               RAW_GETCALC.call(a0, key);
               RAW_GETCALC.call(b0, key);
               C.p1KeyCompares++;
               var ra = canonical(a0.allRecipes[key]);
               var rb = canonical(b0.allRecipes[key]);
               if (ra !== rb) {
                  p1Bad++;
                  C.p1Mismatches++;
                  jslog(TAG + ' P1 MISMATCH ' + alias + ' key=' + key
                     + ' aLen=' + ra.length + ' bLen=' + rb.length);
                  logDiffs('P1', alias, a0.allRecipes[key], b0.allRecipes[key]);
               }
            }
            jslog(TAG + ' P1 ' + (p1Bad === 0 ? 'MATCH ' : 'FAILED ') + alias
               + ' rev=' + rev + ' keys=' + log1.length + ' bad=' + p1Bad);
         }

         // --- P2: queue-derived, one shared orders snapshot ---
         var ordersSnap = {
            orders: self.get('model.order_list.orders') || [],
            secondary_orders: self.get('model.order_list.secondary_orders') || [],
            auto_craft_orders: self.get('model.order_list.auto_craft_orders') || []
         };
         a0.set('model.order_list', ordersSnap);
         b0.set('model.order_list', ordersSnap);
         RAW_QUEUED.call(a0);
         RAW_QUEUED.call(b0);
         C.p2Runs++;
         var q2a = { map: a0._orderRecipeMap || null, flags: flagMap(a0, 'is_already_queued') };
         var q2b = { map: b0._orderRecipeMap || null, flags: flagMap(b0, 'is_already_queued') };
         if (canonical(q2a) === canonical(q2b)) {
            C.p2Matches++;
            jslog(TAG + ' P2 MATCH ' + alias + ' rev=' + rev
               + ' orders=' + (ordersSnap.orders.length + ordersSnap.secondary_orders.length
                  + ordersSnap.auto_craft_orders.length));
         } else {
            C.p2Mismatches++;
            jslog(TAG + ' P2 MISMATCH ' + alias + ' rev=' + rev);
            logDiffs('P2', alias, q2a, q2b);
         }

         // --- P3: workshop-derived, same selected entity for both sides ---
         var selEntity = (typeof App !== 'undefined' && App.workshopManager)
            ? App.workshopManager.selectedWorkshopEntity : null;
         RAW_SELWS.call(a0, selEntity, undefined);
         RAW_SELWS.call(b0, selEntity, undefined);
         C.p3Runs++;
         var w3a = flagMap(a0, 'is_workshop_selected');
         var w3b = flagMap(b0, 'is_workshop_selected');
         if (canonical(w3a) === canonical(w3b)) {
            C.p3Matches++;
            jslog(TAG + ' P3 MATCH ' + alias + ' rev=' + rev
               + ' selected=' + (selEntity && selEntity.uri ? selEntity.uri : 'none'));
         } else {
            C.p3Mismatches++;
            jslog(TAG + ' P3 MISMATCH ' + alias + ' rev=' + rev);
            logDiffs('P3', alias, w3a, w3b);
         }

         try { a0.destroy(); } catch (eA) {}
         try { b0.destroy(); } catch (eB) {}
      } catch (e) {
         C.oracleErr++;
         jslog(TAG + ' oracle error (' + alias + '): ' + e);
      }
      summary();
   }

   function scheduleOracles(self) {
      if (self._sperfOraclePending) { return; }
      self._sperfOraclePending = true;
      var epoch = self._sperfEpoch || 0;
      setTimeout(function () {
         self._sperfOraclePending = false;
         if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
         runOracles(self);
      }, 2000);
   }

   function armOracle(self) {
      if (self._sperfOracleReq || self._sperfStockTrace || !self._sperfAlias) { return; }
      self._sperfOracleReq = true;
      self._sperfEpoch = self._sperfEpoch || 0;
      var epoch = self._sperfEpoch;
      var alias = self._sperfAlias;
      radiant.call('aoc:sperf_get_recipe_oracle', alias)
         .done(function (resp) {
            if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
            self._sperfOracleReq = false;
            if (!resp || !resp.stock_store || !resp.cand_store) {
               C.nilStore++;
               jslog(TAG + ' no oracle stores for ' + alias
                  + ' (server oracle may be disabled)');
               summary();
               return;
            }
            jslog(TAG + ' SERVERPRE ' + alias + ' rev=' + resp.revision
               + ' verdict=' + resp.verdict + ' reveals=' + resp.reveals);
            var traceStore = function (storeAddr, onPayload) {
               var t = new RadiantTrace();
               var chain = t.traceUri(storeAddr,
                  { 'recipe_list': { '*': { 'recipes': { '*': { 'recipe': {} } } } } })
                  .progress(function (data) {
                     if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
                     if (!data || !data.recipe_list) { return; }
                     try {
                        onPayload(data);
                     } catch (e5) {
                        C.traceErr++;
                        jslog(TAG + ' payload error: ' + e5);
                     }
                  });
               // A dead store must clear and report through the asynchronous
               // report, never hang the oracle silently.
               if (chain && typeof chain.fail === 'function') {
                  chain.fail(function (err) {
                     C.traceErr++;
                     jslog(TAG + ' async trace failure (' + alias + '): ' + err);
                     summary();
                  });
               }
               return t;
            };
            try {
               self._sperfStockTrace = traceStore(resp.stock_store, function (data) {
                  self._sperfStock = {
                     revision: data.revision,
                     digest: canonical(data.recipe_list),
                     tree: deepCopy(data.recipe_list)
                  };
                  // A root snapshot taken before the first payload has no
                  // revision of its own; adopt the store's. A rebuild always
                  // pushes a new model progress, which resets the pairing.
                  if (self._sperfRootDigest && self._sperfRootRevision === null) {
                     self._sperfRootRevision = data.revision;
                  }
                  C.stockPayloads++;
                  tryTransportRoot(self);
                  tryTransportCand(self);
                  scheduleOracles(self);
               });
               self._sperfCandTrace = traceStore(resp.cand_store, function (data) {
                  self._sperfCand = {
                     revision: data.revision,
                     digest: canonical(data.recipe_list),
                     tree: deepCopy(data.recipe_list)
                  };
                  C.candPayloads++;
                  tryTransportCand(self);
                  scheduleOracles(self);
               });
            } catch (e) {
               C.traceErr++;
               jslog(TAG + ' trace error (' + alias + '): ' + e);
               summary();
            }
         })
         .fail(function () {
            if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
            self._sperfOracleReq = false;
            C.rpcFail++;
            jslog(TAG + ' RPC error for ' + alias + ' (oracle inert)');
            summary();
         });
   }

   function teardown(self) {
      if (self._sperfToreDown) { return; }
      self._sperfToreDown = true;
      self._sperfEpoch = (self._sperfEpoch || 0) + 1;
      var fields = ['_sperfStockTrace', '_sperfCandTrace'];
      for (var i = 0; i < fields.length; i++) {
         if (self[fields[i]]) {
            try { self[fields[i]].destroy(); } catch (e) {}
            self[fields[i]] = null;
         }
      }
      C.teardowns++;
   }

   function apply() {
      var View = typeof App !== 'undefined' && App.StonehearthTeamCrafterView;
      if (!View || !View.reopen || App._sperfFps1Applied !== true) {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (view or FPS1 sentinel did not become available)'); }
         return;
      }

      // Capture the RAW ACE bodies before our reopen. None references
      // _super (read 2026-08-16: show_team_workshop.js:865-974, :1155-1208,
      // :1933-1945, :1980-2013, :2015-2041), so they are callable headless.
      try {
         var proto = View.proto();
         RAW_BUILD = proto._buildRecipeArray;
         RAW_MATERIALS = proto._constructMaterialsToQuery;
         RAW_GETCALC = proto._getOrCalculateRecipeData;
         RAW_QUEUED = proto._updateAlreadyQueuedRecipes;
         RAW_SELWS = proto._updateSelectedWorkshopEntity;
         RAW_CMP = proto._compareByLevelAndAlphabetical;
      } catch (eP) {}
      var raws = [RAW_BUILD, RAW_MATERIALS, RAW_GETCALC, RAW_QUEUED, RAW_SELWS, RAW_CMP];
      for (var ri = 0; ri < raws.length; ri++) {
         if (typeof raws[ri] !== 'function') {
            jslog(TAG + ' SKIPPED (raw consumer method ' + ri + ' not found)');
            return;
         }
         if (/_super/.test(raws[ri].toString())) {
            jslog(TAG + ' SKIPPED (raw method ' + ri + ' references _super -- '
               + 'another reopen got there first; run without v066_shadow)');
            return;
         }
      }

      View.reopen({
         _setModel: function (model) {
            var self = this;
            try {
               if (model && model.recipe_list) {
                  self._sperfEpoch = self._sperfEpoch || 0;
                  self._sperfAlias = model.alias || self._sperfAlias;
                  self._sperfRootSeq = (self._sperfRootSeq || 0) + 1;
                  self._sperfRootDigest = canonical(model.recipe_list);
                  // The root has no revision field of its own; pair it with
                  // the latest revision the server reported for this alias.
                  self._sperfRootRevision = self._sperfStock
                     ? self._sperfStock.revision : null;
                  // New generation: the access log restarts with the model.
                  self._sperfAccessLog = [];
                  C.rootSnapshots++;
               } else if (self._sperfRootDigest) {
                  self._sperfRootDigest = null;
                  C.rootCleared++;
               }
            } catch (e) {
               C.snapshotErr++;
               jslog(TAG + ' snapshot error: ' + e);
            }
            var r = this._super.apply(this, arguments);
            try {
               if (self._sperfRootDigest && self._sperfStock
                     && self._sperfRootRevision === null) {
                  self._sperfRootRevision = self._sperfStock.revision;
               }
               tryTransportRoot(self);
            } catch (e2) {}
            try { armOracle(self); } catch (e3) {}
            return r;
         },

         // P1 input: ordered access sequence, recorded transparently.
         _getOrCalculateRecipeData: function (recipe_key) {
            try {
               if (recipe_key) {
                  var log1 = this._sperfAccessLog;
                  if (log1) {
                     if (log1.length < ACCESS_LOG_CAP) {
                        log1.push(recipe_key);
                        C.accessesLogged++;
                        if (this._sperfStock && this._sperfCand) {
                           scheduleOracles(this);
                        }
                     } else {
                        C.accessLogOverflow++;
                     }
                  }
               }
            } catch (eL) {}
            return this._super.apply(this, arguments);
         },

         // Live consumer state is used only for integration diagnostics; the
         // verdicts come from the headless P0-P3 sides.
         _buildRecipeArray: function () {
            var self = this;
            var wasInit = self._recipeListInitialized === true;
            C.consumerPasses++;
            var r = this._super.apply(this, arguments);
            if (!wasInit && self._recipeListInitialized === true) {
               C.initEvents++;
            }
            if (!self._sperfCensusPending) {
               self._sperfCensusPending = true;
               var epoch = self._sperfEpoch || 0;
               Ember.run.scheduleOnce('afterRender', function () {
                  self._sperfCensusPending = false;
                  if (epoch !== self._sperfEpoch || self.isDestroying || self.isDestroyed) { return; }
                  try {
                     var live = canonical(consumerState(self));
                     C.liveCensus++;
                     jslog(TAG + ' LIVECENSUS ' + (self._sperfAlias || '?')
                        + ' len=' + live.length + ' hash=' + hashString(live)
                        + ' currentRecipe=' + (self.currentRecipe ? 1 : 0));
                  } catch (e4) {}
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

      jslog(TAG + ' INSTALLED (P0 pass oracle + P1/P2/P3 derived; '
         + 'stock authoritative)');
      summary();

      // Micro cell: create hidden team crafter views for every job the
      // server oracle covers (createWorkshop(alias, false) never shows UI;
      // show_team_workshop.js:78-102).
      setTimeout(function () {
         try {
            if (!App.workshopManager || !App.gameView) { return; }
            radiant.call('aoc:sperf_get_oracle_aliases')
               .done(function (resp) {
                  var aliases = (resp && resp.aliases) || [];
                  for (var i = 0; i < aliases.length; i++) {
                     (function (alias) {
                        try {
                           if (!App.workshopManager.workshops[alias]) {
                              C.autoOpens++;
                              App.workshopManager.getWorkshop(alias, function () {
                                 jslog(TAG + ' AUTOVIEW ready ' + alias);
                              });
                           }
                        } catch (eA) {
                           C.autoOpenErr++;
                        }
                     })(aliases[i]);
                  }
                  jslog(TAG + ' AUTOVIEW spawned=' + C.autoOpens
                     + ' of ' + aliases.length);
                  summary();
               })
               .fail(function () { C.rpcFail++; summary(); });
         } catch (e) {
            C.autoOpenErr++;
         }
      }, 25000);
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
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v066_oracle')
                  .done(function (o2) {
                     if (o2['mods.aoc.v066_oracle'] !== true) { return; }
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v066_shadow')
                        .done(function (o3) {
                           if (o3['mods.aoc.v066_shadow'] === true) {
                              jslog(TAG + ' SKIPPED (v066_shadow is also enabled; '
                                 + 'the oracles must run without the shadow reopen)');
                              return;
                           }
                           apply();
                        });
                  });
               })
            .fail(function () { /* Oracle stays inert without configuration. */ });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9ea35463 */
