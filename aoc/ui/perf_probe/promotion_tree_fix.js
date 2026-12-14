(window._aocUiEntries = window._aocUiEntries || []).push('promotion_tree_fix');
// Stop the promotion tree's inventory trace while ACE keeps the view hidden.
// Recreate the projection on show and reject responses from an earlier display
// cycle. ES5 for the embedded browser.

(function () {
   'use strict';

   var TAG = '[aoc] PATCH s4_promotion_tree_trace';
   var tries = 0;
   var MAX_TRIES = 30;   // 30 x 2 s = give up after 60 s (class never appeared)

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function apply() {
      if (window._aocV008 && window._aocV008.counters && window._aocV008.counters.installed === 1) {
         jslog(TAG + ' SKIPPED (superseded: the v008 owner is installed on this page)');
         return;
      }
      if (typeof App === 'undefined' || !App.StonehearthPromotionTree || !App.StonehearthPromotionTree.reopen) {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (view class never appeared)');
         }
         return;
      }

      // ACE-ONLY form lock (vanilla bug report 2026-08-20, Bruno): this
      // patch exists for ACE's persistent hidden-view lifecycle. Vanilla
      // creates/destroys the tree per open and has NO dismiss/show --
      // reopening dismiss onto the vanilla class made BOTH close paths
      // (gui.js:24-27 X button, container_view.js:29-31 ESC) take the
      // dismiss branch into a no-op _super, so the tree could never be
      // closed. Only patch the ACE shape; anything else is untouched.
      var proto = App.StonehearthPromotionTree.proto ? App.StonehearthPromotionTree.proto() : null;
      if (!proto || typeof proto.dismiss !== 'function' || typeof proto.show !== 'function') {
         jslog(TAG + ' SKIPPED (no dismiss/show on class -- vanilla lifecycle, nothing to fix)');
         return;
      }

      // Increment the generation on both show and dismiss so responses from a
      // previous display cycle cannot create a trace on the hidden view.
      // Keep inventory_data: ACE gates its availability rebuild on this value,
      // and clearing it would leave stale rendered state.
      App.StonehearthPromotionTree.reopen({
         // Install a temporary generation-aware accessor before stock starts
         // its initial RPC. It removes itself after the first real assignment
         // so later show cycles use a normal data field.
         didInsertElement: function () {
            var self = this;
            var gen0 = (self._sperfShowGen || 0);
            self._sperfCreatedAt = Date.now();
            self._sperfLastShowAt = Date.now();
            jslog(TAG + ' DIAG create citizen=' + (typeof self.get('citizen')) +
               ' inv=' + (self.get('inventory_data') ? 1 : 0));
            if (!self._sperfInvObserver) {
               self._sperfInvObserver = true;
               try {
                  self.addObserver('inventory_data', function () {
                     if (self._sperfInvLogged) { return; }
                     self._sperfInvLogged = true;
                     jslog(TAG + ' DIAG inventory_data forst efter ' +
                        (Date.now() - (self._sperfCreatedAt || 0)) + ' ms');
                  });
               } catch (eO) {}
            }
            try {
               var backing;
               Object.defineProperty(self, '_playerInventoryTrace', {
                  configurable: true,
                  get: function () { return backing; },
                  set: function (v) {
                     if (v) {
                        var stale = (self._sperfShowGen || 0) !== gen0;
                        if (stale && typeof v.destroy === 'function') {
                           try { v.destroy(); } catch (eK) {}
                           jslog(TAG + ' STALE RESPONSE: initial tracker result discarded after dismiss');
                        } else {
                           backing = v;
                        }
                        // The guard is needed only for this first assignment.
                        try {
                           Object.defineProperty(self, '_playerInventoryTrace', {
                              configurable: true, writable: true, value: backing
                           });
                        } catch (eD) {}
                        return;
                     }
                     backing = v;
                  }
               });
            } catch (eP) {}
            this._super();
         },
         dismiss: function () {
            var sinceShow = Date.now() - (this._sperfLastShowAt || 0);
            if (sinceShow >= 0 && sinceShow < 250) {
               jslog(TAG + ' DIAG dismiss SUPPRESSED (' + sinceShow + ' ms efter show -- toggle-dubbelanrop)');
               return;
            }
            this._sperfShowGen = (this._sperfShowGen || 0) + 1;
            jslog(TAG + ' DIAG dismiss gen=' + this._sperfShowGen +
               ' trace=' + (this._playerInventoryTrace ? 1 : 0) +
               ' citizen=' + (this.get('citizen') ? (typeof this.get('citizen')) : 'null'));
            if (this._playerInventoryTrace) {
               this._playerInventoryTrace.destroy();
               this._playerInventoryTrace = null;
            }
            this._super();
         },
         // Recreation with a starvation watchdog. inventory_data gates
         // ACE's ENTIRE tree build (_updateTalismanData bails without it),
         // so a single dead link here silently blocks EVERY promotion.
         // Any failure mode -- RPC reject, constructor throw, dead trace --
         // is retried while the view stays visible in this display cycle.
         _sperfRecreateTrace: function (gen, attempt) {
            var self = this;
            radiant.call_obj('stonehearth.inventory', 'get_item_tracker_command', 'stonehearth:basic_inventory_tracker')
               .done(function (response) {
                  if (self.isDestroyed || self.isDestroying || self._playerInventoryTrace) {
                     return;
                  }
                  if (self._sperfShowGen !== gen) {
                     jslog(TAG + ' DIAG rpc-stale gen=' + gen + ' cur=' + self._sperfShowGen);
                     return;   // The display cycle changed during the RPC.
                  }
                  try {
                     var newTrace = new StonehearthDataTrace(response.tracker, { tracking_data: { '*': {} } });
                     newTrace.progress(function (r) {
                        if (self.isDestroyed || self.isDestroying) {
                           return;
                        }
                        if (self._playerInventoryTrace !== newTrace) {
                           jslog(TAG + ' DIAG progress-stale (trace ersatt/riven)');
                           return;
                        }
                        self.set('inventory_data', r.tracking_data);
                     });
                     self._playerInventoryTrace = newTrace;
                  } catch (eT) {
                     jslog(TAG + ' DIAG trace-create THREW gen=' + gen + ' err=' + eT);
                     self._playerInventoryTrace = null;
                  }
               })
               .fail(function (e) {
                  jslog(TAG + ' DIAG RPC FAILED gen=' + gen + ' attempt=' + attempt + ' err=' + JSON.stringify(e));
               });
            // Watchdog: if this display cycle still has no inventory_data
            // shortly, the chain above died somewhere -- rebuild it.
            if (attempt < 3) {
               setTimeout(function () {
                  if (self.isDestroyed || self.isDestroying) { return; }
                  if (self._sperfShowGen !== gen) { return; }
                  if (self.get('inventory_data')) { return; }
                  jslog(TAG + ' DIAG SELF-HEAL gen=' + gen + ' attempt=' + (attempt + 1));
                  if (self._playerInventoryTrace) {
                     try { self._playerInventoryTrace.destroy(); } catch (eD) {}
                     self._playerInventoryTrace = null;
                  }
                  self._sperfRecreateTrace(gen, attempt + 1);
               }, 3000);
            }
         },
         show: function (citizen, job_index) {
            var self = this;
            self._sperfLastShowAt = Date.now();
            var gen = (self._sperfShowGen || 0) + 1;
            self._sperfShowGen = gen;
            jslog(TAG + ' DIAG show gen=' + gen +
               ' trace=' + (self._playerInventoryTrace ? 1 : 0) +
               ' inv=' + (self.get('inventory_data') ? 1 : 0));
            if (!self._playerInventoryTrace) {
               self._sperfRecreateTrace(gen, 1);
            }
            this._super(citizen, job_index);
         }
      });
      jslog(TAG + ' INSTALLED');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               var enabled = o['mods.aoc.patches_enabled'];
               if (enabled === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               // V-008: mods.aoc.v008_fix (default on since its fix/control cells, C720) hands the PromotionTree
               // lifecycle to v008_promotion_owner.js, which installs under a readiness token; this patch then stands
               // down so the two never stack. Only the kill switch mods.aoc.v008_fix=false keeps this patch.
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v008_fix')
                  .done(function (o2) {
                     if (!o2 || o2['mods.aoc.v008_fix'] !== false) {
                        jslog(TAG + ' SKIPPED (superseded by mods.aoc.v008_fix, default on; kill switch mods.aoc.v008_fix=false keeps this patch)');
                        return;
                     }
                     apply();
                  })
                  .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      // V-008 residual: the former 3 s warmup was an artificial readiness gap
      // in which a stock PromotionTree could be created, dismissed and left
      // with its hidden trace (app.js advances readiness on script onload,
      // not on this timer). The gate itself already waits for the radiant
      // bridge and apply() polls for the class, so arm immediately.
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f092f25b */
