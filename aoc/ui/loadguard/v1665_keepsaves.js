(window._aocUiEntries = window._aocUiEntries || []).push('v1665_keepsaves');
// V-1665 Which automatic saves ACE's limit may remove (client UI only; ES5 for Chromium 55; kill switch
// mods.aoc.v1665_fix=false; default on; ACE only: the game itself has one automatic save).
//
// With "Auto Save Unique Files" and "Maximum Auto Save Files", _deleteOldAutoSaves removes the oldest saves whose key
// begins with auto_save until the limit is met. A save keeps its key when the player gives it a name of their own, so a
// renamed one is removed like the rest; and the limit counts every town together, so a few minutes in one town remove
// the last automatic save of another.
//
// Here two kinds are left out of the count and never removed by the limit: automatic saves the player has renamed, and
// the newest automatic save of every town but the one of the newest save. The rest is as shipped: the oldest first, one
// at a time. A save with no name or time is treated as shipped.
//
// ACE gives a save the key "auto_save <date>" (without the characters a folder may not have) and the name
// "Auto save (<date>)" in the player's language. Any other name is the player's own, also one that only adds to it.
(function () {
   'use strict';
   var KEY = 'auto_save', BAD = /[/\\?%*:|"<>]/g;
   var api = window._aocV1665 = { counters: { asked: 0, spared: 0, shown: 0, faults: 0, delivered: 0 } };
   var c = api.counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   // the date in the key and in the name, whatever the language or its marks do to it: only the digits count
   function digits(t) { return String(t).replace(/&#?\w+;/g, '').replace(/\D/g, ''); }
   // what stands before and after the date in ACE's own name: this language's, and the three ACE has, so that a save from
   // before a change of language is not taken for renamed
   var SHIPPED = [['Auto save (', ')'], ['Auto-Speichern (', ')'], ['\u81ea\u52a8\u4fdd\u5b58 (', ')']];
   function frames() {
      var t = i18n.t('stonehearth_ace:ui.game.save_view.auto_save_name', { i18n_data: { date_time: 'AOCDATE' } });
      var own = typeof t === 'string' ? t.split('AOCDATE') : [];
      return own.length === 2 ? [own].concat(SHIPPED) : SHIPPED;
   }
   function clean(t) { return t.replace(/&#(?:x0*2f|0*47);/ig, '/').replace(BAD, '-'); }
   // what a date looks like here before and after noon, every number as 0
   function shape(t) { return clean(t).replace(/\d+/g, '0'); }
   function here(d) { return d.toLocaleString(window.navigator.userLanguage || window.navigator.language); }
   function looks(t) { return [9, 21].some(function (h) { return shape(here(new Date(2026, 11, 22, h, 30, 5))) === shape(t); }); }
   function renamed(key, info, known) {
      var name = info && info.name, stamp = key.substr(KEY.length + 1);
      if (typeof name !== 'string' || !name) { return false; }
      var date = digits(stamp);
      if (!date) { return key === KEY && name !== i18n.t('stonehearth:ui.game.save_view.auto_save_prefix'); }
      return !known.some(function (f) {
         var end = name.length - f[1].length;
         if (end < f[0].length || name.slice(0, f[0].length) !== f[0] || name.slice(end) !== f[1]) { return false; }
         var middle = clean(name.slice(f[0].length, end));
         // other alphabets may come back changed in the folder's name: then the same digits, and nothing but a date in the name
         return middle === stamp || (digits(middle) === date && looks(middle));
      });
   }
   // a save named now, as ACE does it, must not look renamed; if it does in this language, none is taken for renamed
   function tellable() {
      var now = here(new Date());
      var name = i18n.t('stonehearth_ace:ui.game.save_view.auto_save_name', { i18n_data: { date_time: now } });
      return digits(now).length > 7 && !renamed(KEY + ' ' + now.replace(BAD, '-'), { name: name }, frames());
   }
   // the keys the limit may not touch
   api.spare = function (saves) {
      var spare = {}, newest = {}, last = null, told = tellable(), known = frames();
      Object.keys(saves).forEach(function (key) {
         var info = saves[key] && saves[key].gameinfo;
         if (!info || typeof info.timestamp !== 'number') { return; }
         if (!last || info.timestamp > last.at) { last = { town: info.town_name, at: info.timestamp }; }
         if (key.substr(0, KEY.length) !== KEY) { return; }
         if (told && renamed(key, info, known)) { spare[key] = 'renamed'; return; }
         if (typeof info.town_name !== 'string' || !info.town_name) { return; }
         var t = newest['t:' + info.town_name];
         if (!t || info.timestamp > t.at) { newest['t:' + info.town_name] = { key: key, at: info.timestamp, town: info.town_name }; }
      });
      Object.keys(newest).forEach(function (t) { if (!last || newest[t].town !== last.town) { spare[newest[t].key] = 'town'; } });
      return spare;
   };

   function install() {
      var View = window.App && App.SaveView, p = View && View.proto();
      if (!p || typeof p._deleteOldAutoSaves !== 'function' || typeof p._setSaves !== 'function') { return 'SKIPPED (no limit on automatic saves without ACE)'; }
      if (p._aocV1665Installed) { return 'INSTALLED (already)'; }
      View.reopen({
         _aocV1665Installed: true,
         _aocV1665Cut: null,
         _deleteOldAutoSaves: function (saves, maxNum) {
            if (api.off) { return this._super.apply(this, arguments); }
            var spare = null, cut = {}, left = 0, n = 0;
            try {
               c.asked++;
               spare = api.spare(saves);
               n = Object.keys(spare).length;
               Object.keys(saves).forEach(function (key) {
                  if (spare[key]) { return; }
                  cut[key] = saves[key];
                  if (key.substr(0, KEY.length) === KEY) { left++; }
               });
            } catch (e) {
               c.faults++;
               if (c.faults === 1) { jslog('[aoc] V1665 fault (as shipped): ' + String((e && e.message) || e)); }
               n = 0;
            }
            if (!n) { this._aocV1665Cut = null; return this._super(saves, maxNum); }
            if (left + n > maxNum) {
               c.spared++;
               if (!c.delivered) { c.delivered = 1; jslog('[aoc] V1665 DELIVERED #1 ' + n + ' automatic saves are left out of the limit'); }
            }
            if (left > maxNum) {
               this._aocV1665Cut = { cut: cut, all: saves };
               return this._super(cut, maxNum);
            }
            this._aocV1665Cut = null;
            c.shown++;
            this._setSaves(saves);
         },
         // the list shown is always the whole one
         _setSaves: function (saves) {
            var k = this._aocV1665Cut;
            return this._super(k && k.cut === saves ? k.all : saves);
         }
      });
      View.proto();   // Ember applies a reopen at the next proto(); the hidden view may exist already
      return 'INSTALLED (renamed automatic saves and the newest of every other town are left out of the limit)';
   }
   api.install = install;

   function report(text) { jslog('[aoc] PATCH v1665_fix ' + text); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      // the title screen's save list already prunes, so this is in place before any window exists
      var reg = window._aocPageGate.register({
         name: 'v1665_keepsaves', gate: 'mods.aoc.v1665_fix', default_on: true,
         preflight: function () {
            var View = window.App && App.SaveView;
            return View && typeof View.reopen === 'function' && View.proto() && typeof View.proto()._deleteOldAutoSaves === 'function' ? true : 'ACE SaveView body absent';
         },
         install: function () { api.off = false; report(install()); },
         uninstall: function () { api.off = true; },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1665_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8ab9a067 */
