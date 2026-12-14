(window._aocUiEntries = window._aocUiEntries || []).push('v1598_seed_history');
// V-1598 (UI; kill switch mods.aoc.v1598_fix=false, default on; the map pick page). The map pick's dice and seed entry
// (ui/shell/select_settlement/select_settlement.js; Extra Map Options replaces that file and sends its map options as a
// sixth argument) change the map without a history: a map the dice replaced cannot be had back. Fix: back and forward
// buttons just right of the dice, with the base game's own arrows (/stonehearth/ui/shell/mods/images/left_arrow.png and
// right_arrow.png, edit_template_mod.less), each its own click target. Every map the server answers for (the first
// map, the dice, a typed seed including 0, EMO's Apply) is kept as its seed and a deep copy of EMO's map options (no
// map pictures); going back or forward puts EMO's options back (map_options_table, map_options_to_ui) and asks the
// active view's own _newGame for that seed, as the dice do. The place in the history moves only when the server
// answers; a map met again by going back or forward is not added again; a new map cuts what lay ahead of the current
// one. While a map is asked for, both buttons are off and the map stays suspended (no start); a failed ask brings the
// last map the server answered for back once, and if that fails too the map stays suspended. ACE's season and year are
// on the page and untouched. Bounded receipt: one `V1598 DELIVERED #1` row at the first map had back. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1598_fix';
   var LEFT = '/stonehearth/ui/shell/mods/images/left_arrow.png';
   var RIGHT = '/stonehearth/ui/shell/mods/images/right_arrow.png';
   var MAX = 50;
   var counters = { install_state: 'none', installed: 0, recorded: 0, back: 0, forward: 0, failed: 0, restored: 0, faults: 0, delivered: 0 };
   var api = window._aocV1598 = { counters: counters, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function copy(o) { return o === undefined ? undefined : JSON.parse(JSON.stringify(o)); }

   // the map options a seed was made with: EMO's table, or nothing
   function options(view) { return view.map_options_table ? copy(view.map_options_table) : null; }
   function same(a, b) { return a.seed === b.seed && JSON.stringify(a.opts) === JSON.stringify(b.opts); }
   function hist(view) {
      if (!view._aocV1598) { view._aocV1598 = { list: [], i: -1, busy: false }; }
      return view._aocV1598;
   }
   api.hist = hist;

   function refresh(view) {
      var h = hist(view);
      try {
         var back = view.$('#aocSeedBack'), fwd = view.$('#aocSeedForward');
         back.toggleClass('disabled', h.busy || h.i <= 0);
         fwd.toggleClass('disabled', h.busy || h.i < 0 || h.i >= h.list.length - 1);
         shade(back); shade(fwd);
      } catch (e) {}
      place(view);
   }
   // an arrow that cannot go is greyed out (the game's own .disabled is half opacity with the arrow cursor)
   function shade(el) {
      var off = el.hasClass('disabled');
      el.css({ opacity: off ? 0.35 : 1, filter: off ? 'grayscale(100%)' : '', cursor: off ? 'default' : 'pointer' });
   }
   // the game places the dice absolutely (select_settlement.less: top 900, left 56, 114 high; its label right-aligned
   // after the picture): the arrows go just right of the label, centred on its height
   function place(view) {
      try {
         var dice = view.$('#regenerateButton'), back = view.$('#aocSeedBack'), fwd = view.$('#aocSeedForward');
         if (!dice.length || !back.length || dice.css('position') !== 'absolute') { return; }
         var S = 48, pos = dice.position() || { top: 0, left: 0 };
         var top = pos.top + Math.max(0, (dice.outerHeight() - S) / 2);
         var left = pos.left + dice.outerWidth() + 16;
         back.css({ position: 'absolute', top: top + 'px', left: left + 'px', margin: 0 });
         fwd.css({ position: 'absolute', top: top + 'px', left: (left + S + 12) + 'px', margin: 0 });
      } catch (e) {}
   }

   // a map the server answered for: kept, or the place moved to it when it was asked for by going back or forward
   function answered(view, entry) {
      var h = hist(view);
      if (entry.nav !== undefined) {
         h.i = entry.nav;
      } else {
         var cur = h.list[h.i];
         if (!(cur && same(cur, entry))) {
            h.list = h.list.slice(0, h.i + 1);
            h.list.push({ seed: entry.seed, opts: entry.opts });
            if (h.list.length > MAX) { h.list.shift(); }
            h.i = h.list.length - 1;
            counters.recorded++;
         }
      }
      h.good = h.list[h.i];
   }

   // what the dice do after an answer, as the page's own handlers do it
   function show(view, e) {
      radiant.call('radiant:play_sound', { 'track': 'stonehearth:sounds:ui:start_menu:paper_menu' });
      view.$('#map').show();
      view.$('#map').stonehearthMap('setMap', e.map, e.map_info);
      view.$('#map').stonehearthMap('resume');
   }

   function go(view, step) {
      var h = hist(view);
      var target = h.i + step;
      if (h.busy || target < 0 || target >= h.list.length) { return false; }
      if (view.$('#regenerateButton').hasClass('disabled')) { return false; }
      var e = h.list[target];
      if (e.opts && view.map_options_table) {
         view.map_options_table = copy(e.opts);
         if (typeof view.map_options_to_ui === 'function') { view.map_options_to_ui(); }
      }
      // no dice sound (Alviun 2026-12-14): as a typed seed, only the paper sound when the map shows (show)
      view._clearSelection();
      view.$('#map').hide();
      view.$('#map').stonehearthMap('suspend');
      view._aocV1598Next = { seed: e.seed, opts: copy(e.opts), nav: target };
      view._newGame(e.seed, function (r) { show(view, r); });
      if (step < 0) { counters.back++; } else { counters.forward++; }
      if (counters.delivered === 0 && !api.cell_active) {
         counters.delivered = 1;
         jslog('[aoc] V1598 DELIVERED #1 a map the dice had replaced was had back');
      }
      return true;
   }
   api.go = go;

   function install() {
      if (counters.install_state === 'installed') { return; }
      var C = window.App && App.StonehearthSelectSettlementView;
      if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { counters.install_state = 'skipped'; jslog(TAG + ' SKIPPED (no map pick view)'); return; }
      var p = C.proto();
      if (typeof p._newGame !== 'function' || typeof p._clearSelection !== 'function' || typeof p.didInsertElement !== 'function') {
         counters.install_state = 'skipped';
         jslog(TAG + ' SKIPPED (the map pick view is not the shape this knows)');
         return;
      }
      C.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            var view = this;
            try {
               var dice = view.$('#regenerateButton');
               if (dice.length && !view.$('#aocSeedBack').length) {
                  var S = 48;
                  var mk = function (id, src, step) {
                     return $('<div>').attr('id', id).addClass('aocSeedArrow button disabled')
                        .css({ display: 'inline-block', width: S + 'px', height: S + 'px', margin: '0 4px', 'vertical-align': 'middle', cursor: 'pointer',
                               'background-image': 'url(' + src + ')', 'background-size': 'contain', 'background-repeat': 'no-repeat', 'background-position': 'center' })
                        .on('click.aocV1598', function (ev) {
                           ev.stopPropagation();
                           if (!$(this).hasClass('disabled')) { go(view, step); }
                           return false;
                        });
                  };
                  var back = mk('aocSeedBack', LEFT, -1), fwd = mk('aocSeedForward', RIGHT, 1);
                  dice.after(fwd);
                  dice.after(back);
                  place(view);
                  // the dice's label widens when the game's font has loaded: placed again after it
                  setTimeout(function () { place(view); }, 300);
                  setTimeout(function () { place(view); }, 1500);
                  try { if (document.fonts && document.fonts.ready) { document.fonts.ready.then(function () { place(view); }); } } catch (e2) {}
               }
               refresh(view);
            } catch (e) { counters.faults++; }
            return r;
         },
         willDestroyElement: function () {
            try { this.$('.aocSeedArrow').off('.aocV1598').remove(); } catch (e) {}
            return this._super.apply(this, arguments);
         },
         _newGame: function (seed, fn) {
            var view = this, h = hist(view);
            var entry = view._aocV1598Next || { seed: seed, opts: options(view) };
            view._aocV1598Next = null;
            h.busy = true;
            refresh(view);
            var captured = null, orig = radiant.call_obj;
            radiant.call_obj = function () {
               var d = orig.apply(this, arguments);
               if (arguments[1] === 'new_game_command') { captured = d; }
               return d;
            };
            var res;
            try {
               res = this._super(seed, function (e) {
                  try { answered(view, entry); } catch (x) { counters.faults++; }
                  return fn.apply(this, arguments);
               });
            } finally {
               radiant.call_obj = orig;
            }
            if (captured && typeof captured.always === 'function') {
               captured.fail(function () {
                  counters.failed++;
                  // the last map the server answered for, once; if that fails too the map stays suspended
                  var good = h.good;
                  if (good && !entry.retry) {
                     setTimeout(function () {
                        if (good.opts && view.map_options_table) {
                           view.map_options_table = copy(good.opts);
                           if (typeof view.map_options_to_ui === 'function') { view.map_options_to_ui(); }
                        }
                        view._aocV1598Next = { seed: good.seed, opts: copy(good.opts), nav: h.list.indexOf(good), retry: true };
                        view._newGame(good.seed, function (r) { counters.restored++; show(view, r); });
                     }, 0);
                  }
               }).always(function () { h.busy = false; refresh(view); });
            } else {
               h.busy = false;
               refresh(view);
            }
            return res;
         }
      });
      C.proto();
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (back and forward between the map pick\'s seeds beside the dice; default on, kill switch mods.aoc.v1598_fix=false)');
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
      if (window.App && App.StonehearthSelectSettlementView) { try { install(); } catch (e) { jslog(TAG + ' SKIPPED (install fault: ' + errText(e) + ')'); } return; }
      if (tries >= 60) { jslog(TAG + ' SKIPPED (the map pick view never became ready)'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (master gate unanswered -- fail-closed)'); return; }
         if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false -- disabled via config)'); return; }
         query('mods.aoc.v1598_fix', function (ok2, val) {
            if (!ok2) { if (attempts < 3) { setTimeout(gate, 1000); return; } jslog(TAG + ' SKIPPED (config reply missing -- fail-closed)'); return; }
            if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1598_fix=false)'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b1e684b6 */
