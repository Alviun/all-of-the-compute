(window._aocUiEntries = window._aocUiEntries || []).push('v890_workshop_search');
// V-890 (gate mods.aoc.v890_fix, default on, kill switch mods.aoc.v890_fix=false; client page only, no save state; Codex
// G-1229 SP08-H1, Alviun 2026-10-30 "allt som går att göra ifrån codex"). ACE's StonehearthTeamCrafterView.
// _applySearchFilter (show_team_workshop.js:1784-1826) decides for every recipe category whether it has a visible
// recipe with el.find('.itemContainer:visible').length > 0: jQuery collects every visible row of the category, so the
// :visible predicate (jquery-2.1.4 :8405-8412, offsetWidth/offsetHeight) runs for each row although the first visible
// one settles the answer.
//
// Fix (body pinned, normalized FNV-1a 32 + length; the page's :visible predicate pinned to jquery 2.1.4's text and
// required to be the selector engine's pseudo): the same method through the class's own reopen, whose category test
// walks the category's .itemContainer rows in document order with that predicate and stops at the first visible one.
// Every recipe match call, every show/hide and their order are unchanged; .is-hidden rows, hidden parents and zero
// sizes give the predicate's own answer. No global jQuery change and no size cache. One bounded `V890 DELIVERED #1` the
// first time a natural search skipped predicate calls; cell traffic (window._aocV890.cell_active) is booked
// separately. ES5.
// V-1540 (gate mods.aoc.v1540_fix, default on, needs v890_fix; Codex G-1427, Alviun 2026-12-08): with "search by job"
// ticked, ACE 0.9.6.23's _recipeMatchesSearch (:1904-1935) builds the job list of each recipe's equipment roles
// (stonehearth_ace.findRelevantClassesArray, stonehearth_ace.js:123-162) and translates it (radiant.getClassString,
// object.js:448) for every row, although a smithy's 49 recipes have 18 role lists. During the row loop of one pass of
// the replica both helpers are swapped for wrappers that answer a role list already seen in that pass with the same
// array and the same string, and leave the global i the originals leave. Only plain role data (a string, or an array
// of strings) is reused, and only while the returned array is unchanged; anything else, a helper or predicate that is
// not the pinned one captured at install, or a nested pass calls the originals. The cache dies with the pass and both
// helpers are put back in a finally. One bounded `V1540 DELIVERED #1` the first time a natural pass reused a list.
(function () {
   var TAG = '[aoc] PATCH v890_fix';
   var counters = { install_state: 'none', installed: 0, categories: 0, predicate_calls: 0, predicate_skipped: 0,
                    cell_skipped: 0, delivered: 0,
                    jobs_state: 'none', jobs_passes: 0, jobs_built: 0, jobs_reused: 0, jobs_labels: 0,
                    jobs_labels_reused: 0, jobs_plain_passed: 0, jobs_foreign: 0, jobs_nested: 0, jobs_slot_taken: 0,
                    jobs_cell_reused: 0, jobs_delivered: 0 };
   var api = window._aocV890 = { counters: counters, cell_active: false, pins: null };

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
   // ACE 0.9.6.23 show_team_workshop.js :1784-1826 (with its search by job); jquery-2.1.4 filters.hidden :8405-8409 and filters.visible :8410-8412
   var PINS = { applySearchFilter: 'efae630d/1017', hidden: '669f22ca/55', visible: '293b7fb0/44' };
   api.pins = PINS;
   api.signatureOf = signatureOf;

   var visibleFn = null;
   // the first visible row in document order settles the category, as the collection's length would
   function anyVisible(items) {
      var n = items.length;
      for (var k = 0; k < n; k++) {
         counters.predicate_calls++;
         if (visibleFn(items[k])) {
            var left = n - k - 1;
            if (left > 0) {
               if (api.cell_active === true) { counters.cell_skipped += left; }
               else {
                  counters.predicate_skipped += left;
                  if (counters.delivered === 0) {
                     counters.delivered = 1;
                     jslog('[aoc] V890 DELIVERED #1 a workshop search settled a category at its first visible recipe (' + left + ' visibility checks skipped)');
                  }
               }
            }
            return true;
         }
      }
      return false;
   }

   // ---- V-1540 ------------------------------------------------------------------------------------------------------
   // ACE 0.9.6.23 _recipeMatchesSearch, stonehearth_ace.js findRelevantClassesArray, radiant object.js getClassString
   var JOBS_PINS = { predicate: 'ee3b6e54/969', roles: '9f09ad9b/1007', label: '29da2836/313' };
   api.jobs_pins = JOBS_PINS;
   var JOBS = { on: false, F: null, G: null, pred: null, pass: null };
   api.jobs = JOBS;
   var ISARR = function (x) { return Object.prototype.toString.call(x) === '[object Array]'; };
   function jobsKey(roles) {
      if (typeof roles === 'string') { return 's' + roles; }
      if (!ISARR(roles)) { return null; }
      for (var k = 0; k < roles.length; k++) { if (typeof roles[k] !== 'string') { return null; } }
      return 'a' + JSON.stringify(roles);
   }
   // the array a helper returned is still the one recorded: same length, same elements, same names
   function intact(e) {
      var a = e.arr;
      if (!ISARR(a) || a.length !== e.snap.length) { return false; }
      for (var k = 0; k < a.length; k++) {
         if (a[k] !== e.snap[k] || (a[k] && a[k].readableName) !== e.names[k]) { return false; }
      }
      return true;
   }
   function memoRoles(roles) {
      var P = JOBS.pass;
      if (!P || P.nested > 0) { return JOBS.F.apply(this, arguments); }
      var key = jobsKey(roles);
      if (key === null) { counters.jobs_plain_passed++; return JOBS.F.apply(this, arguments); }
      var e = P.byKey[key];
      if (e && intact(e)) {
         counters.jobs_reused++;
         P.reused++;
         window.i = e.iF;
         return e.arr;
      }
      var arr = JOBS.F.apply(this, arguments);
      counters.jobs_built++;
      if (ISARR(arr)) {
         e = { arr: arr, iF: window.i, snap: arr.slice(), names: [], has: false, str: null, iG: undefined };
         for (var k = 0; k < arr.length; k++) { e.names.push(arr[k] && arr[k].readableName); }
         P.byKey[key] = e;
         P.list.push(e);
      }
      return arr;
   }
   function memoLabel(classArray) {
      var P = JOBS.pass;
      if (!P || P.nested > 0) { return JOBS.G.apply(this, arguments); }
      var e = null;
      for (var k = 0; k < P.list.length; k++) { if (P.list[k].arr === classArray) { e = P.list[k]; break; } }
      if (e && e.has && intact(e)) {
         counters.jobs_labels_reused++;
         window.i = e.iG;
         return e.str;
      }
      var str = JOBS.G.apply(this, arguments);
      counters.jobs_labels++;
      if (e && intact(e)) { e.str = str; e.iG = window.i; e.has = true; }
      return str;
   }
   function jobsBegin(self, searchJobs) {
      if (!JOBS.on || !searchJobs) { return null; }
      if (JOBS.pass) { JOBS.pass.nested++; counters.jobs_nested++; return 'nested'; }
      var SA = window.stonehearth_ace, R = window.radiant;
      if (!SA || !R || SA.findRelevantClassesArray !== JOBS.F || R.getClassString !== JOBS.G
            || self._recipeMatchesSearch !== JOBS.pred) {
         counters.jobs_foreign++;
         return null;
      }
      JOBS.pass = { nested: 0, byKey: Object.create(null), list: [], reused: 0 };
      SA.findRelevantClassesArray = memoRoles;
      R.getClassString = memoLabel;
      counters.jobs_passes++;
      return JOBS.pass;
   }
   function jobsEnd(pass) {
      if (pass === 'nested') { if (JOBS.pass) { JOBS.pass.nested--; } return; }
      JOBS.pass = null;
      var SA = window.stonehearth_ace, R = window.radiant;
      if (SA && SA.findRelevantClassesArray === memoRoles) { SA.findRelevantClassesArray = JOBS.F; } else { counters.jobs_slot_taken++; }
      if (R && R.getClassString === memoLabel) { R.getClassString = JOBS.G; } else { counters.jobs_slot_taken++; }
      if (pass.reused > 0) {
         if (api.cell_active === true) { counters.jobs_cell_reused += pass.reused; }
         else if (counters.jobs_delivered === 0) {
            counters.jobs_delivered = 1;
            jslog('[aoc] V1540 DELIVERED #1 a workshop search by job reused ' + pass.reused + ' job list(s) within one pass');
         }
      }
   }
   api.jobsKey = jobsKey;
   api.jobs_fns = { roles: memoRoles, label: memoLabel, begin: jobsBegin, end: jobsEnd };

   // show_team_workshop.js:1784-1826 with the category test of :1819 replaced (and V-1540's pass around the row loop)
   var REPLICA = function () {
      var self = this;
      var search = self._curSearchTerm;

      var searchTitle = self.get('searchTitle');
      var searchDescription = self.get('searchDescription');
      var searchIngredients = self.get('searchIngredients');
      var searchJobs = self.get('searchJobs');
      // if not searching for anything, just cancel
      if (!searchTitle && !searchDescription && !searchIngredients && !searchJobs) {
         return;
      }

      if (!search || search == '') {
         self.$('.itemContainer:not(.is-hidden)').show();
         self.$('.category').show();
      } else {
         self.$('.category').show();

         // hide items that don't match the search
         var jobsPass = jobsBegin(self, searchJobs);
         try {
            self.$('.itemContainer:not(.is-hidden)').each(function (i, item) {
               var el = $(item);
               var recipeKey = el.attr('recipe_key');

               if (self._recipeMatchesSearch(recipeKey, search, searchTitle, searchDescription, searchIngredients, searchJobs)) {
                  el.show();
               } else {
                  el.hide();
               }
            });
         } finally {
            if (jobsPass) { jobsEnd(jobsPass); }
         }

         self.$('.category').each(function (i, category) {
            var el = $(category)
            counters.categories++;

            if (anyVisible(el.find('.itemContainer'))) {
               el.show();
            } else {
               el.hide();
            }
         });
      }
   };
   api.replica = REPLICA;

   var TAG40 = '[aoc] PATCH v1540_fix';
   var want1540 = true;
   function say1540(installed, text) {
      if (counters.jobs_state !== 'none') { return; }
      counters.jobs_state = installed ? 'installed' : 'skipped';
      jslog(TAG40 + (installed ? ' INSTALLED (' : ' SKIPPED (') + text + ')');
   }
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      if (state !== 'installed') { say1540(false, 'needs v890_fix: ' + reason); }
      return false;
   }
   // V-1540 on top of an installed replica: both helpers and the predicate are the pinned bodies
   function install1540(V) {
      if (!want1540) { say1540(false, 'kill switch mods.aoc.v1540_fix=false'); return; }
      var SA = window.stonehearth_ace, R = window.radiant;
      var f = SA && SA.findRelevantClassesArray, g = R && R.getClassString, pred = V.proto()._recipeMatchesSearch;
      if (signatureOf(pred) !== JOBS_PINS.predicate) { say1540(false, '_recipeMatchesSearch differs: read ' + signatureOf(pred)); return; }
      if (signatureOf(f) !== JOBS_PINS.roles) { say1540(false, 'findRelevantClassesArray differs: read ' + signatureOf(f)); return; }
      if (signatureOf(g) !== JOBS_PINS.label) { say1540(false, 'getClassString differs: read ' + signatureOf(g)); return; }
      if (typeof JSON === 'undefined' || typeof Object.create !== 'function') { say1540(false, 'JSON or Object.create missing'); return; }
      JOBS.F = f; JOBS.G = g; JOBS.pred = pred; JOBS.on = true;
      say1540(true, 'a workshop search by job builds and translates each role list once per pass; _recipeMatchesSearch '
         + JOBS_PINS.predicate + ', findRelevantClassesArray ' + JOBS_PINS.roles + ', getClassString ' + JOBS_PINS.label
         + '; default on, kill switch mods.aoc.v1540_fix=false');
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthTeamCrafterView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('workshop view is not an Ember class'); }
      var J = window.jQuery;
      var F = J && J.expr && J.expr.filters;
      if (!F || typeof F.visible !== 'function' || typeof F.hidden !== 'function') { return skip('jQuery :visible predicate missing'); }
      if (J.expr.pseudos !== F || (J.expr[':'] && J.expr[':'] !== F)) { return skip('the selector engine resolves :visible elsewhere'); }
      if (signatureOf(F.hidden) !== PINS.hidden || signatureOf(F.visible) !== PINS.visible) {
         return skip('jQuery :visible predicate differs: read ' + signatureOf(F.hidden) + ' ' + signatureOf(F.visible));
      }
      if (typeof window.$ !== 'function' || window.$ !== J) { return skip('$ is not the page jQuery'); }
      var live = V.proto()._applySearchFilter;
      if (live === REPLICA || (live && live.wrappedFunction === REPLICA)) { return skip('already applied', 'installed'); }
      if (signatureOf(live) !== PINS.applySearchFilter) { return skip('_applySearchFilter differs: read ' + signatureOf(live)); }
      visibleFn = F.visible;
      try {
         V.reopen({ _applySearchFilter: REPLICA });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._applySearchFilter;
      if (now !== REPLICA && !(now && now.wrappedFunction === REPLICA)) { return skip('reopen did not land', 'failed'); }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (workshop search stops a category\'s visibility test at its first visible recipe; _applySearchFilter '
         + PINS.applySearchFilter + ' through the class reopen, jQuery :visible ' + PINS.visible + '; default on, kill switch mods.aoc.v890_fix=false)');
      try { install1540(V); } catch (e1540) { say1540(false, 'install fault: ' + errText(e1540)); }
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
      if (window.App && App.StonehearthTeamCrafterView && typeof App.StonehearthTeamCrafterView.proto === 'function' && window.jQuery) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('workshop view class never became available'); return; }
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
         query('mods.aoc.v890_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v890_fix=false'); return; }
            query('mods.aoc.v1540_fix', function (ok3, val3) {
               if (!ok3) { say1540(false, 'config reply missing -- fail-closed'); want1540 = false; }
               else { want1540 = val3 !== false; }
               waitReady(0);
            });
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e9f13b5d */
