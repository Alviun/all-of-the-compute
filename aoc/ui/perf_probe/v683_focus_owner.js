(window._aocUiEntries = window._aocUiEntries || []).push('v683_focus_owner');
// V-683 (P7, blue contract G1001): ACE's _build_workshop_ui (show_team_workshop.js:1468-1647) writes
// _focusCheckIntervalID = null on every build (:1550) and binds one more anonymous focusin/focusout pair on
// #searchContainer (:1551-1570). The focusout interval clears the MUTABLE field, not its own handle (:1563-1569), so
// a rebuild while a hide is pending (recipes observer -> afterRender, :1423-1426) orphans the 100 ms interval: it
// keeps calling set('showSearchSettings', false) after release, after a refocus and after destroy.
//
// Fix (gate mods.aoc.v683_fix, default on since its fix/control cells (C720), kill switch mods.aoc.v683_fix=false;
// client-local, no server body, no save state): the prototype's build becomes a replica of the pinned ACE body with
// ONE contiguous change -- the focus block :1549-1570 is a call to the per-view owner below. Every other statement is
// ACE's text (the offline suite proves the diff mechanically).
//   * Owner (an OWN slot of the view): concrete container node(s), exact own namespaced focusin/focusout functions,
//     a nullable interval handle, an event generation and a closed flag.
//   * The first owned build binds one namespaced pair. A rebuild on the same node is a no-op for the pair and keeps
//     the live handle (the pending hide). A node change unbinds only our functions from the old node and binds the
//     same pair on the new one; the pending hide is untouched.
//   * focusout cancels our previous handle and starts a 100 ms interval with its captured handle and generation.
//     focusin cancels our work BEFORE set(true), so a reentrant focusout gets a new generation that survives.
//   * A tick needs its exact owner, generation and handle and a live view; mouse-down waits as stock. Otherwise it
//     retires exactly its captured handle, once, then calls set(false). A stale tick never clears a newer handle.
//   * _focusCheckIntervalID only mirrors the owner's current handle.
//   * willDestroyElement: an own slot on each owned view marks the owner closed first, retires our interval and our
//     handlers, drops the node/view references and delegates the existing chain exactly once. A failing release is
//     reported and its exact debt (handle, node) is kept in a module ledger and retried; nothing is called released
//     that was not.
// A view whose build already ran stock (own _focusCheckIntervalID) or whose container carries foreign focus handlers
// keeps ACE's focus block verbatim for its lifetime. Unknown build body or wrapper, unknown mouse helper or missing
// jQuery event internals: nothing installed (SKIPPED). A build error propagates; nothing is retried or swallowed.
// V-686 composition: V-683 installs first and refuses any build that is not the pinned ACE body. V-686 may accept
// window._aocV683.build only by identity AND the frozen candidate pin window._aocV683.candidate.
// Bounded receipt: one `V683 DELIVERED #1` row the first time a pending hide that survived a rebuild (the handle
// ACE's :1550 orphans) is retired by its owner. Cell mode (window._aocV683.cell_active) never emits it.
// ES5, except ACE's own template literals inside the replica (they ship in the same CEF page).
(function () {
   var TAG = '[aoc] PATCH v683_fix';
   var NS = '.aocV683';
   var MARK = '_aocV683Owner';
   var SLOT = '_aocV683Slot';
   var MAX_FAULT_ROWS = 5;
   var counters = { install_state: 'none', installed: 0, existing_views: 0, existing_stock: 0,
                    owned_builds: 0, stock_builds: 0, admitted: 0, readmitted: 0, refused: 0,
                    binds: 0, node_moves: 0, pair_noops: 0, carried: 0,
                    focusins: 0, focusouts: 0, ticks: 0, waits: 0, hides: 0, stale_ticks: 0,
                    closes: 0, release_faults: 0, debts: 0, debts_retired: 0, delivered: 0, cell_delivered: 0 };
   var DEBTS = [];
   var api = window._aocV683 = { counters: counters, debts: DEBTS, cell_active: false, build: null, candidate: null,
                                 ace: null, original: null };
   var armed = false;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function dead(view) { return !view || view.isDestroying || view.isDestroyed; }
   function fault(where, e) {
      counters.release_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' release fault at ' + where + ' (kept as owned debt for retry): ' + errText(e)); }
   }
   function receipt(kind, detail) {
      if (api.cell_active) { counters.cell_delivered++; return; }
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V683 DELIVERED #1 ' + kind + ' (' + detail + ')');
   }

   // ---- full-body guard (the v396_container_guard form: normalized text, FNV-1a 32 + length) ----------------------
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
   // Ember 1.8.1's superWrapper in both shipped forms: the game loads ember-1.8.1.min.js (67af46d8/196); the
   // unminified reference file gives ee49ae14/308. A marker such as wrappedFunction alone is never admission.
   var EMBER_SUPERWRAPPERS = [
      { fnv: '67af46d8', len: 196 },
      { fnv: 'ee49ae14', len: 308 }
   ];
   function isEmberSuperWrapper(fn) {
      var outer = normText(fn);
      for (var i = 0; i < EMBER_SUPERWRAPPERS.length; i++) {
         var w = EMBER_SUPERWRAPPERS[i];
         if (outer.length === w.len && fnv1a(outer) === w.fnv) { return true; }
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
   function signatureOf(fn) {
      var body = normBody(fn);
      return body === null ? null : fnv1a(body) + '/' + body.length;
   }
   function matches(pin, fn) {
      var body = normBody(fn);
      return body !== null && body.length === pin.len && fnv1a(body) === pin.fnv;
   }
   function describeBody(fn) {
      if (typeof fn !== 'function') { return 'unreadable'; }
      if (fn.wrappedFunction && !isEmberSuperWrapper(fn)) {
         var o = normText(fn);
         return 'UNKNOWN OUTER WRAPPER ' + fnv1a(o) + '/' + o.length + ' head="' + o.substring(0, 80) + '"';
      }
      var body = normBody(fn);
      if (body === null) { return 'unreadable'; }
      return fnv1a(body) + '/' + body.length + (fn.wrappedFunction ? ' (ember-wrapped)' : ' (plain)') + ' head="' + body.substring(0, 80) + '"';
   }

   // ACE 0.9.6.23 show_team_workshop.js 7CFFF8BDA5783658310F27FD74DE0A79D2E19586DE30C3827F2219B0D5180B5D, :1468-1647
   // (0.9.6.22's body plus the tooltip of the new search-by-job box, :1575).
   var ACE_BUILD = { fnv: '7b091542', len: 6131 };
   // ACE stonehearth_ace.js 93BBF24F43F3BF5B699213E4FD93A1F44977DAB8848915C52ADF174A4D6EC44D, isMouseDown (:26).
   var MOUSE = { fnv: 'f8abfc1b', len: 37 };
   // Frozen pins of this module's own replica and verbatim stock block (recomputed by the offline suite).
   var CANDIDATE = { fnv: '645a4e4b', len: 5538 };
   var STOCK_BLOCK = { fnv: 'a77aaa57', len: 678 };

   // ---- owner ledger helpers ------------------------------------------------------------------------------------
   function ownedRecord(view) {
      if (!view || !hasOwn(view, MARK)) { return null; }
      var rec = view[MARK];
      if (!rec || rec.aocV683 !== true) { return null; }
      return (rec.view === view || (rec.closed && rec.view === null)) ? rec : null;
   }
   function mirrorClear(view, h) {
      if (view && view._focusCheckIntervalID === h) { view._focusCheckIntervalID = null; }
   }
   function bindNode(node, onIn, onOut) { $(node).on('focusin' + NS, onIn).on('focusout' + NS, onOut); }
   function unbindNode(node, onIn, onOut) { $(node).off('focusin' + NS, onIn).off('focusout' + NS, onOut); }
   function addDebt(debt) {
      DEBTS.push(debt);
      counters.debts++;
   }
   function hasHandleDebt(h) {
      for (var i = 0; i < DEBTS.length; i++) { if (DEBTS[i].handle === h) { return true; } }
      return false;
   }
   // Retry every owned debt; a debt leaves the ledger only once each of its parts was released without a throw.
   function retryDebts() {
      for (var i = DEBTS.length - 1; i >= 0; i--) {
         var d = DEBTS[i];
         if (d.handle !== null) {
            try { clearInterval(d.handle); d.handle = null; } catch (e) {}
         }
         for (var n = d.nodes.length - 1; n >= 0; n--) {
            try { unbindNode(d.nodes[n], d.onIn, d.onOut); d.nodes.splice(n, 1); } catch (e2) {}
         }
         if (d.handle === null && d.nodes.length === 0) {
            DEBTS.splice(i, 1);
            counters.debts_retired++;
         }
      }
   }
   // Retire one interval handle owned by `view`'s owner. Returns true when released; a throw becomes a debt.
   function retire(h, view, where) {
      try { clearInterval(h); }
      catch (e) {
         fault(where, e);
         if (!hasHandleDebt(h)) { addDebt({ handle: h, nodes: [], onIn: null, onOut: null }); }
         return false;
      }
      mirrorClear(view, h);
      return true;
   }
   function foreignFocusHandlers(nodes) {
      for (var i = 0; i < nodes.length; i++) {
         var ev = $._data(nodes[i], 'events');
         if (!ev) { continue; }
         if ((ev.focusin && ev.focusin.length) || (ev.focusout && ev.focusout.length)) { return true; }
      }
      return false;
   }

   // ---- focus events and the interval ---------------------------------------------------------------------------
   function cancelOwn(rec, why) {
      rec.gen++;
      var h = rec.handle;
      if (h === null) { return; }
      var carried = rec.carried;
      rec.handle = null;
      rec.carried = 0;
      if (retire(h, rec.view, why) && carried > 0) {
         receipt(why, 'a pending hide carried through ' + carried + ' rebuild(s) was retired by its owner; ACE :1550 would have orphaned it');
      }
   }
   function onFocusIn(rec) {
      var view = rec.view;
      if (rec.closed || dead(view)) { return; }
      counters.focusins++;
      cancelOwn(rec, 'refocus');
      view.set('showSearchSettings', true);
   }
   function onFocusOut(rec) {
      var view = rec.view;
      if (rec.closed || dead(view)) { return; }
      counters.focusouts++;
      cancelOwn(rec, 'blur');
      var g = rec.gen;
      var h = null;
      h = setInterval(function () { tick(rec, h, g); }, 100);
      rec.handle = h;
      rec.carried = 0;
      view._focusCheckIntervalID = h;
   }
   function tick(rec, h, g) {
      counters.ticks++;
      if (DEBTS.length) { retryDebts(); }
      var view = rec.view;
      if (rec.closed || rec.gen !== g || rec.handle !== h || dead(view) || view[MARK] !== rec) {
         // stale: retire exactly the captured handle; a newer handle or field is never touched
         counters.stale_ticks++;
         if (rec.handle === h) { rec.handle = null; rec.carried = 0; }
         retire(h, view, 'stale tick');
         return;
      }
      if (stonehearth_ace.isMouseDown()) { counters.waits++; return; }
      var carried = rec.carried;
      rec.handle = null;
      rec.carried = 0;
      var released = retire(h, view, 'tick');
      counters.hides++;
      if (released && carried > 0) {
         receipt('hide', 'a pending hide carried through ' + carried + ' rebuild(s) hid once and retired its own interval; ACE :1550 would have orphaned it');
      }
      view.set('showSearchSettings', false);
   }

   // ---- lifecycle -------------------------------------------------------------------------------------------------
   // Marks the owner closed first, then releases our interval and handlers and drops node/view references. A part
   // that fails to release stays referenced in one debt (no false release, no lost reference).
   function closeOwner(rec, where) {
      if (rec.closed) { return; }
      rec.closed = true;
      rec.gen++;
      counters.closes++;
      var view = rec.view;
      var debt = { handle: null, nodes: [], onIn: rec.onIn, onOut: rec.onOut };
      var h = rec.handle;
      var carried = rec.carried;
      rec.handle = null;
      rec.carried = 0;
      if (h !== null) {
         try {
            clearInterval(h);
            mirrorClear(view, h);
            if (carried > 0) {
               receipt('close', 'a pending hide carried through ' + carried + ' rebuild(s) was retired at willDestroyElement; ACE :1550 would have orphaned it');
            }
         } catch (e) {
            if (!hasHandleDebt(h)) { debt.handle = h; }
            fault(where + ' (interval)', e);
         }
      }
      for (var i = 0; i < rec.nodes.length; i++) {
         try { unbindNode(rec.nodes[i], rec.onIn, rec.onOut); }
         catch (e2) {
            debt.nodes.push(rec.nodes[i]);
            fault(where + ' (handlers)', e2);
         }
      }
      rec.nodes = [];
      rec.view = null;
      if (debt.handle !== null || debt.nodes.length > 0) { addDebt(debt); }
   }
   // An OWN willDestroyElement slot: reached whichever class chain the instance has, and delegating exactly once to
   // the slot it shadows (an earlier own slot, else the class chain read at call time).
   function installSlot(view) {
      var had = hasOwn(view, 'willDestroyElement');
      var prior = had ? view.willDestroyElement : null;
      var slot = function () {
         if (DEBTS.length) { retryDebts(); }   // earlier debts only; this view's own debt waits for a later event
         var rec = ownedRecord(this);
         if (rec && !rec.closed) {
            try { closeOwner(rec, 'willDestroyElement'); }
            catch (e) { fault('willDestroyElement', e); }
         }
         if (had) { return prior.apply(this, arguments); }
         return Object.getPrototypeOf(this).willDestroyElement.apply(this, arguments);
      };
      slot.aocV683Slot = true;
      view.willDestroyElement = slot;
      view[SLOT] = true;
   }
   function writableSlot(obj, name) {
      var d = Object.getOwnPropertyDescriptor(obj, name);
      return !d || (hasOwn(d, 'value') && d.writable === true && d.configurable === true);
   }
   // Admission (first owned build, or a new element after a closed owner). Everything is preflighted before the
   // first write; a refusal leaves the view on ACE's verbatim focus block.
   function admit(view, prev) {
      if (!Object.isExtensible(view)) { return null; }
      var names = [MARK, SLOT, '_focusCheckIntervalID', 'willDestroyElement'];
      for (var i = 0; i < names.length; i++) { if (!writableSlot(view, names[i])) { return null; } }
      if (typeof view.willDestroyElement !== 'function') { return null; }
      var rec = { aocV683: true, view: view, nodes: [], handle: null, gen: prev ? prev.gen + 1 : 0, closed: false,
                  carried: 0, onIn: null, onOut: null };
      rec.onIn = function (e) { onFocusIn(rec, e); };
      rec.onOut = function (e) { onFocusOut(rec, e); };
      if (!hasOwn(view, SLOT)) { installSlot(view); }
      view[MARK] = rec;
      if (!prev) { view._focusCheckIntervalID = null; }
      counters[prev ? 'readmitted' : 'admitted']++;
      return rec;
   }
   // Same node: no-op for the pair. Node change: our functions leave the old node and the same pair is bound on the
   // new one. The pending hide (rec.handle) is never touched here.
   function placePair(rec, nodes) {
      var moved = false, added = false;
      for (var i = rec.nodes.length - 1; i >= 0; i--) {
         var old = rec.nodes[i];
         if (nodes.indexOf(old) >= 0) { continue; }
         try { unbindNode(old, rec.onIn, rec.onOut); }
         catch (e) {
            fault('node change', e);
            addDebt({ handle: null, nodes: [old], onIn: rec.onIn, onOut: rec.onOut });
         }
         rec.nodes.splice(i, 1);
         moved = true;
      }
      for (var j = 0; j < nodes.length; j++) {
         if (rec.nodes.indexOf(nodes[j]) >= 0) { continue; }
         bindNode(nodes[j], rec.onIn, rec.onOut);
         rec.nodes.push(nodes[j]);
         counters.binds++;
         added = true;
      }
      if (moved) { counters.node_moves++; } else if (!added) { counters.pair_noops++; }
   }

   // ACE show_team_workshop.js:1550-1570, verbatim: the focus block for a view this module does not own.
   function stockFocusBlock(self) {
      self._focusCheckIntervalID = null;
      self.$('#searchContainer').focusin(function (e) {
         self.set('showSearchSettings', true);
         if (self._focusCheckIntervalID != null) {
            clearInterval(self._focusCheckIntervalID);
            self._focusCheckIntervalID = null;
         }
      });
      self.$('#searchContainer').focusout(function (e) {
         if (self._focusCheckIntervalID != null) {
            clearInterval(self._focusCheckIntervalID);
            self._focusCheckIntervalID = null;
         }
         self._focusCheckIntervalID = setInterval(function () {
            if (!stonehearth_ace.isMouseDown()) {
               clearInterval(self._focusCheckIntervalID);
               self._focusCheckIntervalID = null;
               self.set('showSearchSettings', false);
            }
         }, 100);
      });
   }

   // Called by the replica at the position of ACE's focus block :1549-1570.
   function focusOwner(self) {
      if (DEBTS.length) { retryDebts(); }
      var rec = ownedRecord(self);
      var $c = self.$('#searchContainer');
      var nodes = [];
      if ($c) { for (var i = 0; i < $c.length; i++) { nodes.push($c[i]); } }
      if (!rec || rec.closed) {
         if (!armed || dead(self) || (!rec && hasOwn(self, '_focusCheckIntervalID')) || foreignFocusHandlers(nodes)) {
            counters.stock_builds++;
            return stockFocusBlock(self);
         }
         var next = admit(self, rec);
         if (!next) {
            counters.refused++;
            counters.stock_builds++;
            return stockFocusBlock(self);
         }
         rec = next;
      }
      counters.owned_builds++;
      if (rec.handle !== null) {
         // a rebuild with a live pending hide: ACE :1550 would have dropped this handle here
         rec.carried++;
         counters.carried++;
      }
      placePair(rec, nodes);
   }

   // Replica of ACE _build_workshop_ui (:1468-1647). ONE change: :1549-1570 -> focusOwner(self).
   var BUILD = function () {
      var self = this;

      if (!self.$("#craftWindow")) {
         return;
      }

      self._buildOrderList(self.$('#orderList'), self.get('model.order_list.orders'));
      var secondaryOrders = self.get('model.order_list.secondary_orders');
      var autoCraftOrders = self.get('model.order_list.auto_craft_orders');
      self._buildOrderList(self.$('#secondaryOrderList'),
         (secondaryOrders && secondaryOrders.length > 0) || (autoCraftOrders && autoCraftOrders.length > 0));

      //build the order list(s) on the order tab
      self._ordersTableSortable('#makeOrdersTable');
      self._ordersTableSortable('#secondaryOrdersTable');
      self._ordersTableSortable('#autoCraftOrdersTable');

      $(document).on('keyup.show_team_workshop keydown.show_team_workshop', function (e) {
         self._updateCraftInsertShown();
      });

      self.$("#craftButton").hover(function () {
         $(this).find('#craftButtonLabel').fadeIn();
         self.HOVERING_CRAFT_BUTTON = true;
         self.set('insertRecipePortrait', self.get('currentRecipe.portrait'));
         self._updateCraftInsertShown();
      }, function () {
         $(this).find('#craftButtonLabel').fadeOut();
         self.HOVERING_CRAFT_BUTTON = false;
         self._updateCraftInsertShown();
      });

      self.$(".category").on({
         mouseenter: function () {
            var recipe = self._getOrCalculateRecipeData($(this).attr('recipe_key'));
            if (recipe) {
               self.HOVERING_ITEM = true;
               self._hoveredRecipeIsAutoCraft = recipe.is_auto_craft;
               self.set('insertRecipePortrait', recipe.portrait);
               self._updateCraftInsertShown();
            }
         },
         mouseleave: function () {
            self.HOVERING_ITEM = false;
            self._updateCraftInsertShown();
         }
      }, '.itemContainer');

      var tooltip = App.tooltipHelper.createTooltip(
         i18n.t('stonehearth_ace:ui.game.show_workshop.craft_button.title'),
         i18n.t('stonehearth_ace:ui.game.show_workshop.craft_button.description'));
      self.$('#craftButton').tooltipster({
         delay: 1000,
         content: $(tooltip)
      });

      // Perform filter after keyup to ensure that key has already been applied
      self.searchInput = self.$('#searchInput');
      self.searchInput.keydown(function (e) {
         if (e.key == 'Escape') {
            e.stopPropagation();
         }
      });
      self.searchInput.keyup(function (e) {
         if (e.key == 'Escape') {
            self.searchInput.val('');
            e.stopPropagation();
         }

         var search = $(this).val().toLowerCase();
         self._curSearchTerm = search;

         self._applySearchFilter();

         if (e.key == 'Enter' || e.key == 'Escape') {
            self.searchInput.blur();
            self.$('#searchContainer').blur();
         }
      });

      // V-683: ACE's focus block (:1549-1570) is owned per view (focusOwner above).
      focusOwner(self);

      App.guiHelper.addTooltip(self.$('#searchTitleDiv'), 'stonehearth_ace:ui.game.show_workshop.search_title_description');
      App.guiHelper.addTooltip(self.$('#searchDescriptionDiv'), 'stonehearth_ace:ui.game.show_workshop.search_description_description');
      App.guiHelper.addTooltip(self.$('#searchIngredientsDiv'), 'stonehearth_ace:ui.game.show_workshop.search_ingredients_description');
      App.guiHelper.addTooltip(self.$('#searchJobsDiv'), 'stonehearth_ace:ui.game.show_workshop.search_jobs_description');

      //App.tooltipHelper.createDynamicTooltip(self.$('[title]'));
      App.guiHelper.createDynamicTooltip(self.$('#recipeItems'), '.interactionOverlay', function ($el) {
         var key = $el.parent().attr('recipe_key');
         var recipe = self._getOrCalculateRecipeData(key);
         var jobAlias = self.get('model.alias');
         var options = {
            recipe_key: jobAlias + "|" + key,
            display_name: recipe.display_name,
            description: recipe.description,
         };
         if (recipe.product_stacks) {
            options.self = { 'stonehearth:stacks': { stacks: recipe.product_stacks } };
         }
         var tooltip = $(App.guiHelper.createUriTooltip(recipe.product_uri, options));

         // if the recipe has already-queued orders, show them in the tooltip
         var queuedOrders = self._orderRecipeMap[key];
         if (queuedOrders) {
            // show the total number of orders; also show the total make amount and the max maintain amount
            var totalOrders = queuedOrders.length;
            var totalMakeAmount = 0;
            var maxMaintainAmount = 0;
            for (var i = 0; i < totalOrders; i++) {
               var order = queuedOrders[i];
               if (order.condition && order.condition.type) {
                  if (order.condition.type == 'maintain') {
                     maxMaintainAmount = Math.max(maxMaintainAmount, order.condition.at_least);
                  }
                  else {
                     totalMakeAmount += order.condition.remaining;
                  }
               }
            }

            if (totalMakeAmount > 0 || maxMaintainAmount > 0) {
               var queuedOrdersString = i18n.t('stonehearth_ace:ui.game.show_workshop.tooltip_queued_orders', { count: totalOrders });
               var div = `<div class='stat verticalSpacer'>${queuedOrdersString}`;
               if (totalMakeAmount > 0) {
                  div += `<div class='indented'>${i18n.t('stonehearth_ace:ui.game.show_workshop.tooltip_total_make_amount', { amount: totalMakeAmount })}</div>`;
               }
               if (maxMaintainAmount > 0) {
                  div += `<div class='indented'>${i18n.t('stonehearth_ace:ui.game.show_workshop.tooltip_max_maintain_amount', { amount: maxMaintainAmount })}</div>`;
               }

               tooltip.append($(div + '</div>'));
            }
         }

         return tooltip;
      });

      App.guiHelper.createDynamicTooltip(self.$('#craftingWindow'), '.statusSign', function ($el) {
         var id = $el.attr('id');
         var title, text;
         if (id == 'secondaryListStatusSign') {
            title = 'stonehearth_ace:ui.game.show_workshop.status_sign.secondary_list_title';
            text = 'stonehearth_ace:ui.game.show_workshop.status_sign.secondary_list_description';
         }
         else {
            title = 'stonehearth_ace:ui.game.show_workshop.status_sign.title';
            text = 'stonehearth_ace:ui.game.show_workshop.status_sign.description';
         }
         return $(App.tooltipHelper.createTooltip(i18n.t(title), i18n.t(text)));
      });

      // Select the first recipe if currentRecipe isn't set.
      // Current recipe can be set by autotest before we reach this point.
      if (!this.currentRecipe) {
         this._selectFirstValidRecipe();
      }
   };

   api.build = BUILD;
   api.candidate = { fnv: CANDIDATE.fnv, len: CANDIDATE.len };
   api.ace = { fnv: ACE_BUILD.fnv, len: ACE_BUILD.len };
   api.signatureOf = signatureOf;
   api.isOwned = function (view) { var r = ownedRecord(view); return !!(r && !r.closed); };

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthTeamCrafterView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthTeamCrafterView is not an Ember class'); }
      var P = C.proto();
      var live = P._build_workshop_ui;
      if (live === BUILD) { return skip('already applied (the prototype carries this build)', 'installed'); }
      if (!matches(ACE_BUILD, live)) { return skip('_build_workshop_ui body signature differs: read ' + describeBody(live)); }
      if (!matches(CANDIDATE, BUILD) || !matches(STOCK_BLOCK, stockFocusBlock)) {
         return skip('own replica pin differs: read ' + signatureOf(BUILD) + ' / ' + signatureOf(stockFocusBlock));
      }
      if (typeof P.willDestroyElement !== 'function') { return skip('willDestroyElement missing on the workshop class'); }
      var mouse = window.stonehearth_ace && window.stonehearth_ace.isMouseDown;
      if (!matches(MOUSE, mouse)) { return skip('stonehearth_ace.isMouseDown body signature differs: read ' + describeBody(mouse)); }
      if (typeof $ !== 'function' || typeof $._data !== 'function' || !$.fn || typeof $.fn.on !== 'function' || typeof $.fn.off !== 'function') {
         return skip('jQuery event internals missing');
      }
      var d = Object.getOwnPropertyDescriptor(P, '_build_workshop_ui');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype build slot is not a plain writable value'); }
      try {
         P._build_workshop_ui = BUILD;
         if (C.proto()._build_workshop_ui !== BUILD) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._build_workshop_ui === BUILD) { P._build_workshop_ui = live; } } catch (e2) {}
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      armed = true;
      counters.installed = 1;
      counters.install_state = 'installed';
      try {
         var ws = (App.workshopManager && App.workshopManager.workshops) || {};
         for (var k in ws) {
            if (!hasOwn(ws, k) || !ws[k]) { continue; }
            counters.existing_views++;
            if (hasOwn(ws[k], '_focusCheckIntervalID')) { counters.existing_stock++; }
         }
      } catch (e3) {}
      jslog(TAG + ' INSTALLED (ACE _build_workshop_ui ' + ACE_BUILD.fnv + '/' + ACE_BUILD.len + ' -> replica '
         + CANDIDATE.fnv + '/' + CANDIDATE.len + ' with the focus block owned per view: one namespaced pair, the pending '
         + 'hide kept through rebuilds, own willDestroyElement release; existing workshops ' + counters.existing_views
         + ' (' + counters.existing_stock + ' already built stock, kept stock); default on since its fix/control cells '
         + '(C720); kill switch mods.aoc.v683_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell drive it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply --------------
   var attempts = 0;
   var bridgeWaits = 0;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthTeamCrafterView && window.stonehearth_ace) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('workshop class never became ready'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) {
            if (attempts < 3) { setTimeout(gate, 1000); return; }
            skip('master gate unanswered -- fail-closed');
            return;
         }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v683_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v683_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e308f05 */
