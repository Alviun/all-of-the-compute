(window._aocUiEntries = window._aocUiEntries || []).push('v198_v199_crops');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   var MEMO = { key: null, data: null, canary: null };
   var initialCropsPromise = null;
   var v794On = true;   // mods.aoc.v794_fix: default on since its fix/control cells; false is the kill switch

   function getInitialCrops() {
      // Fetch once per browser session; null selects the legacy path.
      if (!initialCropsPromise) {
         var d = $.Deferred();
         initialCropsPromise = d.promise();
         radiant.call('aoc:get_initial_crops')
            .done(function (o) {
               if (o && o.canonical === true && o.initial_crops) {
                  d.resolve(o.initial_crops);
               } else {
                  d.resolve(null);
               }
            })
            .fail(function () { d.resolve(null); });
      }
      return initialCropsPromise;
   }

   function localeKey() {
      try { return (i18n && i18n.lng) ? i18n.lng() : 'unknown'; } catch (e) { return 'unknown'; }
   }

   function makeCanary(data) {
      try {
         var n = 0, s = 0;
         radiant.each(data.crops, function () { n++; });
         radiant.each(data.seed_index, function () { s++; });
         return n + '|' + s + '|' + (data.no_crop && data.no_crop.display_name);
      } catch (e) { return null; }
   }

   var tries = 0;
   var emberDone = false;
   var widgetDone = false;
   var arm = function () {
      tries++;
      try {
         if (!emberDone
               && typeof App !== 'undefined' && App.AceHerbalistPlanterView
               && App.AceHerbalistPlanterView.reopen
               && App.AcePlanterTypePaletteView
               && App.AcePlanterTypePaletteView.reopen) {
            emberDone = true;

            // V-198: cache the planter catalog for this browser session.
            App.AceHerbalistPlanterView.reopen({
               init: function () {
                  var self = this;
                  var key = localeKey();
                  if (MEMO.data && MEMO.key === key && MEMO.canary === makeCanary(MEMO.data)) {
                     var realCall = radiant.call;
                     radiant.call = function (name) {
                        if (name === 'stonehearth_ace:get_all_herbalist_planter_data') {
                           return $.Deferred().promise();
                        }
                        return realCall.apply(radiant, arguments);
                     };
                     try {
                        this._super.apply(this, arguments);
                     } finally {
                        radiant.call = realCall;
                     }
                     self.set('allCropData', MEMO.data);
                     if (typeof self._updateAvailableSeeds === 'function') {
                        self._updateAvailableSeeds();
                     }
                     return;
                  }
                  MEMO.data = null;
                  var realCall2 = radiant.call;
                  var chained = false;
                  radiant.call = function (name) {
                     if (name === 'stonehearth_ace:get_all_herbalist_planter_data' && !chained) {
                        chained = true;
                        var d = $.Deferred();
                        realCall2.apply(radiant, arguments)
                           .done(function (response) {
                              d.resolve(response);   // Let the stock callback process the response first.
                              try {
                                 var data = self.get('allCropData');
                                 if (data) {
                                    MEMO.key = key;
                                    MEMO.data = data;
                                    MEMO.canary = makeCanary(data);
                                 }
                              } catch (e) { }
                           })
                           .fail(function () {
                              MEMO.data = null;
                              d.reject.apply(d, arguments);
                           });
                        return d.promise();
                     }
                     return realCall2.apply(radiant, arguments);
                  };
                  try {
                     this._super.apply(this, arguments);
                  } finally {
                     radiant.call = realCall2;
                  }
               }
            });

            // V-199: resolve the planting palette through a compact map.
            App.AcePlanterTypePaletteView.reopen({
               didInsertElement: function () {
                  var self = this;
                  var realCall = radiant.call;
                  var stockDeferred = null;
                  radiant.call = function (name) {
                     if (name === 'stonehearth:get_all_crops' && !stockDeferred) {
                        stockDeferred = $.Deferred();
                        return stockDeferred.promise();
                     }
                     return realCall.apply(radiant, arguments);
                  };
                  var r;
                  try {
                     r = this._super.apply(this, arguments);
                  } finally {
                     radiant.call = realCall;
                  }
                  if (stockDeferred) {
                     var waits = 0;
                     var onMap = function (map) {
                        if (self.isDestroyed || self.isDestroying) { return; }
                        // V-794: ACE's reply handler marks every crop locked while the palette has no farmer job info
                        // (planter.js _isCropLocked "Too early") and sorts once; stock's RPC always arrives after the
                        // job info, but a cached map resolves at once from the second opening on. Wait for the job
                        // info (at most 5 s) so the handler runs in stock's order.
                        if (v794On && waits < 100 && !(self.get('model') && self.get('model.manually_unlocked') !== undefined)) {
                           waits++;
                           setTimeout(function () { onMap(map); }, 50);
                           return;
                        }
                        var pd = self.planter_data;
                        if (map && pd && pd.crops) {
                           var synth = {};
                           radiant.each(pd.crops, function (k, crop) {
                              synth[k] = {
                                 herbalist_crop_info: {
                                    crop_info: {
                                       icon: crop.icon,
                                       name: crop.display_name,
                                       description: crop.description
                                    },
                                    crop_level_requirement: crop.level,
                                    initial_crop: map[k] === true,
                                    hidden: crop.hidden
                                 }
                              };
                           });
                           stockDeferred.resolve({ all_crops: synth });
                        } else {
                           realCall.call(radiant, 'stonehearth:get_all_crops')
                              .done(function (o) { stockDeferred.resolve(o); })
                              .fail(function () { stockDeferred.reject.apply(stockDeferred, arguments); });
                        }
                     };
                     getInitialCrops().done(onMap);
                  }
                  return r;
               }
            });

            jslog('[aoc] PATCH v198_planter_session_memo INSTALLED (+v199 planter map only)');
         }
      } catch (e) {
         emberDone = true;
         jslog('[aoc] v198/v199 SKIPPED err=' + e);
      }

      // V-199's generic item-palette pre-seed is intentionally retired.
      // Creating an unrelated item palette during new-world startup could
      // otherwise request the ACE crop list before kingdom data was ready.
      // ACE caches that successful empty result for the live session. The
      // stock widget already fetches crops lazily when an item can unlock one.
      try {
         if (!widgetDone && $.stonehearth && $.stonehearth.stonehearthItemPalette) {
            widgetDone = true;
            jslog('[aoc] v199_item_palette_initial_crops RETIRED (new-world readiness race; stock lazy path retained)');
         }
      } catch (e2) {
         widgetDone = true;
         jslog('[aoc] v199 item palette SKIPPED err=' + e2);
      }

      if ((!emberDone || !widgetDone) && tries < 60) {
         setTimeout(arm, 1000);
      }
   };

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o['mods.aoc.patches_enabled'] === false) {
               jslog('[aoc] v198/v199 SKIPPED (patches disabled -- baseline mode)');
               return;
            }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v794_fix')
               .done(function (o2) {
                  v794On = !(o2 && o2['mods.aoc.v794_fix'] === false);
                  jslog('[aoc] PATCH v794_fix ' + (v794On ? 'INSTALLED (the cached planter crop map waits for the palette job info)' : 'SKIPPED (kill switch mods.aoc.v794_fix=false)'));
                  arm();
               })
               .fail(function () {
                  jslog('[aoc] PATCH v794_fix INSTALLED (config request failed; default on)');
                  arm();
               });
         })
         .fail(function () { try { jslog('[aoc] v198/v199 config request failed (fail-closed)'); } catch (e) {} });
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f1e8481 */
