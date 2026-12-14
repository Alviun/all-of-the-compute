(window._aocUiEntries = window._aocUiEntries || []).push('v1240_promotion_tree');
// V-1240 (CPU/UI; kill switch mods.aoc.v1240_fix=false, default on; client UI only). ACE's promotion tree observes the
// town's whole basic inventory while it is shown (promotion_tree.js: the tracker trace sets inventory_data) and its
// observer _updateTalismanData (:555-621) runs on every inventory update: it empties #content, rebuilds the tree and
// calls _updateUi, whose _updateJobTooltips rebuilds the tooltip of every .perkDiv in the document with two or three
// translations and an HTML parse each. On a 105-citizen town that was 853 ms of the page thread per 15 s with the tree
// open (UI census, uideep_20261119_130412). The inventory only enters the tree through each job's talisman
// availability (talismanAvailable / available, :571-596).
//
// Fix: ACE's observer stays the method (Ember reopen, _super keeps the class chain); when Ember calls it for an
// inventory_data change (observer arguments (sender, 'inventory_data')) and nothing the tree is drawn from has changed
// since its last full run -- the same job data object, selected job, citizen, citizen job data, allowed jobs, base job,
// starting job and job lock (everything _buildTree and _updateUi read besides the static catalog), a drawn #content, and every job's talisman availability computed from the new inventory exactly as ACE's loop
// computes it (talisman_uris or {talisman_uri: true}, first_item, _calculateRequirementsMet) -- the update is skipped:
// the tree and its tooltips are already what a rebuild would draw. Anything else, every direct call (the citizen's
// trace on show) and any fault run ACE's observer unchanged. The tree is dismissed with its job data cleared, so a
// hidden tree costs nothing either way. ACE drops the citizen's own trace after its first answer, so while the tree is
// open a live promotion or demotion reaches it only through the talismans in the inventory: a talisman taken or added
// changes the availability and the tree is rebuilt as before; a promotion through the tree closes it (invokeDestroy).
// Install: ACE's raw _updateTalismanData (the class's own mixin) must match its pin and observe inventory_data;
// otherwise SKIPPED. Bounded receipt: one `V1240 DELIVERED #1` row at the first skipped rebuild outside a cell.
// ES5 for Chromium 55.
(function () {
   var TAG = '[aoc] PATCH v1240_fix';
   var MAX_FAULT_ROWS = 3;
   var counters = { install_state: 'none', installed: 0, observed: 0, skipped: 0, rebuilt: 0, faults: 0, delivered: 0 };
   var api = window._aocV1240 = { counters: counters, cell_active: false, wrapper: null, stateOf: null, pin: null, signatureOf: null };
   var RECORD = typeof WeakMap === 'function' ? new WeakMap() : null;
   var faultRows = 0;
   // ACE promotion_tree.js _updateTalismanData :555-621 (normalized text, FNV-1a 32 + length)
   var PIN = '184cb734/1624';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(e) {
      counters.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog('[aoc] V1240 check fault (the tree is rebuilt as shipped): ' + errText(e)); }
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
   function signatureOf(fn) {
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }

   // every job's talisman availability for the view's current inventory, computed as ACE's loop (:571-596) computes it,
   // without writing anything
   function talismans(view) {
      var jobData = view._jobData;
      var inv = view.get('inventory_data');
      if (!jobData || !inv) { return null; }
      var parts = [];
      radiant.each(jobData, function (jobAlias, jd) {
         var available = false, tal = null;
         if (jd && jd.description) {
            var uris = jd.description.talisman_uris;
            if (!uris) { uris = {}; uris[jd.description.talisman_uri] = true; }
            radiant.each(uris, function (uri, enabled) {
               if (tal) { return; }
               if (enabled) {
                  tal = tal || false;
                  if (inv[uri] && inv[uri].first_item) {
                     tal = true;
                     if (view._calculateRequirementsMet(jobAlias)) { available = true; }
                  }
               }
            });
         }
         parts.push(jobAlias + ':' + (tal === null ? 'n' : (tal ? 't' : 'f')) + (available ? 'a' : '-'));
      });
      return parts.join('|');
   }
   // what the drawn tree depends on
   function stateOf(view) {
      var sig = talismans(view);
      if (sig === null) { return null; }
      return { sig: sig, jobData: view._jobData, selected: view.get('selectedJobAlias'), citizen: view.get('citizen'),
               cjd: view._citizenJobData, allowed: view._citizenAllowedJobs, base: view._baseWorkerJob, start: view._startingJob,
               locked: view.get('jobLocked') };
   }
   function same(a, b) {
      return !!(a && b && a.sig === b.sig && a.jobData === b.jobData && a.selected === b.selected && a.citizen === b.citizen &&
                a.cjd === b.cjd && a.allowed === b.allowed && a.base === b.base && a.start === b.start && a.locked === b.locked);
   }
   function drawn(view) {
      var c = view.$ ? view.$('#content') : null;
      return !!(c && c.length === 1 && c[0].childNodes.length > 0);
   }
   function delivered() {
      if (counters.delivered > 0 || api.cell_active === true) { return; }
      counters.delivered = 1;
      jslog('[aoc] V1240 DELIVERED #1 the open promotion tree kept its tree and tooltips on an inventory update that changed no '
         + 'talisman (stock rebuilds both on every update)');
   }

   // the reopened observer: ACE's own runs through _super
   var WRAP = function () {
      if (arguments.length >= 2 && arguments[1] === 'inventory_data' && RECORD) {
         counters.observed++;
         try {
            var rec = RECORD.get(this);
            if (rec && drawn(this)) {
               var now = stateOf(this);
               if (now && same(now, rec)) {
                  counters.skipped++;
                  delivered();
                  return;
               }
            }
         } catch (e) { fault(e); }
      }
      counters.rebuilt++;
      var r = this._super.apply(this, arguments);
      if (RECORD) {
         try {
            var st = stateOf(this);
            if (st) { RECORD.set(this, st); } else { RECORD['delete'](this); }
         } catch (e2) {
            fault(e2);
            try { RECORD['delete'](this); } catch (e3) {}
         }
      }
      return r;
   };
   api.wrapper = WRAP;
   api.stateOf = stateOf;
   api.signatureOf = signatureOf;
   api.pin = PIN;

   // ---- install --------------------------------------------------------------------------------------------------
   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   // the class's effective _updateTalismanData (G-1333: when V-1246 reopened the already applied class first, Ember had
   // nested ACE's mixin one level deeper and the first-level scan read null); the first mixin level stays the fallback.
   // The pinned signature and the observer check below still refuse anything else.
   function aceRaw(C) {
      try {
         var fn = C.proto()._updateTalismanData;
         if (typeof fn === 'function' && fn !== WRAP && fn.wrappedFunction !== WRAP) { return fn.wrappedFunction || fn; }
      } catch (e) {}
      var mixins = (C.PrototypeMixin && C.PrototypeMixin.mixins) || [];
      for (var i = 0; i < mixins.length; i++) {
         var p = mixins[i] && mixins[i].properties;
         if (p && typeof p._updateTalismanData === 'function' && p._updateTalismanData !== WRAP) { return p._updateTalismanData; }
      }
      return null;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var C = window.App && App.StonehearthPromotionTree;
      if (!C || typeof C.reopen !== 'function' || typeof C.proto !== 'function') { return skip('the promotion tree view class is missing'); }
      if (!RECORD) { return skip('WeakMap is not available'); }
      var raw = aceRaw(C);
      if (signatureOf(raw) !== PIN) { return skip('ACE _updateTalismanData body signature differs: read ' + signatureOf(raw)); }
      var obs = raw.__ember_observes__ || [];
      if (obs.length !== 1 || obs[0] !== 'inventory_data') { return skip('ACE _updateTalismanData does not observe inventory_data alone'); }
      try {
         C.reopen({ _updateTalismanData: WRAP.observes('inventory_data') });
         var live = C.proto()._updateTalismanData;
         if (live !== WRAP && (live && live.wrappedFunction) !== WRAP) { throw new Error('the reopened observer did not land'); }
      } catch (e) {
         return skip('install fault: ' + errText(e), 'faulted');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (ACE _updateTalismanData ' + PIN + ' reopened: an inventory update that changes no job\'s talisman '
         + 'availability keeps the drawn tree and its tooltips; default on, kill switch mods.aoc.v1240_fix=false)');
      return true;
   }
   api.install = install;

   // ---- gate: master, then the fix flag (default ON: only false skips), fail-closed on a missing reply -------------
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
      if (window.App && App.StonehearthPromotionTree && window.radiant && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('the promotion tree view class never became ready'); return; }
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
         query('mods.aoc.v1240_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1240_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6ce3ab6 */
