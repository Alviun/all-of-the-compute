(window._aocUiEntries = window._aocUiEntries || []).push('seasonal_events');
// V-949 Seasonal events (server kill switch mods.aoc.v949_fix=false): a part of AOC's section in Settings > Gameplay,
// built by AOC Advanced Settings and shown only in a game whose server has the feature, in a box of its own before
// Multiplayer and diagnostics (setting_groups.js). One row per ACE seasonal event
// with this world's choice (As in ACE, Allow year-round, Block new starts) and where the story is. The host's OK saves
// a changed choice with the world; Cancel or closing drops it. Other players see the choices without a menu.
// The menu is ACE's own list selector (App.guiHelper.createCustomSelector, as ACE's settings rows): the game's browser
// does not open a native <select> list and draws it unstyled (players' report against 0.98.5). Without that helper
// (no ACE: the feature is ACE-only) a native select is the fallback.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH seasonal_events';
   var BLOCK_ID = 'aocSeasonalBlock';
   var S = {};
   window.AOCSeasonalEvents = S;

   S.MODES = [
      { key: 'follow_ace', name: 'As in ACE' },
      { key: 'year_round', name: 'Allow year-round' },
      { key: 'block_new', name: 'Block new starts' }
   ];
   S.state = null;
   S.pending = {};     // event key -> mode chosen in this settings window, sent on OK
   S.sent = 0;
   S.generation = 0;   // a reply for an older window is dropped

   function log(msg) { try { console.log(TAG + ' ' + msg); } catch (e) {} }

   function el(tag, css, text) {
      var e = document.createElement(tag);
      if (css) { e.style.cssText = css; }
      if (text !== undefined && text !== null) { e.textContent = text; }
      return e;
   }

   S.modeName = function (key) {
      for (var i = 0; i < S.MODES.length; i++) { if (S.MODES[i].key === key) { return S.MODES[i].name; } }
      return key;
   };

   // where the event is in this world, in words
   S.statusText = function (ev) {
      if (ev.availability === 'missing' || ev.state === 'unsupported') { return 'Not in this ACE version'; }
      if (ev.state === 'no_town') { return 'Can start once your town is founded'; }
      if (ev.state === 'finished') { return 'Finished in this world'; }
      if (ev.state === 'in_progress') { return 'Underway'; }
      if (ev.state === 'waiting') {
         if (ev.mode === 'block_new') { return 'Blocked before it starts'; }
         if (ev.availability === 'inactive' && ev.mode === 'follow_ace') { return 'Out of season'; }
         return 'Waiting for its requirements';
      }
      if (ev.availability === 'inactive' && ev.mode !== 'year_round') { return 'Out of season'; }
      return 'Not started';
   };

   S.choose = function (key, mode) {
      var cur = null, list = (S.state && S.state.events) || [];
      for (var i = 0; i < list.length; i++) { if (list[i].key === key) { cur = list[i].mode; } }
      if (cur === mode) { delete S.pending[key]; } else { S.pending[key] = mode; }
   };

   // ACE's list selector when the page has it
   function aceSelector() {
      var G = window.App && App.guiHelper;
      return (G && typeof G.createCustomSelector === 'function' && typeof G.setListSelectorValue === 'function' && typeof $ === 'function') ? G : null;
   }

   function menu(ev) {
      var G = aceSelector();
      if (G) {
         var vals = [];
         for (var i = 0; i < S.MODES.length; i++) { vals.push({ key: S.MODES[i].key, display_name: S.MODES[i].name }); }
         var skin = G.createCustomSelector('aocSeasonal__' + ev.key, vals, function (id, value) { S.choose(ev.key, value.key); }).container;
         G.setListSelectorValue(skin, { key: ev.mode, display_name: S.modeName(ev.mode) });
         // an opened list is brought into view: the list hangs below its row, and the last row's list ends below what
         // the settings window shows (Alviun: one could not scroll down far enough)
         if (skin && skin.jquery) { skin.find('.select-selected').on('click', function () {
            setTimeout(function () {
               try {
                  var list = skin.find('.select-items')[0];
                  if (list && !$(list).hasClass('select-hide') && list.scrollIntoView) { list.scrollIntoView(false); }
               } catch (e) {}
            }, 0);
         }); }
         return skin[0];
      }
      var sel = el('select', 'margin: 0 10px 0 0;');
      sel.id = 'aocSeasonal__' + ev.key;
      for (var j = 0; j < S.MODES.length; j++) {
         var o = el('option', null, S.MODES[j].name);
         o.value = S.MODES[j].key;
         if (S.MODES[j].key === ev.mode) { o.selected = true; }
         sel.appendChild(o);
      }
      sel.onchange = function () { S.choose(ev.key, sel.value); };
      return sel;
   }

   // laid out as ACE's list rows (settings.less .list-setting: the name on the left, the menu on the right)
   function row(ev, isHost) {
      var r = el('div');
      r.className = 'setting list-setting';
      var label = el('span', null, ev.name);
      label.className = 'list-label';
      label.appendChild(el('span', 'opacity: 0.7; margin-left: 14px;', S.statusText(ev)));
      r.appendChild(label);
      if (isHost && ev.availability !== 'missing') {
         r.appendChild(menu(ev));
      } else {
         r.appendChild(el('span', 'display: inline-block; min-width: 140px; margin-right: 10px;', S.modeName(ev.mode)));
      }
      return r;
   }

   // the block this script built, removed with jQuery so that the list selectors' click handlers go with it (a bare
   // removeChild left 12 bindings per window, 48 after four openings); kept by reference, because a window that was
   // detached first is no longer found by id
   S.block = null;
   var _tipped = null;   // the heading, when it carries a tooltip: the plugin's own data goes before the element
   function drop() {
      var b = S.block || document.getElementById(BLOCK_ID);
      S.block = null;
      if (_tipped) { try { $(_tipped).tooltipster('destroy'); } catch (e0) {} _tipped = null; }
      if (!b) { return; }
      if (typeof $ === 'function') {
         try { $(b).remove(); return; } catch (e) {}
      }
      if (b.parentNode) { b.parentNode.removeChild(b); }
   }

   var TITLE = 'Seasonal events (this world)';
   // what the three choices mean: the heading's tooltip
   function explain(head, isHost) {
      // the game's tooltip draws <b> black on its black ground
      function b(t) { return '<span style="color:#ffe05e">' + t + '</span>'; }
      var text = b('As in ACE') + ': ACE\'s own season.<br>' + b('Allow year-round') + ': the event can start at any time of year. ' +
         'It still needs town tier 2, and Firstbloom also the heirbloom crop; a town that already knows some of ' +
         'Firstbloom\'s recipes does not get it.<br>' + b('Block new starts') + ': an event that has not begun stays away; ' +
         'one already underway continues.<br><br>' +
         (isHost ? 'Saved with this world.' : 'Only the host can change these.');
      try {
         var $h = $(head);
         if (typeof $h.tooltipster === 'function' && App.tooltipHelper && App.tooltipHelper.createTooltip) {
            $h.tooltipster({ content: $(App.tooltipHelper.createTooltip(TITLE, text, '')) });
            _tipped = head;
            return;
         }
      } catch (e) {}
      head.title = text.replace(/<br>/g, ' ').replace(/<[^>]+>/g, '');
   }

   S.render = function (sec, st) {
      drop();
      var G = window.AOCSettingGroups, styled = !!(G && G.heading && G.box);
      var block = el('div');
      block.id = BLOCK_ID;
      var head = styled ? G.heading('seasonal', TITLE) : el('h3', null, TITLE);
      var frame = styled ? G.box() : el('div');
      block.appendChild(head);
      block.appendChild(frame);
      explain(head, st.is_host === true);
      if (st.is_host !== true) { frame.appendChild(el('div', 'padding: 8px 0;', 'Only the host can change these.')); }
      var list = st.events || [];
      for (var i = 0; i < list.length; i++) { frame.appendChild(row(list[i], st.is_host === true)); }
      var before = styled && G.anchor ? G.anchor(sec, 'shared') : null;
      if (before) { sec.insertBefore(block, before); } else { sec.appendChild(block); }
      S.block = block;
      return block;
   };

   // called by AOC Advanced Settings when it builds its part of AOC's section
   S.build = function (sec) {
      S.pending = {};
      var gen = ++S.generation;
      radiant.call('aoc:v949_seasonal_state')
         .done(function (st) {
            if (gen !== S.generation || !st || st.ok !== true || st.enabled !== true) { return; }
            if (!sec.parentNode || !document.getElementById('aocAdvancedBlock')) { return; }
            S.state = st;
            S.render(sec, st);
         })
         .fail(function () {});   // no game server (title screen): no part
   };

   S.remove = function () {
      S.generation++;
      drop();
   };

   // called on the settings window's OK: each changed choice is sent once; the server keeps it only for the host
   S.apply = function () {
      var n = 0, k;
      if (!document.getElementById(BLOCK_ID)) { S.pending = {}; return 0; }
      for (k in S.pending) {
         if (S.pending.hasOwnProperty(k)) {
            (function (key, mode) {
               radiant.call('aoc:v949_seasonal_set', key, mode)
                  .done(function (r) { log((r && r.ok ? 'saved ' : 'refused ') + key + '=' + mode + (r && r.reason ? ' (' + r.reason + ')' : '')); })
                  .fail(function () { log('FAULT set ' + key); });
            })(k, S.pending[k]);
            n++;
         }
      }
      S.sent += n;
      S.pending = {};
      return n;
   };

   (window._aocSettingExtras = window._aocSettingExtras || []).push(S);   // whichever script runs first
   log('INSTALLED (part of AOC Advanced Settings; shown in a game)');
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bc3037f5 */
