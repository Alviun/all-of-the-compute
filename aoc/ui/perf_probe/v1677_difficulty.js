(window._aocUiEntries = window._aocUiEntries || []).push('v1677_difficulty');
/*
   V-1677 The difficulty of a running town can be changed in ACE's town overview (default on; kill switch
   mods.aoc.v1677_fix=false; the change itself is patches/v1677_difficulty.lua on the server).

   The overview shows the kingdom, the biome and the difficulty under the town's name (ui/game/town/town.html,
   #townInformation). In a town that nobody else plays in the difficulty is made clickable: a question with one button for each other level and
   one that keeps things as they are. Nothing changes without that click.
   The window asks for permission each time it opens; then there is one click handler on the document, and a style that applies
   only while the page root carries our class, which it gets when the server says that this player may change it.
   ES5 for Chromium 55.
*/
(function () {
   'use strict';
   if (window.__aocV1677) { return; }
   var ROOT = 'aocV1677', BIT = '#town #townInformation > div';
   var api = window.__aocV1677 = { on: false, may: false, asked: 0, changed: 0, faults: 0, view: null };
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function t(key) { return i18n.t(key); }
   function plain(text) { return $('<div>').text(text).html(); }

   function style() {
      if (document.getElementById(ROOT)) { return; }
      var s = document.createElement('style'), bit = 'html.' + ROOT + ' ' + BIT + ':last-child';
      s.id = ROOT;
      s.textContent = bit + '{cursor:pointer;border-bottom:1px solid;}' + bit + ':hover{color:#fff;}' +
         '.aocDifficulty{text-align:left;margin:0 0 8px 0;}.aocDifficulty b{color:#f7ce5b;}';
      document.head.appendChild(s);
   }

   // what stood in the window and in the unit frame is read again (both ask only once, when they open)
   function refresh() {
      radiant.call_obj('stonehearth.game_creation', 'get_game_world_options_commands').done(function (r) {
         var town = App.gameView && App.gameView.getView(App.StonehearthTownView);
         if (town && !town.isDestroyed && !town.isDestroying) { town.set('game_mode', t(r.game_mode_name)); }
      });
      radiant.call('stonehearth_ace:get_game_mode_json').done(function (r) {
         var frame = App.StonehearthUnitFrameView && App.gameView && App.gameView.getView(App.StonehearthUnitFrameView);
         if (frame && !frame.isDestroyed && !frame.isDestroying && r && r.game_mode_json) {
            frame._game_mode_json = r.game_mode_json;
            if (frame.$() && frame._updateHealth) { frame._updateHealth(); }
         }
      });
   }

   api.choose = function (uri) {
      return radiant.call('aoc:v1677_set', uri).done(function () {
         api.changed++;
         refresh();
      }).fail(function (e) {
         api.faults++;
         jslog('[aoc] V1677 the difficulty was not changed: ' + (e && (e.message || e.result) || e));
      });
   };

   function currentTown() { return App.gameView && App.gameView.getView(App.StonehearthTownView); }
   function active(v) { return api.on && v && !v.isDestroyed && !v.isDestroying && v === currentTown(); }
   api.ask = function () {
      var owner = currentTown();
      return radiant.call('aoc:v1677_modes').done(function (r) {
         if (!active(owner)) { return; }
         if (api.on && r && !r.may) { api.may = false; $(document.documentElement).removeClass(ROOT); }   // opened to others since
         if (!api.on || !r || !r.may || (api.view && !api.view.isDestroyed && !api.view.isDestroying)) { return; }
         var others = [], buttons = [], keep = '';
         r.modes.forEach(function (m) {
            var name = plain(t(m.name));
            if (m.uri === r.now) { keep = name; return; }
            others.push($('<div class="aocDifficulty">').append($('<b>').html(name), document.createTextNode(' \u2013 ' + (m.description ? t(m.description) : ''))));
            buttons.push({ label: name, click: function () { api.choose(m.uri); } });
         });
         buttons.push({ id: 'cancel', label: plain(t('aoc:difficulty.keep')) + ' ' + keep });
         api.asked++;
         api.view = App.gameView.addView(App.StonehearthConfirmView, { title: 'aoc:difficulty.title', message: 'aoc:difficulty.text', buttons: buttons });
         // the descriptions are the game's own; they go in as text, since the message is looked up as a key and cut at a colon
         Ember.run.schedule('afterRender', function () {
            var el = api.view && api.view.$ && api.view.$('#buttons');
            if (el && el.length) { el.before(others); }
         });
      }).fail(function () { api.faults++; });
   };

   function click() {
      if (!api.on || !api.may || this !== this.parentNode.lastElementChild) { return; }
      try { api.ask(); } catch (e) { api.faults++; }
   }

   // asked each time the overview opens: this file runs before there is a town, and a town can be opened to others
   function allowed(view) {
      api.may = false;
      $(document.documentElement).removeClass(ROOT);
      radiant.call('aoc:v1677_modes').done(function (r) {
         if (!active(view)) { return; }
         api.may = !!(api.on && r && r.may && r.modes && r.modes.length > 1);
         $(document.documentElement).toggleClass(ROOT, api.may);
      }).fail(function () { api.faults++; });
   }

   function install() {
      api.on = true;
      style();
      $(document).off('click.' + ROOT).on('click.' + ROOT, BIT, click);
      if (!api.hooked) {
         api.hooked = true;
         App.StonehearthTownView.reopen({
            didInsertElement: function () {
               this._super.apply(this, arguments);
               if (api.on) { allowed(this); }
            }
         });
      }
      return 'INSTALLED (the difficulty in the town overview can be clicked)';
   }
   api.install = install;

   function report(text) { jslog('[aoc] PATCH v1677_difficulty.js ' + text); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var reg = window._aocPageGate.register({
         name: 'v1677_difficulty', gate: 'mods.aoc.v1677_fix', default_on: true,
         preflight: function () {
            var A = window.App;
            if (!A || !A.StonehearthTownView || !A.StonehearthConfirmView) { return 'the town overview or the question window is absent'; }
            return typeof A.StonehearthTownView.reopen === 'function' ? true : 'the town overview is another kind of window';   // no game view yet
         },
         install: function () { report(install()); },
         uninstall: function () {
            api.on = api.may = false;
            $(document).off('click.' + ROOT);
            $(document.documentElement).removeClass(ROOT);
         },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1677_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 024dabf1 */
