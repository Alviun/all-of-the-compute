(window._aocUiEntries = window._aocUiEntries || []).push('v892_citizen_sort_memo');
// V-892 (gate mods.aoc.v892_fix, default on, kill switch mods.aoc.v892_fix=false; client page only, no save state; Codex
// G-1230 SP09-H1, Alviun 2026-10-30 "allt som går att göra ifrån codex"). ACE's Citizens list sorts its rows with the
// comparator from StonehearthCitizenTasksContainerView._getCitizenRowsSortFn (citizens.js:921-1002): every comparison
// extracts both citizens' sort keys again, and the name/activity/job/employer keys go through i18n.t each time (the
// name a second time for the tie-break). A sort of n citizens translates each citizen's key O(log n) times.
//
// Fix (bodies pinned, normalized FNV-1a 32 + length): the comparator factory is the same text with each extraction
// routed through extract(), and the three synchronous owners that sort with it (insertInSortedOrder :870,
// resetChildren :887, _sortCitizensDom :1020) open a scope for the length of their own call and close it in finally.
// Inside a scope the translated keys are kept per citizen id, extractor and model object; outside one (a comparator
// kept and called later) every key is extracted as stock does. Numeric keys, the comparison, direction, the name
// tie-break, missing ids/models and errors are unchanged. A scope opens only while i18n.t is one of ACE's two pinned
// translators and i18next's sendMissing is off (no missing-key side effects are skipped). One bounded
// `V892 DELIVERED #1` the first time a natural sort reused keys; cell traffic (window._aocV892.cell_active) is booked
// separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v892_fix';
   var counters = { install_state: 'none', installed: 0, scopes: 0, refused_scopes: 0, extracted: 0, reused: 0, cell_reused: 0,
                    delivered: 0 };
   var api = window._aocV892 = { counters: counters, cell_active: false, pins: null };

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
   // an override of a base method sits in Ember's super wrapper: its own body is the wrapped function (one layer only)
   function bodyOf(fn) {
      if (typeof fn !== 'function') { return null; }
      var w = fn.wrappedFunction;
      return w ? (w.wrappedFunction ? null : w) : fn;
   }
   // ACE 0.9.6.22 citizens.js :921-1002, :1004-1013, :870-884, :887-905, :1020-1032; helpers.js :62-108 and :111-159
   // sortFn_23b: ACE 0.9.6.23b's factory, the same text with its gather key reading the gather refs (V-1532 taken in)
   var PINS = { sortFn: 'c46ce435/3611', sortFn_23b: 'c6011cb9/3613', jobKey: 'eb1396c4/288', insert: '6d82d197/375', reset: 'ae896a5a/408', sortDom: 'ca4dede2/359',
                t_plain: '6a658100/1715', t_backup: '8d180c20/1884' };
   api.pins = PINS;
   api.signatureOf = signatureOf;
   var MEMO = { 'job': true, 'name': true, 'activity': true, 'working-for': true };

   var lastT = null, lastTok = false;
   function translatorPure() {
      var t = window.i18n && i18n.t;
      if (t !== lastT) {
         lastT = t;
         var s = signatureOf(t);
         lastTok = s !== null && (s === PINS.t_plain || s === PINS.t_backup);
      }
      return lastTok && !!i18n.options && i18n.options.sendMissing !== true;
   }

   // the comparator factory of citizens.js:921-1002; extractions go through extract()
   var SORT_FN = function(citizensMap) {
      var self = this;
      // Sort based on the sorting property selected by player
      var sortDirection = self.containerParentView.get('sortDirection') || citizensLastSortDirection;
      var sortKey = self.containerParentView.get('sortKey') || citizensLastSortKey;
      var keyExtractors = {
         'job': function(x) {
            return self._getJobSortKey(x['stonehearth:job']);
         },
         'name': function(x) {
            return x['stonehearth:unit_info'] && i18n.t(x['stonehearth:unit_info'].custom_name, {self: x});
         },
         'activity': function(x) {
            return x['stonehearth:ai'] && i18n.t(x['stonehearth:ai'].status_text_key, {self: x});
         },
         'body': function(x) {
            return x['stonehearth:attributes'] && x['stonehearth:attributes'].attributes.body.user_visible_value;
         },
         'mind': function(x) {
            return x['stonehearth:attributes'] && x['stonehearth:attributes'].attributes.mind.user_visible_value;
         },
         'spirit': function(x) {
            return x['stonehearth:attributes'] && x['stonehearth:attributes'].attributes.spirit.user_visible_value;
         },
         'happiness': function(x) {
            return x['stonehearth:happiness'] && x['stonehearth:happiness'].current_happiness;
         },
         'health': function(x) {
            var incapacitationState = x['stonehearth:incapacitation'].sm.current_state;
            var currentGuts = Math.ceil(x['stonehearth:expendable_resources'].resources.health);
            var maxGuts = Math.ceil(x['stonehearth:attributes'].attributes.max_guts.user_visible_value);
            if (currentGuts < maxGuts) {
               return currentGuts / maxGuts + (incapacitationState == 'recuperating' ? 2 : 0);
            }
            var currentHealth = Math.ceil(x['stonehearth:expendable_resources'].resources.health);
            var maxHealth = Math.ceil(x['stonehearth:attributes'].attributes.max_health.user_visible_value);
            var effMaxHealthPercent = Math.ceil(x['stonehearth:attributes'].attributes.effective_max_health_percent.user_visible_value || 100);
            return currentHealth / maxHealth + (effMaxHealthPercent != 100 && 6 || 4);
         },
         'working-for': function(x) {
            return x['stonehearth:work_order'] && i18n.t(x['stonehearth:work_order'].working_for);
         },
         'haul-enabled': function(x) {
            return x['stonehearth:work_order'] && (x['stonehearth:work_order'].work_order_refs.haul && x['stonehearth:work_order'].work_order_statuses.haul != 'disabled') ? 1 : 0;
         },
         'mine-enabled': function(x) {
            return x['stonehearth:work_order'] && (x['stonehearth:work_order'].work_order_refs.mine && x['stonehearth:work_order'].work_order_statuses.mine != 'disabled') ? 1 : 0;
         },
         'gather-enabled': function(x) {
            // ACE reads the mine refs here (its gather row is a copy of the mine row); V-1532's switch
            // (v1532_gather_sort.js) makes this copy read the gather refs; without it the line is ACE's
            var refs = (api.ace_gather === true || (window._aocV1532 && window._aocV1532.on === true)) ? 'gather' : 'mine';
            return x['stonehearth:work_order'] && (x['stonehearth:work_order'].work_order_refs[refs] && x['stonehearth:work_order'].work_order_statuses.gather != 'disabled') ? 1 : 0;
         },
         'build-enabled': function(x) {
            return x['stonehearth:work_order'] && (x['stonehearth:work_order'].work_order_refs.build && x['stonehearth:work_order'].work_order_statuses.build != 'disabled') ? 1 : 0;
         },
         'job-enabled': function(x) {
            return x['stonehearth:work_order'] && (x['stonehearth:work_order'].work_order_refs.job && x['stonehearth:work_order'].work_order_statuses.job != 'disabled') ? 1 : 0;
         },
      };

      // inside an owner's scope a translated key is kept per citizen id, extractor and model object
      var extract = function(k, id, model) {
         var scope = self._aocV892Scope;
         if (!scope || scope.view !== self || MEMO[k] !== true) {
            return keyExtractors[k](model);
         }
         var slot = '#' + id + '|' + k;
         var hit = scope.memo[slot];
         if (hit && hit.m === model) {
            if (api.cell_active === true) { counters.cell_reused++; } else { counters.reused++; scope.reused++; }
            return hit.v;
         }
         var v = keyExtractors[k](model);
         counters.extracted++;
         scope.memo[slot] = { m: model, v: v };
         return v;
      };

      return function(aCitizenId, bCitizenId) {
         if (!aCitizenId || !bCitizenId) {
            return 0;
         }

         var aModel = self.currentCitizensMap[aCitizenId];
         var bModel = self.currentCitizensMap[bCitizenId];

         if (!aModel || !bModel) {
            return 0;
         }
         var aKey = extract(sortKey, aCitizenId, aModel);
         var bKey = extract(sortKey, bCitizenId, bModel);
         var n = (typeof aKey == 'string') ? aKey.localeCompare(bKey) : (aKey < bKey ? -1 : (aKey > bKey) ? 1 : 0);
         if (n == 0) {
            var aName = extract('name', aCitizenId, aModel);
            var bName = extract('name', bCitizenId, bModel);
            n = aName ? aName.localeCompare(bName) : 0;
         }

         return n * sortDirection;
      };
   };

   // an owner's own call: a fresh scope (when the translator is pure), restored in finally
   function scoped(view, run) {
      var prev = view._aocV892Scope;
      var scope = null;
      if (translatorPure()) { scope = { view: view, memo: {}, reused: 0 }; counters.scopes++; } else { counters.refused_scopes++; }
      view._aocV892Scope = scope;
      try {
         return run();
      } finally {
         view._aocV892Scope = prev;
         if (scope && scope.reused > 0 && counters.delivered === 0) {
            counters.delivered = 1;
            jslog('[aoc] V892 DELIVERED #1 a Citizens sort reused ' + scope.reused + ' translated sort keys within one sort');
         }
      }
   }
   api.replica = SORT_FN;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthCitizenTasksContainerView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('Citizens container view is not an Ember class'); }
      if (!window.i18n || typeof i18n.t !== 'function' || !i18n.options) { return skip('i18n missing'); }
      var P = V.proto();
      var have = { sortFn: bodyOf(P._getCitizenRowsSortFn), jobKey: bodyOf(P._getJobSortKey), insert: bodyOf(P.insertInSortedOrder),
                   reset: bodyOf(P.resetChildren), sortDom: bodyOf(P._sortCitizensDom) };
      for (var k in have) {
         if (k === 'sortFn' && signatureOf(have[k]) === PINS.sortFn_23b) { api.ace_gather = true; continue; }
         if (Object.prototype.hasOwnProperty.call(have, k) && signatureOf(have[k]) !== PINS[k]) {
            return skip(k + ' differs: read ' + (have[k] ? signatureOf(have[k]) : 'a foreign layer'));
         }
      }
      var tsig = signatureOf(i18n.t);
      if (tsig !== PINS.t_plain && tsig !== PINS.t_backup) { return skip('i18n.t is not ACE\'s translator: read ' + tsig); }
      try {
         V.reopen({
            _getCitizenRowsSortFn: SORT_FN,
            insertInSortedOrder: function () { var self = this, args = arguments, sup = this._super; return scoped(self, function () { return sup.apply(self, args); }); },
            resetChildren: function () { var self = this, args = arguments, sup = this._super; return scoped(self, function () { return sup.apply(self, args); }); },
            _sortCitizensDom: function () { var self = this, args = arguments, sup = this._super; return scoped(self, function () { return sup.apply(self, args); }); }
         });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._getCitizenRowsSortFn;
      if (now !== SORT_FN && !(now && now.wrappedFunction === SORT_FN)) { return skip('reopen did not land', 'failed'); }
      api.originals = have;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (Citizens sorting keeps translated sort keys for the length of one synchronous sort; comparator '
         + PINS.sortFn + ', owners scoped; default on, kill switch mods.aoc.v892_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthCitizenTasksContainerView && typeof App.StonehearthCitizenTasksContainerView.proto === 'function' && window.i18n) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('Citizens container view never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v892_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v892_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b63ae721 */
