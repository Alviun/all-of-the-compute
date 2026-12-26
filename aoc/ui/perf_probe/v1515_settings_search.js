(window._aocUiEntries = window._aocUiEntries || []).push('v1515_settings_search');
// V-1515 (Alviun 2026-12-02; client page only, no save state; kill switch mods.aoc.v1515_fix): one search field at the
// top of the Settings window (title screen and in a game, with ACE and without). Typing filters every tab at once: a
// row (div.setting, or a key binding's div.bindingEntry) stays when every word is found in its label, in its tooltip's
// translated help text (tooltipster content; ACE's mod rows carry their description there) or in its option id;
// other rows are hidden. Each tab shows its number of matches; when the open tab has none, the first tab that has some
// opens through its own click handler. With ACE, a mod's section of the Gameplay accordion without a match is hidden
// with its header (a mod whose title matches keeps all its rows), and every section with a match is shown open. On Graphics,
// AOC's own layout (#aocGfx, which hides the game's graphics rows) is searched by its rows (div.aocGfxRow) and group
// headings the same way; a row that was not shown before the search (a moved game row, a layout row that does not
// apply) is neither counted nor touched. AOC's own
// "Individual fixes" list gets the same words (its own filter) and says how many fixes match; it opens by itself only for
// a fix's own number (V-1234), and goes when none matches. Troubleshooting on Graphics is unfolded while a row in it
// matches. Each search starts at the top of the page. The key bindings are
// built for the search when the Controls tab was never opened (the view's own _updateControlsTabPage, as a click on
// the tab would). An empty field puts back every row, header, tab label and the tab that was open; no setting value is
// read or written, so OK and Cancel are unchanged. ES5.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1515_fix';
   var FIELD_ID = 'aocSettingsSearch';
   var api = window._aocV1515 = { on: false, query: '', counters: { searches: 0, faults: 0, delivered: 0, cell: 0 }, cell_active: false };
   var _hidden = [];      // [element, its display before] for every element this search hid
   var _opened = [];      // [panel, its display before] for every collapsed mod section this search opened
   var _tabs = [];        // [tab element, its html before]
   var _prevTab = null;   // the tab that was open when the search moved to another
   var _aocWas = null;    // whether AOC's fix list was open before the search
   var _byId = false;     // the search opened it for a fix's own number
   var _unfold = null;    // [box, heading] of Troubleshooting on the Graphics tab while the search holds it open
   var _timer = null;
   var _pendingKeys = false;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }

   api.words = function (q) {
      var w = String(q || '').toLowerCase().split(/\s+/), out = [];
      for (var i = 0; i < w.length; i++) { if (w[i]) { out.push(w[i]); } }
      return out;
   };
   api.matches = function (text, words) {
      var t = String(text || '').toLowerCase();
      for (var i = 0; i < words.length; i++) { if (t.indexOf(words[i]) < 0) { return false; } }
      return true;
   };

   function tipText(el) {
      try {
         var $e = $(el);
         if (!$e.hasClass('tooltipstered')) { return ''; }
         var c = $e.tooltipster('content');
         return c ? $('<div>').append($(c).clone()).text() : '';
      } catch (e) { return ''; }
   }
   // the words a row can be found by
   api.rowText = function (row) {
      var t = row.textContent || '';
      var tips = $(row).find('.tooltipstered').addBack('.tooltipstered');
      for (var i = 0; i < tips.length; i++) { t += ' ' + tipText(tips[i]); }
      var opt = row.querySelector && row.querySelector('[id^="opt"]');
      if (opt && opt.id) { t += ' ' + opt.id.replace(/^opt_+/, '').replace(/_+/g, ' '); }
      return t;
   };

   // rows a player can find: the game's rows, key bindings and AOC's graphics layout rows
   var ROWS = '.setting, .bindingEntry, #aocGfx .aocGfxRow';
   // shown before the search: nothing between the row and its tab page is display:none (a hidden tab page or a closed
   // section of the mod accordion, which the search opens, does not count)
   function shownBefore(row, page) {
      for (var e = row; e && e !== page; e = e.parentNode) {
         if (e.className && typeof e.className === 'string' && (' ' + e.className + ' ').indexOf(' ui-accordion-content ') >= 0) { continue; }
         try { if (window.getComputedStyle(e).display === 'none') { return false; } } catch (x) { return true; }
      }
      return true;
   }

   function hide(el) {
      if (el && el.style.display !== 'none') { _hidden.push([el, el.style.display]); el.style.display = 'none'; }
   }
   function putBack() {
      for (var i = _hidden.length - 1; i >= 0; i--) { _hidden[i][0].style.display = _hidden[i][1]; }
      _hidden = [];
      for (var o = _opened.length - 1; o >= 0; o--) { _opened[o][0].style.display = _opened[o][1]; }
      _opened = [];
      for (var j = 0; j < _tabs.length; j++) {
         var tb = _tabs[j];
         if (tb[1] && tb[1].parentNode) { tb[1].parentNode.removeChild(tb[1]); }
         tb[0].style.opacity = tb[2];
         tb[0].style.position = tb[3];
      }
      _tabs = [];
      if (_unfold) { $(_unfold[0]).addClass('aocGfxGone'); $(_unfold[1]).removeClass('open'); _unfold = null; }
   }
   function settingsView(root) {
      var views = window.Ember && Ember.View && Ember.View.views;
      for (var n = root; n && views; n = n.parentNode) {
         if (n.id && views[n.id] && typeof views[n.id]._updateControlsTabPage === 'function') { return views[n.id]; }
      }
      return null;
   }

   // AOC's own fix list (advanced_settings.js): its field gets the words; it says how many match and stays closed, unless
   // the words are one fix's own number. An empty search puts it back as it was
   function aocList(q, words) {
      var M = window.AOCAdvancedSettings, block = document.getElementById('aocAdvancedBlock');
      if (!M || !block) { return 0; }
      var n = 0;
      if (words.length && typeof M.countMatches === 'function') {
         // the part's own count: each fix matched with its group's name, as the part shows it
         try { n = M.countMatches(q); } catch (e) { n = 0; }
      } else if (words.length && typeof M.matches === 'function') {
         var list = (M.catalog && M.catalog.entries) || [];
         for (var i = 0; i < list.length; i++) { try { if (M.matches(list[i], '', q)) { n++; } } catch (e1) {} }
      }
      var field = block.querySelector('input[type="text"]');
      if (field && field.value !== q) {
         field.value = q;
         try { field.dispatchEvent(new Event('input')); } catch (e2) { if (field.oninput) { field.oninput(); } }
      }
      var head = block.querySelector('.aocAdvHead');
      var body = head && head.nextSibling;
      var open = !!(body && body.style.display !== 'none');
      if (words.length) {
         if (_aocWas === null) { _aocWas = open; }
         var id = n > 0 && typeof M.isFixId === 'function' && M.isFixId(q);
         if (head && id && !open) { head.click(); _byId = true; }
         else if (!id && _byId) { if (head && open) { head.click(); } _byId = false; }
      } else {
         if (_aocWas !== null && _aocWas !== open && head) { head.click(); }
         _aocWas = null;
         _byId = false;
      }
      return n;
   }

   api.apply = function (q, recheck) {
      var root = document.getElementById('settings');
      if (!root) { return; }
      putBack();
      var words = api.words(q);
      api.query = q;
      _pendingKeys = false;
      var aocHits = aocList(q, words);
      if (!words.length) {
         if (_prevTab && document.body.contains(_prevTab)) { $(_prevTab).click(); }
         _prevTab = null;
         return;
      }
      if (!recheck) {
         if (api.cell_active) { api.counters.cell++; } else { api.counters.searches++; }
      }
      // the key bindings are built only when the Controls tab is first opened (V-166 makes that lazy too)
      var keys = document.getElementById('keyBindings');
      if (keys && !keys.querySelector('.bindingEntry')) {
         var v = settingsView(root);
         // Absence of rows does NOT mean unbuilt. Stock and ACE wait on
         // getPrettyKeyComboNames; the builder also binds click handlers.
         if (v && typeof v._aocEnsureControls === 'function') {
            try { v._aocEnsureControls(); } catch (e) { api.counters.faults++; }
         }
         _pendingKeys = !keys.querySelector('.bindingEntry');
      }
      var first = null, activeHas = false;
      $(root).find('#tabs .tab').each(function () {
         var tab = this, page = document.getElementById(tab.getAttribute('tabPage'));
         if (!page) { return; }
         var n = 0;
         var acc = page.querySelector('#modSettingsAccordion');
         var part = document.getElementById('aocAdvancedBlock');
         var fold = page.querySelector('#aocGfxTrouble');
         if (fold && $(fold).hasClass('aocGfxGone')) {
            _unfold = [fold, fold.previousElementSibling];
            $(fold).removeClass('aocGfxGone');
            $(_unfold[1]).addClass('open');
         }
         var rows = page.querySelectorAll(ROWS);
         for (var i = 0; i < rows.length; i++) {
            var row = rows[i];
            if (part && part.contains(row)) { continue; }   // AOC's list filters itself
            if (!shownBefore(row, page)) { continue; }
            if (api.matches(api.rowText(row), words)) { n++; } else { hide(row); }
         }
         // AOC's boxes of rows, on Graphics and in its part of Gameplay (setting_groups.js), most under a heading (the top
         // one on Graphics has none). A box with no row left is hidden with its heading, so no empty frame stays; a
         // heading that matches keeps its whole box
         var boxes = page.querySelectorAll('#aocGfx .aocGfxBox, #modSettingsAccordion .aocSetBox');
         for (var gi = 0; gi < boxes.length; gi++) {
            var gbox = boxes[gi], head = gbox.previousElementSibling;
            if (!(head && head.tagName === 'H3' && /(^| )(aocGfxGroup|aocSetGroup)( |$)/.test(head.className))) { head = null; }
            if (!shownBefore(gbox, page)) { continue; }
            if (head && api.matches(head.textContent, words)) {
               for (var y = _hidden.length - 1; y >= 0; y--) {
                  if (gbox.contains(_hidden[y][0])) { _hidden[y][0].style.display = _hidden[y][1]; n++; _hidden.splice(y, 1); }
               }
               continue;
            }
            var left = 0, grows = gbox.querySelectorAll('.aocGfxRow, .setting');
            for (var gr = 0; gr < grows.length; gr++) { if (grows[gr].style.display !== 'none' && shownBefore(grows[gr], page)) { left++; } }
            if (!left) { if (head) { hide(head); } hide(gbox); }
         }
         if (acc) {
            // the line that points to Graphics is no match, and neither is a fix list without one
            hide(acc.querySelector('.aocGfxPointer'));
            if (!aocHits) { hide(part); }
            var heads = acc.querySelectorAll('h3.modHeader'), open = -1;
            for (var h = 0; h < heads.length; h++) {
               var sec = heads[h].nextElementSibling;
               if (!sec) { continue; }
               var titleHit = api.matches(heads[h].textContent, words);
               var visible = 0, secRows = sec.querySelectorAll('.setting');
               for (var r = 0; r < secRows.length; r++) { if (secRows[r].style.display !== 'none' && shownBefore(secRows[r], page)) { visible++; } }
               var aocHere = sec.querySelector('#aocAdvancedBlock') && aocHits > 0;
               if (titleHit) {
                  // a mod whose title matches keeps all its rows
                  for (var x = _hidden.length - 1; x >= 0; x--) {
                     if (sec.contains(_hidden[x][0])) { if ($(_hidden[x][0]).hasClass('setting')) { n++; } _hidden[x][0].style.display = _hidden[x][1]; _hidden.splice(x, 1); }
                  }
               }
               if (!titleHit && !visible && !aocHere) { hide(heads[h]); hide(sec); }
               else if (window.getComputedStyle(sec).display === 'none') {
                  // every section with a match is shown open, not only the accordion's one active panel (a second
                  // section with matches showed as an empty heading, 2026-12-03); the accordion's own state is not touched
                  _opened.push([sec, sec.style.display]);
                  sec.style.display = 'block';
               }
            }
         }
         if (page.querySelector('#aocAdvancedBlock')) { n += aocHits; }
         // The count is a small badge on the tab, out of the flow, and a tab without a match is dimmed. No text is added
         // to the label: that made the tab row wider than the window, and the pages, which follow that row's width, ran
         // out of the window together with their scrollbar (Alviun 2026-12-03).
         var rec = [tab, null, tab.style.opacity, tab.style.position];
         if (n > 0) {
            var badge = document.createElement('span');
            badge.className = 'aocTabCount';
            badge.textContent = String(n);
            badge.style.cssText = 'position: absolute; top: -9px; right: -5px; min-width: 20px; height: 20px; line-height: 18px; ' +
               'padding: 0 4px; box-sizing: border-box; border-radius: 10px; background: #ffd800; color: #1c1a17; ' +
               'border: 1px solid #111; font-size: 12px; font-weight: bold; text-align: center; text-shadow: none; ' +
               'letter-spacing: normal; pointer-events: none; z-index: 3;';
            if (window.getComputedStyle(tab).position === 'static') { tab.style.position = 'relative'; }
            tab.appendChild(badge);
            rec[1] = badge;
         } else {
            tab.style.opacity = '0.45';
         }
         _tabs.push(rec);
         if (n > 0 && !first) { first = tab; }
         if ($(tab).hasClass('active') && n > 0) { activeHas = true; }
      });
      if (!activeHas && first) {
         if (!_prevTab) { _prevTab = $(root).find('#tabs .tab.active')[0] || null; }
         $(first).click();
      }
      if (!recheck) { $(root).find('.tabPage').scrollTop(0); }
      if (api.counters.delivered === 0 && !api.cell_active) {
         api.counters.delivered = 1;
         jslog('[aoc] V1515 DELIVERED #1 the Settings search filtered every tab');
      }
   };

   function build(root) {
      var win = root.querySelector('.window') || root;
      var title = win.querySelector('.title');
      var field = document.createElement('input');
      field.type = 'text';
      field.id = FIELD_ID;
      field.placeholder = 'Search settings...';
      // in the title bar, right of the title and out of the flow: the settings window has a fixed height (845px), so a
      // row of its own pushed the tabs over OK and Cancel (Alviun 2026-12-03, at 3840x2160)
      // its own look: inside the title it would take the title's font, colour and outline and show no box
      var bodyFont = '';
      try { bodyFont = window.getComputedStyle(win.querySelector('label') || win).fontFamily || ''; } catch (e0) {}
      field.style.cssText = 'position: absolute; right: 14px; top: 50%; transform: translateY(-50%); width: 46%; height: 70%; ' +
         'box-sizing: border-box; margin: 0; z-index: 2; padding: 0 8px; background: #2b2623; border: 2px solid #111; ' +
         'color: #ece3d0; font-size: 14px; font-weight: normal; text-shadow: none; letter-spacing: normal;' +
         (bodyFont ? ' font-family: ' + bodyFont + ';' : '');
      field.oninput = function () {
         var q = field.value || '';
         clearTimeout(_timer);
         _timer = setTimeout(function () {
            if (document.getElementById(FIELD_ID) !== field || field.value !== q) { return; }
            try { api.apply(q); } catch (e) { api.counters.faults++; }
         }, 150);
      };
      // typing must not reach the game's hotkeys
      field.onkeydown = function (e) { if (e && e.stopPropagation) { e.stopPropagation(); } };
      field.onkeyup = function (e) { if (e && e.stopPropagation) { e.stopPropagation(); } };
      if (title) {
         // the title holds the field; a static title becomes the field's containing block (no offset, so it does not move)
         if (window.getComputedStyle(title).position === 'static') { title.style.position = 'relative'; }
         title.appendChild(field);
      } else {
         field.style.position = 'relative'; field.style.transform = ''; field.style.top = ''; field.style.right = '';
         field.style.display = 'block'; field.style.height = ''; field.style.margin = '4px auto 8px auto';
         win.insertBefore(field, win.firstChild);
      }
      api.query = '';
      _pendingKeys = false;
      _prevTab = null; _aocWas = null; _byId = false; _unfold = null; _hidden = []; _opened = []; _tabs = [];
   }

   function poll() {
      try {
         var root = document.getElementById('settings');
         if (!root || root.offsetWidth === 0) { return; }
         var field = root.querySelector('#' + FIELD_ID);
         if (!field) { build(root); }
         else if (_pendingKeys && api.query && field.value === api.query &&
                  root.querySelector('#keyBindings .bindingEntry')) {
            api.apply(api.query, true);
         }
      } catch (e) {
         api.counters.faults++;
         if (api.counters.faults <= 3) { jslog(TAG + ' FAULT ' + errText(e)); }
      }
   }

   function skip(reason) { jslog(TAG + ' SKIPPED (' + reason + ')'); }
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
         query('mods.aoc.v1515_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1515_fix=false'); return; }
            api.on = true;
            setInterval(poll, 500);
            jslog(TAG + ' INSTALLED (a search field at the top of Settings filters every tab, every mod section and AOC\'s fixes)');
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 79b305f6 */
