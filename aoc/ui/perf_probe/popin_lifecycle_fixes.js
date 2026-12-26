(window._aocUiEntries = window._aocUiEntries || []).push('popin_lifecycle_fixes');
// Lifecycle repairs for three view chains: CharacterSheet dismiss leaves its
// selection trace alive, Stockpile accumulates anonymous workshop handlers,
// and UnitFrame blanks and refetches mood data on every selection while its
// teardown never destroys the trace. Stale asynchronous callbacks are fenced
// with monotonic generations; each fix source-verifies the method it replaces
// and skips loudly on mismatch, leaving stock behavior untouched.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH popin_lifecycle';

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

   function fixV147() {
      var View = App.StonehearthCitizenCharacterSheetView;
      var p = protoOf(View);
      var dsrc = src(p.dismiss);
      var osrc = src(p._onEntitySelected);
      if (dsrc.indexOf("this.set('uri', null)") < 0 || dsrc.indexOf('selectedEntityTrace') >= 0) {
         throw 'dismiss() body is not the expected stock shape';
      }
      if (osrc.indexOf('StonehearthDataTrace(entity)') < 0
            || osrc.indexOf('_examineEntity(result)') < 0
            || osrc.indexOf('e.player_id') < 0) {
         throw '_onEntitySelected body is not the expected stock shape';
      }
      View.reopen({
         // Invariant: only the callback of the current generation AND the
         // currently active trace may mutate the view.
         _onEntitySelected: function (e) {
            var self = this;
            if (!self.get('uri')) {
               return;
            }
            var entity = e.selected_entity;
            if (!entity || App.stonehearthClient.getPlayerId() != e.player_id) {
               self.dismiss();
               return;
            }
            self._sperfSelGen = (self._sperfSelGen || 0) + 1;
            var gen = self._sperfSelGen;
            if (self.selectedEntityTrace) {
               self.selectedEntityTrace.destroy();
            }
            var trace = new StonehearthDataTrace(entity)
               .progress(function (result) {
                  if (self.isDestroyed || self.isDestroying) {
                     return;
                  }
                  if (gen !== self._sperfSelGen || trace !== self.selectedEntityTrace) {
                     return;
                  }
                  self._examineEntity(result);
               })
               .fail(function (err) {
                  console.log(err);
               });
            self.selectedEntityTrace = trace;
         },
         dismiss: function () {
            this._sperfSelGen = (this._sperfSelGen || 0) + 1;
            if (this.selectedEntityTrace) {
               try { this.selectedEntityTrace.destroy(); } catch (e) {}
               this.selectedEntityTrace = null;
            }
            return this._super.apply(this, arguments);
         },
         destroy: function () {
            this._sperfSelGen = (this._sperfSelGen || 0) + 1;
            return this._super.apply(this, arguments);
         }
      });
   }

   function fixV148() {
      var View = App.StonehearthStockpileView;
      var p = protoOf(View);
      var usrc = src(p._updateRecipes);
      if (usrc.indexOf("$(workshop).on('stonehearth_ace:workshop:auto_craft_orders_changed'") < 0
            || usrc.indexOf('self._workshopViews[job] = workshop') < 0) {
         throw '_updateRecipes body is not the expected stock shape';
      }
      View.reopen({
         // One owned, namespaced handler per view and live job-workshop
         // relation. Every pass reconciles the owned map against the current
         // job set: removed jobs and replaced workshops are unregistered
         // before rebinding, and the asynchronous workshop callback is
         // generation-fenced so an older response cannot write state after
         // a newer recipe change.
         _updateRecipes: function () {
            var self = this;
            var recipes = self.get('model.stonehearth_ace:auto_craft.recipes');
            self._sperfRecipeGen = (self._sperfRecipeGen || 0) + 1;
            var gen = self._sperfRecipeGen;
            var ev = 'stonehearth_ace:workshop:auto_craft_orders_changed.sperf' + Ember.guidFor(self);
            if (recipes) {
               if (!self._sperfAutoCraftCb) {
                  self._sperfAutoCraftCb = function () { self._updateRecipesList(); };
               }
               self._sperfOwned = true;
               var cb = function () {
                  if (self.isDestroying || self.isDestroyed || gen !== self._sperfRecipeGen) { return; }
                  self._autoCraftRecipes = {};
                  var stale = [];
                  radiant.each(self._workshopViews || {}, function (job, ws) {
                     if (!recipes[job]) { stale.push(job); }
                  });
                  for (var si = 0; si < stale.length; si++) {
                     try { $(self._workshopViews[stale[si]]).off(ev); } catch (e) {}
                     delete self._workshopViews[stale[si]];
                  }
                  radiant.each(recipes, function (job, jobRecipe) {
                     var workshop = App.workshopManager.getWorkshop(job);
                     var prev = self._workshopViews[job];
                     if (prev && prev !== workshop) {
                        try { $(prev).off(ev); } catch (e) {}
                     }
                     self._workshopViews[job] = workshop;
                     $(workshop).off(ev).on(ev, self._sperfAutoCraftCb);
                     radiant.each(jobRecipe, function (recipe_key, allowed) {
                        if (allowed) {
                           var recipe = workshop._getOrCalculateRecipeData(recipe_key);
                           if (recipe) {
                              var jobRecipeKey = job + '.' + recipe_key;
                              self._autoCraftRecipes[jobRecipeKey] = {
                                 key: jobRecipeKey,
                                 recipe: recipe,
                                 job: job,
                                 recipe_key: recipe_key,
                              };
                           }
                        }
                     });
                  });
                  self.set('autoCraftRecipes', []);
                  self._updateRecipesList();
               };
               radiant.each(recipes, function (job, jobRecipe) {
                  if (!self._workshopViews[job]) {
                     App.workshopManager.getWorkshop(job, cb);
                     cb = null;
                  }
               });
               if (cb != null) {
                  cb();
               }
            } else {
               self._autoCraftRecipes = null;
               // The whole job set is gone: release every owned relation.
               if (self._sperfOwned && self._workshopViews) {
                  radiant.each(self._workshopViews, function (job, ws) {
                     try { $(ws).off(ev); } catch (e) {}
                  });
                  self._workshopViews = {};
               }
            }
         }.observes('model.stonehearth_ace:auto_craft.recipes'),
         willDestroyElement: function () {
            // Views this patch has managed carry only namespaced handlers:
            // remove the namespace and clear the map so the stock broad
            // off() is skipped and other views' subscriptions survive. A
            // view created BEFORE the patch may still carry anonymous stock
            // handlers, so it keeps its map and falls through to the stock
            // teardown, which removes them broadly.
            var mine = this._workshopViews;
            if (mine && this._sperfOwned) {
               var ns = '.sperf' + Ember.guidFor(this);
               radiant.each(mine, function (_, workshop) {
                  try { $(workshop).off(ns); } catch (e) {}
               });
               this._workshopViews = null;
            }
            return this._super.apply(this, arguments);
         }
      });
   }

   function fixV149() {
      var View = App.StonehearthUnitFrameView;
      var p = protoOf(View);
      var oldFn = p._modelUpdated;
      var msrc = src(oldFn);
      if (msrc.indexOf('get_mood_datastore') < 0
            || msrc.indexOf("self.set('moodData', null)") < 0
            || msrc.indexOf('self._uri != uri') < 0) {
         throw '_modelUpdated body is not the expected stock shape';
      }

      // Invariant: every model.uri transition, deselection and destroy bumps
      // the generation; RPC and trace callbacks from older generations must
      // not mutate the view. Datastore addresses and last seen data are
      // cached per uri so revisiting a citizen shows the icon immediately
      // and skips the address RPC; the live trace refreshes the cache.
      var newModelUpdated = function () {
         var self = this;
         var uri = self.get('uri');
         // Do not invalidate the only callback when the same model re-notifies.
         if (uri && self._uri == uri && self._moodTrace) {
            return;
         }
         self._sperfMoodGen = (self._sperfMoodGen || 0) + 1;
         var gen = self._sperfMoodGen;
         // A previous entity's trace must not satisfy this entity's fast path.
         if (self._moodTrace) {
            try { self._moodTrace.destroy(); } catch (e) {}
            self._moodTrace = null;
         }
         self._uri = uri || null;
         if (!uri) {
            self.set('moodData', null);
            return;
         }

         var cache = self._sperfMoodCache;
         if (!cache || Object.keys(cache).length > 64) {
            cache = self._sperfMoodCache = {};
         }
         var entry = cache[uri];
         self.set('moodData', (entry && entry.data !== undefined) ? entry.data : null);

         var startTrace = function (store) {
            if (self.isDestroying || self.isDestroyed || gen !== self._sperfMoodGen) {
               return;
            }
            if (self._moodTrace) {
               try { self._moodTrace.destroy(); } catch (e) {}
            }
            self._moodTrace = new RadiantTrace(store, { current_mood_buff: {} })
               .progress(function (data) {
                  if (self.isDestroying || self.isDestroyed || gen !== self._sperfMoodGen) {
                     return;
                  }
                  self.set('moodData', data);
                  var c = self._sperfMoodCache = self._sperfMoodCache || {};
                  if (!c[uri]) { c[uri] = {}; }
                  c[uri].data = data;
               });
         };

         if (entry && entry.store) {
            startTrace(entry.store);
            return;
         }
         var attempts = 0;
         var fetchStore = function () {
            if (self.isDestroying || self.isDestroyed || gen !== self._sperfMoodGen || self.get('uri') != uri) {
               return;
            }
            attempts++;
            radiant.call('stonehearth:get_mood_datastore', uri)
               .done(function (response) {
                  if (self.isDestroying || self.isDestroyed || gen !== self._sperfMoodGen) {
                     return;
                  }
                  if (!response || !response.mood_datastore) {
                     return;
                  }
                  var c = self._sperfMoodCache = self._sperfMoodCache || {};
                  if (!c[uri]) { c[uri] = {}; }
                  c[uri].store = response.mood_datastore;
                  startTrace(response.mood_datastore);
               })
               .fail(function (err) {
                  // the game's answer for a thing without a mood; it arrives as { result: text }
                  if ((err && err.result || err) === 'no mood datastore' || self.isDestroying || self.isDestroyed || gen !== self._sperfMoodGen) {
                     return;
                  }
                  if (attempts < 2) {
                     setTimeout(fetchStore, 1000);
                  }
               });
         };
         fetchStore();
      };

      View.reopen({
         _modelUpdated: newModelUpdated.observes
            ? newModelUpdated.observes('model.uri')
            : newModelUpdated,
         willDestroyElement: function () {
            // Stock reads self._moodTrace without defining self, so the trace
            // was never destroyed here.
            this._sperfMoodGen = (this._sperfMoodGen || 0) + 1;
            if (this._moodTrace) {
               try { this._moodTrace.destroy(); } catch (e) {}
               this._moodTrace = null;
            }
            return this._super.apply(this, arguments);
         }
      });

      // No retrofit: Ember 1.8 registers .observes by METHOD NAME (target
      // null), so an already-registered observer on a live instance resolves
      // to the replaced method through normal name lookup after reopen().
      // Observer surgery here could corrupt watch counts or duplicate
      // observers; installing before instance creation is the supported
      // path and every recorded boot shows exactly that order.
      return 0;
   }

   // Manifest scripts have no ordering barrier, so each target arms on its
   // own bounded retry instead of sharing one readiness probe.
   function armTarget(name, className, fn) {
      var tries = 0;
      var attempt = function () {
         var View = typeof App !== 'undefined' && App[className];
         if (!View || !View.reopen || typeof Ember === 'undefined') {
            tries++;
            if (tries < 60) { setTimeout(attempt, 1000); }
            else { jslog(TAG + ' ' + name + ' SKIPPED (' + className + ' did not become available)'); }
            return;
         }
         try {
            var extra = fn();
            jslog(TAG + ' ' + name + ' INSTALLED'
               + (typeof extra === 'number' ? ' (retrofits=' + extra + ')' : ''));
         } catch (err) {
            jslog(TAG + ' ' + name + ' SKIPPED (' + err + ')');
         }
      };
      attempt();
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o && o['mods.aoc.patches_enabled'] === false) {
               jslog(TAG + ' SKIPPED (patches_enabled=false)');
               return;
            }
            armTarget('v147_charsheet_dismiss', 'StonehearthCitizenCharacterSheetView', fixV147);
            armTarget('v148_stockpile_handlers', 'StonehearthStockpileView', fixV148);
            armTarget('v149_unitframe_mood', 'StonehearthUnitFrameView', fixV149);
         })
         .fail(function () {
            jslog(TAG + ' gate RPC fail, fail-closed, patch NOT applied');
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b7b23171 */
