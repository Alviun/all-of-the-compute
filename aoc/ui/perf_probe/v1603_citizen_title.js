(window._aocUiEntries = window._aocUiEntries || []).push('v1603_citizen_title');
// V-1603 (Codex G-1477 item 3; client page only, no save state; kill switch mods.aoc.v1603_fix=false): after a promotion
// the Citizens list's details pane kept the old job in its title ("Lvl1 Apprentice Worker" for a new farmer) until the
// list was opened again; the unit frame and the row's icon had the new job. The pane renders
// {{i18n_key view.selected.stonehearth:unit_info.description self=view.selected}} (ACE citizens.html:16), a bound helper
// that renders again only when the title key or view.selected itself changes. The game sets the job and then the title
// (job_component.lua promote_to); they reach the page through two traces, and when the title comes first the pane
// renders it with the old job's name and nothing renders it again (cells_fix_20261215_120952 with AOC's rows and
// cells_control_20261215_121633 without them: the same, past 8 s). Fix: when the selected citizen's job name changes,
// the Citizens view announces 'selected' again (once per run loop), so the pane and its two cheap observers (the
// experience bar, the trait list) read the citizen anew. The view is found as the game keeps it
// (App.stonehearthClient._citizensManager) and checked every 2 s, since ACE builds it at game start and it may be built
// again. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1603_fix';
   var PATH = 'selected.stonehearth:job.curr_job_name';
   var api = window._aocCitizenTitle = { on: false, counters: { attached: 0, notified: 0, faults: 0, delivered: 0 }, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function onJobName() {
      var tv = this;
      // announcing 'selected' fires this chain again; only a name that differs from the last one seen acts (else the
      // announce would call itself without end)
      var name;
      try { name = tv.get(PATH); } catch (eg) { api.counters.faults++; return; }
      if (name === tv._aocV1603Last) { return; }
      tv._aocV1603Last = name;
      // one named method per view, so run.once folds several changes in one run loop into one announce
      try { Ember.run.once(tv, announce); } catch (e) { api.counters.faults++; }
   }
   function announce() {
      var tv = this;
      if (tv.isDestroyed || tv.isDestroying) { return; }
      tv.notifyPropertyChange('selected');
      api.counters.notified++;
      if (!api.cell_active && api.counters.delivered === 0) {
         api.counters.delivered = 1;
         jslog('[aoc] V1603 DELIVERED #1 the Citizens details pane read the selected citizen again after a job change');
      }
   }
   // attaches once to the live Citizens view; returns the view or null
   api.attach = function (tv) {
      if (!tv || tv.isDestroyed || tv.isDestroying || tv._aocV1603) { return null; }
      try { tv._aocV1603Last = tv.get(PATH); } catch (e) { tv._aocV1603Last = undefined; }
      Ember.addObserver(tv, PATH, tv, onJobName);
      tv._aocV1603 = true;
      api.counters.attached++;
      return tv;
   };
   api.tick = function () {
      try { api.attach(window.App && App.stonehearthClient && App.stonehearthClient._citizensManager); } catch (e) { api.counters.faults++; }
   };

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
      if (typeof radiant === 'undefined' || !radiant.call || typeof Ember === 'undefined') {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1603_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1603_fix=false'); return; }
            api.on = true;
            setInterval(api.tick, 2000);
            api.tick();
            jslog(TAG + ' INSTALLED (the Citizens details pane reads the selected citizen again when its job changes)');
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 667c521a */
