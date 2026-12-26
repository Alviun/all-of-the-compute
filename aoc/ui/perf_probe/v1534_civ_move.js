(window._aocUiEntries = window._aocUiEntries || []).push('v1534_civ_move');
// V-1534 Move any hearthling, not only soldiers (player toggle civilian_move_orders, default off; kill switch
// mods.aoc.v1534_fix=false; client page, ACE). ACE's unit frame shows its Move/Attack/Defend/Cancel row only for a
// combat class or a party (unit_frame.js _updateCombatTools :940-954) and gives an order only while that row is shown
// (_callCombatCommand :957-961). Both through the class's own reopen, bodies pinned (normalized FNV-1a 32 + length):
// after the game's own decision, a player's hearthling with a job, no combat class and no party also gets the row when
// the server says the toggle is on (aoc:v1534_status), with Party, Attack and Defend hidden; its Move (button or
// hotkey) opens AOC's Move cursor (aoc:v1534_civ_move, the game's selector plus the player's banners) through the
// game's own tool slot and repeats after each order like the game's; Attack and Defend hotkeys do nothing for it.
// Cancel is the game's own call. Soldiers and parties go through the game's bodies unchanged. ES5.
(function () {
   var TAG = '[aoc] PATCH v1534_fix';
   var counters = { install_state: 'none', installed: 0, updates: 0, shown: 0, moves: 0, blocked: 0, faults: 0 };
   var api = window._aocV1534 = { counters: counters, pins: null };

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
   // ACE 0.9.6.21b-0.9.6.22c unit_frame.js
   var PIN_TOOLS = '62b54fe8/488';
   var PIN_CALL = '47fcc886/139';
   var OBSERVES = ['model.stonehearth:job.curr_job_controller', 'model.stonehearth:party'];
   api.pins = { updateCombatTools: PIN_TOOLS, callCombatCommand: PIN_CALL, observes: OBSERVES };
   api.signatureOf = signatureOf;

   // the server's answer, reused for 3 s (one call per selection at most)
   var status = { on: false, at: 0, waiting: [] };
   function queryStatus(cb) {
      if (Date.now() - status.at < 3000) { cb(status.on); return; }
      status.waiting.push(cb);
      if (status.waiting.length > 1) { return; }
      var settle = function (on) {
         status.on = on === true;
         status.at = Date.now();
         var w = status.waiting;
         status.waiting = [];
         for (var i = 0; i < w.length; i++) { try { w[i](status.on); } catch (e) { counters.faults++; } }
      };
      radiant.call('aoc:v1534_status')
         .done(function (r) { settle(!!(r && r.on === true)); })
         .fail(function () { settle(false); });
   }
   api.forgetStatus = function () { status.at = 0; };

   // a player's hearthling with a loaded job, no combat class, not a party and not a party's member: the server's own
   // rule (v1534_civmove.lua V.civilian), so the row never offers what the server treats as a soldier (Codex G-1422)
   function civilian(view) {
      var pid = view.get('model.player_id');
      if (!pid || pid !== App.stonehearthClient.getPlayerId()) { return false; }
      var ctl = view.get('model.stonehearth:job.curr_job_controller');
      if (!ctl || typeof ctl !== 'object') { return false; }
      if (view.get('model.stonehearth:job.curr_job_controller.is_combat_class')) { return false; }
      if (view.get('model.stonehearth:party')) { return false; }
      if (view.get('model.stonehearth:party_member.party')) { return false; }
      return true;
   }
   api.civilian = civilian;

   // for a hearthling without a combat job only the game's Move and Cancel stay in the row: Party, Attack, Defend and any
   // button another mod puts there (Unit Frame Plus, for example) are hidden
   function applyCiv(view, on) {
      var div = view.$('#combatButtonDiv');
      if (!div || !div.length) { return; }
      div.children().each(function () {
         var keep = $(this).find('#moveToLocation, #cancelCombatButton').length > 0;
         $(this).toggleClass('aocV1534Hide', on && !keep);
      });
      div.toggleClass('aocV1534Civ', on);
      if (on) { div.show(); }
   }

   function update(view) {
      counters.updates++;
      if (!civilian(view)) {
         if (view._aocV1534Civ) { view._aocV1534Civ = false; applyCiv(view, false); }
         return;
      }
      var uri = view.get('uri');
      queryStatus(function (on) {
         if (view.isDestroyed || view.isDestroying || view.get('uri') !== uri || !civilian(view)) { return; }
         view._aocV1534Civ = on;
         applyCiv(view, on);
         if (on) { counters.shown++; }
      });
   }
   api.update = update;

   function giveCivMove(uri) {
      var sc = App.stonehearthClient;
      return sc._callTool('execute_combat_command', function () {
         return radiant.call('aoc:v1534_civ_move', uri)
            .done(function () { giveCivMove(uri); });
      });
   }
   api.giveCivMove = giveCivMove;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthUnitFrameView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('UnitFrame view is not an Ember class'); }
      if (!window.Ember || typeof Ember.observer !== 'function') { return skip('Ember API missing'); }
      if (!App.stonehearthClient || typeof App.stonehearthClient._callTool !== 'function'
          || typeof App.stonehearthClient.getPlayerId !== 'function') { return skip('stonehearthClient tool API missing'); }
      var tools = V.proto()._updateCombatTools;
      var call = V.proto()._callCombatCommand;
      if (tools && tools._aocV1534) { return skip('already applied', 'installed'); }
      if (signatureOf(tools) !== PIN_TOOLS) { return skip('_updateCombatTools differs: read ' + signatureOf(tools)); }
      if (signatureOf(call) !== PIN_CALL) { return skip('_callCombatCommand differs: read ' + signatureOf(call)); }
      var obs = tools.__ember_observes__;
      if (!obs || obs.length !== OBSERVES.length || obs[0] !== OBSERVES[0] || obs[1] !== OBSERVES[1]) {
         return skip('_updateCombatTools observes other paths');
      }
      var TOOLS = Ember.observer(OBSERVES[0], OBSERVES[1], function () {
         tools.call(this);
         try { update(this); } catch (e) { counters.faults++; }
      });
      TOOLS._aocV1534 = true;
      var CALL = function (command) {
         if (this._aocV1534Civ === true && this.$('#combatButtonDiv').is(':visible')) {
            if (command === 'place_move_target_command') {
               counters.moves++;
               giveCivMove(this.get('uri'));
            } else {
               counters.blocked++;
            }
            return;
         }
         return call.apply(this, arguments);
      };
      // joining or leaving a party changes the answer too; the game's own observer does not watch membership
      var MEMBER = Ember.observer('model.stonehearth:party_member.party', function () {
         if (!(this._aocV1534Civ || civilian(this))) { return; }
         tools.call(this);   // the game's own decision for the row first, then ours
         try { update(this); } catch (e) { counters.faults++; }
      });
      try {
         V.reopen({ _updateCombatTools: TOOLS, _callCombatCommand: CALL, _aocV1534Member: MEMBER });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var landed = V.proto()._callCombatCommand;
      if (landed !== CALL && !(landed && landed.wrappedFunction === CALL)) { return skip('reopen did not land', 'failed'); }
      try {
         $('<style id="aocV1534Style"></style>').text('#combatButtonDiv .aocV1534Hide { display: none !important; }')
            .appendTo('head');
      } catch (e) {}
      api.original = { updateCombatTools: tools, callCombatCommand: call };
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (unit frame: Move and Cancel for a hearthling without a combat job while the server\'s '
         + 'toggle civilian_move_orders is on; _updateCombatTools ' + PIN_TOOLS + ' and _callCombatCommand ' + PIN_CALL
         + ' through the class reopen; kill switch mods.aoc.v1534_fix=false)');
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
      if (window.App && App.StonehearthUnitFrameView && typeof App.StonehearthUnitFrameView.proto === 'function'
          && window.Ember && App.stonehearthClient) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('UnitFrame class never became available'); return; }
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
         query('mods.aoc.v1534_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1534_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 141a6cba */
