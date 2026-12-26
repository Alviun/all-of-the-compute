(window._aocUiEntries = window._aocUiEntries || []).push('v1734_systemtab');
/*
   V-1734 The System tab of the settings: the language is an ordinary list, and the profile button says what it does
   (Alviun 2026-12-25; default on; kill switch mods.aoc.v1734_fix=false).

   The game shows the language as a button with its name. A click puts an unframed list over the button, and as the game
   comes with English alone (/stonehearth/locales/supported_languages.json; a translation mod adds its language there)
   the list was the word English over the word English. Here the languages stand in the list ACE's settings use
   (App.guiHelper.createCustomSelector); with one language its name stands there without a button, and a line says where
   others come from. A choice does what the game's own list does: it sets currentLanguage and _languageChanged, which the
   game saves on OK. Without ACE's list the game's button stays.
   "Collect profile" had no word about what it is for: a line under it says it (seen 2026-12-25: five seconds of "Timeline
   profile" rows, one per frame, in stonehearth.log, about a megabyte). Nothing else on the tab is touched.
   ES5 for Chromium 55.
*/
(function () {
   'use strict';
   if (window.__aocV1734) { return; }
   var api = window.__aocV1734 = { on: false, draws: 0, picks: 0, faults: 0 };
   var EN = {
      one_language: 'The game itself comes in English. Other languages are translation mods from the Steam Workshop: turn one on under Mods and you can choose it here.',
      profile: 'For reporting a slow game: for five seconds the game writes what each frame spends its time on to stonehearth.log in the game folder. Nothing in your game changes.'
   };
   var CSS = [
      '#settings .aocSysLang { display: inline-block; vertical-align: middle; margin-left: 8px; }',
      '#settings .aocSysLang.aocSysName { vertical-align: baseline; }',
      '#settings .aocSysLang .custom-select { width: 300px; }',
      '#settings .aocSysNote { margin: 4px 0 0 0; font-size: 14px; line-height: 19px; color: #c9c9c9; max-width: 640px; }',
      '#settings .aocSysGone { display: none !important; }'
   ].join('\n');

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function text(key) {
      try { var k = 'aoc:settings.system_tab.' + key, t = i18n.t(k); return t && t !== k ? t : EN[key]; } catch (e) { return EN[key]; }
   }
   function style() {
      if (document.getElementById('aocSysStyle')) { return; }
      var s = document.createElement('style');
      s.id = 'aocSysStyle';
      s.appendChild(document.createTextNode(CSS));
      (document.head || document.body).appendChild(s);
   }
   function note(cls, words) { return $('<div>').addClass('aocSysNote ' + cls).text(words); }

   // the language's row as the window now is; drawn again only when the languages or the choice are others than before
   function drawLanguage(view) {
      var button = view.$('#selectLanguageButton'), langs = view.get('languages'), now = view.get('currentLanguage'), G = App.guiHelper;
      if (!button.length || !langs || !langs.length || !now) { return; }
      var sig = JSON.stringify([langs, now]);
      var row = button.closest('.setting');
      if (row.attr('data-aoc-lang') === sig && row.find('.aocSysLang').length) { return; }
      var shown = null, vals = [], holder = $('<span>').addClass('aocSysLang');
      for (var i = 0; i < langs.length; i++) {
         vals.push({ key: langs[i].__id, display_name: langs[i].display_name });
         if (langs[i].__id === now) { shown = vals[i]; }
      }
      if (vals.length > 1 || !shown) {   // a chosen language whose mod is off: English can be taken from the list
         var list = G.createCustomSelector('aocSysLangList', vals, function (id, value) {
            if (!value || value.key === view.get('currentLanguage')) { return; }
            api.picks++;
            view._languageChanged = true;
            view.set('currentLanguage', value.key);
         }).container;
         G.setListSelectorValue(list, shown || { key: now, display_name: now });
         holder.append(list);
      } else {
         holder.addClass('aocSysName').text(shown.display_name);
      }
      row.find('.aocSysLang, .aocSysNoteLang').remove();
      button.addClass('aocSysGone').after(holder);
      if (vals.length < 2) { row.append(note('aocSysNoteLang', text('one_language'))); }
      row.attr('data-aoc-lang', sig);
      api.draws++;
   }
   function drawProfile(view) {
      var row = view.$('#collectClientProfile').closest('.setting');
      if (row.length && !row.find('.aocSysNoteProf').length) { row.append(note('aocSysNoteProf', text('profile'))); }
   }
   function draw(view) {
      if (!api.on || !view || view.isDestroyed || view.isDestroying || typeof view.$ !== 'function' || !view.$() || !view.$('#systemTab').length) { return; }
      try { style(); drawLanguage(view); drawProfile(view); } catch (e) {
         api.faults++;
         try { view.$('#selectLanguageButton').removeClass('aocSysGone'); view.$('.aocSysLang, .aocSysNoteLang').remove(); } catch (e2) {}
      }
   }
   api.draw = draw;

   function usable() {
      var W = window.App && App.SettingsView, G = window.App && App.guiHelper;
      if (!W || typeof W.reopen !== 'function' || typeof W.proto !== 'function') { return 'the settings window is absent'; }
      if (!G || typeof G.createCustomSelector !== 'function' || typeof G.setListSelectorValue !== 'function') { return 'ACE\'s list is absent'; }
      if (typeof W.proto().show !== 'function' || typeof W.proto()._updateLanguageOptions !== 'function') { return 'the settings window has another shape'; }
      return true;
   }
   function install() {
      App.SettingsView.reopen({
         // the window is made once and then shown and hidden; both answers can come before or after it is shown
         show: function () {
            var r = this._super.apply(this, arguments);
            draw(this);
            return r;
         },
         _aocLanguageAnswers: function () { draw(this); }.observes('languages', 'currentLanguage')
      });
      App.SettingsView.proto();   // flush the lazy reopen
      api.on = true;
      return 'INSTALLED (the System tab: the language as a list, a word on the profile button)';
   }
   api.install = install;

   function report(words) { jslog('[aoc] PATCH v1734_fix ' + words); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var reg = window._aocPageGate.register({
         name: 'v1734_systemtab', gate: 'mods.aoc.v1734_fix', default_on: true,
         preflight: usable,
         install: function () { report(install()); },
         uninstall: function () { api.on = false; },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1734_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7a3fef54 */
