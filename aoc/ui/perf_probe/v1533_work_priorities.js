(window._aocUiEntries = window._aocUiEntries || []).push('v1533_work_priorities');
// V-1533 work priorities, the Citizens list (gate mods.aoc.v1533_fix, default on, kill switch mods.aoc.v1533_fix=false;
// client page; the ranks live on the server, patches/v1533_workrank.lua). A "Priorities" button in the list's bottom bar
// switches the work-order boxes between the game's ticks and numbers 1-5 (1 first, 3 = the game's own order, equal
// numbers = the game decides). Each ticked box shows the hearthling's number on the game's own box: a dimmed number
// follows the town, a bright one is the hearthling's own. The town's numbers sit as badges on the column icons. A box the
// job cannot do stays as the game draws it. Left-click raises, right-click lowers, and both go round (past 1 to 5, past 5
// to 1; Alviun 2026-12-08: "hela vägen runt"); ctrl-click unticks the box through the game's own checkbox, shift-click
// follows the town again; an unticked box ticks as before.
//
// No Ember class is reopened (several AOC fixes check the Citizens classes' own layers): the layer attaches to the list
// through App.stonehearthClient.showCitizenManager, which the start menu and the hotkey both call, and reads the ranks
// from the models the list already traces (population _sv.aoc_work_ranks, work order _sv.aoc_ranks). ES5.
(function () {
   var TAG = '[aoc] PATCH v1533_fix';
   var ORDERS = ['haul', 'mine', 'gather', 'build', 'job'];
   var NORMAL = 3, MIN = 1, MAX = 5;
   // past the highest to the lowest and back: the ranks go round
   function wrap(v) { return v > MAX ? MIN : (v < MIN ? MAX : v); }
   var counters = { install_state: 'none', attached: 0, renders: 0, clicks: 0, calls: 0, call_faults: 0, faults: 0,
                    off_skips: 0, off_cleans: 0, rank_writes: 0 };
   // lean (Codex G-1460): with the priorities hidden the cells are cleaned once and then not read. Shown, the list draws
   // as before (a read-compare before each write measured slower in game). false runs the form before (a lab A/B)
   var api = window._aocV1533 = { counters: counters, ORDERS: ORDERS, lean: true };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function skip(reason) {
      counters.install_state = 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
   }
   var WORD = { 1: 'Highest', 2: 'High', 3: 'Normal', 4: 'Low', 5: 'Lowest' };
   var ORDER_NAME = { haul: 'Haul', mine: 'Mine', gather: 'Gather', build: 'Build', job: 'Job' };
   var HOW = 'Left-click: higher priority. Right-click: lower. Both go round from 1 to 5. Ctrl-click: untick. Shift-click: follow the town again.';
   function rankOf(v) {
      v = parseInt(v, 10);
      return (v >= MIN && v <= MAX) ? v : null;
   }

   var OUTLINE = '-2px -2px 0 #000, 0 -2px 0 #000, 2px -2px 0 #000, -2px 0 0 #000, 2px 0 0 #000, -2px 2px 0 #000, 0 2px 0 #000, 2px 2px 0 #000';
   var OUTLINE_THIN = '-1px -1px 0 #000, 0 -1px 0 #000, 1px -1px 0 #000, -1px 0 0 #000, 1px 0 0 #000, -1px 1px 0 #000, 0 1px 0 #000, 1px 1px 0 #000';
   // In the Citizens list a ticked box is white with a black tick and an unticked one dark (the checkbox sprite carries the
   // tick in its white frames). With numbers on, a ticked box is drawn as the same white box with the number in the tick's
   // black (grey when it follows the town) and a tint by number (green first, white for 3, orange last), so white
   // still means on and dark off; unticked and locked boxes keep the game's own frames.
   // The game shows its page about 1.23x brighter than the CSS (rgb(143,120,70) is (176,148,88) on Alviun's screen,
   // 2026-12-06; the harness's PrintWindow captures read about 1.76x and are not the screen), so each colour is its
   // on-screen target divided by 1.23: 1 green (120,200,90), 2 light green (190,230,160), 4 orange (245,190,110),
   // 5 red-orange (235,120,80).
   var TINT = { 1: '#62a349', 2: '#9abb82', 3: '#ffffff', 4: '#c79a59', 5: '#bf6241' };
   var STYLE = [
      '#tasksWorkersList td.workOrderColumn label { position: relative; }',
      '#tasksWorkersList.aocPrio td.workOrderColumn input[type=checkbox]:checked + label { background-image: none; }',
      '#tasksWorkersList .aocRank { position: absolute; left: 2px; top: 2px; width: 24px; height: 24px; line-height: 27px;',
      '   border: 2px solid #1e1e1e; border-radius: 3px; background: #fff; text-align: center; font-family: groboldregular;',
      '   font-size: 18px; font-weight: normal; color: #141414 !important; text-shadow: none !important; pointer-events: none; }',
      '#tasksWorkersList td.workOrderColumn label:hover .aocRank { border-color: #c79a00; }',
      '#tasksWorkersList .aocRank.aocFollow { color: #5a5a5a !important; }',
      '#tasksWorkersList .workOrderTitle .statButton, #tasksWorkersList .workOrderTitle.aocBadgeHost { position: relative; }',
      '#tasksWorkersList .aocTownRank { display: none; position: absolute; right: -9px; bottom: -9px; width: 20px; height: 20px;',
      '   line-height: 23px; background: #fff; border: 2px solid #1e1e1e; border-radius: 3px; color: #141414 !important; text-shadow: none !important;',
      '   font-family: groboldregular; font-size: 15px; text-align: center; cursor: pointer; }',
      '#tasksWorkersList.aocPrio .aocTownRank { display: block; }',
      '#tasksWorkersList #aocPrioLegend { display: none; vertical-align: middle; margin: 0 18px 0 0; font-family: groboldregular;',
      '   font-size: 15px; color: #ffc000; text-shadow: ' + OUTLINE + '; white-space: nowrap; }',
      '#tasksWorkersList.aocPrio #aocPrioLegend { display: inline-block; }',
      '#tasksWorkersList #aocPrioLegend .aocKey { display: inline-block; position: relative; vertical-align: middle; width: 18px;',
      '   height: 18px; line-height: 21px; margin: 0 4px 0 12px; border: 2px solid #1e1e1e; border-radius: 3px; background: #fff;',
      '   color: #141414 !important; text-shadow: none !important; font-size: 14px; text-align: center; }',
      '#tasksWorkersList #aocPrioLegend .aocKeyWord { vertical-align: middle; }',
      // on: the game's own active button skin (gui.less button.gold, button.active: button_gold.png)
      '#tasksWorkersList #aocPrioToggle { vertical-align: middle; margin: 0 10px 0 0; }'
   ];
   for (var tr = 1; tr <= 5; tr++) {
      if (TINT[tr] && tr !== NORMAL) {
         STYLE.push('#tasksWorkersList .aocRank.aocR' + tr + ', #tasksWorkersList .aocTownRank.aocR' + tr
            + ', #tasksWorkersList #aocPrioLegend .aocKey.aocR' + tr + ' { background-color: ' + TINT[tr] + '; }');
      }
   }
   STYLE = STYLE.join('\n');
   function injectStyle() {
      if (document.getElementById('aocV1533Style')) { return; }
      var s = document.createElement('style');
      s.id = 'aocV1533Style';
      s.type = 'text/css';
      s.appendChild(document.createTextNode(STYLE));
      document.head.appendChild(s);
   }

   // ---- state: the traced models, with the player's own clicks shown until the model has them ------------------------
   var pendingTown = {};      // order -> { r: rank, t: time }
   var pendingOwn = {};       // citizenId -> order -> { r: rank or 0 (follow), t: time }
   var pendingView = null;    // { on, t }
   var PENDING_MS = 4000;
   function now() { return Date.now(); }

   function townRanks(view) {
      var m = view.get('model');
      var t = (m && m.aoc_work_ranks) || {};
      var out = {};
      for (var i = 0; i < ORDERS.length; i++) {
         var o = ORDERS[i];
         var p = pendingTown[o];
         var r = rankOf(t[o]) || NORMAL;
         if (p && now() - p.t < PENDING_MS) {
            if (p.r === r) { delete pendingTown[o]; } else { r = p.r; }
         } else if (p) { delete pendingTown[o]; }
         out[o] = r;
      }
      return out;
   }
   function viewOn(view) {
      var m = view.get('model');
      var on = !!(m && m.aoc_work_ranks_view === true);
      if (pendingView && now() - pendingView.t < PENDING_MS) {
         if (pendingView.on === on) { pendingView = null; } else { on = pendingView.on; }
      } else { pendingView = null; }
      return on;
   }
   function rowModel(rowEl) {
      try {
         var v = rowEl && rowEl.id && Ember.View.views[rowEl.id];
         return v && v.get ? v.get('model') : null;
      } catch (e) { return null; }
   }
   // a hearthling's own rank for an order: a number, or null (follows the town)
   function ownRank(model, citizenId, order) {
      var wo = model && model['stonehearth:work_order'];
      var t = (wo && wo.aoc_ranks) || {};
      var r = rankOf(t[order]);
      var p = pendingOwn[citizenId] && pendingOwn[citizenId][order];
      if (p && now() - p.t < PENDING_MS) {
         var want = p.r || null;
         if (want === r) { delete pendingOwn[citizenId][order]; } else { r = want; }
      } else if (p) { delete pendingOwn[citizenId][order]; }
      return r;
   }

   function call(name) {
      counters.calls++;
      var args = Array.prototype.slice.call(arguments);
      try {
         radiant.call.apply(radiant, args).fail(function () { counters.call_faults++; });
      } catch (e) { counters.call_faults++; }
   }
   function clickSound() {
      try { radiant.call('radiant:play_sound', { 'track': 'stonehearth:sounds:ui:action_click' }); } catch (e) {}
   }

   // ---- rendering ---------------------------------------------------------------------------------------------------
   // the generator runs at every hover; one that returns null shows nothing (the game's createDynamicTooltip shows a
   // tooltip only for content)
   function tooltip(el, fn) {
      if (el._aocV1533Tip || !(window.App && App.tooltipHelper && App.tooltipHelper.createDynamicTooltip)) { return; }
      el._aocV1533Tip = true;
      try {
         App.tooltipHelper.createDynamicTooltip($(el), function () {
            var t = fn();
            if (!t) { counters.tips_none = (counters.tips_none || 0) + 1; return null; }
            return $(App.tooltipHelper.createTooltip(t[0], t[1]));
         });
      } catch (e) {}
   }
   api.tooltip = tooltip;
   // a box shows a rank only with the priorities on and while it is ticked and not locked
   function boxShowsRank(view, input) { return !!(viewOn(view) && input && input.checked && !input.disabled); }
   api.boxShowsRank = boxShowsRank;
   // the switch takes the pause buttons' height and top edge: they differ between the game's list (padding 5, a 26 px
   // image) and ACE's (3 and 20 px), and the game's button style made the switch taller and lower (Alviun: «priorities
   // knappen är lite för långt ner»). Measured once the list is laid out; a list built again is measured again.
   function alignToggle(root) {
      var tg = root.find('#aocPrioToggle');
      if (!tg.length || tg.data('aocAligned')) { return; }
      var ref = root.find('#buttonsBar .suspendButton').filter(function () { return this.offsetHeight > 0; }).first();
      if (!ref.length || !tg[0].offsetHeight) { return; }
      tg.css({ position: 'relative', top: '0px', height: ref.outerHeight() + 'px', 'box-sizing': 'border-box',
               'padding-top': '0px', 'padding-bottom': '0px', 'line-height': '1', 'vertical-align': 'top' });
      tg.css('top', Math.round(ref.offset().top - tg.offset().top) + 'px');
      tg.data('aocAligned', true);
      counters.aligned = (counters.aligned || 0) + 1;
   }
   api.alignToggle = alignToggle;

   function render(view) {
      var root = view.$ && view.$('#tasksWorkersList');
      if (!root || !root.length) { return; }
      counters.renders++;
      var on = viewOn(view);
      root.toggleClass('aocPrio', on);
      var toggle = root.find('#aocPrioToggle');
      toggle.toggleClass('aocOn', on).toggleClass('active', on);
      try { alignToggle(root); } catch (e) { counters.faults++; }
      var town = townRanks(view);
      var lean = api.lean !== false;
      // the town badges show only with the priorities on (G-1471: hidden, they were written on every redraw)
      if (on || !lean) {
         root.find('.aocTownRank').each(function () {
            var o = this.getAttribute('data-order');
            this.textContent = String(town[o]);
            this.className = 'aocTownRank aocR' + town[o];
         });
      }
      if (lean && !on) {
         // hidden: the ranks go once (when switched off, or for a list built again), then the cells are not read
         if (view._aocV1533Off === root[0]) { counters.off_skips++; return; }
         root.find('.aocRank').remove();
         view._aocV1533Off = root[0];
         counters.off_cleans++;
         return;
      }
      view._aocV1533Off = null;
      root.find('td.workOrderColumn').each(function () {
         var td = this;
         var input = td.querySelector('input[workOrder]');
         var label = td.querySelector('label');
         if (!input || !label) { return; }
         var span = label.querySelector('.aocRank');
         if (!on || !input.checked || input.disabled) {
            if (span) { label.removeChild(span); }
            return;
         }
         var order = input.getAttribute('workOrder');
         var rowEl = td.parentNode;
         var cid = rowEl && rowEl.getAttribute('data-citizen-id');
         var own = ownRank(rowModel(rowEl), cid, order);
         var r = own || town[order] || NORMAL;
         if (!span) {
            span = document.createElement('div');
            span.className = 'aocRank';
            label.appendChild(span);
         }
         span.textContent = String(r);
         span.className = 'aocRank aocR' + r + (own ? '' : ' aocFollow');
         counters.rank_writes++;
         tooltip(label, function () {
            // made once per box, read at every hover: with the priorities off, or the box unticked or locked since, the
            // box has no rank to show (G-1471)
            if (!boxShowsRank(view, input)) { return null; }
            var o2 = input.getAttribute('workOrder');
            var own2 = ownRank(rowModel(td.parentNode), cid, o2);
            var town2 = townRanks(view)[o2];
            var r2 = own2 || town2;
            return [(ORDER_NAME[o2] || o2) + ' priority ' + r2 + ' \u2013 ' + WORD[r2],
               (own2 ? 'This hearthling\'s own priority (the town\'s is ' + town2 + ' \u2013 ' + WORD[town2] + ').'
                     : 'This hearthling follows the town\'s priority.')
               + ' Work with priority 1 is done first; 3 is the game\'s own order. ' + HOW];
         });
      });
   }

   // ---- clicks (capture phase, before the game's checkbox handler) ---------------------------------------------------
   var bypass = false;
   function onPointer(view, e) {
      if (bypass) { return; }
      var t = e.target;
      // a click on the checkbox itself is the label's activation click (or the game's own): it always goes through, or
      // ticking an unticked box would read the now-ticked box as a raise and cancel the tick (cell workprioui)
      if (t && t.tagName === 'INPUT') { return; }
      var right = e.type === 'contextmenu';
      // a town badge on a column icon: never sorts the column
      if (t && t.className && String(t.className).indexOf('aocTownRank') >= 0) {
         e.preventDefault(); e.stopPropagation();
         if (e.type === 'mousedown') { return; }
         counters.clicks++;
         var o = t.getAttribute('data-order');
         var cur = townRanks(view)[o];
         var next = e.shiftKey ? NORMAL : wrap(cur + (right ? 1 : -1));
         if (next !== cur) {
            pendingTown[o] = { r: next, t: now() };
            call('aoc:v1533_set_rank', null, o, next);
            clickSound();
         }
         render(view);
         return;
      }
      if (!viewOn(view)) { return; }
      var td = t && $(t).closest('td.workOrderColumn')[0];
      if (!td) { return; }
      var input = td.querySelector('input[workOrder]');
      if (!input || input.disabled) { return; }
      if (!input.checked) {
         if (right) { e.preventDefault(); }
         return;   // an unticked box ticks as the game does (left click)
      }
      e.preventDefault(); e.stopPropagation();
      if (e.type === 'mousedown') { return; }
      counters.clicks++;
      var order = input.getAttribute('workOrder');
      var cid = td.parentNode && td.parentNode.getAttribute('data-citizen-id');
      var own = ownRank(rowModel(td.parentNode), cid, order);
      var town = townRanks(view)[order];
      var cur2 = own || town;
      pendingOwn[cid] = pendingOwn[cid] || {};
      if (e.shiftKey) {
         if (own) {
            pendingOwn[cid][order] = { r: 0, t: now() };
            call('aoc:v1533_set_rank', cid, order, null);
            clickSound();
         }
      } else if (e.ctrlKey && !right) {
         // untick through the game's own checkbox and handler
         bypass = true;
         try { input.click(); } finally { bypass = false; }
      } else {
         var next2 = wrap(cur2 + (right ? 1 : -1));
         if (next2 !== cur2 || !own) {
            pendingOwn[cid][order] = { r: next2, t: now() };
            call('aoc:v1533_set_rank', cid, order, next2);
            clickSound();
         }
      }
      render(view);
   }

   // ---- attach to a Citizens list -------------------------------------------------------------------------------------
   function attach(view) {
      if (!view || view.isDestroyed || view.isDestroying || view._aocV1533) { return; }
      var root = view.$ && view.$('#tasksWorkersList');
      if (!root || !root.length) {
         // not rendered yet: try again shortly
         setTimeout(function () { attach(view); }, 250);
         return;
      }
      view._aocV1533 = true;
      counters.attached++;
      injectStyle();
      // the town badges on the five column icons
      root.find('.workOrderTitle').each(function () {
         var key = this.getAttribute('data-sort-key') || '';
         var o = key.replace('-enabled', '');
         // ACE's list has an icon button per column, the game's own list a text heading
         var btn = this.querySelector('.statButton');
         if (!btn) { btn = this; $(this).addClass('aocBadgeHost'); }
         if (ORDERS.indexOf(o) < 0 || btn.querySelector('.aocTownRank')) { return; }
         var b = document.createElement('div');
         b.className = 'aocTownRank';
         b.setAttribute('data-order', o);
         btn.appendChild(b);
         tooltip(b, function () {
            var r = townRanks(view)[o];
            return ['Town ' + (ORDER_NAME[o] || o) + ' priority ' + r + ' \u2013 ' + WORD[r],
               'Every hearthling without its own priority for this work follows this. Work with priority 1 is done first; 3 '
               + 'is the game\'s own order. Left-click: higher. Right-click: lower. Shift-click: back to 3 (Normal).'];
         });
      });
      // the switch, left of the pause buttons
      var bar = root.find('#buttonsBar');
      if (bar.length && !bar.find('#aocPrioToggle').length) {
         // the game's own button with the word, and a key of the same coloured boxes the list shows
         var tg = $('<button id="aocPrioToggle" class="uisounds"></button>').text('Priorities');
         bar.prepend(tg);
         var key = $('<div id="aocPrioLegend"></div>').append($('<span></span>').text('Priority:'));
         for (var kr = MIN; kr <= MAX; kr++) {
            key.append($('<span></span>').addClass('aocKey aocR' + kr).text(String(kr)));
            key.append($('<span class="aocKeyWord"></span>').text(WORD[kr]));
         }
         bar.prepend(key);
         setTimeout(function () { try { alignToggle(root); } catch (e) { counters.faults++; } }, 50);
         tooltip(tg[0], function () {
            return ['Work priorities', 'Turn on to rank the work in the boxes from 1 (Highest, done first) to 5 (Lowest, done '
               + 'last), for the whole town on the column icons and for any hearthling on its own row. 3 (Normal) is the '
               + 'game\'s own order, so a town that sets nothing plays exactly as before. Turn off to see the ticks again.'];
         });
         tg.on('click', function (e) {
            e.preventDefault();
            var on = !viewOn(view);
            pendingView = { on: on, t: now() };
            call('aoc:v1533_set_view', on);
            clickSound();
            render(view);
         });
      }
      var el = root[0];
      var handler = function (e) { try { onPointer(view, e); } catch (err) { counters.faults++; } };
      el.addEventListener('mousedown', handler, true);
      el.addEventListener('click', handler, true);
      el.addEventListener('contextmenu', handler, true);
      // redraw while the list is visible: the models change under the list's own traces
      var tick = function () {
         if (view.isDestroyed || view.isDestroying) { return; }
         try { if (view.get('isVisible') !== false) { render(view); } } catch (e) { counters.faults++; }
         setTimeout(tick, 400);
      };
      render(view);
      setTimeout(tick, 400);
   }
   api.attach = attach;
   api.render = render;

   function install() {
      var C = window.App && App.stonehearthClient;
      if (!C || typeof C.showCitizenManager !== 'function') { return false; }
      if (C._aocV1533Wrapped) { return true; }
      var old = C.showCitizenManager;
      C.showCitizenManager = function () {
         var r = old.apply(this, arguments);
         try { attach(this._citizensManager); } catch (e) { counters.faults++; }
         return r;
      };
      C._aocV1533Wrapped = true;
      if (C._citizensManager) { try { attach(C._citizensManager); } catch (e2) { counters.faults++; } }
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (work priorities in the Citizens list: numbers 1-5 per work order, 3 = the game\'s order; '
         + 'kill switch mods.aoc.v1533_fix=false)');
      return true;
   }
   function waitClient(tries) {
      if (install()) { return; }
      if (tries >= 120) { skip('the Citizens list opener never became available'); return; }
      setTimeout(function () { waitClient(tries + 1); }, 500);
   }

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
         query('mods.aoc.v1533_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1533_fix=false'); return; }
            waitClient(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d5fb9b34 */
