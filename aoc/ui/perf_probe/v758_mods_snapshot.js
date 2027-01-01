(window._aocUiEntries = window._aocUiEntries || []).push('v758_mods_snapshot');
// V-758 (blue CR-134, Codex G-1220): ACE's Mods screen (stonehearth_ace ui/shell/mods/mods.js 8452D2B2...) declares
// _installedModsList on the class prototype, and _updateModsList (:126-211) writes every reply entry into it (:195)
// without retiring absent keys: every mod radiant:get_all_mods ever returned during the page's life stays in one map
// shared by all Mods views. The per-type maps are reset when a request starts (:129-131), so a refresh in flight empties
// them and an older reply can still fill and publish them after a newer one.
//
// Fix (gate mods.aoc.v758_fix, default on, kill switch mods.aoc.v758_fix=false; client page only, no save state): a
// pinned replica of _updateModsList fills fresh local maps per request under a per-view generation. Only the latest
// request of a live view publishes; it assigns all four maps as the view's own slots together, before the two Ember
// setters, and re-checks the generation between them so a refresh started from an observer is not overwritten. A
// request without a reply leaves the last accepted maps in place. Per-entry handling, sorting and the RPC are stock,
// including the :177-178 branch that reads an undeclared elementId (it throws, as stock does).
// Folder names (a player's report, 2026-12-31): a mod without a Workshop id gets "opt_mod_" + its folder name as id, and
// the page puts that id into $() in :177, _multipleModNameEnabled and _applyMods. With a bracket in the name jQuery throws:
// the list stays empty. With a space or a dot the row's check box is not found, and leaving the page asks to turn the mod
// off. In the replica such characters stand in the id as their code between middle dots; every other id is stock's.
// Install: the pinned body on a plain writable prototype slot; anything else is SKIPPED and the page keeps the original.
// Bounded receipt: one `V758 DELIVERED #1` row the first time an accepted reply drops entries the view's previous reply
// had (stock keeps them in the shared map). Cell traffic (window._aocV758.cell_active, or an own _aocV758Cell === true on
// the view) is booked as cell_retired and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v758_fix';
   var GEN = '_aocV758Gen';
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, requests: 0, accepted: 0, stale: 0, dead: 0, nested: 0,
                    retired_keys: 0, cell_retired: 0, renamed_ids: 0, faults: 0, delivered: 0, delivered_names: 0 };
   var api = window._aocV758 = { counters: counters, cell_active: false, pins: null };
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   // the characters jQuery takes as part of a name stay (word characters, the hyphen, everything from U+00A0)
   function idPart(name) {
      return String(name).replace(/[^\w\-\u00a0-\uffff]/g, function (c) { return '\u00b7' + c.charCodeAt(0).toString(16) + '\u00b7'; });
   }
   function fault(where, e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' fault in ' + where + ': ' + errText(e)); }
   }

   // ---- body guard (the v162 form: normalized text, FNV-1a 32 + length) ------------------------------------------------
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
   var PIN = '78ab2576/2630';   // ACE mods.js _updateModsList :126-211
   api.pins = { _updateModsList: PIN };
   api.signatureOf = signatureOf;

   // ---- per-view generation ------------------------------------------------------------------------------------------
   function genOf(view) {
      var d = Object.getOwnPropertyDescriptor(view, GEN);
      return (d && hasOwn(d, 'value')) ? d.value : 0;
   }
   function nextGen(view) {
      var g = genOf(view) + 1;
      Object.defineProperty(view, GEN, { value: g, enumerable: false, configurable: true, writable: true });
      return g;
   }
   function ownTrue(o, k) {
      var d = Object.getOwnPropertyDescriptor(o, k);
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   // Entries of the view's previous accepted reply that the new one no longer has. Before the view's first accepted
   // reply its map is the shared prototype one, which is not this view's reply: nothing is counted.
   function retired(view, installed) {
      if (!hasOwn(view, '_installedModsList')) { return 0; }
      var prev = view._installedModsList;
      var n = 0;
      if (prev && typeof prev === 'object') {
         for (var k in prev) { if (hasOwn(prev, k) && !hasOwn(installed, k)) { n++; } }
      }
      return n;
   }
   function booked(view, n, total) {
      counters.retired_keys += n;
      if (api.cell_active === true || ownTrue(view, '_aocV758Cell')) { counters.cell_retired += n; return; }
      if (counters.delivered > 0) { return; }
      counters.delivered = 1;
      jslog('[aoc] V758 DELIVERED #1 the Mods screen retired ' + n + ' entr' + (n === 1 ? 'y' : 'ies') + ' its previous '
         + 'mod list had (' + total + ' in the new list; stock keeps every past entry in the shared class map)');
   }

   function bookedNames(view, n) {
      counters.renamed_ids += n;
      if (api.cell_active === true || ownTrue(view, '_aocV758Cell') || counters.delivered_names > 0) { return; }
      counters.delivered_names = 1;
      jslog('[aoc] V758 DELIVERED #1 the Mods screen listed ' + n + ' mod' + (n === 1 ? '' : 's') + ' whose folder name has characters a '
         + 'page id cannot hold (stock stops at a bracket and loses the check box at a space or a dot)');
   }

   // The replica of ACE mods.js _updateModsList :126-211. Lines marked "stock" are the original text with the four maps
   // read from the request's locals.
   var REPLICA = function () {
      var self = this;
      var generation = nextGen(self);
      var installed = {}, workshop = {}, unmanaged = {}, uploads = {};
      var renamed = 0;
      function current() { return !self.isDestroyed && !self.isDestroying && genOf(self) === generation; }
      counters.requests++;

      radiant.call('radiant:get_all_mods')
         .done(function(mods) {
            if (self.isDestroyed || self.isDestroying) { counters.dead++; return; }
            if (!current()) { counters.stale++; return; }
            radiant.each(mods, function(_, modData) {
                  // stock :136-193
                  var key = modData.name;
                  if (modData.steamFileId) {
                     modData.id = modData.steamFileId;
                  } else {
                     var part = idPart(key);   // stock: "opt_mod_" + key
                     if (part !== String(key)) { renamed++; }
                     modData.id = "opt_mod_" + part;
                  }
                  modData.typedId = modData.id + modData.modType;

                  if (modData.status == 0 && (key == 'rayyas_children' || key == 'northern_alliance')) {
                     modData.status = self.mod_status.REQUIRED;
                  }

                  if (modData.status != 0) {
                     modData.unavailable = true;
                     switch(modData.status) {
                        case self.mod_status.INVALID_MANIFEST:
                           modData.tooltip = i18n.t('stonehearth:ui.shell.settings.mods_tab.invalid_manifest');
                           modData.has_error = true;
                           break;
                        case self.mod_status.OUT_OF_DATE:
                           modData.tooltip = i18n.t('stonehearth:ui.shell.settings.mods_tab.out_of_date');
                           modData.has_error = true;
                           break;
                        case self.mod_status.DEFERRED_LOAD:
                           modData.tooltip = i18n.t('stonehearth:ui.shell.settings.mods_tab.deferred_load');
                           break;
                        case self.mod_status.REQUIRED:
                           modData.tooltip = i18n.t('stonehearth:ui.shell.settings.mods_tab.required');
                           break;
                     }
                  }

                  if (modData.flag != self.mod_flag.DEFAULT) {
                     switch (modData.flag) {
                        case self.mod_flag.DEBUG:
                        Ember.set(modData, 'flag_description', i18n.t('stonehearth:ui.shell.settings.mods_tab.debug'));
                        break;
                     }
                  }

                  if ($(modData.id).length) {
                     // stock :178 reads an undeclared elementId here
                     throw new ReferenceError('elementId is not defined');
                  } else {
                     modData.isChecked = modData.userEnabled;
                  }

                  if (modData.modType == self.mod_type.BASE_MODULE || modData.modType == self.mod_type.ZIP_MODULE || modData.modType == self.mod_type.DIRECTORY_MODULE) {
                     modData.isBaseMod = modData.modType == self.mod_type.BASE_MODULE;
                     if (modData.isBaseMod) {
                        Ember.set(modData, 'flag_description', i18n.t('stonehearth:ui.shell.mods_menu.base_mod'));
                     }
                     unmanaged[modData.id] = modData;
                  } else if (modData.modType == self.mod_type.WORKSHOP_MODULE) {
                     workshop[modData.id] = modData;
                  } else if (modData.modType == self.mod_type.STEAM_UPLOADS_MODULE) {
                     uploads[modData.id] = modData;
                  }

                  installed[modData.typedId] = modData;
               });

            // stock :198-206
            var unmanagedModsList = radiant.map_to_array(unmanaged);
            self._sortUnmanagedMods(unmanagedModsList);
            var steamUploadsArray = radiant.map_to_array(uploads);
            self._sortModsByName(steamUploadsArray);

            // the sorts are the view's own methods: re-check before publishing
            if (!current()) { counters.stale++; return; }
            var n = 0;
            try { n = retired(self, installed); } catch (eR) { fault('retired count', eR); }
            self._installedModsList = installed;
            self._workshopMods = workshop;
            self._unmanagedMods = unmanaged;
            self._steamUploadMods = uploads;
            counters.accepted++;
            if (n > 0) {
               var total = 0;
               for (var k in installed) { if (hasOwn(installed, k)) { total++; } }
               try { booked(self, n, total); } catch (eB) { fault('receipt', eB); }
            }

            if (renamed > 0) { try { bookedNames(self, renamed); } catch (eN) { fault('receipt', eN); } }

            self.set('unmanagedMods', unmanagedModsList);
            // an observer of unmanagedMods may have started (and finished) a newer refresh
            if (current()) {
               self.set('steamUploadMods', steamUploadsArray);
            } else {
               counters.nested++;
            }
         });
   };
   api.replica = REPLICA;

   // ---- install -----------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthModsView;
      if (!C || typeof C.proto !== 'function') { return skip('App.StonehearthModsView is not an Ember class'); }
      var P = C.proto();
      var live = P._updateModsList;
      if (live === REPLICA) { return skip('already applied (the prototype carries this replica)', 'installed'); }
      if (signatureOf(live) !== PIN) { return skip('_updateModsList body differs: read ' + signatureOf(live)); }
      var d = Object.getOwnPropertyDescriptor(P, '_updateModsList');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _updateModsList slot is not a plain writable value'); }
      if (typeof radiant.each !== 'function' || typeof radiant.map_to_array !== 'function') { return skip('radiant.each/map_to_array missing'); }
      try {
         P._updateModsList = REPLICA;
         if (C.proto()._updateModsList !== REPLICA) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._updateModsList === REPLICA) { P._updateModsList = live; } } catch (e2) {}
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (Mods screen keeps one accepted mod list per view instead of every entry ever returned in '
         + 'the shared class map; only the latest reply of a live view publishes; _updateModsList ' + PIN
         + ' replaced by its replica; default on, kill switch mods.aoc.v758_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

   // ---- gate: master, then the fix flag (default on: only false skips), fail-closed on a missing reply -------------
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
      if (window.App && App.StonehearthModsView && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('Mods view class never became ready'); return; }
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
         query('mods.aoc.v758_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v758_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4b96faa3 */
