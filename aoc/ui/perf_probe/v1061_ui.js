(window._aocUiEntries = window._aocUiEntries || []).push('v1061_ui');
// V-1061..V-1065 (Codex G-1294..G-1299, CR-331/CR-346; client page only, no save state; kill switches
// mods.aoc.v1061_fix .. mods.aoc.v1065_fix, default on). Two ACE views, every replaced body pinned (normalized
// FNV-1a 32 + length); a body that differs keeps the original.
//
// The delivery quest dialog (delivery_quest_dialog.js, identical in stock and ACE for these methods):
//   V-1061 _traceGold (:262-297) traces the basic inventory tracker down to every gold item's stacks component and sums
//          the stacks on every tracker delivery. The inventory already publishes that sum: _pre_activate keeps
//          read_only_gold_amount equal to get_gold_count through trace_gold on the same tracker (inventory.lua
//          :107-111, :828-844, :948-962). Fix: goldOnHand comes from a shallow trace of the inventory, and the tracker
//          is traced with an empty projection only so that each of its deliveries still asks the server to
//          recalculate, as stock's progress did (child stack updates never reach that progress: trace.js notifies a
//          parent only on its first expansion).
//   V-1062 _startTraces (:34-57) guards only on `_traces.length > 0`, and a leg pushes its trace when its RPC
//          answers. A second requirements snapshot before any answer starts every RPC leg again (each tracker traced
//          twice, each delivery recalculated twice). Fix: the original bodies run; while a leg's RPC is pending, the
//          start stock would make again is held as a debt and run when that answer fails (stock's second start acted
//          as the retry), and dropped when it succeeds. Legs that are not pending start as stock.
// The building cost list (ACE cost_list.js):
//   V-1064 _updateAvailable (:283-306) sets a new row list on every inventory and crafter update, re-rendering every
//          row and queueing a tooltip pass. Fix: a list equal to the shown one (same length, every entry with the
//          same keys and strictly equal values; the template reads only entry fields) is not set again.
//   V-1065 _updateCraftableItems (:219-281) compares `i < craftable.crafters.count`; an array has no count, so each
//          recipe adds a crafter record and a job with two recipes for a product is listed twice. Fix: `.length`, and
//          the lower-level comparison uses the `level_requirement || 1` the record stores, so each job keeps one
//          record at its lowest level and the product's craftable flag is unchanged. Deliberate output change: the
//          missing-crafter tooltip lists each job once, at its lowest level.
// One bounded `V106x DELIVERED #1` row per fix for the first natural effect; cell traffic
// (window._aocV1061.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var GOLD = 'stonehearth:loot:gold';
   var counters = {
      v1061: { state: 'none', views: 0, gold_updates: 0, recalc_triggers: 0, cell_views: 0, delivered: 0 },
      v1062: { state: 'none', legs: 0, held: 0, dropped: 0, retried: 0, cell_held: 0, delivered: 0 },
      v1064: { state: 'none', updates: 0, published: 0, equal_kept: 0, cell_equal_kept: 0, delivered: 0 },
      v1065: { state: 'none', runs: 0, records: 0, merged: 0, cell_merged: 0, delivered: 0 }
   };
   var api = window._aocV1061 = { counters: counters, cell_active: false, on: {}, original: {} };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   function signatureOf(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   // ACE 0.9.6.22; the delivery quest methods are the same text in stock 949
   var PINS = {
      startTraces: '1a9d9ec3/1057',          // :34-57
      traceItems: '947c41a1/917',            // :184-216
      traceHappiness: 'fbc6689f/679',        // :231-260
      traceGold: 'b0fe6834/806',             // :262-297
      traceTradeStats: 'd573d588/486',       // :299-319
      traceItemQualities: '1d35216b/833',    // :321-344
      updateAvailable: 'a4a94ba5/456',       // ACE cost_list.js :283-306 (stock's differs: not patched)
      updateCraftableItems: '3b97cf90/1559'  // ACE cost_list.js :219-281 (ACE only)
   };
   var START_OBSERVES = ['model.data.requirements'];
   api.pins = PINS;
   api.signatureOf = signatureOf;

   function cell() { return api.cell_active === true; }
   function delivered(id, text) {
      var c = counters[id];
      if (c.delivered === 0) {
         c.delivered = 1;
         jslog('[aoc] ' + id.toUpperCase() + ' DELIVERED #1 ' + text);
      }
   }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }

   // ---- V-1061: the gold sum from the inventory, the tracker only as the recalculation trigger -------------------
   var GOLD_V1061 = function () {
      var self = this;
      if (cell()) { counters.v1061.cell_views++; } else { counters.v1061.views++; }
      radiant.call_obj('stonehearth.inventory', 'get_inventory_command')
         .done(function (response) {
            if (self.isDestroying || self.isDestroyed) {
               return;
            }
            self._traces.push(new StonehearthDataTrace(response.result, {})
               .progress(function (inventory) {
                  if (self.isDestroying || self.isDestroyed) {
                     return;
                  }
                  counters.v1061.gold_updates++;
                  if (!cell()) { delivered('v1061', 'a gold delivery quest showed the inventory\'s gold sum without tracing every gold item'); }
                  self.set('goldOnHand', inventory.read_only_gold_amount || 0);
               }));
         });
      radiant.call_obj('stonehearth.inventory', 'get_item_tracker_command', 'stonehearth:basic_inventory_tracker')
         .done(function (response) {
            if (self.isDestroying || self.isDestroyed) {
               return;
            }
            self._traces.push(new StonehearthDataTrace(response.tracker, {})
               .progress(function () {
                  if (self.isDestroying || self.isDestroyed) {
                     return;
                  }
                  counters.v1061.recalc_triggers++;
                  self._callCallback('on_recalculate_requirements');
               }));
         });
   };

   // ---- V-1062: one owner per RPC leg -------------------------------------------------------------------------------
   var LEGS = ['_traceItems', '_traceHappiness', '_traceGold', '_traceTradeStats', '_traceItemQualities'];
   var LEG_PIN = { _traceItems: 'traceItems', _traceHappiness: 'traceHappiness', _traceGold: 'traceGold',
                   _traceTradeStats: 'traceTradeStats', _traceItemQualities: 'traceItemQualities' };
   var RPC_TARGETS = { 'stonehearth.inventory': true, 'stonehearth:get_population': true };

   function settleAttempt(view, leg, att) {
      if (!att.closed || att.failed || att.ok < att.rpcs) { return; }
      if (leg.owed > 0) { counters.v1062.dropped += leg.owed; }
      leg.owed = 0;
   }
   function failAttempt(view, leg, att) {
      if (att.retried) { return; }
      att.retried = true;
      if (leg.owed > 0 && !dead(view)) {
         leg.owed--;
         counters.v1062.retried++;
         view[leg.name].apply(view, leg.args);
      }
   }
   function hookRpc(orig, view, leg, att) {
      return function () {
         var d = orig.apply(this, arguments);
         if (RPC_TARGETS[arguments[0]] === true && d && typeof d.done === 'function' && typeof d.fail === 'function') {
            att.rpcs++;
            leg.pending++;
            d.done(function () { leg.pending--; att.ok++; settleAttempt(view, leg, att); });
            d.fail(function () { leg.pending--; att.failed = true; failAttempt(view, leg, att); });
         }
         return d;
      };
   }
   function held(view, leg) {
      leg.owed++;
      if (cell()) { counters.v1062.cell_held++; return; }
      counters.v1062.held++;
      delivered('v1062', 'a delivery quest did not start a tracker leg again while its first answer was pending');
   }
   function legWrapper(name) {
      return function () {
         var self = this;
         var args = Array.prototype.slice.call(arguments);
         var legs = self._aocV1062Legs || (self._aocV1062Legs = {});
         var key = name + '(' + args.join(',') + ')';
         var leg = legs[key] || (legs[key] = { name: name, args: args, pending: 0, owed: 0 });
         if (self._aocV1062InStart === true && leg.pending > 0) {
            held(self, leg);
            return;
         }
         counters.v1062.legs++;
         var att = { rpcs: 0, ok: 0, failed: false, retried: false, closed: false };
         var oc = radiant.call_obj, oc2 = radiant.call;
         radiant.call_obj = hookRpc(oc, self, leg, att);
         radiant.call = hookRpc(oc2, self, leg, att);
         try {
            return self._super.apply(self, arguments);
         } finally {
            radiant.call_obj = oc;
            radiant.call = oc2;
            att.closed = true;
            settleAttempt(self, leg, att);
         }
      };
   }
   var START_V1062 = function () {
      var self = this;
      var prev = self._aocV1062InStart;
      self._aocV1062InStart = true;
      try {
         return self._super.apply(self, arguments);
      } finally {
         self._aocV1062InStart = prev;
      }
   };

   // ---- V-1064: an equal row list is not set again -----------------------------------------------------------------
   function sameRows(shown, arr) {
      if (!shown || typeof shown !== 'object' || shown.length !== arr.length) { return false; }
      for (var i = 0; i < arr.length; i++) {
         var a = shown[i], b = arr[i];
         if (!a || typeof a !== 'object' || !b || typeof b !== 'object') { return false; }
         var ka = Object.keys(a), kb = Object.keys(b);
         if (ka.length !== kb.length) { return false; }
         for (var j = 0; j < kb.length; j++) {
            if (!Object.prototype.hasOwnProperty.call(a, kb[j]) || a[kb[j]] !== b[kb[j]]) { return false; }
         }
      }
      return true;
   }
   api.sameRows = sameRows;

   // cost_list.js:283-306; the only change is the comparison before the set
   var AVAIL_V1064 = function() {
      var self = this;

      if (!self._resource_cost || !self._item_cost || !self.usableInventoryTracker) {
         return;
      }

      var arr = [];
      _.forEach(self._resource_cost, function(count, material) {
         var entry = self._materialToViewData(material, count);
         if (entry && entry.count > 0) {
            arr.push(entry);
         }
      });

      _.forEach(self._item_cost, function(item) {
         var entry = self._itemToViewData(item);
         if (entry) {
            arr.push(entry);
         }
      });

      counters.v1064.updates++;
      if (sameRows(self.get('building_cost'), arr)) {
         if (cell()) { counters.v1064.cell_equal_kept++; } else {
            counters.v1064.equal_kept++;
            delivered('v1064', 'the building cost list kept its rows when an update left them unchanged');
         }
         return;
      }
      counters.v1064.published++;
      self.set('building_cost', arr);
   };

   // ---- V-1065: one crafter record per job --------------------------------------------------------------------------
   function mergedRecord() {
      if (cell()) { counters.v1065.cell_merged++; return; }
      counters.v1065.merged++;
      delivered('v1065', 'the building cost list kept one crafter entry per job for an item with several recipes');
   }
   // cost_list.js:219-281 with `.length` and the stored level in the comparison
   var CRAFT_V1065 = function() {
      var self = this;

      var craftableProducts = {};
      var jobData = App.jobController.getJobControllerData();
      if (!jobData || !jobData.jobs) {
         return;
      }
      counters.v1065.runs++;

      _.forEach(jobData.jobs, function(jobControllerInfo, jobUri) {
         if (!jobControllerInfo.recipe_list) {
            return;
         }

         var highestLevel = jobControllerInfo.highest_level;

         _.forEach(jobControllerInfo.recipe_list, function(category) {
            _.forEach(category.recipes, function(recipe_info, recipe_key) {
               var recipe = recipe_info.recipe;

               if (recipe.manual_unlock && !jobControllerInfo.manually_unlocked[recipe.recipe_key]) {
                  // do not show if no one can craft it
                  return;
               }

               var product_uri = recipe.product_uri;
               var craftable = craftableProducts[product_uri];
               if (!craftable) {
                  craftable = { crafters: [] };
                  craftableProducts[product_uri] = craftable;
               }

               var jobCraftable;
               for (var i = 0; i < craftable.crafters.length; i++) {
                  if (craftable.crafters[i].jobUri == jobUri) {
                     jobCraftable = craftable.crafters[i];
                     break;
                  }
               }

               if (!jobCraftable) {
                  jobCraftable = { jobUri: jobUri};
                  craftable.crafters.push(jobCraftable);
                  counters.v1065.records++;
               } else {
                  mergedRecord();
               }

               if (!jobCraftable.level || jobCraftable.level > (recipe.level_requirement || 1)) {
                  jobCraftable.level = recipe.level_requirement || 1;
                  jobCraftable.craftable = jobControllerInfo.num_members > 0 && jobCraftable.level <= highestLevel;
               }
            });
         });
      });

      radiant.each(craftableProducts, function(uri, craftable) {
         var isCraftable = false;
         _.forEach(craftable.crafters, function(jobCraftable) {
            isCraftable |= jobCraftable.craftable;
         });
         craftable.craftable = isCraftable;
      });

      self._craftableItems = craftableProducts;
   };

   api.bodies = { gold1061: GOLD_V1061, start1062: START_V1062, avail1064: AVAIL_V1064, craft1065: CRAFT_V1065 };

   // ---- install -------------------------------------------------------------------------------------------------------
   function row(key, text) { jslog(TAG + key + ' ' + text); }
   function skip(id, reason, state) {
      counters[id].state = state || 'skipped';
      row(id + '_fix', 'SKIPPED (' + reason + ')');
   }
   function landed(P, key, body) {
      var now = P[key];
      return now === body || !!(now && now.wrappedFunction === body);
   }
   function emberClass(C) { return !!C && typeof C.proto === 'function' && typeof C.reopen === 'function'; }

   function installDialog(on) {
      var D = window.App && App.StonehearthDeliveryQuestBulletinDialog;
      var ids = ['v1061', 'v1062'];
      var i;
      if (!emberClass(D) || !window.Ember || typeof Ember.observer !== 'function') {
         for (i = 0; i < ids.length; i++) { if (on[ids[i]]) { skip(ids[i], 'delivery quest dialog is not an Ember class'); } }
         return;
      }
      if (typeof StonehearthDataTrace !== 'function' || !window.radiant || typeof radiant.call_obj !== 'function' || typeof radiant.each !== 'function') {
         for (i = 0; i < ids.length; i++) { if (on[ids[i]]) { skip(ids[i], 'StonehearthDataTrace or the radiant bridge is missing'); } }
         return;
      }
      var P = D.proto();
      var live = {};
      for (i = 0; i < LEGS.length; i++) { live[LEGS[i]] = P[LEGS[i]]; }
      live._startTraces = P._startTraces;
      var goldOk = signatureOf(live._traceGold) === PINS.traceGold;

      var goldBody = null, goldId = null;
      if (on.v1061) {
         if (goldOk) { goldBody = GOLD_V1061; goldId = 'v1061'; } else { skip('v1061', '_traceGold differs: read ' + signatureOf(live._traceGold)); }
      }

      // V-1062 checks the original bodies before the gold body changes
      var legsOk = null;
      if (on.v1062) {
         if (signatureOf(live._startTraces) !== PINS.startTraces) {
            legsOk = '_startTraces differs: read ' + signatureOf(live._startTraces);
         } else {
            var obs = live._startTraces.__ember_observes__;
            if (!obs || obs.length !== 1 || obs[0] !== START_OBSERVES[0]) { legsOk = '_startTraces observes other paths'; }
         }
         for (i = 0; !legsOk && i < LEGS.length; i++) {
            if (signatureOf(live[LEGS[i]]) !== PINS[LEG_PIN[LEGS[i]]]) { legsOk = LEGS[i] + ' differs: read ' + signatureOf(live[LEGS[i]]); }
         }
         if (legsOk) { skip('v1062', legsOk); }
      }

      if (goldBody) {
         try {
            D.reopen({ _traceGold: goldBody });
            D.proto();
            if (!landed(D.proto(), '_traceGold', goldBody)) { throw new Error('reopen did not land'); }
            api.original._traceGold = live._traceGold;
            api.on[goldId] = true;
            counters[goldId].state = 'installed';
            row('v1061_fix', 'INSTALLED (gold delivery quests read the inventory\'s gold sum; the inventory tracker is traced without its gold items, only to ask for the recalculation; _traceGold '
               + PINS.traceGold + '; default on, kill switch mods.aoc.v1061_fix=false)');
         } catch (e) {
            skip(goldId, 'reopen threw: ' + errText(e), 'failed');
         }
      }

      if (on.v1062 && !legsOk) {
         try {
            var mixin = { _startTraces: Ember.observer(START_OBSERVES[0], START_V1062) };
            for (i = 0; i < LEGS.length; i++) { mixin[LEGS[i]] = legWrapper(LEGS[i]); }
            D.reopen(mixin);
            var P2 = D.proto();
            if (!landed(P2, '_startTraces', START_V1062)) { throw new Error('reopen did not land'); }
            var o2 = P2._startTraces.__ember_observes__;
            if (!o2 || o2.length !== 1 || o2[0] !== START_OBSERVES[0]) { throw new Error('observer lost'); }
            api.original._startTraces = live._startTraces;
            api.on.v1062 = true;
            counters.v1062.state = 'installed';
            row('v1062_fix', 'INSTALLED (a delivery quest starts each tracker leg once while its answer is pending; a failed answer gets the start stock would have made; _startTraces '
               + PINS.startTraces + ' and five legs pinned, original bodies run; default on, kill switch mods.aoc.v1062_fix=false)');
         } catch (e2) {
            skip('v1062', 'reopen threw: ' + errText(e2), 'failed');
         }
      }
   }

   function installCostList(on) {
      var L = window.App && App.StonehearthBuildingCostListView;
      if (!emberClass(L) || typeof window._ !== 'function' || !window.radiant || typeof radiant.each !== 'function') {
         if (on.v1064) { skip('v1064', 'cost list view, underscore or radiant.each missing'); }
         if (on.v1065) { skip('v1065', 'cost list view, underscore or radiant.each missing'); }
         return;
      }
      var P = L.proto();
      var mixin = {}, n = 0;
      var liveAvail = P._updateAvailable, liveCraft = P._updateCraftableItems;
      if (on.v1064) {
         if (signatureOf(liveAvail) !== PINS.updateAvailable) { skip('v1064', '_updateAvailable differs: read ' + signatureOf(liveAvail)); }
         else if (typeof P._materialToViewData !== 'function' || typeof P._itemToViewData !== 'function') { skip('v1064', 'cost list row helpers missing'); }
         else { mixin._updateAvailable = AVAIL_V1064; n++; }
      }
      if (on.v1065) {
         if (signatureOf(liveCraft) !== PINS.updateCraftableItems) { skip('v1065', '_updateCraftableItems differs: read ' + signatureOf(liveCraft)); }
         else { mixin._updateCraftableItems = CRAFT_V1065; n++; }
      }
      if (!n) { return; }
      try {
         L.reopen(mixin);
         var P2 = L.proto();
         if (mixin._updateAvailable && !landed(P2, '_updateAvailable', AVAIL_V1064)) { throw new Error('_updateAvailable reopen did not land'); }
         if (mixin._updateCraftableItems && !landed(P2, '_updateCraftableItems', CRAFT_V1065)) { throw new Error('_updateCraftableItems reopen did not land'); }
      } catch (e) {
         if (mixin._updateAvailable) { skip('v1064', 'reopen threw: ' + errText(e), 'failed'); }
         if (mixin._updateCraftableItems) { skip('v1065', 'reopen threw: ' + errText(e), 'failed'); }
         return;
      }
      if (mixin._updateAvailable) {
         api.original._updateAvailable = liveAvail;
         api.on.v1064 = true;
         counters.v1064.state = 'installed';
         row('v1064_fix', 'INSTALLED (the building cost list does not set a row list equal to the shown one; _updateAvailable '
            + PINS.updateAvailable + '; default on, kill switch mods.aoc.v1064_fix=false)');
      }
      if (mixin._updateCraftableItems) {
         api.original._updateCraftableItems = liveCraft;
         api.on.v1065 = true;
         counters.v1065.state = 'installed';
         row('v1065_fix', 'INSTALLED (the building cost list keeps one crafter record per job at its lowest recipe level; _updateCraftableItems '
            + PINS.updateCraftableItems + '; default on, kill switch mods.aoc.v1065_fix=false)');
      }
   }
   api.installDialog = installDialog;
   api.installCostList = installCostList;

   // ---- gate ----------------------------------------------------------------------------------------------------------
   var IDS = ['v1061', 'v1062', 'v1064', 'v1065'];
   var GROUP = { dialog: ['v1061', 'v1062'], list: ['v1064', 'v1065'] };
   function skipAll(reason) { for (var i = 0; i < IDS.length; i++) { skip(IDS[i], reason); } }
   // every fix of a group that is on and not yet decided
   function skipOpen(group, on, reason, state) {
      for (var i = 0; i < GROUP[group].length; i++) {
         var id = GROUP[group][i];
         if (on[id] && counters[id].state === 'none') { skip(id, reason, state); }
      }
   }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries, on, done) {
      var A = window.App;
      var dOk = !!(A && emberClass(A.StonehearthDeliveryQuestBulletinDialog) && window.Ember);
      var lOk = !!(A && emberClass(A.StonehearthBuildingCostListView) && window.Ember);
      if (!done.dialog && dOk) {
         done.dialog = true;
         try { installDialog(on); } catch (e) { skipOpen('dialog', on, 'install fault: ' + errText(e), 'failed'); }
      }
      if (!done.list && lOk) {
         done.list = true;
         try { installCostList(on); } catch (e2) { skipOpen('list', on, 'install fault: ' + errText(e2), 'failed'); }
      }
      if (done.dialog && done.list) { return; }
      if (tries >= 90) {
         if (!done.dialog) { done.dialog = true; skipOpen('dialog', on, 'delivery quest dialog class never became available'); }
         if (!done.list) { done.list = true; skipOpen('list', on, 'cost list class never became available'); }
         return;
      }
      setTimeout(function () { waitReady(tries + 1, on, done); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skipAll('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skipAll('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skipAll('patches_enabled=false -- disabled via config'); return; }
         var on = {};
         (function next(i) {
            if (i >= IDS.length) {
               var any = false;
               for (var k = 0; k < IDS.length; k++) { if (on[IDS[k]]) { any = true; } }
               if (any) { waitReady(0, on, {}); }
               return;
            }
            var id = IDS[i];
            query('mods.aoc.' + id + '_fix', function (ok, val) {
               on[id] = ok && val !== false;
               if (!ok) { skip(id, 'config reply missing -- fail-closed'); }
               else if (val === false) { skip(id, 'kill switch mods.aoc.' + id + '_fix=false'); }
               next(i + 1);
            });
         })(0);
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8d3d5697 */
