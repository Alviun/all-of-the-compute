(window._aocUiEntries = window._aocUiEntries || []).push('mod_compat_check');
// Mod compatibility check (kill switch mods.aoc.mod_compat_check=false). Once the title screen is shown, the mods the
// game reports as enabled (radiant:get_all_mods) are matched against AOC's list of mods known to break
// (aoc/data/mod_compat/broken_mods.json, by namespace or Steam file id). When any match, one dialog in the game's own
// confirm view names them and offers: play anyway, open the Mods menu, or turn them off. Turning them off writes
// mods.<type>.<name>.enabled=false through the same radiant:set_config call the Mods menu's Apply makes, then returns to
// the main menu so the game reloads its mods, as that Apply does. Nothing else is written; a failed request shows
// nothing. mods.aoc.mod_compat_extra (comma list of namespaces) adds names to the list for a title-screen test only.
// An entry with kind "conflict" is a mod that works on its own but must not run together with AOC (Steady Hearth,
// Alviun 2026-10-30, G-1247): it is never called broken, the dialog says "not compatible" (its own title and text when
// only conflicts match), and "Turn them off" never turns it off; the player picks which of the two to keep in Mods.
$(document).ready(function () {
   'use strict';
   var TAG = '[aoc] PATCH mod_compat_check';
   var LIST_URL = '/aoc/data/mod_compat/broken_mods.json';
   var FALLBACK = {
      title: 'Mods with known problems',
      message: 'AOC knows that the mods below are broken or cause problems. You can play anyway, open the Mods menu, or let AOC turn them off for you, after which the game reloads its mods.',
      source_ace: 'flagged by ACE',
      source_aoc: 'flagged by AOC',
      source_cyber: 'reported by Cyber',
      fixed_by: 'fixed by',
      conflict_tag: 'not compatible with AOC',
      conflict_title: 'AOC and __MODS__ are not compatible',
      conflict_message: 'AOC and the mods below change the same parts of the game. Enable only one of them to avoid conflicts. You can play anyway, or open the Mods menu and choose which one to turn off.',
      mixed_message: 'Some of the mods below are broken or cause problems, and some are not compatible with AOC. You can play anyway, open the Mods menu, or let AOC turn off the broken ones for you, after which the game reloads its mods. AOC never turns off a mod that is only not compatible; choose in the Mods menu which one to keep.',
      btn_continue: 'Play anyway',
      btn_menu: 'Mods menu',
      btn_disable: 'Turn them off'
   };
   var tries = 0;
   var started = false;

   function tr(key) {
      var k = 'aoc:mod_compat.' + key;
      try {
         var s = i18n.t(k);
         if (s && s !== k && s !== 'mod_compat.' + key) { return s; }
      } catch (e) { }
      return FALLBACK[key] || key;
   }

   function log(s) {
      try { console.log(TAG + ' ' + s); } catch (e) { }
   }

   function each(coll, fn) {
      if (!coll) { return; }
      if (Object.prototype.toString.call(coll) === '[object Array]') {
         for (var i = 0; i < coll.length; i++) { fn(coll[i]); }
         return;
      }
      for (var k in coll) {
         if (Object.prototype.hasOwnProperty.call(coll, k) && k !== '__self') { fn(coll[k]); }
      }
   }

   // enabled, loadable mods that the list names (by namespace, else by Steam file id), once each; an entry with
   // only_with counts only while one of those namespaces is enabled (an ACE incompatibility needs ACE), one with fixed_by
   // not while one of those is enabled (a mod that works through a repair mod). A listed mod whose repair mod is not
   // enabled carries the repair mods' titles (list.repair_mods, else the namespace) so the dialog can name the fix.
   function match(list, mods, typeStrings, extra) {
      var repairTitles = (list && list.repair_mods) || {};
      var byName = {}, byId = {};
      each(list && list.mods, function (e) {
         if (!e || typeof e !== 'object') { return; }
         if (e.name) { byName[String(e.name)] = e; }
         if (e.steam_file_id) { byId[String(e.steam_file_id)] = e; }
      });
      each(extra, function (n) {
         if (n && !byName[n]) { byName[n] = { name: n, reason: '' }; }
      });
      var on = {};
      each(mods, function (m) {
         if (m && m.userEnabled && !(m.status && m.status !== 0)) { on[String(m.name)] = true; }
      });
      function any(names) {
         var hit = false;
         each(names, function (n) { if (on[String(n)]) { hit = true; } });
         return hit;
      }
      var out = [];
      var seen = {};
      each(mods, function (m) {
         if (!m || !m.userEnabled || (m.status && m.status !== 0)) { return; }
         var e = byName[String(m.name)] || (m.steamFileId ? byId[String(m.steamFileId)] : null);
         if (!e) { return; }
         if (e.only_with && !any(e.only_with)) { return; }
         if (e.fixed_by && any(e.fixed_by)) { return; }
         var key = String(m.name) + '|' + String(m.modType);
         if (seen[key]) { return; }
         seen[key] = true;
         var type = typeStrings ? typeStrings[m.modType] : null;
         var fixers = [];
         each(e.fixed_by, function (n) { fixers.push(String(repairTitles[n] || n)); });
         out.push({
            name: String(m.name),
            title: String(e.title || m.title || m.name),
            reason: e.reason ? String(e.reason) : '',
            source: e.source ? String(e.source) : '',
            kind: e.kind === 'conflict' ? 'conflict' : 'broken',
            fixedBy: fixers,
            configKey: type ? 'mods.' + type + '.' + m.name + '.enabled' : null
         });
      });
      return out;
   }
   window._aocModCompat = { match: match, disable: disable };   // disable: for the in-game cell (V-1430), which stubs the calls

   // the confirm template runs its message through i18n again (i18next splits at ':'), so the names go into the
   // rendered dialog as text nodes
   function addList(view, hits, n) {
      var el = null;
      try { el = (view && !view.isDestroyed && !view.isDestroying) ? view.get('element') : null; } catch (e) { el = null; }
      if (!el) {
         if (n < 40 && view && !view.isDestroyed && !view.isDestroying) {
            setTimeout(function () { addList(view, hits, n + 1); }, 100);
         }
         return;
      }
      var $box = $(el).find('.window p').first();
      if (!$box.length) { return; }
      // the stock view is at most 600 px wide and its button row never wraps (confirm.less): three buttons need more
      $(el).find('#confirmView').css('max-width', '760px');
      var $ul = $('<ul>').attr('id', 'aocModCompatList').css({ 'text-align': 'left', margin: '8px 0 0 0' });
      hits.forEach(function (h) {
         var $li = $('<li>').attr('data-mod', h.name);
         $li.append($('<strong>').css('color', '#ffc000').text(h.title));
         // who flagged it: ACE's list, AOC, or Cyber's reports; a conflict is only "not compatible with AOC"
         if (h.kind === 'conflict') {
            $li.append($('<em>').css('color', '#d8c9a8').text(' (' + tr('conflict_tag') + ')'));
         } else if (FALLBACK['source_' + h.source]) {
            $li.append($('<em>').css('color', '#d8c9a8').text(' (' + tr('source_' + h.source) + ')'));
         }
         // a repair mod that makes it work, as ACE's own list shows it
         if (h.fixedBy && h.fixedBy.length) { $li.append($('<em>').css('color', '#9fd27a').text(' – ' + tr('fixed_by') + ' ' + h.fixedBy.join(', '))); }
         if (h.reason) { $li.append($('<span>').text(' – ' + h.reason)); }
         $ul.append($li);
      });
      $box.append($ul);
   }

   // V-1430: the game reloads its mods only when every write answered that it succeeded within three seconds; a refused
   // write, one still unanswered at the deadline or a call that gave no request opens the Mods menu instead, so the
   // player sees what is on and what is off. A write that did succeed stays written; nothing is tried again.
   function disable(hits) {
      var calls = [];
      var all = true;
      hits.forEach(function (h) {
         if (h.configKey) {
            try {
               var d = radiant.call('radiant:set_config', h.configKey, false);
               if (d && typeof d.done === 'function' && typeof d.fail === 'function') { calls.push(d); } else { all = false; }
            } catch (e) { all = false; }
         } else {
            all = false;
         }
      });
      log('DISABLE ' + calls.length + ' of ' + hits.length + ' mods by the player\'s choice');
      var done = false, written = 0;
      var go = function (why) {
         if (done) { return; }
         done = true;
         if (all && calls.length > 0 && written === calls.length) {
            log('DISABLE confirmed: ' + written + ' written');
            radiant.call('radiant:client:return_to_main_menu');
         } else {
            log('DISABLE not confirmed (' + written + ' of ' + hits.length + ' written, ' + why + '): Mods menu');
            App.navigate('shell/mods');
         }
      };
      calls.forEach(function (d) {
         d.done(function () { written++; if (written === calls.length) { go('every write answered'); } });
         d.fail(function () { go('a write was refused'); });
      });
      setTimeout(function () { go('no answer within 3 s'); }, calls.length ? 3000 : 0);
   }

   // title, message and buttons for a set of hits: broken only (stock dialog), conflicts only (their own title and
   // text, no turn-off button) or both (a mixed text; the turn-off button takes the broken ones only)
   function dialog(hits) {
      var broken = hits.filter(function (h) { return h.kind !== 'conflict'; });
      var conflicts = hits.filter(function (h) { return h.kind === 'conflict'; });
      var buttons = [
         { id: 'aocModCompatContinue', label: tr('btn_continue'), click: function () { log('CHOICE continue'); } },
         // the confirm view destroys itself right after a click: navigate once it is gone
         { id: 'aocModCompatMenu', label: tr('btn_menu'), click: function () { log('CHOICE menu'); setTimeout(function () { App.navigate('shell/mods'); }, 0); } }
      ];
      if (broken.length) {
         buttons.push({ id: 'aocModCompatDisable', label: tr('btn_disable'), click: function () { log('CHOICE disable'); setTimeout(function () { disable(broken); }, 0); } });
      }
      if (!conflicts.length) { return { title: tr('title'), message: tr('message'), buttons: buttons }; }
      if (!broken.length) {
         var names = conflicts.map(function (h) { return h.title; }).join(', ');
         return { title: tr('conflict_title').replace('__MODS__', names), message: tr('conflict_message'), buttons: buttons };
      }
      return { title: tr('title'), message: tr('mixed_message'), buttons: buttons };
   }
   window._aocModCompat.dialog = dialog;

   function show(hits) {
      var d = dialog(hits);
      var view = App.shellView.addView(App.StonehearthConfirmView, { title: d.title, message: d.message, buttons: d.buttons });
      addList(view, hits, 0);
   }

   function run(extra) {
      $.getJSON(LIST_URL)
         .done(function (list) {
            radiant.call('radiant:get_all_mods')
               .done(function (mods) {
                  var types = (App.constants && App.constants.mods) ? App.constants.mods.mod_type_string : null;
                  var hits = match(list, mods, types, extra);
                  var listed = 0;
                  each(list && list.mods, function () { listed++; });
                  log('INSTALLED (' + listed + ' mods on the list, ' + hits.length + ' enabled: ' + hits.map(function (h) { return h.name; }).join(',') + ')');
                  if (hits.length) { show(hits); }
               })
               .fail(function () { log('SKIPPED (mod list request failed)'); });
         })
         .fail(function () { log('SKIPPED (known-mods list missing)'); });
   }

   function start() {
      radiant.call('radiant:get_config', 'mods.aoc.mod_compat_check')
         .done(function (o) {
            var v = o ? o['mods.aoc.mod_compat_check'] : undefined;
            if (v === false || v === 'false') {
               log('SKIPPED (kill switch mods.aoc.mod_compat_check=false)');
               return;
            }
            radiant.call('radiant:get_config', 'mods.aoc.mod_compat_extra')
               .always(function (x) {
                  var raw = x && typeof x === 'object' ? x['mods.aoc.mod_compat_extra'] : null;
                  var extra = raw ? String(raw).split(',').map(function (s) { return s.trim(); }).filter(function (s) { return s; }) : [];
                  run(extra);
               });
         })
         .fail(function () { log('SKIPPED (configuration request failed)'); });
   }

   var poll = setInterval(function () {
      tries++;
      if (tries > 1200) { clearInterval(poll); return; }
      try {
         if (typeof App !== 'undefined' && typeof App.getCurrentScreenName === 'function' && App.getCurrentScreenName() === 'game') {
            clearInterval(poll);
            return;
         }
      } catch (e) { }
      if (typeof App === 'undefined' || !App.shellView || !App.StonehearthConfirmView || typeof radiant === 'undefined') { return; }
      // after the title screen's fade-in, where the game shows its own mod-conflict notice
      var $t = $('#titlescreen');
      if (!$t.length || !$t.is(':visible')) { return; }
      clearInterval(poll);
      if (started) { return; }
      started = true;
      start();
   }, 500);
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 88da4590 */
