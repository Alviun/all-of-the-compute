(window._aocUiEntries = window._aocUiEntries || []).push('setting_groups');
/*
   AOC's own settings on the Gameplay tab stand in boxes, one per subject, each with its heading above it: the look of
   the Graphics tab (part of the advanced settings; no switch of its own).

   ACE lists a mod's settings by one number. AOC has some thirty, most with the same number, and the page's sort does not
   keep the order of equal ones, so the list came out mixed. Here the rows that are already drawn are moved into the
   boxes below. Nothing is drawn again: a row keeps its element, its value and its handlers. A setting that is not in the
   list goes last in "Other" (a test keeps the list complete). The rows drawn on the Graphics tab instead
   (aoc_gfx_menu.js hides them here with the class aocGfxMoved) have a box of their own that shows only while one of them
   does. Runs with the rest of AOC's part of the section (_aocSettingExtras), however the rows were built. The seasonal
   events and the fix list use the same look (G.heading, G.box) and G.anchor for their place. The search hides a box
   without a match together with its heading (v1515_settings_search.js). ES5 for Chromium 55.
*/
(function () {
   'use strict';
   var G = window.AOCSettingGroups = { HEAD: 'aocSetGroup', BOX: 'aocSetBox', GONE: 'aocSetGone', KEY: 'data-aoc-group' };
   G.LIST = [
      ['interface', 'Interface and notices', ['ui_digital_clock', 'show_wild_game_sightings']],
      ['sound', 'Sound', ['quiet_flies', 'ui_loading_music']],
      ['camera', 'Camera', ['camera_low_angle', 'camera_invert', 'camera_edge_scroll']],
      ['time', 'Game speed', ['fight_speed', 'downed_speed', 'alert_speed', 'build_speed']],
      ['work', 'Work and daily life', ['civilian_move_orders', 'miners_finish_sweep', 'shepherd_animals_first', 'food_times']],
      ['danger', 'Combat and raids', ['undergrowth_raids', 'raid_pause_longer', 'block_mining_golems', 'shorter_dragon_sight']],
      ['graphics', 'Graphics', ['perf_preset', 'perf_shadows', 'shadows_items', 'shadows_classic_edges', 'perf_offscreen_figures', 'perf_far_lamps', 'perf_lamp_particles']],
      ['shared', 'Multiplayer and diagnostics', ['mp_all_fixes', 'diag_share']],
      ['other', 'Other', []]
   ];
   // Each row's top line lies on the row above it, and the first row's on the box's own edge, so whichever rows the
   // search leaves, no line stands alone. The list control keeps its width when a long name wraps.
   var CSS = [
      '#settings h3.aocSetGroup { margin: 20px 0 0 2px; font-size: 20px; }',
      '#settings .aocSetBox { border: 1px solid #000; background: rgba(0,0,0,0.13); padding: 0 14px; margin: 6px 0 0 0; }',
      '#settings .aocSetBox > .setting { position: relative; min-height: 32px; margin: -1px 0 0 0; padding: 8px 0; border-top: 1px solid rgba(0,0,0,0.38); }',
      '#settings .aocSetBox > .setting.list-setting { padding: 6px 0; }',
      '#settings .aocSetBox .list-label { padding-right: 12px; }',
      '#settings .aocSetBox .custom-select { flex: none; }',
      '#settings .aocSetGone { display: none !important; }'
   ].join('\n');
   function style() {
      if (document.getElementById('aocSetStyle')) { return; }
      var s = document.createElement('style');
      s.id = 'aocSetStyle';
      s.appendChild(document.createTextNode(CSS));
      (document.head || document.body).appendChild(s);
   }
   function has(el, cls) { return (' ' + el.className + ' ').indexOf(' ' + cls + ' ') >= 0; }
   G.text = function (key, fallback) {
      try { var k = 'aoc:settings.groups.' + key, t = i18n.t(k); return t && t !== k ? t : fallback; } catch (e) { return fallback; }
   };
   G.heading = function (key, fallback) {
      style();
      var h = document.createElement('h3');
      h.className = G.HEAD;
      h.textContent = G.text(key, fallback);
      return h;
   };
   G.box = function () {
      var b = document.createElement('div');
      b.className = G.BOX;
      return b;
   };
   // the element another part of the section stands before: the heading of a group, or the fix list when it has none
   G.anchor = function (sec, key) {
      for (var i = 0; i < sec.children.length; i++) {
         if (sec.children[i].getAttribute(G.KEY) === key) { return sec.children[i]; }
      }
      var fixes = document.getElementById('aocAdvancedBlock');
      return fixes && fixes.parentNode === sec ? fixes : null;
   };
   // the rows of AOC's own settings that stand in the section or in one of these boxes, by setting name
   G.rows = function (sec) {
      var out = { names: [], el: {} };
      function take(el) {
         var opt = has(el, 'setting') && el.querySelector('[id^="opt__aoc__"]');
         if (!opt) { return; }
         var name = opt.id.substr(10);
         if (out.el[name]) { return; }
         out.names.push(name);
         out.el[name] = el;
      }
      for (var i = 0; i < sec.children.length; i++) {
         var c = sec.children[i];
         if (!has(c, G.BOX)) { take(c); continue; }
         for (var j = 0; j < c.children.length; j++) { take(c.children[j]); }
      }
      return out;
   };
   G.build = function (sec) {
      G.remove(sec);
      var rows = G.rows(sec), placed = {}, made = 0;
      if (rows.names.length < 2) { return 0; }
      var mark = document.createComment('aoc');
      sec.insertBefore(mark, rows.el[rows.names[0]]);
      G.LIST.forEach(function (g) {
         var names = g[0] === 'other' ? rows.names.filter(function (n) { return !placed[n]; }) : g[2].filter(function (n) { return rows.el[n]; });
         if (!names.length) { return; }
         var h = G.heading(g[0], g[1]), b = G.box();
         h.setAttribute(G.KEY, g[0]);
         b.setAttribute(G.KEY, g[0] + '_box');
         sec.insertBefore(h, mark);
         sec.insertBefore(b, mark);
         names.forEach(function (n) { placed[n] = true; b.appendChild(rows.el[n]); });
         made++;
      });
      sec.removeChild(mark);
      // ACE sizes a section with lists for its own long column. The boxes are shorter, and an opened list hangs over the
      // box below it; what is kept is room for one list when the search leaves a single row
      sec.style.minHeight = '260px';
      G.refresh(sec);
      return made;
   };
   // a box whose rows are all drawn on the Graphics tab is not shown (called again by aoc_gfx_menu.js when it hides one)
   G.refresh = function (sec) {
      var boxes = (sec || document).querySelectorAll('.' + G.BOX + '[' + G.KEY + ']'), gone = 0;
      for (var i = 0; i < boxes.length; i++) {
         var b = boxes[i], h = b.previousElementSibling, left = 0;
         for (var j = 0; j < b.children.length; j++) { if (!has(b.children[j], 'aocGfxMoved')) { left++; } }
         b.className = G.BOX + (left ? '' : ' ' + G.GONE);
         if (h && has(h, G.HEAD)) { h.className = G.HEAD + (left ? '' : ' ' + G.GONE); }
         if (!left) { gone++; }
      }
      return gone;
   };
   // the rows go back into the section, the boxes and headings away
   G.remove = function (sec) {
      var own = (sec || document).querySelectorAll('[' + G.KEY + ']');
      for (var i = 0; i < own.length; i++) {
         var e = own[i], p = e.parentNode;
         if (!p) { continue; }
         while (has(e, G.BOX) && e.firstChild) { p.insertBefore(e.firstChild, e); }
         p.removeChild(e);
      }
   };
   (window._aocSettingExtras = window._aocSettingExtras || []).push(G);   // whichever script runs first
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e6bcc9a */
