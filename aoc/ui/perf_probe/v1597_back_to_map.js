(window._aocUiEntries = window._aocUiEntries || []).push('v1597_back_to_map');
// V-1597 (UI; kill switch mods.aoc.v1597_fix=false, default on). From the banner view of a new single-player world,
// before the camp is founded, a button goes back to the map pick with the same group, start choices, map and season.
// The game starts the new world's simulation before the banner (game_creation_service.lua:193) and reloads the page
// (loading_screen.js:73-81), so the way back is a new session: the server half (call_handlers/v1597_call_handler.lua,
// aoc:v1597_capture) hands the kingdom, the final options, the custom game data and the group as ACE's starting roster;
// the page keeps them once in localStorage (it lives through the page reloads and the return to the main menu) and
// goes to the main menu (radiant:client:return_to_main_menu), which ends the unfounded world. On the title page of the
// new, empty session it is taken once and the chain runs as the new-game screens run it: select_player_kingdom,
// set_custom_game_info_command, generate_citizens_command(true), ACE's generate_citizens_for_reembark_command with the
// roster (it replaces the made slots in order: the same names, looks, stats and traits), update_player_options_command
// with the final options (the same start package, pets and gold), then the map pick with the same seed, Extra Map
// Options' map options and season (and V-1598's arrows from there). Each key lives at most TTL; a key too old, a
// refused capture, any failed step or a group whose size came back different leaves the player on the title screen
// with the key gone (no loop, nothing half restored is played). The button shows only in a world whose map was picked
// in this game run (a save loaded before its banner keeps the game's flow), under the game's tip at the top, is off
// while the banner is being placed and back when that is cancelled. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1597_fix';
   var KEY_PICK = 'aocV1597.pick', KEY_RETURN = 'aocV1597.return', KEY_RESTORE = 'aocV1597.restore';
   var PICK_TTL = 60 * 60 * 1000, RETURN_TTL = 3 * 60 * 1000, RESTORE_TTL = 5 * 60 * 1000;
   var counters = { install_state: 'none', installed: 0, picks: 0, shown: 0, captures: 0, refused: 0, returns: 0, restores: 0, restore_failed: 0, maps: 0, faults: 0, delivered: 0 };
   var api = window._aocV1597 = { counters: counters, cell_active: false, last: null, now: function () { return Date.now(); }, store: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && (e.error || e.message)) || e); } catch (e2) { return '?'; } }
   function copy(o) { return o === undefined || o === null ? o : JSON.parse(JSON.stringify(o)); }
   function store() { return api.store || window.localStorage; }
   function put(k, v) { try { store().setItem(k, JSON.stringify(v)); return true; } catch (e) { counters.faults++; return false; } }
   // one-time read: the key is gone before anything is done with it
   function take(k, ttl) {
      var raw = null;
      try { raw = store().getItem(k); store().removeItem(k); } catch (e) { counters.faults++; }
      if (!raw) { return null; }
      var v = null;
      try { v = JSON.parse(raw); } catch (e2) { return null; }
      if (!v || typeof v.t !== 'number' || api.now() - v.t > ttl || api.now() < v.t) { return null; }
      return v;
   }
   function peek(k, ttl) {
      var raw = null;
      try { raw = store().getItem(k); } catch (e) { return null; }
      if (!raw) { return null; }
      try { var v = JSON.parse(raw); return (v && typeof v.t === 'number' && api.now() - v.t <= ttl && api.now() >= v.t) ? v : null; } catch (e2) { return null; }
   }
   function label(key, fallback) {
      try { var t = i18n.t('aoc:v1597.' + key, { defaultValue: fallback }); return t && t !== 'aoc:v1597.' + key ? t : fallback; } catch (e) { return fallback; }
   }
   api.take = take; api.peek = peek;

   // ---- the map pick: keep what the world was made from; in a restored session make the same map first ------------
   function settlementPart() {
      var C = window.App && App.StonehearthSelectSettlementView;
      if (!C || typeof C.reopen !== 'function') { return 'no map pick view'; }
      C.reopen({
         _selectSettlement: function (cellX, cellY) {
            try {
               var season = this.$('[data-season-id] input:checked').closest('[data-season-id]').attr('data-season-id') || null;
               put(KEY_PICK, { t: api.now(), seed: this.get('world_seed'), opts: this.map_options_table ? copy(this.map_options_table) : null, season: season });
               counters.picks++;
            } catch (e) { counters.faults++; }
            return this._super.apply(this, arguments);
         },
         _generate_seed: function () {
            if (!this._aocV1597Restore && this._aocV1597Restore !== false) {
               this._aocV1597Restore = take(KEY_RESTORE, RESTORE_TTL) || false;
            }
            var r = this._aocV1597Restore;
            if (r && !r.seedUsed && typeof r.seed === 'number') {
               r.seedUsed = true;
               return r.seed;
            }
            return this._super.apply(this, arguments);
         },
         _newGame: function (seed, fn) {
            var r = this._aocV1597Restore;
            if (r && r.seedUsed && !r.optsUsed) {
               r.optsUsed = true;
               try {
                  if (r.opts && this.map_options_table) {
                     this.map_options_table = copy(r.opts);
                     if (typeof this.map_options_to_ui === 'function') { this.map_options_to_ui(); }
                  }
                  var view = this;
                  if (r.season) {
                     var tries = 0;
                     (function pickSeason() {
                        var el = view.$ && view.$('[data-season-id="' + r.season + '"] input');
                        if (el && el.length) { el.prop('checked', true); return; }
                        if (++tries < 20) { setTimeout(pickSeason, 250); }
                     })();
                  }
                  counters.maps++;
               } catch (e) { counters.faults++; }
            }
            return this._super.apply(this, arguments);
         }
      });
      C.proto();
      return 'installed';
   }

   // ---- the banner view: the way back -------------------------------------------------------------------------------
   function back(view, btn) {
      if (btn.hasClass('disabled') || view._aocV1597Placing) { return; }
      btn.addClass('disabled');
      counters.captures++;
      radiant.call('aoc:v1597_capture').done(function (r) {
         var pick = peek(KEY_PICK, PICK_TTL);
         if (!r || !r.ok || !r.roster || !pick) {
            counters.refused++;
            btn.removeClass('disabled');
            return;
         }
         if (!put(KEY_RETURN, { t: api.now(), pick: pick, capture: r })) { btn.removeClass('disabled'); return; }
         try { store().removeItem(KEY_PICK); } catch (e) {}
         counters.returns++;
         api.last = { returned: 1, count: r.count };
         jslog('[aoc] V1597 back to the map pick: ' + r.count + ' citizens kept');
         radiant.call('radiant:client:return_to_main_menu');
      }).fail(function (e) {
         counters.refused++;
         api.last = { refused: errText(e) };
         jslog('[aoc] V1597 back to the map pick refused: ' + errText(e));
         btn.removeClass('disabled');
      });
   }
   function placeBtn(btn) {
      try {
         var tip = $('#tipPopup'), top = 90;
         if (tip.length && tip.is(':visible') && tip[0].getBoundingClientRect) {
            var r = tip[0].getBoundingClientRect();
            if (r.bottom > 0 && r.bottom < 400) { top = Math.round(r.bottom + 12); }
         }
         btn.css('top', top + 'px');
      } catch (e) {}
   }
   function campPart() {
      var C = window.App && App.StonehearthCreateCampView;
      if (!C || typeof C.reopen !== 'function') { return 'no banner view'; }
      C.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            var view = this;
            try {
               if (peek(KEY_PICK, PICK_TTL) && !$('#aocBackToMap').length) {
                  var btn = $('<button>').attr('id', 'aocBackToMap').addClass('flat').text(label('back_to_map', 'Back to map selection'))
                     .css({ position: 'fixed', top: '90px', left: '50%', transform: 'translateX(-50%)', 'z-index': 1000, 'font-size': '18px', padding: '6px 16px' })
                     .on('click.aocV1597', function () { back(view, $(this)); return false; });
                  $('body').append(btn);
                  view._aocV1597Btn = btn;
                  counters.shown++;
                  // the game's tip («Click the banner ...», ui/game/tip_popup) shows at the top a moment later: under it
                  placeBtn(btn);
                  setTimeout(function () { placeBtn(btn); }, 300);
                  setTimeout(function () { placeBtn(btn); }, 1500);
               }
            } catch (e) { counters.faults++; }
            return r;
         },
         _placeBanner: function () {
            this._aocV1597Placing = true;
            if (this._aocV1597Btn) { this._aocV1597Btn.addClass('disabled').hide(); }
            return this._super.apply(this, arguments);
         },
         _showBanner: function () {
            this._aocV1597Placing = false;
            if (this._aocV1597Btn) { this._aocV1597Btn.removeClass('disabled').show(); placeBtn(this._aocV1597Btn); }
            return this._super.apply(this, arguments);
         },
         willDestroyElement: function () {
            if (this._aocV1597Btn) { this._aocV1597Btn.off('.aocV1597').remove(); this._aocV1597Btn = null; }
            // the camp is founded (the view goes with it): this world's map pick is done with
            try { store().removeItem(KEY_PICK); } catch (e) {}
            return this._super.apply(this, arguments);
         }
      });
      C.proto();
      return 'installed';
   }

   // ---- the title of the new session: the chain once ------------------------------------------------------------------
   function call(obj, fn) {
      var args = [].slice.call(arguments);
      return radiant.call_obj.apply(radiant, args);
   }
   function restore() {
      var p = take(KEY_RETURN, RETURN_TTL);
      if (!p || !p.capture || !p.pick) { return false; }
      var c = p.capture, pick = p.pick;
      function fail(step, e) {
         counters.restore_failed++;
         api.last = { restore_failed: step, why: errText(e) };
         jslog('[aoc] V1597 the way back stopped at ' + step + ' (' + errText(e) + '); the title screen stays');
      }
      counters.restores++;
      call('stonehearth.game_creation', 'select_player_kingdom', c.kingdom).done(function () {
         call('stonehearth.game_creation', 'set_custom_game_info_command', c.custom || {}).done(function () {
            call('stonehearth.game_creation', 'generate_citizens_command', true).done(function () {
               call('stonehearth.game_creation', 'generate_citizens_for_reembark_command', c.roster).done(function (g) {
                  var n = 0;
                  try { radiant.each(g && g.citizens, function () { n++; }); } catch (e) {}
                  if (n !== c.count || (g && typeof g.num_reembarked === 'number' && g.num_reembarked !== c.count)) {
                     fail('the group', { error: 'made ' + n + ' (' + (g && g.num_reembarked) + ' from the roster) for ' + c.count });
                     return;
                  }
                  call('stonehearth.population', 'update_player_options_command', c.options).done(function () {
                     put(KEY_RESTORE, { t: api.now(), seed: pick.seed, opts: pick.opts, season: pick.season });
                     api.last = { restored: 1, count: n, seed: pick.seed };
                     jslog('[aoc] V1597 restored ' + n + ' citizens and the start choices; to the map pick of seed ' + pick.seed);
                     if (counters.delivered === 0 && !api.cell_active) {
                        counters.delivered = 1;
                        jslog('[aoc] V1597 DELIVERED #1 back to the map pick with the same group');
                     }
                     App.navigate('shell/select_settlement', { options: c.options, analytics: {} });
                  }).fail(function (e) { fail('the options', e); });
               }).fail(function (e) { fail('the roster', e); });
            }).fail(function (e) { fail('the citizens', e); });
         }).fail(function (e) { fail('the custom game data', e); });
      }).fail(function (e) { fail('the kingdom', e); });
      return true;
   }
   api.restore = restore;
   function titlePart() {
      var C = window.App && App.StonehearthTitleScreenView;
      if (!C || typeof C.reopen !== 'function') { return 'no title view'; }
      C.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            try { restore(); } catch (e) { counters.faults++; }
            return r;
         }
      });
      C.proto();
      return 'installed';
   }

   function install() {
      if (counters.install_state === 'installed') { return; }
      var parts = [settlementPart(), campPart(), titlePart()];
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (from the banner view back to the map pick with the same group and start choices; parts: '
         + parts.join(', ') + '; default on, kill switch mods.aoc.v1597_fix=false)');
      // the title may already be on screen when this installs (the page's first load): the chain runs from here then
      try { if (window.App && App.shellView && App.StonehearthTitleScreenView && App.shellView.getView && App.shellView.getView(App.StonehearthTitleScreenView)) { restore(); } } catch (e) {}
   }
   api.install = install;

   var attempts = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && (App.StonehearthSelectSettlementView || App.StonehearthCreateCampView || App.StonehearthTitleScreenView)) {
         try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + errText(e) + ')'); }
         return;
      }
      if (tries >= 60) { jslog(TAG + ' SKIPPED (no view to install on)'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)'); return; }
         if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         query('mods.aoc.v1597_fix', function (ok2, val) {
            if (!ok2) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) {
               try { store().removeItem(KEY_RETURN); store().removeItem(KEY_RESTORE); } catch (e) {}
               jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1597_fix=false)');
               return;
            }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ea069839 */
