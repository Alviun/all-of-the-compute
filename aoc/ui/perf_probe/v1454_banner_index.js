(window._aocUiEntries = window._aocUiEntries || []).push('v1454_banner_index');
// V-1454 (gate mods.aoc.v1454_fix, default on, kill switch mods.aoc.v1454_fix=false; client page only, no save state;
// Codex G-1383 MILITARY-BANNER-SELECTION-INDEX). ACE's AceMilitaryModeView._onEntitySelected (military_mode.js:166-199)
// runs on every selection once the military panel has been opened and, when the selection is not a party, walks every
// patrol banner of every party comparing banner.entity_id with the selected entity (48 banners: 4 608 visits for 96
// misses). The banner table is rebuilt as a new object by _updateData each time the list is published.
//
// Fix (body pinned, normalized FNV-1a 32 + length): the same method through the class's own reopen; the banner search
// reads an index built once per published table (by identity) in the same walk order ACE uses (radiant.each over
// parties, then banners), the first banner for an entity id kept, as ACE's first match. The index is used only when
// every entity_id in the table is a string and the selection is a string (then ACE's loose == is plain equality);
// any other table or selection walks as ACE. Selection, party switch, row selection and the kept banner object are
// ACE's. One bounded `V1454 DELIVERED #1` the first time a natural selection is answered from the index; cell traffic
// (window._aocV1454.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v1454_fix';
   var counters = { install_state: 'none', installed: 0, selections: 0, indexed: 0, walked: 0, builds: 0, cell_indexed: 0, delivered: 0 };
   var api = window._aocV1454 = { counters: counters, cell_active: false, pins: null };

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
   // ACE 0.9.6.21b-0.9.6.22b military_mode.js :166-199
   var PIN = 'a00c337f/857';
   api.pins = { onEntitySelected: PIN };
   api.signatureOf = signatureOf;

   // the index of one published banner table: entity id -> the first banner ACE's walk meets; null when the table holds
   // an entity_id that is not a string (then ACE's loose comparison decides, by walking)
   function indexOf(view) {
      var table = view.allPartyBanners;
      var ix = view._aocV1454Index;
      if (ix && ix.table === table) { return ix.map; }
      counters.builds++;
      var map = {}, pure = true;
      radiant.each(table, function (party, banners) {
         radiant.each(banners, function (id, banner) {
            var k = banner.entity_id;
            if (typeof k !== 'string') { pure = false; return; }
            if (!Object.prototype.hasOwnProperty.call(map, k)) { map[k] = banner; }
         });
      });
      view._aocV1454Index = { table: table, map: pure ? map : null };
      return view._aocV1454Index.map;
   }

   // military_mode.js:166-199 with the banner search answered from the index when it is exact
   var BODY = function(e) {
      var self = this;
      counters.selections++;

      // when the selected entity changes, select the correct entry if it's a party or a party banner in the currently shown party
      var found = false;
      var prevSelectedId = self.selectedEntityId;
      self.selectedEntityId = e.selected_entity && e.selected_entity.split('/').pop();
      var party = self.partyEntities[e.selected_entity];

      if (party) {
         self.selectParty(party);
      }
      else {
         var map = (typeof e.selected_entity === 'string' && self.allPartyBanners && typeof self.allPartyBanners === 'object') ? indexOf(self) : null;
         if (map) {
            if (Object.prototype.hasOwnProperty.call(map, e.selected_entity)) {
               found = true;
               self.selectedEntity = map[e.selected_entity];
            }
            if (api.cell_active === true) { counters.cell_indexed++; }
            else {
               counters.indexed++;
               if (counters.delivered === 0) {
                  counters.delivered = 1;
                  jslog('[aoc] V1454 DELIVERED #1 a selection in the military panel was matched to its patrol banner from the index');
               }
            }
         } else {
            counters.walked++;
            radiant.each(self.allPartyBanners, function(party, banners) {
               if (found) return;
               radiant.each(banners, function(id, banner) {
                  if (found) return;
                  if (banner.entity_id == e.selected_entity) {
                     found = true;
                     self.selectedEntity = banner;
                  }
               });
            });
         }

         if (!found) {
            self.selectedEntity = null;
         }

         if (prevSelectedId != self.selectedEntityId) {
            self._selectRowByEntityId(self.selectedEntityId);
         }
      }
   };
   api.replica = BODY;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.AceMilitaryModeView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('AceMilitaryModeView is not an Ember class'); }
      if (!window.radiant || typeof radiant.each !== 'function') { return skip('radiant.each missing'); }
      var live = V.proto()._onEntitySelected;
      if (live === BODY || (live && live.wrappedFunction === BODY)) { return skip('already applied', 'installed'); }
      if (signatureOf(live) !== PIN) { return skip('_onEntitySelected differs: read ' + signatureOf(live)); }
      if (live.__ember_observes__ && live.__ember_observes__.length) { return skip('_onEntitySelected is an observer here'); }
      try {
         V.reopen({ _onEntitySelected: BODY });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._onEntitySelected;
      if (now !== BODY && !(now && now.wrappedFunction === BODY)) { return skip('reopen did not land', 'failed'); }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a military panel selection is matched to its patrol banner from an index per published banner list; _onEntitySelected '
         + PIN + ' through the class reopen; default on, kill switch mods.aoc.v1454_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.AceMilitaryModeView && typeof App.AceMilitaryModeView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('AceMilitaryModeView never became available (ACE not loaded?)'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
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
         query('mods.aoc.v1454_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1454_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 39c11ebd */
