(window._aocUiEntries = window._aocUiEntries || []).push('v432_matrix');
(function () {
   'use strict';

   /*
      V-432 real-interaction matrix (gate mods.aoc.v432_matrix, default
      OFF). G-551's remaining legs, driven on a REAL rendered
      StonehearthTeamCrafterView in a live game world:

        closes   100 show/hide cycles through the real observer chain
                 (rooted, hidden branch) with a balanced modal stack;
        modify   _setupModifyOrder on a real order row, then the four
                 exits: Escape-dismiss, close-while-modifying,
                 Enter-with-unchanged-amount (no RPC fires on equal
                 value, so the world is not mutated), Escape on the
                 amount input;
        remove   add_order_command with a recipe taken from the live
                 _orderRecipeMap, then delete_order_command on exactly
                 the row we created -- net-zero mutation;
        F5(x2)   sessionStorage generation counter reloads the UI once,
                 so every leg runs in two independent UI generations.

      Legs whose carrier is absent (no orders, no recipe) are reported
      as SKIP with the reason -- never silently passed. The matrix
      requires the v432_fix guard to be installed; measuring the
      unguarded body on a live view would throw into real UI state.
   */

   var TAG = '[aoc] v432_matrix';

   function log(msg) {
      try { console.log(TAG + ' ' + msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', TAG + ' ' + msg); } catch (e2) {}
   }

   var results = [];
   function check(name, ok, why) {
      results.push({ name: name, ok: !!ok, skip: false, why: why || '' });
      if (!ok) { log('LEG FAIL ' + name + ' -- ' + (why || '')); }
   }
   function skip(name, why) {
      results.push({ name: name, ok: true, skip: true, why: why || '' });
      log('LEG SKIP ' + name + ' -- ' + (why || ''));
   }

   var rerunCount = 0;
   function gen() {
      var g = 1;
      try { g = parseInt(sessionStorage.getItem('aocV432MatrixGen') || '1', 10) || 1; } catch (e) {}
      // In-page reruns (driver hook below) report as "<gen>.<n>" so their rows
      // never merge with the boot's own generation; report() runs after the
      // async order-remove leg, so the suffix must live here, not in a
      // temporary override (R325b printed the rerun as gen=1).
      return rerunCount > 0 ? (g + '.' + rerunCount) : g;
   }

   function report(done) {
      var pass = 0, skips = 0;
      for (var i = 0; i < results.length; i++) {
         if (results[i].skip) { skips++; }
         else if (results[i].ok) { pass++; }
      }
      var real = results.length - skips;
      var counters = {};
      try { counters = window._aocV432 ? window._aocV432.counters : {}; } catch (e) {}
      log('V432MATRIX gen=' + gen() + ' ' + (pass === real ? 'PASS' : 'FAIL')
         + ' legs=' + real + ' pass=' + pass + ' skip=' + skips
         + ' | ' + JSON.stringify(counters));
      // Generation counting is per BOOT: an in-page location.reload()
      // never re-executes the probe scripts in this CEF context (R7 and
      // R8b both went silent after the reload), so the F5x2 requirement
      // is carried by two independent boots, the same form V-428's
      // generations were judged on.
      log('V432MATRIX DONE gen=' + gen());
      if (done) { done(); }
   }

   function closeMatrix(w) {
      var stack0 = -1;
      try { stack0 = App.stonehearth.modalStack.length; } catch (e) {}
      var thrown = null, cycles = 0;
      var before = {};
      try { before = JSON.parse(JSON.stringify(window._aocV432.counters)); } catch (e) {}
      try {
         for (var i = 0; i < 100; i++) {
            w.show(false);
            if (w.get('isVisible') !== true) { thrown = 'cykel ' + i + ': show gav inte synlig'; break; }
            w.hide(false);
            if (w.get('isVisible') !== false) { thrown = 'cykel ' + i + ': hide gav inte dold'; break; }
            cycles++;
         }
      } catch (e) {
         thrown = 'cykel ' + cycles + ' kastade: ' + e;
      }
      check('100 riktiga closes utan kast', thrown === null && cycles === 100,
         thrown || ('cykler=' + cycles));
      var stack1 = -2;
      try { stack1 = App.stonehearth.modalStack.length; } catch (e) {}
      check('modalstacken balanserad efter 100 closes', stack0 === stack1,
         stack0 + ' -> ' + stack1);
      log('closes raknarforflyttning: fore=' + JSON.stringify(before)
         + ' efter=' + JSON.stringify(window._aocV432 ? window._aocV432.counters : {}));
   }

   function orderRow(w) {
      var $rows = w.$('#orders .orderListItem');
      if (!$rows || $rows.length === 0) {
         $rows = w.$('#secondaryOrders .orderListItem');
      }
      return ($rows && $rows.length > 0) ? $rows.first() : null;
   }

   function modifyLegs(w) {
      var $el = orderRow(w);
      if (!$el) {
         skip('modify/escape/accept/cancel-legs', 'inga orderrader i listan');
         return;
      }

      // a) setup on a real row
      var threw = null;
      try { w._setupModifyOrder($el); } catch (e) { threw = String(e); }
      var divUp = $el.find('.modifyOrder').length === 1;
      check('modify: div skapad pa riktig orderrad', threw === null && divUp
         && w._isModifyingOrder === true,
         'kast=' + threw + ' div=' + $el.find('.modifyOrder').length
         + ' flagga=' + w._isModifyingOrder);
      if (threw !== null || !divUp) { return; }

      // b) Escape via dismiss: destroys the div, keeps the window open
      var ret = null; threw = null;
      try { ret = w.dismiss(true); } catch (e) { threw = String(e); }
      check('escape: dismiss river diven och behaller fonstret',
         threw === null && ret === true
         && $el.find('.modifyOrder').length === 0
         && w._isModifyingOrder === false
         && w.get('isVisible') === true,
         'kast=' + threw + ' ret=' + ret + ' div=' + $el.find('.modifyOrder').length
         + ' synlig=' + w.get('isVisible'));

      // c) close while modifying: the hidden observer branch must clean up
      threw = null;
      try {
         w._setupModifyOrder($el);
         w.hide(false);
      } catch (e) { threw = String(e); }
      check('close mitt i modify: observerkedjan stadar utan kast',
         threw === null && w._isModifyingOrder === false
         && $el.find('.modifyOrder').length === 0,
         'kast=' + threw + ' flagga=' + w._isModifyingOrder
         + ' div=' + $el.find('.modifyOrder').length);
      try { w.show(false); } catch (e) {}

      // d) accept with UNCHANGED amount: Enter destroys the div and,
      // because the value is equal, fires no RPC -- no world mutation.
      threw = null;
      try {
         w._setupModifyOrder($el);
         var $amount = $el.find('.modifyOrderAmount');
         if ($amount.length === 1) {
            $amount.trigger($.Event('keyup', { key: 'Enter' }));
            check('accept (oforandrat antal): diven rivs',
               $el.find('.modifyOrder').length === 0
               && w._isModifyingOrder === false,
               'div=' + $el.find('.modifyOrder').length);
         } else {
            try { w._destroyModifyOrderDiv(); } catch (e2) {}
            skip('accept (oforandrat antal)',
               'ordern saknar amount-falt (auto-queued)');
         }
      } catch (e) {
         check('accept (oforandrat antal): diven rivs', false, 'kast=' + e);
      }

      // e) cancel via Escape on the input itself
      threw = null;
      try {
         w._setupModifyOrder($el);
         var $amount2 = $el.find('.modifyOrderAmount');
         if ($amount2.length === 1) {
            $amount2.trigger($.Event('keyup', { key: 'Escape' }));
            check('cancel (Escape i faltet): diven rivs',
               $el.find('.modifyOrder').length === 0
               && w._isModifyingOrder === false,
               'div=' + $el.find('.modifyOrder').length);
         } else {
            try { w._destroyModifyOrderDiv(); } catch (e2) {}
            skip('cancel (Escape i faltet)', 'ordern saknar amount-falt');
         }
      } catch (e) {
         check('cancel (Escape i faltet): diven rivs', false, 'kast=' + e);
      }
   }

   function orderIds(w) {
      var ids = {};
      w.$('.orderListItem').each(function () {
         var id = $(this).data('orderid');
         if (id !== undefined) { ids[id] = true; }
      });
      return ids;
   }

   function addRemoveLeg(w, done) {
      var recipe = null;
      try {
         // ACE keys _orderRecipeMap by recipe_key -> [queued orders]
         // (show_team_workshop.js:2015-2030); each queued order carries the
         // real recipe object the server accepted, which is exactly what a
         // generation-2 add_order_command needs. (The earlier lookup by
         // order id never matched, so this leg always reported SKIP.)
         var map = w._orderRecipeMap || {};
         for (var key in map) {
            var arr = map[key];
            if (arr && arr.length && arr[0] && arr[0].recipe && !arr[0].recipe.is_auto_craft) { recipe = arr[0].recipe; break; }
         }
      } catch (e) {}
      if (!recipe) {
         skip('order-remove (skapa+ta bort egen order)',
            'ingen recipe tillganglig via _orderRecipeMap');
         done(); return;
      }
      var before = orderIds(w);
      var settled = false;
      function finish(ok, why) {
         if (settled) { return; }
         settled = true;
         check('order-remove: egen order skapad och borttagen (netto noll)', ok, why);
         done();
      }
      try {
         radiant.call_obj(w.getOrderList(), 'add_order_command', recipe, { type: 'make', amount: 1 })
            .always(function () {
               var waited = 0;
               (function pollNew() {
                  var now = orderIds(w);
                  var fresh = null;
                  for (var k in now) { if (!before[k]) { fresh = k; break; } }
                  if (fresh !== null) {
                     radiant.call_obj(w.getOrderList(), 'delete_order_command', parseInt(fresh, 10) || fresh)
                        .always(function () {
                           var waited2 = 0;
                           (function pollGone() {
                              if (!orderIds(w)[fresh]) { finish(true, 'id=' + fresh); return; }
                              waited2 += 500;
                              if (waited2 > 6000) { finish(false, 'raden forsvann aldrig, id=' + fresh); return; }
                              setTimeout(pollGone, 500);
                           })();
                        });
                     return;
                  }
                  waited += 500;
                  if (waited > 6000) { finish(false, 'ny orderrad dok aldrig upp'); return; }
                  setTimeout(pollNew, 500);
               })();
            });
      } catch (e) {
         finish(false, 'kast=' + e);
      }
   }

   function runMatrix(w) {
      var proto = App.StonehearthTeamCrafterView.proto();
      check('vakten installerad pa protot', proto._aocV432 === true,
         'v432=' + proto._aocV432);
      log('v399=' + (proto._aocV399 === true));
      var rendered = false;
      try { rendered = !!w.$() && w.$().length > 0; } catch (e) {}
      check('riktig renderad workshopvy', rendered, 'rot=' + rendered);
      if (!rendered) { report(); return; }

      try { w.show(false); } catch (e) {}
      closeMatrix(w);
      try { w.show(false); } catch (e) {}
      modifyLegs(w);
      addRemoveLeg(w, function () {
         try { w.hide(false); } catch (e) {}
         report();
      });
   }

   // Driver hook (R325): rerun the whole matrix in-page after a driver has
   // created a real order, so the order-remove leg finds a recipe in the live
   // _orderRecipeMap without another boot. Same legs, fresh result list; the
   // reported generation is suffixed so rows from the two runs never merge.
   window._aocV432MatrixRerun = function () {
      rerunCount++;
      results = [];
      findWorkshop(function (w, why) {
         if (!w) { skip('hela matrisen (rerun)', why); report(); return; }
         log('workshop oppen (rerun): ' + why);
         setTimeout(function () {
            try { runMatrix(w); } catch (e) { log('V432MATRIX korfel (rerun): ' + e); report(); }
         }, 1500);
      });
      return 'rerun ' + rerunCount + ' started';
   };

   // R5 lesson: workbenchItemTrackerData is keyed by workbench item
   // URI (e.g. stonehearth:potter:workbench), NOT job alias, so
   // createWorkshop's get_job_call never produced a job_info_object.
   // Probe real job aliases directly instead.
   var JOB_ALIASES = [
      'stonehearth:jobs:carpenter', 'stonehearth:jobs:mason',
      'stonehearth:jobs:blacksmith', 'stonehearth:jobs:weaver',
      'stonehearth:jobs:cook', 'stonehearth:jobs:potter',
      'stonehearth:jobs:herbalist', 'stonehearth:jobs:engineer'
   ];

   function findWorkshop(cb) {
      var i = 0;
      (function tryNext() {
         if (i >= JOB_ALIASES.length) {
            cb(null, 'inget jobbalias gav job_info_object');
            return;
         }
         var alias = JOB_ALIASES[i];
         i++;
         var existing = App.workshopManager.workshops[alias];
         if (existing) { cb(existing, alias + ' (befintlig)'); return; }
         radiant.call_obj('stonehearth.job', 'get_job_call', alias)
            .done(function (response) {
               if (!response || !response.job_info_object) {
                  tryNext();
                  return;
               }
               var waited = 0;
               var done = false;
               App.workshopManager.createWorkshop(alias, false, function (w) {
                  done = true;
                  cb(w, alias);
               });
               (function poll() {
                  waited += 1000;
                  if (done) { return; }
                  if (waited > 20000) {
                     cb(null, 'createWorkshop svarade aldrig for ' + alias);
                     return;
                  }
                  setTimeout(poll, 1000);
               })();
            })
            .fail(function () { tryNext(); });
      })();
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         // Unconditional load marker: gen 2 was silent after F5 in R7,
         // and without this row "reload broke the page" cannot be told
         // apart from "the gate never re-entered".
         log('laddad gen=' + gen());
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.v432_matrix !== true) { return; }
               if (cfg.patches_enabled === false || cfg.v432_fix === false) {
                  log('V432MATRIX SKIPPAD: vakten ar av (patches_enabled/v432_fix=false; matrisen kor mot vakten)');
                  return;
               }
               var v399Expected = (cfg.v399_fix !== false);
               var waited = 0;
               (function wait() {
                  var proto = null, ready = false;
                  try {
                     proto = App.StonehearthTeamCrafterView
                        && App.StonehearthTeamCrafterView.proto();
                     ready = !!proto && proto._aocV432 === true
                        && (!v399Expected || proto._aocV399 === true || waited >= 45000)
                        && !!App.gameView && !!App.workshopManager;
                  } catch (e) {}
                  if (ready) {
                     var settle = 0;
                     (function waitData() {
                        var have = false;
                        try {
                           for (var k in App.workshopManager.workbenchItemTrackerData) { have = true; break; }
                        } catch (e) {}
                        if (have || settle >= 30000) {
                           findWorkshop(function (w, why) {
                              if (!w) {
                                 skip('hela matrisen', why);
                                 report();
                                 return;
                              }
                              log('workshop oppen: ' + why);
                              setTimeout(function () {
                                 try { runMatrix(w); } catch (e) { log('V432MATRIX korfel: ' + e); report(); }
                              }, 1500);
                           });
                           return;
                        }
                        settle += 1000;
                        setTimeout(waitData, 1000);
                     })();
                     return;
                  }
                  waited += 1000;
                  if (waited <= 90000) { setTimeout(wait, 1000); }
                  else { log('V432MATRIX FAIL: vy/vakt/varld dok aldrig upp'); }
               })();
            })
            .fail(function () {});
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71e01370 */
