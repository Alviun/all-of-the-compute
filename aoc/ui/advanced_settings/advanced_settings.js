(window._aocUiEntries = window._aocUiEntries || []).push('advanced_settings');
// AOC Advanced Settings (kill switch mods.aoc.advanced_settings_ui=false). At the end of AOC's own section in Settings >
// Gameplay (ACE's per-mod accordion, on the title screen and in a game) a collapsible "Single AOC fixes" part lists every
// AOC fix (catalog.json, generated from the AOC canon; on by default unless an entry says "default": false, such as
// V-1003 AOC shadows in 0.96.4) in collapsible groups, each fix a checkbox
// like the other settings (input + label, the game's stylesheet draws the box through the label; the description is the
// label's tooltip). Like the other settings, changes are saved by the window's OK button (each changed fix's own
// mods.aoc.<key> switch through radiant:set_config, the call ACE's mods page uses) and dropped by Cancel or closing.
// Fixes install when a game loads, so a change applies the next time a game is started or loaded.
// Each fix also shows whether it is active right now (kill switch mods.aoc.fix_status=false): the install rows recorded by
// lib/fix_status.lua (server and client, through aoc:get_fix_status[_client]) and by fix_status_tap.js (UI fixes). A
// ticked fix that did not install gets a short reason next to its name and the logged reason in its tooltip; server rows
// exist only while a game is loaded.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH advanced_settings';
   var CATALOG_URL = '/aoc/ui/advanced_settings/catalog.json';
   var BLOCK_ID = 'aocAdvancedBlock';
   // ACE's element ids for AOC's own settings (settings.js:1242 'opt__' + mod + '__' + name): any one marks AOC's section
   var ANCHORS = ['opt__aoc__ui_loading_music', 'opt__aoc__ui_digital_clock', 'opt__aoc__quiet_flies'];
   var M = {};   // model and helpers, exposed for the offline test
   window.AOCAdvancedSettings = M;

   M.catalog = null;
   M.values = {};      // key -> saved value: true (on) / false (off)
   M.pending = {};     // key -> value chosen in this settings window, written on OK
   M.writes = 0;
   M.extras = [];      // other parts of AOC's section (seasonal events): build(sec), remove(), apply()
   M.cfg = {};         // the mods.aoc subtree read with the values
   M.status = {};      // key -> { s: 'I' (installed) | 'S' (skipped), r: logged reason, side }
   M.statusSeen = { server: false, client: false, ui: false };

   function log(msg) { try { console.log(TAG + ' ' + msg); } catch (e) {} }

   function extras(fn, arg) {
      for (var i = 0; i < M.extras.length; i++) {
         try { if (typeof M.extras[i][fn] === 'function') { M.extras[i][fn](arg); } } catch (e) { log('FAULT extra ' + fn + ': ' + e); }
      }
   }

   // the mods.aoc subtree from a radiant:get_config reply, or {} when unreadable
   M.subtree = function (reply) {
      if (!reply || typeof reply !== 'object') { return {}; }
      var t = reply['mods.aoc'];
      if (t && typeof t === 'object') { return t; }
      return {};
   };

   // the player's saved true/false, else the catalog default (on unless the entry says "default": false)
   M.readValues = function (catalog, cfg) {
      var out = {};
      var list = (catalog && catalog.entries) || [];
      for (var i = 0; i < list.length; i++) {
         var k = list[i].key;
         out[k] = cfg[k] === true ? true : (cfg[k] === false ? false : (list[i]['default'] !== false));
      }
      return out;
   };

   M.isOn = function (key) { return M.pending.hasOwnProperty(key) ? M.pending[key] : M.values[key] !== false; };

   M.countOn = function () {
      var n = 0;
      var list = (M.catalog && M.catalog.entries) || [];
      for (var i = 0; i < list.length; i++) { if (M.isOn(list[i].key)) { n++; } }
      return n;
   };

   // a choice in the window: kept until OK, forgotten when it equals the saved value
   M.choose = function (key, on) {
      on = on === true;
      if ((M.values[key] !== false) === on) { delete M.pending[key]; } else { M.pending[key] = on; }
   };

   M.setValue = function (key, on) {
      on = on === true;
      M.values[key] = on;
      M.cfg[key] = on;
      M.writes++;
      radiant.call('radiant:set_config', 'mods.aoc.' + key, on);
   };

   // A switch that another box in the same Settings window also sets (G-1331): the Graphics tab's "AOC shadows" box
   // writes mods.aoc.v1003_fix in the stock applyConfig, after this part's OK capture. Both show the latest choice made
   // in either, and on OK the other box holds this part's value, so both write the same one.
   M.MIRRORS = { v1003_fix: 'aocShadowsCheckbox' };
   M.mirror = function (key) {
      var id = M.MIRRORS[key];
      var other = id && document.getElementById(id);
      if (!other) { return; }
      var on = M.isOn(key);
      if (other.checked === on) { return; }
      other.checked = on;
      // its own change handler fits the shadow slider to the mode (and calls chooseFrom with the same value)
      try { if (typeof $ === 'function') { $(other).trigger('change'); } } catch (e) {}
   };
   // a choice made in that other box: this part's row follows it
   M.chooseFrom = function (key, on) {
      on = on === true;
      if (M.isOn(key) === on) { return; }
      M.choose(key, on);
      var box = document.getElementById('aocAdv__' + key);
      if (box) { box.checked = M.isOn(key); }
      try { refreshCount(); } catch (e) {}
   };

   // OK: every changed fix is written once; a mirrored box takes the same value first
   M.apply = function () {
      var n = 0, k;
      for (k in M.pending) {
         if (M.pending.hasOwnProperty(k)) {
            var id = M.MIRRORS[k];
            var other = id && document.getElementById(id);
            if (other) { other.checked = M.pending[k] === true; }
            M.setValue(k, M.pending[k]);
            n++;
         }
      }
      M.pending = {};
      return n;
   };

   // ---- whether each fix is active in this game -------------------------------------------------------------------

   // one status reply ({ on: '1', rows: { key: { s, r } } }) into M.status; true when it was a usable reply
   M.mergeStatus = function (reply, side) {
      if (!reply || typeof reply !== 'object' || reply.on !== '1' || !reply.rows || typeof reply.rows !== 'object') {
         return false;
      }
      var k, row;
      for (k in reply.rows) {
         if (reply.rows.hasOwnProperty(k)) {
            row = reply.rows[k];
            if (row && (row.s === 'I' || row.s === 'S')) { M.status[k] = { s: row.s, r: String(row.r || ''), side: side }; }
         }
      }
      M.statusSeen[side] = true;
      return true;
   };

   // the kind of reason a module logged with SKIPPED
   M.reasonKind = function (r) {
      var s = String(r || '');
      if (/modstack-guard/i.test(s)) { return 'mods'; }
      if (/patches[ _]disabled|patches_enabled/i.test(s)) { return 'all'; }
      if (/kill switch|gate off|disabled via config|config off/i.test(s)) { return 'you'; }
      if (/default off/i.test(s)) { return 'default'; }
      if (/ace not present|ace absent|needs ace|without ace/i.test(s)) { return 'ace'; }
      if (/multiplayer/i.test(s)) { return 'mp'; }
      if (/^err=|fault|foreign|drift|moved|wrapped|pinned|version_lock|shape|hash|mismatch|not the/i.test(s)) { return 'code'; }
      return 'other';
   };

   // the mods a modstack guard named, shortened for the row
   function guardMods(r) {
      var m = /by design:\s*(?:unknown content mod in the stack:\s*)?([^)]*)/i.exec(String(r || ''));
      var list = m ? m[1].replace(/\s+$/, '') : '';
      return list.length > 60 ? list.substring(0, 57) + '...' : list;
   }

   var REASON_TEXT = {
      mods: function (r) { var l = guardMods(r); return 'not active: blocked by another mod' + (l ? ' (' + l + ')' : ''); },
      all: function () { return 'not active: all AOC fixes are off'; },
      'default': function () { return 'not active: off by default'; },
      ace: function () { return 'not active: needs ACE'; },
      mp: function () { return 'not active in multiplayer'; },
      code: function () { return 'not active: the game code here is not what AOC expects (another mod or a different ACE version)'; },
      other: function () { return 'not active in this game'; }
   };

   // null when there is nothing to say; otherwise { kind: 'inactive' | 'pending', text, detail }
   M.statusOf = function (entry) {
      var st = M.status[entry.key];
      if (!st) { return null; }
      var saved = M.values[entry.key] !== false;
      if (st.s === 'I') {
         return saved ? null : { kind: 'pending', text: 'still active until the next load', detail: '' };
      }
      var kind = M.reasonKind(st.r);
      // a default-off fix the player switched on explicitly installs at the next load, like a kill switch put back
      if (kind === 'you' || (kind === 'default' && M.cfg[entry.key] === true)) {
         return saved ? { kind: 'pending', text: 'turns on at the next load', detail: st.r } : null;
      }
      if (!saved) { return null; }
      return { kind: 'inactive', text: REASON_TEXT[kind](st.r), detail: st.r };
   };

   M.countInactive = function () {
      var n = 0;
      var list = (M.catalog && M.catalog.entries) || [];
      for (var i = 0; i < list.length; i++) {
         var st = M.statusOf(list[i]);
         if (st && st.kind === 'inactive') { n++; }
      }
      return n;
   };

   // the line under the part's description
   M.noteText = function (inactive) {
      if (M.cfg.fix_status === false) { return ''; }
      var n = typeof inactive === 'number' ? inactive : M.countInactive();
      if (n > 0) {
         return n + (n === 1 ? ' ticked fix is' : ' ticked fixes are') + ' not active in this game. Hover one to see why.';
      }
      if (!M.statusSeen.server) { return 'Whether each fix is active shows here while a game is loaded.'; }
      return '';
   };

   // reads the rows of the UI tap now and asks both VMs; onChange runs after each usable reply
   M.loadStatus = function (onChange) {
      M.status = {};
      M.statusSeen = { server: false, client: false, ui: false };
      if (M.cfg.fix_status === false) { return; }
      var js = window.AOCFixStatusJs;
      if (js && js.on === true) { M.mergeStatus({ on: '1', rows: js.rows }, 'ui'); }
      function take(side) {
         return function (o) { if (M.mergeStatus(o, side)) { onChange(); } };
      }
      try { radiant.call('aoc:get_fix_status').done(take('server')); } catch (e) {}
      try { radiant.call('aoc:get_fix_status_client').done(take('client')); } catch (e2) {}
   };

   // The settings search's own rule (V-1515): the query is split into words, and a fix matches when every word is found
   // in its name, description, ID, key, group name or status. Until the G-1471 review the whole query had to occur as
   // one piece, so "pathfinding movement" found 0 fixes here and 29 by the search's rule.
   M.words = function (query) {
      var w = String(query || '').toLowerCase().split(/\s+/), out = [];
      for (var i = 0; i < w.length; i++) { if (w[i]) { out.push(w[i]); } }
      return out;
   };
   M.matchCalls = 0;
   M.matchesWords = function (entry, groupName, words) {
      if (!words.length) { return true; }
      M.matchCalls++;
      var st = M.statusOf(entry);
      var hay = [entry.name, entry.desc, entry.id, entry.key, groupName, st ? st.text : ''].join(' ').toLowerCase();
      for (var i = 0; i < words.length; i++) { if (hay.indexOf(words[i]) < 0) { return false; } }
      return true;
   };
   M.matches = function (entry, groupName, query) { return M.matchesWords(entry, groupName, M.words(query)); };

   // The fixes a query shows, by group, each entry matched with its own group's name: one pass shared by the count
   // (V-1515's search asks it) and the drawing that follows it in the same turn (the search then fills the part's
   // field), kept only until the turn ends, so a later status or value change is always matched anew.
   var _memo = null;
   M.matchSet = function (query) {
      var cat = M.catalog;
      if (_memo && _memo.q === query && _memo.cat === cat) { return _memo; }
      var gs = (cat && cat.groups) || [], list = (cat && cat.entries) || [];
      var words = M.words(query), names = {}, groups = {}, n = 0;
      for (var g = 0; g < gs.length; g++) { names[gs[g].key] = gs[g].name; }
      for (var i = 0; i < list.length; i++) {
         var e = list[i];
         if (names.hasOwnProperty(e.group) && M.matchesWords(e, names[e.group], words)) {
            (groups[e.group] = groups[e.group] || []).push(e);
            n++;
         }
      }
      var set = { q: query, cat: cat, groups: groups, n: n };
      if (typeof setTimeout === 'function') {
         _memo = set;
         setTimeout(function () { _memo = null; }, 0);
      }
      return set;
   };

   // the number of fixes the part shows for a query, as renderGroups shows them
   M.countMatches = function (query) { return M.matchSet(query).n; };

   M.entryName = function (key) {
      var list = (M.catalog && M.catalog.entries) || [];
      for (var i = 0; i < list.length; i++) { if (list[i].key === key) { return list[i].name; } }
      return key;
   };

   // ---- the part inside AOC's section ---------------------------------------------------------------------------

   function el(tag, css, text) {
      var e = document.createElement(tag);
      if (css) { e.style.cssText = css; }
      if (text !== undefined && text !== null) { e.textContent = text; }
      return e;
   }

   // the labels this part gave a tooltip; torn down before the rows are drawn again or the part is removed, so the
   // plugin's and jQuery's data for a removed row do not stay behind (G-1331)
   var _tips = [];
   function tooltip(label, title, text) {
      try {
         var $l = $(label);
         if (typeof $l.tooltipster === 'function' && App.tooltipHelper && App.tooltipHelper.createTooltip) {
            $l.tooltipster({ content: $(App.tooltipHelper.createTooltip(title, text, '')) });
            _tips.push(label);
            return;
         }
      } catch (e) {}
      label.title = text;
   }
   function dropTips() {
      var tips = _tips;
      _tips = [];
      for (var i = 0; i < tips.length; i++) {
         try { $(tips[i]).tooltipster('destroy'); } catch (e) {}
         try { if ($.cleanData) { $.cleanData([tips[i]]); } } catch (e2) {}
      }
      M.tipsDropped = (M.tipsDropped || 0) + tips.length;
   }
   M.tipsLive = function () { return _tips.length; };
   M.V1361 = 1;   // this file releases the part when its window went first (read by tools/cells/uilife.ps1)

   var _state = { open: false, groups: {}, query: '' };
   var _count = null, _groupsEl = null, _note = null;

   function refreshCount() {
      var off = (_count || _note) ? M.countInactive() : 0;   // V-1446: counted once for the header and the note
      if (_count) {
         var total = (M.catalog && M.catalog.entries || []).length;
         _count.textContent = M.countOn() + ' of ' + total + ' on' + (off ? ' · ' + off + ' not active' : '');
      }
      if (_note) {
         var t = M.noteText(off);
         _note.textContent = t;
         _note.style.display = t ? '' : 'none';
      }
   }

   function row(entry) {
      var r = el('div', 'margin-left: 18px;');
      r.className = 'setting';
      var box = el('input');
      box.type = 'checkbox';
      box.id = 'aocAdv__' + entry.key;
      box.checked = M.isOn(entry.key);
      box.onchange = function () { M.choose(entry.key, box.checked === true); M.mirror(entry.key); refreshCount(); };
      r.appendChild(box);
      var label = el('label', null, entry.name + (entry.id ? '  (' + entry.id + ')' : ''));
      label.htmlFor = box.id;
      var desc = entry.desc + (entry.needs ? ' Needs "' + M.entryName(entry.needs) + '" to be on.' : '');
      var st = M.statusOf(entry);
      if (st) { desc += ' This game: ' + st.text + '.' + (st.detail ? ' Details: ' + st.detail : ''); }
      tooltip(label, entry.name, desc);
      r.appendChild(label);
      if (st) {
         var tag = el('span', 'margin-left: 8px; font-size: 90%; color: ' + (st.kind === 'inactive' ? '#e8a33d' : '#9fb4c8') + ';',
            st.text);
         tag.className = 'aocAdvStatus';
         r.appendChild(tag);
      }
      return r;
   }

   // V-1446: the groups are drawn only while the part is open. Closed (as it starts), building them scanned all ~800
   // entries once per group, also again at every status reply, for rows nobody could see; the header's count stays live
   // through refreshCount, and opening the part draws them from the state of that moment.
   M.groupRenders = 0;
   M.groupsDeferred = 0;
   function renderGroups() {
      if (!_groupsEl) { return; }
      if (!_state.open) { M.groupsDeferred++; return; }
      M.groupRenders++;
      dropTips();
      while (_groupsEl.firstChild) { _groupsEl.removeChild(_groupsEl.firstChild); }
      var gs = (M.catalog && M.catalog.groups) || [];
      var set = M.matchSet(_state.query);
      var shown = 0;
      for (var g = 0; g < gs.length; g++) {
         var group = gs[g];
         var rows = set.groups[group.key] || [];
         if (!rows.length) { continue; }
         shown += rows.length;
         var open = _state.query ? true : _state.groups[group.key] === true;
         var head = el('div', 'cursor: pointer; padding: 4px 0 2px 6px; font-weight: bold;',
            (open ? '\u25be ' : '\u25b8 ') + group.name + ' (' + rows.length + ')');
         head.className = 'aocAdvGroup';
         head.onclick = (function (k) {
            return function () { _state.groups[k] = !(_state.groups[k] === true); renderGroups(); };
         })(group.key);
         _groupsEl.appendChild(head);
         if (open) {
            for (var j = 0; j < rows.length; j++) { _groupsEl.appendChild(row(rows[j])); }
         }
      }
      if (!shown) { _groupsEl.appendChild(el('div', 'padding: 6px 0 6px 6px;', 'No fix matches "' + _state.query + '".')); }
   }

   M.build = function (sec) {
      var block = el('div', 'margin-top: 6px;');
      block.id = BLOCK_ID;
      var head = el('div', 'cursor: pointer; padding: 6px 0; font-weight: bold;');
      head.className = 'aocAdvHead';
      var arrow = el('span', null, _state.open ? '\u25be ' : '\u25b8 ');
      head.appendChild(arrow);
      head.appendChild(el('span', null, 'Single AOC fixes  '));
      _count = el('span', 'font-weight: normal;');
      head.appendChild(_count);
      block.appendChild(head);
      var body = el('div', _state.open ? '' : 'display: none;');
      body.appendChild(el('div', 'padding: 0 0 6px 6px; line-height: 1.35;',
         'Every AOC fix, grouped. Untick one to turn it off; the game then behaves as it does without that fix. ' +
         'OK saves the change, and it applies the next time you start or load a game. Hover a fix to see what it does.'));
      _note = el('div', 'padding: 0 0 6px 6px; line-height: 1.35; color: #e8a33d;');
      _note.className = 'aocAdvNote';
      body.appendChild(_note);
      var search = el('input', 'margin: 0 0 6px 6px; width: 60%;');
      search.type = 'text';
      search.placeholder = 'Search fixes...';
      search.value = _state.query;
      search.oninput = function () { _state.query = search.value || ''; renderGroups(); };
      body.appendChild(search);
      _groupsEl = el('div');
      body.appendChild(_groupsEl);
      block.appendChild(body);
      head.onclick = function () {
         _state.open = !_state.open;
         arrow.textContent = _state.open ? '\u25be ' : '\u25b8 ';
         body.style.display = _state.open ? '' : 'none';
         if (_state.open) { renderGroups(); }
      };
      // ACE gives a section with a dropdown a fixed height for the list's popup: keep it as a minimum, let the part grow
      var h = parseInt(sec.style && sec.style.height, 10);
      if (h > 0) { sec.style.minHeight = h + 'px'; sec.style.height = ''; }
      sec.appendChild(block);
      renderGroups();
      refreshCount();
      extras('build', sec);
      return block;
   };

   // AOC's section of ACE's gameplay accordion (the .modSettings div holding one of AOC's own setting elements), or null
   M.findSection = function () {
      for (var i = 0; i < ANCHORS.length; i++) {
         var n = document.getElementById(ANCHORS[i]);
         while (n) {
            if (n.className && (' ' + n.className + ' ').indexOf(' modSettings ') >= 0) { return n; }
            n = n.parentNode;
         }
      }
      return null;
   };

   function settingsVisible() {
      var s = document.getElementById('settings');
      return !!(s && s.offsetWidth > 0);
   }

   function removeBlock() {
      dropTips();
      var b = document.getElementById(BLOCK_ID);
      if (b && b.parentNode) { b.parentNode.removeChild(b); }
      _count = null;
      _groupsEl = null;
      _note = null;
      extras('remove');
   }

   var _loading = false;
   M._gen = 0;   // a new value at every discard: a read started for an older window builds nothing
   // V-1426: the unsaved choices of both parts go when the settings window is really hidden or torn down (the window's
   // own hide and willDestroyElement, below). The 500 ms check alone missed a window closed and opened again in
   // between, and the next OK wrote what had been cancelled. OK's capture click has saved its choices before the
   // window hides; a Cancel the window refuses (its unsaved-changes prompt) hides nothing and drops nothing.
   M.discard = function () {
      M._gen++;
      if (document.getElementById(BLOCK_ID) || _tips.length || _groupsEl) { removeBlock(); }
      M.pending = {};
      var S = window.AOCSeasonalEvents;
      if (S && typeof S === 'object') { S.pending = {}; }
   };
   // the window's own hide and teardown call M.discard first; once, on the class (applied to the shared prototype, so
   // a window the game created hidden before this script ran gets it too)
   M.hookView = function () {
      var W = window.App && App.SettingsView;
      if (!W || typeof W.reopen !== 'function') { return false; }
      if (W._aocV1426) { return true; }
      W._aocV1426 = true;
      W.reopen({
         hide: function () {
            try { M.discard(); } catch (e) { log('FAULT discard on hide: ' + e); }
            return this._super.apply(this, arguments);
         },
         willDestroyElement: function () {
            try { M.discard(); } catch (e) { log('FAULT discard on teardown: ' + e); }
            return this._super.apply(this, arguments);
         }
      });
      try { if (typeof W.proto === 'function') { W.proto(); } } catch (e2) {}
      return true;
   };
   // one part per open settings window, built from the saved values; a closed window drops unsaved choices
   M.ensure = function () {
      var block = document.getElementById(BLOCK_ID);
      if (!settingsVisible()) {
         // V-1361: the settings window may be removed with the part still inside it; the lookup by id then finds
         // nothing, but the part's tooltips and element references are still held and are released the same way
         if (block || _tips.length || _groupsEl) { removeBlock(); M.pending = {}; }
         return false;
      }
      if (block || _loading) { return false; }
      var sec = M.findSection();
      if (!sec) { return false; }
      _loading = true;
      var gen = M._gen;
      M.load(function (ok) {
         _loading = false;
         if (gen !== M._gen) { return; }   // the window this read was for has gone
         if (ok && settingsVisible() && !document.getElementById(BLOCK_ID)) {
            var s = M.findSection();
            if (s) {
               M.pending = {};
               M.build(s);
               M.loadStatus(function () {
                  if (document.getElementById(BLOCK_ID)) { renderGroups(); refreshCount(); }
               });
            }
         }
      });
      return true;
   };

   // reads the catalog (once) and the player's current values
   M.load = function (cb) {
      function values() {
         radiant.call('radiant:get_config', 'mods.aoc')
            .done(function (o) { M.cfg = M.subtree(o); M.values = M.readValues(M.catalog, M.cfg); cb(true); })
            .fail(function () { log('FAULT config read failed'); cb(false); });
      }
      if (M.catalog) { values(); return; }
      $.getJSON(CATALOG_URL)
         .done(function (cat) { M.catalog = cat; values(); })
         .fail(function () { log('FAULT catalog not loadable'); cb(false); });
   };

   // OK in the settings window saves the choices; capture phase, before the window's own handler hides it
   M.onClickCapture = function (ev) {
      var t = ev && ev.target;
      if (t && t.id === 'applyButton' && document.getElementById(BLOCK_ID)) {
         var n = M.apply();
         if (n) { log('saved ' + n + ' fix switch(es)'); }
         extras('apply');
      }
   };

   function start() {
      try { document.addEventListener('click', M.onClickCapture, true); } catch (e) {}
      var timer = setInterval(function () {
         try {
            if (!M._hooked) { M._hooked = M.hookView(); }
            M.ensure();
         } catch (e) {
            clearInterval(timer);
            log('FAULT settings part: ' + e);
         }
      }, 500);
      log('INSTALLED (Settings > Gameplay, AOC section: Single AOC fixes)');
   }
   M._start = start;

   $(document).ready(function () {
      radiant.call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var cfg = M.subtree(o);
            if (cfg.patches_enabled === false) { log('SKIPPED (patches_enabled=false)'); return; }
            if (cfg.advanced_settings_ui === false) { log('SKIPPED (kill switch mods.aoc.advanced_settings_ui=false)'); return; }
            start();
         })
         .fail(function () { log('SKIPPED (configuration request failed)'); });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 06416122 */
