(window._aocUiEntries = window._aocUiEntries || []).push('v1035_ui');
// V-1035, V-1036, V-1040 (Codex G-1290..G-1293, CR-346 exact forms; client page only, no save state; kill switches
// mods.aoc.v1035_fix, v1036_fix, v1040_fix, default on). Three behaviour-identical interface savings:
//
// V-1035 ACE's SettingsView._categorizeKeyBindings (settings.js:973-1017) builds and translates a row for every binding
// inside every category and then filters: about 12 x 170 rows and translations where 170 suffice. Fix (body pinned,
// same observed path through the class's own reopen, so R-166's suspension by method name keeps working): a binding
// whose (category || '') != categoryId returns a marker before its row object and translation, and the existing filter
// also drops the marker. Same loose comparison, order, sort, single name RPC and single set.
//
// V-1036 ACE's party member row and roster row (party_editor.js:100-137, 193-233) expand child traces no reader uses.
// Fix (components pinned): the member row stops expanding party_member.party.stonehearth:party, the roster row stops
// expanding job.curr_job_controller and party_member.party.stonehearth:party. Every template, JS and locale path still
// resolves to the same value; removePartyMember's call target becomes the raw URI, which radiant.call_objv sends exactly
// as it sends the expanded object's __self. Applies to rows created after the install.
//
// V-1040 ACE's StonehearthTeamCrafterView._updateDetailedOrderList (show_team_workshop.js:2162-2241) compares the
// status cell's text with failedRequirements, which carries '<br>' markup, so an unchanged status is rewritten with
// .html() on every refresh. Fix (body pinned, the replica below is ACE's text line for line; its one template literal is
// written as concatenation with String()): when the original would write, the write is skipped only if exactly one
// status cell already serialises to exactly that string, the string is plain text and '<br>' only, and the cell's
// children are the same text/BR nodes parsing it would give, none carrying jQuery data.
//
// One bounded DELIVERED row per ID the first time a natural use avoided work; cell traffic (window._aocV1035.cell_active)
// is booked separately. Unknown shapes keep the original. ES5. (V-1041, the same batch, is client Lua:
// aoc/patches/v1041_nameoverlay.lua.)
(function () {
   var TAG = '[aoc] PATCH ';
   var KEYS = ['v1035_fix', 'v1036_fix', 'v1040_fix'];
   var counters = {
      v1035: { install_state: 'none', runs: 0, rows_skipped: 0, cell_rows_skipped: 0, delivered: 0 },
      v1036: { install_state: 'none', member_rows: 0, roster_rows: 0, paths_dropped: 0, cell_paths_dropped: 0, delivered: 0 },
      v1040: { install_state: 'none', would_write: 0, kept: 0, written: 0, cell_kept: 0, delivered: 0 },
      v1441: { indexed: 0 }
   };
   var api = window._aocV1035 = { counters: counters, cell_active: false, pins: {}, original: {}, on: {} };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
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
   function signatureOf(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   api.signatureOf = signatureOf;
   // Ember 1.8 wraps a method that overrides one (superWrapper.wrappedFunction)
   function holds(fn, body) { return fn === body || !!(fn && fn.wrappedFunction === body); }
   api.holds = holds;

   // ---------------------------------------------------------------------------------------------------------- V-1035
   // ACE 0.9.6.22 settings.js :973-1017
   var PIN_1035 = '58130ab3/1396';
   api.pins.v1035 = PIN_1035;
   var SKIP_ROW = {};

   function rowsSkipped(n) {
      var c = counters.v1035;
      c.runs++;
      if (api.cell_active === true) { c.cell_rows_skipped += n; return; }
      c.rows_skipped += n;
      if (n > 0 && c.delivered === 0) {
         c.delivered = 1;
         jslog('[aoc] V1035 DELIVERED #1 the Controls tab built and translated ' + n + ' fewer binding rows (each binding once, in its own category)');
      }
   }

   // settings.js:973-1017; the binding map returns SKIP_ROW for another category before the row and its translation
   var BODY_1035 = function () {
      var self = this;
      var bindings = self.get('keyBindings');

      var combos = [];
      _.each(bindings, function (hotkeyDefinition) {
         combos.push(hotkeyDefinition.combo1);
         combos.push(hotkeyDefinition.combo2);
      });
      App.hotkeyManager.getPrettyKeyComboNames(combos).done(function (names) {
         var comboNames = {};
         _.each(Object.keys(bindings), function (bindingId, i) {
            comboNames[bindingId] = {combo1: names[i * 2] || '', combo2: names[i * 2 + 1] || ''};
         });

         var compareOrdinal = function (a, b) {
            return (a.ordinal || 0) - (b.ordinal || 0);
         };
         var categories = App.hotkeyManager.getHotkeyCategories();
         categories[''] = {
            displayName: 'i18n(stonehearth:ui.shell.settings.controls_tab.key_category_names.other)',
            ordinal: Infinity
         };
         var skipped = 0;
         self.set('categorizedKeyBindings', _.map(categories, function (categoryDefinition, categoryId) {
            return {
               name: i18n.t(categoryDefinition.displayName),
               ordinal: categoryDefinition.ordinal,
               keys: _.map(bindings, function (hotkeyDefinition, bindingId) {
                  if ((hotkeyDefinition.category || '') != categoryId) {
                     skipped++;
                     return SKIP_ROW;
                  }
                  return {
                     id: bindingId,
                     categoryId: hotkeyDefinition.category,
                     ordinal: hotkeyDefinition.ordinal,
                     name: i18n.t(hotkeyDefinition.displayName),
                     combo1: comboNames[bindingId].combo1,
                     combo2: comboNames[bindingId].combo2,
                  };
               }).filter(function (binding) {
                  return binding !== SKIP_ROW && (binding.categoryId || '') == categoryId;
               }).sort(compareOrdinal)
            }
         }).filter(function (category) {
            return !_.isEmpty(category.keys);
         }).sort(compareOrdinal));
         rowsSkipped(skipped);
      });
   };
   api.replica1035 = BODY_1035;

   function install1035() {
      var V = window.App && App.SettingsView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return 'SettingsView is not an Ember class'; }
      if (typeof Ember.observer !== 'function') { return 'Ember.observer missing'; }
      var live = V.proto()._categorizeKeyBindings;
      if (holds(live, BODY_1035)) { return 'already applied'; }
      if (signatureOf(live) !== PIN_1035) { return '_categorizeKeyBindings differs: read ' + signatureOf(live); }
      var obs = live.__ember_observes__;
      if (!obs || obs.length !== 1 || obs[0] !== 'keyBindings') { return '_categorizeKeyBindings observes other paths'; }
      V.reopen({ _categorizeKeyBindings: Ember.observer('keyBindings', BODY_1035) });
      V.proto();   // flush the lazy reopen now
      if (!holds(V.proto()._categorizeKeyBindings, BODY_1035)) { return 'reopen did not land'; }
      api.original.v1035 = live;
      return null;
   }

   // ---------------------------------------------------------------------------------------------------------- V-1036
   // ACE 0.9.6.22 party_editor.js :106-116 and :199-211, as JSON
   var ROWS_1036 = [
      { cls: 'StonehearthPartyMemberRowView', count: 'member_rows', dropped: 1,
        pin: '{"stonehearth:unit_info":{},"stonehearth:job":{"job_uri":{}},"stonehearth:party_member":{"party":{"stonehearth:party":{}}}}',
        fix: function () {
           return { 'stonehearth:unit_info': {}, 'stonehearth:job': { 'job_uri': {} }, 'stonehearth:party_member': { 'party': {} } };
        } },
      { cls: 'StonehearthPartyEditorEditRosterRowView', count: 'roster_rows', dropped: 2,
        pin: '{"stonehearth:unit_info":{},"stonehearth:job":{"curr_job_controller":{},"job_uri":{}},"stonehearth:party_member":{"party":{"stonehearth:unit_info":{},"stonehearth:party":{}}}}',
        fix: function () {
           return { 'stonehearth:unit_info': {}, 'stonehearth:job': { 'job_uri': {} },
                    'stonehearth:party_member': { 'party': { 'stonehearth:unit_info': {} } } };
        } }
   ];
   api.pins.v1036 = [ROWS_1036[0].pin, ROWS_1036[1].pin];

   function rowCounter(row) {
      return function () {
         try {
            var c = counters.v1036;
            c[row.count]++;
            if (api.cell_active === true) { c.cell_paths_dropped += row.dropped; return; }
            c.paths_dropped += row.dropped;
            if (c.delivered === 0) {
               c.delivered = 1;
               jslog('[aoc] V1036 DELIVERED #1 a party ' + (row.dropped === 1 ? 'member' : 'roster') + ' row was traced without the child expansions no reader uses (' + row.dropped + ' fewer)');
            }
         } catch (e) {}
      };
   }

   function install1036() {
      if (typeof Ember.on !== 'function') { return 'Ember.on missing'; }
      var classes = [];
      for (var i = 0; i < ROWS_1036.length; i++) {
         var row = ROWS_1036[i];
         var V = window.App && App[row.cls];
         if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return row.cls + ' is not an Ember class'; }
         var live = V.proto().components;
         var read;
         try { read = JSON.stringify(live); } catch (e) { read = 'unserialisable'; }
         if (live && live._aocV1036) { return 'already applied'; }
         if (read !== row.pin) { return row.cls + '.components differs: read ' + String(read).slice(0, 160); }
         classes.push({ V: V, row: row, live: live });
      }
      api.original.v1036 = {};
      for (var k = 0; k < classes.length; k++) {
         var c = classes[k];
         var comps = c.row.fix();
         // a marker that JSON.stringify and the trace's key walk do not see
         Object.defineProperty(comps, '_aocV1036', { value: true, enumerable: false });
         c.V.reopen({ components: comps, _aocV1036Row: Ember.on('init', rowCounter(c.row)) });
         c.V.proto();
         if (c.V.proto().components !== comps) { return c.row.cls + ': reopen did not land'; }
         api.original.v1036[c.row.cls] = c.live;
      }
      return null;
   }

   // ---------------------------------------------------------------------------------------------------------- V-1040
   // ACE 0.9.6.22 show_team_workshop.js :2162-2241
   var PIN_1040 = '5b02165b/2663';
   api.pins.v1040 = PIN_1040;
   // text without markup, entities, CR or NUL (all of which parsing or serialising would change), '<br>' between
   var INERT = /^[^<>&\r\0]*(<br>[^<>&\r\0]*)*$/;

   // true when $status.html(text) would give the cell the DOM it already has
   function statusKept($status, text) {
      var c = counters.v1040;
      c.would_write++;
      var kept = false;
      try {
         if (typeof text === 'string' && $status.length === 1 && INERT.test(text) && $status[0].innerHTML === text) {
            kept = true;
            var kids = $status[0].childNodes, prevText = false;
            for (var k = 0; k < kids.length && kept; k++) {
               var n = kids[k];
               if (n.nodeType === 3) {
                  kept = !prevText && n.data.length > 0;
                  prevText = true;
               } else {
                  kept = n.nodeType === 1 && n.nodeName === 'BR' && n.attributes.length === 0 && n.childNodes.length === 0;
                  prevText = false;
               }
               if (kept && jQuery.hasData(n)) { kept = false; }
            }
         }
      } catch (e) {
         kept = false;
      }
      if (!kept) { c.written++; return false; }
      if (api.cell_active === true) { c.cell_kept++; return true; }
      c.kept++;
      if (c.delivered === 0) {
         c.delivered = 1;
         jslog('[aoc] V1040 DELIVERED #1 a workshop order status that had not changed was left in place instead of rebuilt');
      }
      return true;
   }
   api.statusKept = statusKept;

   // V-1441 (kill switch mods.aoc.v1441_fix, default on; read with this module's gates; inside V-1040's copy below): the
   // body looked up each order's row and list item with an attribute selector over the whole workshop view, every
   // order on every hover in and out (O(n^2); 3 ms a hover with 25 rows in Ottoman's kitchen, 79 % of it outside the
   // requirement check, cells_fix_20261201_100049). Both lookups now come from one pass over the view's rows and items,
   // keyed by the same attribute values, in document order: the same elements, since the loop adds, removes or renames
   // no row or item.
   function indexRows(self) {
      var rows = {}, items = {};
      self.$('.orderListRow').each(function () { var k = String(this.getAttribute('data')); (rows[k] = rows[k] || []).push(this); });
      self.$('.orderListItem').each(function () { var k = String(this.getAttribute('data-orderid')); (items[k] = items[k] || []).push(this); });
      counters.v1441.indexed++;
      return { rows: rows, items: items };
   }
   api.indexRows = indexRows;

   // show_team_workshop.js:2162-2241; only the status write is guarded (and, V-1441, the two lookups indexed)
   var BODY_1040 = function (orderList, orders) {
      var self = this;
      if (!orders || !self.$('.orderListItem') || !self._recipeListInitialized) {
         return;
      }
      var ix = api.v1441 === true ? indexRows(self) : null;
      for (var i = 0; i < orders.length; i++) {
         var order = orders[i];
         if (!order || !order.recipe || !order.recipe.recipe_key) {
            //can happen if the recipe is being destroyed as the update happens
            return;
         }
         var recipe = self._getOrCalculateRecipeData(order.recipe.recipe_key);
         if (!recipe) {
            //can happen if the recipe is being destroyed as the update happens
            return;
         }

         //var recipe = order.recipe;
         var orderListRow = ix ? $(ix.rows[String(orders[i].id)] || []) : self.$('.orderListRow[data ="' + orders[i].id + '"]');
         var orderListItem = ix ? $(ix.items[String(order.id)] || []) : self.$('.orderListItem[data-orderid = "' + order.id + '"]');
         var $issueIcon = orderListItem.find('.issueIcon');
         //var $interactionOverlay = orderListItem.find('.interactionOverlay');

         var failedRequirements = "";
         // Only calculate failed requirements if this recipe isn't currently being processed (stonehearth.constants.crafting_status.CRAFTING = 3)
         if (order.order_progress != 3 && order.curr_crafters.length == 0) {
            failedRequirements = self._calculate_failed_requirements(recipe);
         }
         var currentText = orderListRow.find('.orderListRowCraftingStatus').text();
         if (failedRequirements != currentText) {
            var $statusCell = orderListRow.find('.orderListRowCraftingStatus');
            if (!statusKept($statusCell, failedRequirements)) {
               $statusCell.html(failedRequirements);
            }
         }
         if (failedRequirements != "") {
            //display a badge on the RHS order list also
            $issueIcon.show();
         } else {
            //remove any badge on the RHS order list
            $issueIcon.hide();
         }

         //if we have a curr crafter, show their portrait
         var curCrafters = order.curr_crafters;
         if (curCrafters.length > 0) {
            // if the recipe for this order indicates it's an auto-craft recipe,
            // then it can only be performed by an auto-crafter, so just show the entity icon
            for (j = 0; j < curCrafters.length; j++) {
               var crafter = curCrafters[j];
               var crafterDiv = orderListRow.find(".workerPortrait[crafter_id='" + String(crafter.__self) + "']");
               if (crafterDiv.length > 0) {
                  if (recipe.is_auto_craft) {
                     var catalogData = crafter && App.catalog.getCatalogData(crafter.uri);
                     crafterDiv.attr('src', catalogData && catalogData.icon);
                  }
                  else {
                     crafterDiv.attr('src', '/r/get_portrait/?type=headshot&animation=idle_breathe.json&entity=' + crafter.__self);
                  }
               }
            }
         }

         // if this order should be highlighted, highlight it
         var highlighted = false;
         if (self.highlightType && !self._isModifyingOrder) {
            for (var j = 0; j < self.highlightedOrders.length; j++) {
               var o = self.highlightedOrders[j];
               if (o == order.__self) {
                  orderListItem.addClass(self.highlightType);
                  highlighted = true;
                  break;
               }
            }
         }

         if (!highlighted) {
            orderListItem.removeClass('buildingHighlighted craftHighlighted');
         }
      }

      self._updateButtonStates(orderList);
   };
   api.replica1040 = BODY_1040;

   function install1040() {
      var V = window.App && App.StonehearthTeamCrafterView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return 'TeamCrafterView is not an Ember class'; }
      if (typeof jQuery !== 'function' || typeof jQuery.hasData !== 'function') { return 'jQuery.hasData missing'; }
      var live = V.proto()._updateDetailedOrderList;
      if (holds(live, BODY_1040)) { return 'already applied'; }
      if (signatureOf(live) !== PIN_1040) { return '_updateDetailedOrderList differs: read ' + signatureOf(live); }
      V.reopen({ _updateDetailedOrderList: BODY_1040 });
      V.proto();
      if (!holds(V.proto()._updateDetailedOrderList, BODY_1040)) { return 'reopen did not land'; }
      api.original.v1040 = live;
      return null;
   }

   // ---------------------------------------------------------------------------------------------------------- install
   var INSTALLERS = {
      v1035_fix: { fn: install1035, c: counters.v1035, cls: 'SettingsView',
                   text: 'the Controls tab builds and translates each key binding once, in its own category' },
      v1036_fix: { fn: install1036, c: counters.v1036, cls: 'StonehearthPartyEditorEditRosterRowView',
                   text: 'party member and roster rows do not expand the child traces no reader uses' },
      v1040_fix: { fn: install1040, c: counters.v1040, cls: 'StonehearthTeamCrafterView',
                   text: 'an unchanged workshop order status is not rebuilt with identical markup' }
   };

   function skip(key, reason, state) {
      INSTALLERS[key].c.install_state = state || 'skipped';
      jslog(TAG + key + ' SKIPPED (' + reason + ')');
   }
   function tryInstall(key) {
      var inst = INSTALLERS[key];
      var why;
      try { why = inst.fn(); } catch (e) { why = 'install fault: ' + errText(e); }
      if (why) { skip(key, why, why === 'already applied' ? 'installed' : 'skipped'); return; }
      inst.c.install_state = 'installed';
      api.on[key] = true;
      jslog(TAG + key + ' INSTALLED (' + inst.text + '; default on, kill switch mods.aoc.' + key + '=false)');
   }

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function ready(key) {
      var cls = INSTALLERS[key].cls;
      return !!(window.Ember && window.App && App[cls] && typeof App[cls].proto === 'function');
   }
   function waitReady(tries, pending) {
      var left = [];
      for (var i = 0; i < pending.length; i++) {
         if (ready(pending[i])) { tryInstall(pending[i]); } else { left.push(pending[i]); }
      }
      if (!left.length) { return; }
      if (tries >= 90) {
         for (var k = 0; k < left.length; k++) { skip(left[k], INSTALLERS[left[k]].cls + ' never became available'); }
         return;
      }
      setTimeout(function () { waitReady(tries + 1, left); }, 1000);
   }
   function skipAll(reason) { for (var i = 0; i < KEYS.length; i++) { skip(KEYS[i], reason); } }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skipAll('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skipAll('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skipAll('patches_enabled=false -- disabled via config'); return; }
         // V-1441 rides on V-1040's copy: on unless its own switch is false (read once, like the others)
         query('mods.aoc.v1441_fix', function (ok, val) {
            api.v1441 = ok && val !== false;
            jslog(TAG + 'v1441_fix ' + (api.v1441 ? 'INSTALLED (the workshop order list finds its rows from one index per update; with v1040_fix; default on, kill switch mods.aoc.v1441_fix=false)'
               : 'SKIPPED (' + (ok ? 'kill switch mods.aoc.v1441_fix=false' : 'config reply missing -- fail-closed') + ')'));
         });
         var want = [];
         var i = 0;
         (function next() {
            if (i >= KEYS.length) { if (want.length) { waitReady(0, want); } return; }
            var key = KEYS[i++];
            query('mods.aoc.' + key, function (ok, val) {
               if (!ok) { skip(key, 'config reply missing -- fail-closed'); }
               else if (val === false) { skip(key, 'kill switch mods.aoc.' + key + '=false'); }
               else { want.push(key); }
               next();
            });
         })();
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c067aee9 */
