// FARM_PALETTE_HARDENING v4 (default on; kill switch
// mods.aoc.farm_palette_hardening=false). Protects ACE's Add Crop palette
// from a new-world readiness race and records bounded diagnostics:
//  L0 _createPalette bail (farm view has no farmer_field yet) -- logged.
//  L1 the crop RPC: response shape logged (rows / with field_types);
//     rows that carry crop_info but no field_types are backfilled on the
//     client only when field_types is genuinely absent. A failed or
//     successful-empty RPC is retried once before ACE sees the result.
//  L2 _isCropHidden: null-safe unlock map (empty tables may be omitted on
//     the wire), otherwise exact ACE truthiness. Unknown/null values remain
//     false rather than being promoted to gameplay permissions.
//  L3 after the lock/hidden pass: a fully hidden non-empty list is
//     unhidden and logged (a blank window is never an intended state).
// Bounded logging: one row per palette generation per layer.
// TEST-ONLY window flags (never set in normal play; undefined = off):
//  window._aocFarmPalHoleTest  = true  -> the RPC proxy nulls the three
//     booleans in every row like a degraded session does (reproduces the
//     blank window on demand); logged per generation.
(window._aocUiEntries = window._aocUiEntries || []).push('farm_palette_hardening');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   var TAG = '[aoc] FARMPAL';
   var counters = { nullsafe: 0, rescued: 0, allhidden: 0, backfilled: 0, retried: 0, bails: 0, holes: 0, injected: 0 };
   var gen = 0;
   // G-705 p2: the all-hidden unhide is opt-in (mods.aoc.farm_palette_rescue=true).
   var rescueEnabled = false;

   function holeTest() { return window._aocFarmPalHoleTest === true; }

   // L2: exact ACE truthiness, with a null-safe unlock map so an omitted
   // empty map cannot abort the filtering pass.
   function hiddenDecision(crop, hasModel, manuallyUnlocked, fieldType, c) {
      if (!hasModel || !crop || !crop.crop_key) { return false; }
      if (manuallyUnlocked == null) { c.nullsafe++; manuallyUnlocked = {}; }
      var ft = crop.field_types;
      var ftIsMap = ft !== null && typeof ft === 'object';
      if (ftIsMap && ft[fieldType] === null) { c.holes++; }
      if (crop.initial_crop === null) { c.holes++; }
      if (manuallyUnlocked[crop.crop_key] === null) { c.holes++; }
      var correctFieldType = ft == 'all' || (ftIsMap && !!ft[fieldType]);
      return !correctFieldType
         || (!crop.initial_crop && !manuallyUnlocked[crop.crop_key]);
   }
   window._aocFarmPalHidden = function (crop, hasModel, manuallyUnlocked, fieldType) {
      return hiddenDecision(crop, hasModel, manuallyUnlocked, fieldType || 'farm', counters);
   };
   window._aocFarmPalCounters = counters;

   // Test-only degradation model: every `true` among the three booleans
   // becomes null, exactly the shape the getevents repair produces.
   function injectHoles(o) {
      var n = 0;
      var ac = o && o.all_crops;
      if (!ac || typeof ac !== 'object') { return 0; }
      for (var k in ac) {
         var v = ac[k];
         if (!v || typeof v !== 'object') { continue; }
         if (v.field_types && typeof v.field_types === 'object') {
            for (var f in v.field_types) { if (v.field_types[f] === true) { v.field_types[f] = null; } }
         }
         if (v.initial_crop === true) { v.initial_crop = null; }
         n++;
      }
      counters.injected += n;
      return n;
   }
   function nulledUnlockMap(m) {
      if (m == null || typeof m !== 'object') { return m; }
      var out = {};
      for (var k in m) { out[k] = (m[k] === true) ? null : m[k]; }
      return out;
   }

   // Client-side mirror of crop_list_retrofit. Only a genuinely absent
   // field_types property identifies a stock-shaped row; null is unknown
   // transport data and must remain fail-closed.
   function backfillResponse(o) {
      var rows = 0, ft = 0, fixed = 0;
      var ac = o && o.all_crops;
      if (!ac || typeof ac !== 'object') { return { rows: 0, ft: 0, fixed: 0 }; }
      for (var k in ac) {
         var v = ac[k];
         if (!v || typeof v !== 'object') { continue; }
         rows++;
         if (Object.prototype.hasOwnProperty.call(v, 'field_types')) {
            if (v.field_types) { ft++; }
            continue;
         }
         if (v.crop_info && typeof v.crop_info === 'object') {
            v.field_types = { farm: true };
            fixed++;
         }
      }
      counters.backfilled += fixed;
      return { rows: rows, ft: ft, fixed: fixed };
   }
   function shouldRetryEmpty(stats, attempt) {
      return stats.rows === 0 && attempt < 2;
   }
   window._aocFarmPalBackfill = backfillResponse;
   window._aocFarmPalShouldRetryEmpty = shouldRetryEmpty;

   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof App !== 'undefined' && App.StonehearthFarmCropPalette
               && App.StonehearthFarmCropPalette.reopen
               && App.StonehearthFarmView && App.StonehearthFarmView.reopen) {
            var proto = App.StonehearthFarmCropPalette.proto();
            var hiddenBody = proto._isCropHidden && proto._isCropHidden.toString();
            if (!hiddenBody || hiddenBody.indexOf('manually_unlocked') < 0) {
               jslog('[aoc] PATCH farm_palette_hardening SKIPPED (body drifted; stock retained)');
               return;
            }

            // L0: log a silent create-bail on the farm view.
            App.StonehearthFarmView.reopen({
               _createPalette: function () {
                  if (!this.palette && !this.get('model.stonehearth:farmer_field')) {
                     counters.bails++;
                     if (counters.bails <= 3) {
                        jslog(TAG + ' create-bail: farmer_field missing in view model (' + counters.bails + ')');
                     }
                  }
                  return this._super.apply(this, arguments);
               }
            });

            App.StonehearthFarmCropPalette.reopen({
               // L1: capture the crop RPC during stock init; backfill /
               // retry before ACE's own .done handler runs.
               init: function () {
                  var self = this;
                  var myGen = ++gen;
                  var realCall = radiant.call;
                  var proxy = null;
                  radiant.call = function (name) {
                     if (name === 'stonehearth:get_all_crops' && !proxy) {
                        proxy = $.Deferred();
                        return proxy.promise();
                     }
                     return realCall.apply(radiant, arguments);
                  };
                  try {
                     this._super.apply(this, arguments);
                  } finally {
                     radiant.call = realCall;
                  }
                  if (!proxy) { return; }
                  var attempt = 0;
                  var fetch = function () {
                     attempt++;
                     realCall.call(radiant, 'stonehearth:get_all_crops')
                        .done(function (o) {
                           if (self.isDestroyed || self.isDestroying) { return; }
                           var s = backfillResponse(o);
                           var inj = holeTest() ? injectHoles(o) : 0;
                           if (shouldRetryEmpty(s, attempt)) {
                              counters.retried++;
                              jslog(TAG + ' gen=' + myGen + ' rpc=EMPTY, retrying once');
                              self._aocFarmPaletteRetryTimer = setTimeout(function () {
                                 self._aocFarmPaletteRetryTimer = null;
                                 fetch();
                              }, 1500);
                              return;
                           }
                           jslog(TAG + ' gen=' + myGen + ' rpc=done rows=' + s.rows
                              + ' field_types=' + s.ft + ' backfilled=' + s.fixed
                              + (attempt > 1 ? ' retry=' + (attempt - 1) : '')
                              + (inj ? ' HOLETEST injected=' + inj + ' conservative=on' : ''));
                           proxy.resolve(o);
                        })
                        .fail(function () {
                           if (self.isDestroyed || self.isDestroying) { return; }
                           if (attempt < 2) {
                              counters.retried++;
                              jslog(TAG + ' gen=' + myGen + ' rpc=FAIL, retrying once');
                              self._aocFarmPaletteRetryTimer = setTimeout(function () {
                                 self._aocFarmPaletteRetryTimer = null;
                                 fetch();
                              }, 1500);
                              return;
                           }
                           jslog(TAG + ' gen=' + myGen + ' rpc=FAIL x2, list stays empty (stock)');
                           proxy.reject.apply(proxy, arguments);
                        });
                  };
                  fetch();
               },
               destroy: function () {
                  if (this._aocFarmPaletteRetryTimer) {
                     clearTimeout(this._aocFarmPaletteRetryTimer);
                     this._aocFarmPaletteRetryTimer = null;
                  }
                  return this._super.apply(this, arguments);
               },
               // L2: null-safe unlock map, otherwise exact ACE semantics.
               _isCropHidden: function (crop) {
                  var fieldType = (this.farm_view
                     && this.farm_view.get('model.stonehearth:farmer_field.field_type')) || 'farm';
                  var unlocked = this.get('model.manually_unlocked');
                  if (holeTest()) { unlocked = nulledUnlockMap(unlocked); }
                  return hiddenDecision(crop, !!this.get('model'), unlocked, fieldType, counters);
               },
               // L3: fully hidden non-empty list. G-705 p2: the unhide
               // rescue is NOT lossless (legitimate all-hidden states
               // exist: wrong field type, zero initial crops, all
               // locked), so it is DIAGNOSTIC-ONLY by default and acts
               // only when mods.aoc.farm_palette_rescue=true.
               _updateLockedCrops: function () {
                  var r = this._super.apply(this, arguments);
                  try {
                     var crops = this.get('crops');
                     if (crops && crops.length > 0) {
                        var visible = 0;
                        for (var i = 0; i < crops.length; i++) {
                           if (!crops[i].is_hidden) { visible++; }
                        }
                        if (visible === 0) {
                           counters.allhidden++;
                           if (counters.allhidden <= 3) {
                              jslog(TAG + ' all ' + crops.length + ' crops hidden (nullsafe=' + counters.nullsafe
                                 + ', holes=' + counters.holes
                                 + ', rescue=' + (rescueEnabled ? 'on' : 'off') + ')');
                           }
                           if (rescueEnabled) {
                              counters.rescued++;
                              for (var j = 0; j < crops.length; j++) {
                                 Ember.set(crops[j], 'is_hidden', false);
                              }
                           }
                        }
                     }
                  } catch (e) {
                     jslog(TAG + ' rescue error: ' + e);
                  }
                  return r;
               }
            });
            App.StonehearthFarmCropPalette.proto();
            jslog('[aoc] PATCH farm_palette_hardening INSTALLED v4 (startup-empty retry, conservative backfill, null-safe unlock, all-hidden diag, bail diag; rescue=' + (rescueEnabled ? 'on' : 'off') + ')');
            return;
         }
      } catch (e) {
         jslog('[aoc] PATCH farm_palette_hardening SKIPPED err=' + e);
         return;
      }
      if (tries < 60) { setTimeout(arm, 1000); }
   };

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var sub = o && o['mods.aoc'];
            if (sub && typeof sub === 'object' &&
                  (sub.patches_enabled === false || sub.farm_palette_hardening === false)) {
               jslog('[aoc] PATCH farm_palette_hardening SKIPPED (config off)');
               return;
            }
            rescueEnabled = !!(sub && sub.farm_palette_rescue === true);
            arm();
         })
         .fail(function () {});
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2ad076e2 */
