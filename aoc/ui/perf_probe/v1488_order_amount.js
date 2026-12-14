(window._aocUiEntries = window._aocUiEntries || []).push('v1488_order_amount');
// V-1488 (Codex G-1394 point 3, CR-722; client page only, no save state; kill switch mods.aoc.v1488_fix). ACE's workshop
// order editor (show_team_workshop.js, the .modifyOrderAmount keyup handler): Enter reads parseInt of the field and
// clamps it to 1..99, so an empty or unreadable amount becomes NaN, goes to the server as null (JSON), the server's
// expect_argument_types refuses it, and the editor closes anyway: the old amount stays and the player is told nothing.
// Fix: a capture-phase keyup listener on the document runs before the field's own handler and stops Enter only when the
// field holds no integer (parseInt is NaN, the case ACE would send as null): nothing is sent and the editor stays open
// with the field selected, so the player can type an amount or press Escape. Every other key and every readable amount
// (also '1e1' -> 1 and '100' -> 99, as ACE clamps) reaches ACE's handler unchanged. The field's own keyup handler
// (jQuery's record on the element) must carry ACE's exact Enter branch, checked once per element; another mod's
// handler is left alone. One bounded DELIVERED row the first time a natural Enter was held; cell traffic
// (window._aocV1488.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var counters = { install_state: 'none', held: 0, passed: 0, cell_held: 0, other_handler: 0, faults: 0, delivered: 0 };
   var api = window._aocV1488 = { counters: counters, on: false, cell_active: false };
   // ACE 0.9.6.22b/22c show_team_workshop.js, the Enter branch of the amount field's keyup, whitespace-normalized
   var BRANCH = "else if (e.key == 'Enter') { var val = Math.min(99, Math.max(1, parseInt($modifyAmount.val()))); " +
      "if (val != orderAmount) { radiant.call('stonehearth_ace:modify_order_amount', self.get('model.alias'), orderId, val); } " +
      "self._destroyModifyOrderDiv(); }";
   api.branch = BRANCH;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function norm(s) { return String(s).replace(/\s+/g, ' '); }
   function isField(el) { return !!(el && typeof el.className === 'string' && (' ' + el.className + ' ').indexOf(' modifyOrderAmount ') >= 0); }

   // the element's own keyup handlers include ACE's (checked once per element)
   function aceField(el) {
      if (el._aocV1488 !== undefined) { return el._aocV1488; }
      var ok = false;
      var ev = $._data(el, 'events');
      var list = ev && ev.keyup;
      for (var i = 0; list && i < list.length; i++) {
         if (list[i] && typeof list[i].handler === 'function' && norm(list[i].handler).indexOf(BRANCH) >= 0) { ok = true; }
      }
      el._aocV1488 = ok;
      if (!ok) {
         counters.other_handler++;
         if (counters.other_handler === 1) { jslog(TAG + 'v1488_fix the order amount field has no ACE Enter handler here; left alone'); }
      }
      return ok;
   }

   function held() {
      if (api.cell_active === true) { counters.cell_held++; return; }
      counters.held++;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V1488 DELIVERED #1 Enter with no amount in the order editor sent nothing and kept the editor open');
      }
   }

   function onKeyup(e) {
      if (!api.on || e.key !== 'Enter') { return; }
      var t = e.target;
      if (!isField(t)) { return; }
      try {
         if (!isNaN(parseInt($(t).val()))) { counters.passed++; return; }
         if (!aceField(t)) { return; }
         e.stopImmediatePropagation();
         e.stopPropagation();
         e.preventDefault();
         try { t.select(); } catch (e3) {}
         held();
      } catch (err) {
         counters.faults++;
         if (counters.faults <= 3) { jslog(TAG + 'v1488_fix FAULT ' + errText(err) + ' (the field\'s own handler ran)'); }
      }
   }

   function skip(reason) {
      counters.install_state = 'skipped';
      jslog(TAG + 'v1488_fix SKIPPED (' + reason + ')');
   }
   function install() {
      if (!$._data) { skip('jQuery has no element event record'); return; }
      api.on = true;
      document.addEventListener('keyup', onKeyup, true);
      counters.install_state = 'installed';
      jslog(TAG + 'v1488_fix INSTALLED (Enter with no amount in the workshop order editor sends nothing and keeps the editor open)');
   }

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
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
         query('mods.aoc.v1488_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1488_fix=false'); return; }
            try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 33fe5158 */
