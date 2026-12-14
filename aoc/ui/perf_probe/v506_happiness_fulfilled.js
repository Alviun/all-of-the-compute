(window._aocUiEntries = window._aocUiEntries || []).push('v506_happiness_fulfilled');
/*
   V-506 happiness requirement row (gate mods.aoc.v506_fix, default ON since
   2026-09-05; explicit false is the kill switch).

   ACE's delivery quest dialog formats the happiness requirement's `count` as a
   localized string ("5 (all)") when min_citizens == 'all' (delivery_quest_dialog.js
   :123-125) and computes `fulfilled` correctly with a numeric threshold (:141).
   Its `_updateFromI18nData` observer (:359-400) then overwrites the flag in the
   not-found branch with `real_available_count >= requirements[i].count`, i.e.
   `5 >= "5 (all)"` -> false, so a fulfilled happiness row renders as
   unfulfilled. The server's requirements_met and the Complete button are not
   affected; only the row's class is wrong.

   Form: reopen with an exact replica of `_updateFromI18nData` whose ONLY change
   is a numeric threshold for happiness rows (all -> current citizen count,
   otherwise min_citizens), same observer keys. Body tokens are checked first;
   drift keeps stock.
*/
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v506_fix';
   // cell_*: traffic from a harness stand-in `this` marked _aocV506Cell (G-849);
   // it never feeds the product counters or consumes the one receipt.
   var counters = { updates: 0, rows: 0, happiness_rows: 0, corrected: 0, corrected_fulfilled: 0, corrected_unfulfilled: 0, delivered: 0,
                    cell_updates: 0, cell_rows: 0, cell_corrected: 0 };
   window._aocV506 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }
   function orderedTokens(src, tokens) {
      if (!src) { return false; }
      var pos = 0;
      for (var i = 0; i < tokens.length; i++) {
         var at = src.indexOf(tokens[i], pos);
         if (at === -1) { return false; }
         pos = at + tokens[i].length;
      }
      return true;
   }

   // Numeric happiness threshold exactly as the formatter derives `required`
   // (delivery_quest_dialog.js:112-124); every other type keeps its count.
   function thresholdFor(requirement, row) {
      if (requirement && requirement.type === 'happiness') {
         if (requirement.min_citizens === 'all') {
            try { return App.population.getPopulationData().citizens.size; } catch (e) { return row.count; }
         }
         return requirement.min_citizens;
      }
      return row.count;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthDeliveryQuestBulletinDialog) { return false; }
      var proto = App.StonehearthDeliveryQuestBulletinDialog.proto();
      if (proto._aocV506) { return true; }
      var src = realBody(proto._updateFromI18nData);
      if (!orderedTokens(src, ["'model.i18n_data'", "'requirements'", "'model.data.requirements'", "'req_' + id", 'i18n_reqs.push',
                               "'give_item'", 'keep_items', "'give_material'", "'real_available_count'", "'items_cached_class'",
                               "'cached_count'", "'fulfilled'", 'requirement.count', 'foundReq = true', '!foundReq',
                               "'real_available_count'", "'items_cached_class'", "'cached_count'", "'fulfilled'", 'requirements[i].count'])) {
         jslog(TAG + ' SKIPPED (_updateFromI18nData body drifted -- stock kept)');
         return true;
      }
      App.StonehearthDeliveryQuestBulletinDialog.reopen({
         _aocV506: true,
         // Exact replica of delivery_quest_dialog.js:359-400; the ONLY change is
         // the numeric threshold in the not-found branch.
         _updateFromI18nData: function() {
            var self = this;
            var cell = self._aocV506Cell === true;
            if (cell) { counters.cell_updates++; } else { counters.updates++; }
            var i18n_data = self.get('model.i18n_data');
            var requirements = self.get('requirements');
            var rawReqData = self.get('model.data.requirements');
            if (!requirements || !rawReqData) return;

            // we have to match up any requirements listed in i18n_data with the overall requirements
            var id = 1;
            var i18n_reqs = [];
            while (true) {
               var data = i18n_data && i18n_data['req_' + id];
               if (!data) break;
               i18n_reqs.push(data);
               id++;
            }

            for (var i = 0; i < requirements.length; i++) {
               var requirement = rawReqData[i];
               var foundReq = false;
               if (cell) { counters.cell_rows++; } else { counters.rows++; }
               for (var j = 0; j < i18n_reqs.length; j++) {
                  var i18nData = i18n_reqs[j];
                  var i18nReq = i18nData.requirement;
                  if ((requirement.type == 'give_item' && !requirement.keep_items && i18nReq.uri == requirement.uri) ||
                        (requirement.type == 'give_material' && !requirement.keep_items && i18nReq.material == requirement.material)) {
                     Ember.set(requirements[i], 'real_available_count', requirements[i].available_count + (i18nData.quantity || 0));
                     Ember.set(requirements[i], 'items_cached_class', i18nData.items_cached_class || 'noCache');
                     Ember.set(requirements[i], 'cached_count', i18nData.quantity && " <span class='numCached'>(" + i18nData.quantity + ")</span>" || '');
                     Ember.set(requirements[i], 'fulfilled', requirements[i].real_available_count >= requirement.count);
                     foundReq = true;
                     break;
                  }
               }

               if (!foundReq) {
                  Ember.set(requirements[i], 'real_available_count', requirements[i].available_count);
                  Ember.set(requirements[i], 'items_cached_class', '');
                  Ember.set(requirements[i], 'cached_count', '');
                  var threshold = thresholdFor(requirement, requirements[i]);
                  var fulfilled = requirements[i].real_available_count >= threshold;
                  if (requirement && requirement.type === 'happiness') {
                     if (!cell) { counters.happiness_rows++; }
                     var stockVerdict = requirements[i].real_available_count >= requirements[i].count;
                     if (stockVerdict !== fulfilled) {
                        if (cell) {
                           counters.cell_corrected++;
                        } else {
                           counters.corrected++;
                           if (fulfilled) { counters.corrected_fulfilled++; } else { counters.corrected_unfulfilled++; }
                           // One bounded receipt per page generation, only when a counted value meets the numeric
                           // threshold the shipped string compare rejected. The '?' placeholder before the happiness
                           // trace answers is corrected the other way ('?' >= "N (all)" is true as strings) and
                           // never books it. Harness stand-ins never reach this branch.
                           if (fulfilled && counters.delivered === 0) {
                              counters.delivered = 1;
                              jslog(TAG + ' DELIVERED #1 fulfilled happiness row kept fulfilled (' + requirements[i].real_available_count + ' >= ' + threshold + '; the shipped compare ' + requirements[i].real_available_count + ' >= "' + requirements[i].count + '" was false)');
                           }
                        }
                     }
                  }
                  Ember.set(requirements[i], 'fulfilled', fulfilled);
               }
            }
         }.observes('model.i18n_data', 'requirements'),
      });
      jslog(TAG + ' INSTALLED (numeric happiness threshold in _updateFromI18nData; all other rows as stock)');
      return true;
   }

   function arm() {
      var polls = 0;
      var t = setInterval(function () {
         polls++;
         var done = false;
         try { done = tryInstall(); } catch (e) { jslog(TAG + ' installfel: ' + e); done = true; }
         if (done) { clearInterval(t); return; }
         if (polls >= 120) { clearInterval(t); jslog(TAG + ' SKIPPED (the class never appeared within 120 s)'); }
      }, 1000);
   }

   $(document).ready(function () {
      var attempts = 0;
      function query(key, cb) {
         var answered = false;
         var timer = setTimeout(function () { if (!answered) { answered = true; cb(false, null); } }, 8000);
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (answered) { return; } answered = true; clearTimeout(timer); cb(true, o ? o[key] : undefined); })
            .fail(function () { if (answered) { return; } answered = true; clearTimeout(timer); cb(false, null); });
      }
      function gate() {
         attempts++;
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v506_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch: v506_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0ec19a5d */
