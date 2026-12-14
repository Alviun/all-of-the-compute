(window._aocUiEntries = window._aocUiEntries || []).push('uimem_fixes');
// Four small UI leaks, each with its own kill switch (default on), measured on the real views 2026-11-17
// (tools/cells/uimem.ps1, cells_fix_20261117_101118):
//   V-721 mods.aoc.v721_fix  the tutorial highlight (stock element_highlight.js) binds its click handler straight on the
//         highlighted element (:49-60, parent.click(fn)) but its destroy (:177-184) unbinds with the highlight's selector
//         as a delegate argument, which never matches a direct binding: 50 highlights left 50 handlers, each holding
//         its destroyed view. The wrapper unbinds the view's own handler without the selector, then runs destroy.
//   V-725 mods.aoc.v725_fix  ACE's save menu (save_view.js:8-23) binds $(top).on('auto_save_unique_files_changed') in
//         init and never unbinds it: +1 handler, holding the old view, every time the menu is made again (once per
//         game load). The init wrapper records the handlers init added; a destroy wrapper unbinds exactly those.
//   V-726 mods.aoc.v726_fix  the processing meter's history (ACE task_manager.js) appends one <p> per chart each time it
//         opens (:110) and removes only the svg when it closes (:52-56): 50 openings left 100 empty <p>. Before the
//         charts are made again, the empty <p> children of #overallChart and #selectedCategoryChart are removed.
//   V-720 mods.aoc.v720_fix  the hotkey manager (stock hotkey_manager.js) resolves its start only when three start RPCs
//         succeed (:20-29); a failed start leaves it pending forever and every bindActionsWithin/unbindActionsWithin
//         (:137-182) adds a waiter that holds a view. In a normal session the start is resolved (measured). When it
//         is still pending long after the page started, the same three RPCs are asked again; if one fails, the pending
//         start is dropped with its waiters and later bind/unbind calls add none (they could never run): the same
//         hotkeys as before (none), without the held views.
//   V-1357 mods.aoc.v1357_fix  the unit frame's command button (stock unit_frame.js:686-699, the same body in ACE
//         :1508-1521) gets its hotkey from the base view, which binds $(document).on('keydown.<action>') when the button
//         is inserted (view.js:51-58 -> hotkey_manager.js bindActionsWithin), but its own willDestroyElement replaces
//         the base one and never calls it, so the binding stays: every selected entity's buttons leave their handlers
//         on the document (Codex G-1358: 43 row teardowns, 43 handlers, a U press tried 43 detached buttons). The
//         insert wrapper records the handlers the insert added; the destroy wrapper takes exactly those off. Never the
//         base's namespace unbind, which would also take the live button's handler with the same action.
//   V-1356 mods.aoc.v1356_fix  Ember 1.8 takes a destroyed view's DOM out with removeChild, not jQuery's remove(), so
//         jQuery's page-long data cache keeps the handlers the view bound on its own elements, and with them the view:
//         the party editor's member and roster rows (party_editor.js: a click on each .selectable_party_row) and the
//         bulletin dialogs (base_bulletin_dialog.js: delegated button clicks on .bulletinDialog, the window's clicks and
//         the dynamic tooltips' mouseover delegates). Each of those classes, and every subclass of the base dialog,
//         gets one more willDestroyElement listener (Ember.on, a new key: no method is replaced, so V-745's and V-625's
//         pins of the dialog bodies stay true) that takes exactly those handlers off the view's own elements before
//         they are removed. A dialog hidden by destroying is a destroyed view too; one only hidden is untouched.
//   V-1360 mods.aoc.v1360_fix  the bulletin list is a jQuery UI draggable (bulletin_list.js: this.$().draggable); a drag
//         binds scroll.droppable on the list's parents at its start and unbinds them at its stop, but when the list is
//         destroyed mid-drag (hideListView) the stop runs on a detached element without parents and the handlers stay
//         on the surviving ancestors until the next finished drag. A willDestroyElement listener on the list cancels a
//         running drag with jQuery UI's own cancel() while the list is still in the document, and clears
//         $.ui.ddmanager.current when it still points at this list.
// Install: each slot must hold its pinned body (normalized text, FNV-1a 32 + length), plain or inside Ember 1.8.1's
// own superWrapper; anything else is SKIPPED for that fix. Bounded receipts: one `<id> DELIVERED #1` row each; cell
// traffic (window._aocUimem.cell_active) never writes one. ES5.
(function () {
   var counters = { v721_unbound: 0, v725_recorded: 0, v725_unbound: 0, v726_removed: 0, v720_state: 'none', v720_skipped: 0,
                    v1357_recorded: 0, v1357_unbound: 0, v1356_rows: 0, v1356_dialogs: 0, v1356_unbound: 0, v1356_classes: 0,
                    v1360_cancelled: 0, v1360_cleared: 0, v1360_classes: 0,
                    faults: 0, delivered_v721: 0, delivered_v725: 0, delivered_v726: 0, delivered_v720: 0, delivered_v1357: 0,
                    delivered_v1356: 0, delivered_v1360: 0 };
   var api = window._aocUimem = { counters: counters, cell_active: false, installed: {} };
   var CHART_IDS = ['#overallChart', '#selectedCategoryChart'];
   var PINS = {
      v721: { fnv: '874264d0', len: 145 },   // stock element_highlight.js destroy :177-184
      v725: { fnv: 'e09307a3', len: 398 },   // ACE save_view.js init :8-23
      v726: { fnv: '5fed1628', len: 444 },   // ACE task_manager.js _initCharts :280-294
      v720b: { fnv: '05d73487', len: 793 },  // stock hotkey_manager.js bindActionsWithin :137-164
      v720u: { fnv: '2b99fd2d', len: 379 },  // stock hotkey_manager.js unbindActionsWithin :166-182
      v1357i: { fnv: '4e904c47', len: 229 }, // StonehearthCommandButtonView didInsertElement (stock :686-691, ACE :1508-1513)
      v1357d: { fnv: 'a103daa8', len: 70 },  // StonehearthCommandButtonView willDestroyElement (stock :693-695, ACE :1515-1517)
      v1356m: { fnv: 'bc6572e8', len: 215 }, // StonehearthPartyMemberRowView didInsertElement (stock and ACE party_editor.js)
      v1356r: { fnv: '13ac5053', len: 199 }, // StonehearthPartyEditorEditRosterRowView didInsertElement (stock and ACE)
      v1356w: { fnv: 'd58071f6', len: 229 }, // StonehearthBaseBulletinDialog _wireButtonToCallback (stock and ACE)
      v1360s: { fnv: '3931fe50', len: 606 }, // StonehearthBulletinList didInsertElement, stock bulletin_list.js :10-
      v1360a: { fnv: '394a7f85', len: 989 }  // StonehearthBulletinList didInsertElement, ACE bulletin_list.js :10-
   };
   var HOTKEY_RPCS = ['radiant:get_hotkey_definitions', 'radiant:get_hotkey_categories', 'radiant:get_user_hotkey_bindings'];
   api.V720_WAIT_MS = 90000;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function receipt(key, text) {
      if (api.cell_active || counters[key] !== 0) { return; }
      counters[key] = 1;
      jslog(text);
   }
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   // Ember 1.8.1's superWrapper as loaded (min.js) and in the full build (the same certified texts as V-1185)
   var EMBER_SUPERWRAPPERS = [{ fnv: '67af46d8', len: 196 }, { fnv: 'ee49ae14', len: 308 }];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         if (outer.length === EMBER_SUPERWRAPPERS[i].len && fnv1a(outer) === EMBER_SUPERWRAPPERS[i].fnv) { return true; }
      }
      return false;
   }
   function normBody(fn) {
      if (typeof fn !== 'function') { return null; }
      if (fn.wrappedFunction) {
         if (typeof fn.wrappedFunction !== 'function' || !isEmberSuperWrapper(fn)) { return null; }
         return normText(fn.wrappedFunction);
      }
      return normText(fn);
   }
   function pinned(fn, pin) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function signatureOf(fn) {
      var body = normBody(fn);
      return body === null ? 'unreadable' : fnv1a(body) + '/' + body.length;
   }
   api.signatureOf = signatureOf;

   // ---- V-721 ----------------------------------------------------------------------------------------------------------
   function wrap721(orig) {
      return function () {
         try {
            if (this._parent && typeof this._parent.off === 'function' && this._click_fn && this._event_type) {
               this._parent.off(this._event_type, this._click_fn);
               counters.v721_unbound++;
               receipt('delivered_v721', '[aoc] V721 DELIVERED #1 a tutorial highlight took its click handler off the element when it ended');
            }
         } catch (e) { counters.faults++; }
         return orig.apply(this, arguments);
      };
   }
   // ---- V-725 ----------------------------------------------------------------------------------------------------------
   function topHandlers() {
      var out = [];
      try {
         var ev = $._data(top, 'events');
         var list = ev && ev.auto_save_unique_files_changed;
         for (var i = 0; list && i < list.length; i++) { out.push(list[i].handler); }
      } catch (e) {}
      return out;
   }
   function wrap725init(orig) {
      return function () {
         var before = topHandlers();
         var r = orig.apply(this, arguments);
         try {
            var after = topHandlers(), mine = [];
            for (var i = 0; i < after.length; i++) { if (before.indexOf(after[i]) < 0) { mine.push(after[i]); } }
            this._aocV725 = mine;
            counters.v725_recorded += mine.length;
         } catch (e) { counters.faults++; }
         return r;
      };
   }
   function wrap725destroy(orig) {
      return function () {
         try {
            var hs = this._aocV725;
            if (hs && hs.length) {
               for (var i = 0; i < hs.length; i++) { $(top).off('auto_save_unique_files_changed', hs[i]); }
               counters.v725_unbound += hs.length;
               receipt('delivered_v725', '[aoc] V725 DELIVERED #1 a save menu that ended took its handler on the top window with it');
            }
            this._aocV725 = null;
         } catch (e) { counters.faults++; }
         return orig.apply(this, arguments);
      };
   }
   // ---- V-726 ----------------------------------------------------------------------------------------------------------
   function wrap726(orig) {
      return function () {
         try {
            var removed = 0;
            for (var i = 0; i < CHART_IDS.length; i++) {
               $(CHART_IDS[i]).children('p').each(function () {
                  if (this.childNodes.length === 0) { $(this).remove(); removed++; }
               });
            }
            if (removed > 0) {
               counters.v726_removed += removed;
               receipt('delivered_v726', '[aoc] V726 DELIVERED #1 the processing meter\'s history removed the empty chart paragraphs of its last opening');
            }
         } catch (e) { counters.faults++; }
         return orig.apply(this, arguments);
      };
   }
   // ---- V-1357 ---------------------------------------------------------------------------------------------------------
   function docKeydown() {
      var out = [];
      try {
         var ev = $._data(document, 'events');
         var list = ev && ev.keydown;
         for (var i = 0; list && i < list.length; i++) { out.push(list[i].handler); }
      } catch (e) {}
      return out;
   }
   function wrap1357insert(orig) {
      return function () {
         var before = docKeydown();
         var r = orig.apply(this, arguments);
         try {
            var after = docKeydown(), mine = [];
            for (var i = 0; i < after.length; i++) { if (before.indexOf(after[i]) < 0) { mine.push(after[i]); } }
            this._aocV1357 = mine;
            counters.v1357_recorded += mine.length;
         } catch (e) { counters.faults++; }
         return r;
      };
   }
   function wrap1357destroy(orig) {
      return function () {
         try {
            var hs = this._aocV1357;
            if (hs && hs.length) {
               for (var i = 0; i < hs.length; i++) { $(document).off('keydown', hs[i]); }
               counters.v1357_unbound += hs.length;
               receipt('delivered_v1357', '[aoc] V1357 DELIVERED #1 a unit frame command button that ended took its hotkey handler off the document');
            }
            this._aocV1357 = null;
         } catch (e) { counters.faults++; }
         return orig.apply(this, arguments);
      };
   }
   // ---- V-1356 / V-1360 ---------------------------------------------------------------------------------------------
   function clickCount(els) {
      var n = 0;
      try { els.each(function () { var ev = $._data(this, 'events'); n += (ev && ev.click) ? ev.click.length : 0; }); } catch (e) {}
      return n;
   }
   // listener on a party row: its own click on each .selectable_party_row
   function release1356row() {
      try {
         var el = this.$ && this.$();
         var cells = el && el.length ? el.find('.selectable_party_row') : null;
         var n = cells ? clickCount(cells) : 0;
         if (n) {
            cells.off('click');
            counters.v1356_rows++;
            counters.v1356_unbound += n;
            receipt('delivered_v1356', '[aoc] V1356 DELIVERED #1 a destroyed view took its own click and tooltip handlers off its elements');
         }
      } catch (e) { counters.faults++; }
   }
   // listener on a bulletin dialog: the delegated button clicks on .bulletinDialog, the window's clicks and the
   // tooltips' mouseover delegates (the base removes two of its three on its own)
   function release1356dialog() {
      try {
         var n = 0;
         var d = this.dialog;
         if (d && d.length) { n += clickCount(d); d.off('click'); }
         var w = this.$ && this.$('.window');
         if (w && w.length) {
            n += clickCount(w);
            w.off('click');
            if (App.guiHelper && typeof App.guiHelper.removeDynamicTooltip === 'function') {
               App.guiHelper.removeDynamicTooltip(w, '.uriEntry');
               App.guiHelper.removeDynamicTooltip(w, '.questItemsCached');
               App.guiHelper.removeDynamicTooltip(w, '.numCached');
            }
         }
         counters.v1356_dialogs++;
         counters.v1356_unbound += n;
         if (n) { receipt('delivered_v1356', '[aoc] V1356 DELIVERED #1 a destroyed view took its own click and tooltip handlers off its elements'); }
      } catch (e) { counters.faults++; }
   }
   function release1360() {
      try {
         var el = this.$ && this.$();
         var d = el && el.length ? el.data('ui-draggable') : null;
         if (d && d.helper && d.helper.is('.ui-draggable-dragging')) {
            d.cancel();
            counters.v1360_cancelled++;
            receipt('delivered_v1360', '[aoc] V1360 DELIVERED #1 a bulletin list destroyed mid-drag ended its drag before it left the document');
         }
         if (d && $.ui && $.ui.ddmanager && $.ui.ddmanager.current === d) { $.ui.ddmanager.current = null; counters.v1360_cleared++; }
      } catch (e) { counters.faults++; }
   }
   api.release1356row = release1356row;
   api.release1356dialog = release1356dialog;
   api.release1360 = release1360;
   // the class and every App class that extends it (Ember's detect includes the class itself), each reopened with the
   // same listener key: a subclass whose prototype was already built would not see a listener added to its parent only
   function family(base) {
      var B = window.App && App[base], out = [];
      if (!B || typeof B.detect !== 'function') { return out; }
      for (var k in App) {
         var C = null;
         try { C = App[k]; } catch (e) { C = null; }
         if (typeof C === 'function' && typeof C.reopen === 'function' && B.detect(C)) { out.push(C); }
      }
      return out;
   }
   function listen(classes, key, fn) {
      var o = {};
      o[key] = Ember.on('willDestroyElement', fn);
      for (var i = 0; i < classes.length; i++) { classes[i].reopen(o); }
      return classes.length;
   }
   // ---- V-720 ----------------------------------------------------------------------------------------------------------
   function wrap720(orig) {
      return function () {
         if (this._aocInitFailed === true) { counters.v720_skipped++; return; }
         return orig.apply(this, arguments);
      };
   }
   // A start still pending: ask the three start RPCs again (call: radiant.call or a stand-in); when one fails or none
   // answers within 20 s, drop the pending start with its waiters. done(state) gets 'resolved', 'answered' or 'dropped'.
   function settle720(hk, call, done) {
      done = done || function () {};
      if (!hk || !hk._initialized || hk._initialized.state() !== 'pending') { counters.v720_state = 'resolved'; done('resolved'); return; }
      var left = HOTKEY_RPCS.length, failed = false, finished = false;
      function finish(fail) {
         if (finished) { return; }
         finished = true;
         if (fail && hk._initialized.state() === 'pending') {
            hk._aocInitFailed = true;
            hk._initialized = $.Deferred();
            counters.v720_state = 'dropped';
            receipt('delivered_v720', '[aoc] V720 DELIVERED #1 the hotkey start failed: its pending waiters were let go');
            done('dropped');
         } else {
            counters.v720_state = 'answered';
            done('answered');
         }
      }
      for (var i = 0; i < HOTKEY_RPCS.length; i++) {
         call(HOTKEY_RPCS[i])
            .done(function () { if (--left === 0) { finish(failed); } })
            .fail(function () { failed = true; finish(true); });
      }
      setTimeout(function () { finish(true); }, 20000);
   }
   api.settle720 = settle720;
   api.docKeydown = docKeydown;

   // ---- install -----------------------------------------------------------------------------------------------------
   function emberProto(cls) {
      var C = window.App && App[cls];
      return (C && typeof C.proto === 'function') ? C.proto() : null;
   }
   function slotOk(P, name) {
      var d = Object.getOwnPropertyDescriptor(P, name);
      return d && Object.prototype.hasOwnProperty.call(d, 'value') && d.writable === true;
   }
   function put(P, name, fn) {
      P[name] = fn;
      if (P[name] !== fn) { throw new Error(name + ': assignment did not land'); }
   }
   var FIXES = {
      v721: function () {
         var P = emberProto('StonehearthElementHighlight');
         if (!P) { return 'App.StonehearthElementHighlight is not an Ember class'; }
         if (!pinned(P.destroy, PINS.v721)) { return 'destroy body signature differs: read ' + signatureOf(P.destroy); }
         if (!slotOk(P, 'destroy')) { return 'destroy is not a plain writable slot'; }
         put(P, 'destroy', wrap721(P.destroy));
         return null;
      },
      v725: function () {
         var P = emberProto('SaveView');
         if (!P) { return 'App.SaveView is not an Ember class'; }
         if (!pinned(P.init, PINS.v725)) { return 'init body signature differs: read ' + signatureOf(P.init); }
         if (!slotOk(P, 'init')) { return 'init is not a plain writable slot'; }
         if (typeof P.destroy !== 'function') { return 'no destroy to wrap'; }
         var init = P.init, destroy = P.destroy;
         put(P, 'init', wrap725init(init));
         try { put(P, 'destroy', wrap725destroy(destroy)); } catch (e) { P.init = init; throw e; }
         // a menu made before this install bound its handler unrecorded: only ACE's save menu binds this event
         // (save_view.js:20; AOC's settings code only fires it), so the live menu takes over the handlers already there
         try {
            var live = window.App && App.stonehearthClient && App.stonehearthClient._saveMenu;
            var have = topHandlers();
            if (live && !live.isDestroyed && !live.isDestroying && have.length && !live._aocV725) {
               live._aocV725 = have;
               counters.v725_recorded += have.length;
            }
         } catch (e2) { counters.faults++; }
         return null;
      },
      v726: function () {
         var P = emberProto('StonehearthTaskManagerView');
         if (!P) { return 'App.StonehearthTaskManagerView is not an Ember class'; }
         if (!pinned(P._initCharts, PINS.v726)) { return '_initCharts body signature differs: read ' + signatureOf(P._initCharts); }
         if (!slotOk(P, '_initCharts')) { return '_initCharts is not a plain writable slot'; }
         put(P, '_initCharts', wrap726(P._initCharts));
         return null;
      },
      v1357: function () {
         var P = emberProto('StonehearthCommandButtonView');
         if (!P) { return 'App.StonehearthCommandButtonView is not an Ember class'; }
         if (!pinned(P.didInsertElement, PINS.v1357i)) { return 'didInsertElement body signature differs: read ' + signatureOf(P.didInsertElement); }
         if (!pinned(P.willDestroyElement, PINS.v1357d)) { return 'willDestroyElement body signature differs: read ' + signatureOf(P.willDestroyElement); }
         if (!slotOk(P, 'didInsertElement') || !slotOk(P, 'willDestroyElement')) { return 'the slots are not plain writable values'; }
         var ins = P.didInsertElement, des = P.willDestroyElement;
         put(P, 'didInsertElement', wrap1357insert(ins));
         try { put(P, 'willDestroyElement', wrap1357destroy(des)); } catch (e) { P.didInsertElement = ins; throw e; }
         return null;
      },
      v1356: function () {
         if (!window.Ember || typeof Ember.on !== 'function') { return 'Ember.on is not there'; }
         var Pm = emberProto('StonehearthPartyMemberRowView'), Pr = emberProto('StonehearthPartyEditorEditRosterRowView');
         var Pd = emberProto('StonehearthBaseBulletinDialog');
         if (!Pm || !Pr || !Pd) { return 'a party row or the base bulletin dialog is not an Ember class'; }
         if (!pinned(Pm.didInsertElement, PINS.v1356m)) { return 'member row didInsertElement differs: read ' + signatureOf(Pm.didInsertElement); }
         if (!pinned(Pr.didInsertElement, PINS.v1356r)) { return 'roster row didInsertElement differs: read ' + signatureOf(Pr.didInsertElement); }
         if (!pinned(Pd._wireButtonToCallback, PINS.v1356w)) { return 'dialog _wireButtonToCallback differs: read ' + signatureOf(Pd._wireButtonToCallback); }
         var rows = family('StonehearthPartyMemberRowView').concat(family('StonehearthPartyEditorEditRosterRowView'));
         var dialogs = family('StonehearthBaseBulletinDialog');
         counters.v1356_classes = listen(rows, '_aocV1356Release', release1356row) + listen(dialogs, '_aocV1356Release', release1356dialog);
         return null;
      },
      v1360: function () {
         if (!window.Ember || typeof Ember.on !== 'function') { return 'Ember.on is not there'; }
         if (!$.ui || $.ui.version !== '1.10.3' || !$.ui.ddmanager) { return 'jQuery UI is not 1.10.3 with its ddmanager (read ' + ($.ui && $.ui.version) + ')'; }
         var P = emberProto('StonehearthBulletinList');
         if (!P) { return 'App.StonehearthBulletinList is not an Ember class'; }
         if (!pinned(P.didInsertElement, PINS.v1360a) && !pinned(P.didInsertElement, PINS.v1360s)) { return 'didInsertElement differs: read ' + signatureOf(P.didInsertElement); }
         counters.v1360_classes = listen(family('StonehearthBulletinList'), '_aocV1360Release', release1360);
         return null;
      },
      v720: function () {
         var K = window.StonehearthHotkeyManager, P = K && K.prototype, hk = window.App && App.hotkeyManager;
         if (!P || !hk) { return 'the hotkey manager is not there'; }
         if (!pinned(P.bindActionsWithin, PINS.v720b) || !pinned(P.unbindActionsWithin, PINS.v720u)) {
            return 'bind/unbind body signature differs: read ' + signatureOf(P.bindActionsWithin) + ' ' + signatureOf(P.unbindActionsWithin);
         }
         var b = P.bindActionsWithin, u = P.unbindActionsWithin;
         put(P, 'bindActionsWithin', wrap720(b));
         try { put(P, 'unbindActionsWithin', wrap720(u)); } catch (e) { P.bindActionsWithin = b; throw e; }
         counters.v720_state = hk._initialized && hk._initialized.state ? hk._initialized.state() : 'none';
         if (counters.v720_state === 'pending') {
            setTimeout(function () { settle720(hk, function (m) { return radiant.call(m); }); }, api.V720_WAIT_MS);
         }
         return null;
      }
   };
   var TEXT = {
      v721: 'a tutorial highlight takes its click handler off the element when it ends (stock destroy unbinds with a selector that never matches)',
      v725: 'ACE\'s save menu unbinds its handler on the top window when it ends',
      v726: 'the processing meter\'s history removes the empty chart paragraphs before it draws its charts again',
      v720: 'a hotkey start that fails lets its pending waiters go; a normal start is left as it is',
      v1357: 'a unit frame command button takes the hotkey handler its insert put on the document with it when it ends',
      v1356: 'a destroyed party row or bulletin dialog takes its own click and tooltip handlers off its elements',
      v1360: 'a bulletin list destroyed mid-drag ends its drag first, so its scroll handlers leave the surviving parents'
   };
   // classes a fix needs beyond ready()
   var NEEDS = {
      v1356: ['StonehearthPartyMemberRowView', 'StonehearthPartyEditorEditRosterRowView', 'StonehearthBaseBulletinDialog'],
      v1360: ['StonehearthBulletinList']
   };
   function install(id) {
      var tag = '[aoc] PATCH ' + id + '_fix';
      try {
         var why = FIXES[id]();
         if (why) { jslog(tag + ' SKIPPED (' + why + ')'); return; }
         api.installed[id] = true;
         jslog(tag + ' INSTALLED (' + TEXT[id] + '; kill switch mods.aoc.' + id + '_fix=false)');
      } catch (e) {
         jslog(tag + ' SKIPPED (install fault: ' + errText(e) + ')');
      }
   }
   api._install = install;

   // ---- gate: master, then each fix's own flag (default on: only false skips), fail-closed on a missing reply -----------
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function ask(key, attempt, cb) {
      query(key, function (ok, val) {
         if (!ok && attempt < 3) { setTimeout(function () { ask(key, attempt + 1, cb); }, 1000); return; }
         cb(ok, val);
      });
   }
   function ready() {
      return window.App && App.StonehearthElementHighlight && App.SaveView && App.StonehearthTaskManagerView && App.hotkeyManager && window.Ember &&
         App.StonehearthCommandButtonView;
   }
   function readyFor(id) {
      if (!ready()) { return false; }
      var n = NEEDS[id] || [];
      for (var i = 0; i < n.length; i++) { if (!App[n[i]]) { return false; } }
      return true;
   }
   function waitReady(ids, tries) {
      var left = [];
      for (var i = 0; i < ids.length; i++) { if (readyFor(ids[i])) { install(ids[i]); } else { left.push(ids[i]); } }
      if (!left.length) { return; }
      if (tries >= 120) { for (var j = 0; j < left.length; j++) { jslog('[aoc] PATCH ' + left[j] + '_fix SKIPPED (the UI classes never became available)'); } return; }
      setTimeout(function () { waitReady(left, tries + 1); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { jslog('[aoc] PATCH uimem fixes SKIPPED (radiant bridge never became ready)'); return; }
         setTimeout(gate, 1000);
         return;
      }
      var ids = ['v721', 'v725', 'v726', 'v720', 'v1357', 'v1356', 'v1360'];
      ask('mods.aoc.patches_enabled', 1, function (ok1, master) {
         for (var i = 0; i < ids.length; i++) {
            if (!ok1) { jslog('[aoc] PATCH ' + ids[i] + '_fix SKIPPED (master gate unanswered -- fail-closed)'); }
            else if (master === false) { jslog('[aoc] PATCH ' + ids[i] + '_fix SKIPPED (patches_enabled=false -- disabled via config)'); }
         }
         if (!ok1 || master === false) { return; }
         var on = [], pending = ids.length;
         ids.forEach(function (id) {
            ask('mods.aoc.' + id + '_fix', 1, function (ok2, val) {
               if (!ok2) { jslog('[aoc] PATCH ' + id + '_fix SKIPPED (config reply missing -- fail-closed)'); }
               else if (val === false) { jslog('[aoc] PATCH ' + id + '_fix SKIPPED (kill switch mods.aoc.' + id + '_fix=false)'); }
               else { on.push(id); }
               if (--pending === 0 && on.length) { waitReady(on, 0); }
            });
         });
      });
   }
   api._gate = gate;
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e7890605 */
