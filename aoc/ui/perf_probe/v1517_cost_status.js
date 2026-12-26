(window._aocUiEntries = window._aocUiEntries || []).push('v1517_cost_status');
// V-1517 (Alviun 2026-12-03; client page only, no save state; kill switch mods.aoc.v1517_fix): the building's cost list
// in build mode (StonehearthBuildingCostListView, ACE's building_designer_3/cost_list or the game's) says at once, on a
// small line under the name of each item the building still needs, why the town cannot get it, and stops warning about
// one it can:
//   "Crafted by <job>"                 a crafter of the recipe's level exists and the recipe's materials for every craft
//                                      still needed are in stock: the row takes the game's normal (met) look and loses
//                                      its warning mark
//   "Needs <n> more <material> to craft"  a crafter could make it, a recipe material is short
//   "Needs a Lvl <n> <job>"            the job's members are all below the recipe's level ("Needs a <job>" when nobody
//                                      has the job and level 1 is enough)
//   "No known recipe"                  no recipe the town knows makes it (a recipe still to be unlocked counts as none,
//                                      as ACE's own tooltip does)
// The line starts with a small icon: the job's own icon for a crafter line, the material's for a material line.
// Rows the town has enough of and material rows (wood, stone) keep the game's look. Recipes, levels and members come
// from the client's job controller (App.jobController, the data ACE's tooltip reads); stock from the list's own usable
// item tracker, counted as radiant.findUsableCount counts the list's own numbers. Rows pair with the list's data in
// order (the #each renders them in order; ACE also puts data-uri on its rows and a disagreeing row is left alone).
// Values, ACE's tooltips and the list's behaviour are untouched; the lines are drawn again after every update. ES5.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1517_fix';
   var api = window._aocV1517 = { on: false, counters: { rows: 0, ok: 0, bad: 0, faults: 0, delivered: 0 }, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function t(key, fallback) {
      try { var s = i18n.t(key); if (s) { return s; } } catch (e) {}
      return fallback;
   }
   function jobIcon(jobUri) {
      var j = window.App && App.jobConstants && App.jobConstants[jobUri];
      return (j && j.description && j.description.icon) || '';
   }
   function jobName(jobUri) {
      var j = window.App && App.jobConstants && App.jobConstants[jobUri];
      var n = j && j.description && j.description.display_name;
      return n ? t(n, jobUri) : String(jobUri).replace(/^.*:/, '');
   }
   function itemName(uri) {
      var c = window.App && App.catalog && App.catalog.getCatalogData && App.catalog.getCatalogData(uri);
      return c && c.display_name ? t(c.display_name, uri) : uri;
   }
   function itemIcon(uri) {
      var c = window.App && App.catalog && App.catalog.getCatalogData && App.catalog.getCatalogData(uri);
      return (c && c.icon) || '';
   }
   function materialIcon(material) {
      var r = window.App && App.resourceConstants && App.resourceConstants.resources && App.resourceConstants.resources[material];
      return (r && r.icon) || '';
   }
   function materialName(material) {
      var r = window.App && App.resourceConstants && App.resourceConstants.resources && App.resourceConstants.resources[material];
      if (r && r.name) { return t(r.name, material); }
      var s = String(material).replace(/\s*resource\s*/g, ' ').replace(/^\s+|\s+$/g, '');
      return s ? s.charAt(0).toUpperCase() + s.slice(1) : String(material);
   }

   // product uri -> [{ job, level, members, highest, recipe }] over every recipe the town knows
   api.index = function () {
      var data = window.App && App.jobController && App.jobController.getJobControllerData && App.jobController.getJobControllerData();
      var jobs = data && data.jobs;
      if (!jobs) { return null; }
      var idx = {};
      for (var jobUri in jobs) {
         var info = jobs[jobUri];
         if (!info || !info.recipe_list) { continue; }
         for (var cat in info.recipe_list) {
            var recipes = info.recipe_list[cat] && info.recipe_list[cat].recipes;
            for (var key in recipes) {
               var r = recipes[key] && recipes[key].recipe;
               if (!r || !r.product_uri) { continue; }
               if (r.manual_unlock && !(info.manually_unlocked && info.manually_unlocked[r.recipe_key])) { continue; }
               (idx[r.product_uri] = idx[r.product_uri] || []).push({
                  job: jobUri, level: r.level_requirement || 1, members: info.num_members || 0, highest: info.highest_level || 0, recipe: r
               });
            }
         }
      }
      return idx;
   };

   // how many of uri one craft of the recipe makes
   function yieldOf(recipe, uri) {
      var n = 0, p = recipe && recipe.produces;
      if (p && p.length) { for (var i = 0; i < p.length; i++) { if (p[i] && p[i].item === uri) { n++; } } }
      return n || 1;
   }

   // the first recipe material the town is short of for `crafts` crafts, or null
   api.shortMaterial = function (recipe, crafts, tracker) {
      var ing = recipe && recipe.ingredients;
      if (!ing || !tracker) { return null; }
      for (var i = 0; i < ing.length; i++) {
         var g = ing[i];
         if (!g || !(g.material || g.uri)) { continue; }
         var data = g.material ? { kind: 'material', identifier: g.material } : { kind: 'uri', identifier: String(g.uri).replace(/\./g, '&#46;') };
         var need = (g.count || 1) * (g.min_stacks || 1) * crafts;
         var have = 0;
         try { have = radiant.findUsableCount(data, tracker) || 0; } catch (e) { continue; }
         if (have < need) { return { name: g.material ? materialName(g.material) : itemName(g.uri), missing: need - have, icon: g.material ? materialIcon(g.material) : itemIcon(g.uri) }; }
      }
      return null;
   };

   function lvl() { return t('stonehearth:ui.game.citizen_character_sheet.level_abbreviation', 'Lvl'); }

   // { ok, text } for an item entry the building needs more of; null when the job data is not there yet
   api.status = function (entry, tracker, idx) {
      if (!idx) { return null; }
      var makers = idx[entry.uri] || [];
      if (!makers.length) { return { ok: false, text: 'No known recipe' }; }
      var missing = Math.max(1, (entry.count || 0) - (entry.available || 0));
      var short = null, i;
      for (i = 0; i < makers.length; i++) {
         var m = makers[i];
         if (m.members > 0 && m.highest >= m.level) {
            var s = api.shortMaterial(m.recipe, Math.ceil(missing / yieldOf(m.recipe, entry.uri)), tracker);
            if (!s) { return { ok: true, text: 'Crafted by ' + jobName(m.job), icon: jobIcon(m.job) }; }
            if (!short) { short = s; }
         }
      }
      if (short) { return { ok: false, text: 'Needs ' + short.missing + ' more ' + short.name + ' to craft', icon: short.icon }; }
      // nobody able: the staffed job closest to the recipe's level, else the job with the lowest level
      var best = null;
      for (i = 0; i < makers.length; i++) {
         var c = makers[i];
         if (!best) { best = c; continue; }
         if ((c.members > 0) !== (best.members > 0)) { if (c.members > 0) { best = c; } continue; }
         if (c.members > 0 ? (c.level - c.highest < best.level - best.highest) : (c.level < best.level)) { best = c; }
      }
      var needLevel = best.members > 0 || best.level > 1;
      return { ok: false, text: 'Needs a ' + (needLevel ? lvl() + ' ' + best.level + ' ' : '') + jobName(best.job), icon: jobIcon(best.job) };
   };

   var LINE_CSS = 'font-size: 13px; line-height: 16px; margin-top: 1px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; max-width: 250px;';
   var ICON_CSS = 'width: 16px; height: 16px; vertical-align: -3px; margin-right: 4px;';

   function annotate(view) {
      if (!view || view.isDestroyed || view.isDestroying || !view.$) { return; }
      var list = view.$('#buildingCostList');
      if (!list || !list.length) { return; }
      // idempotent: undo what an earlier pass drew on rows Ember kept
      list.find('.aocCostStatus').remove();
      list.prev('.aocCostSummary').remove();
      list.find('tr.aocCostOk .issuesIcon').css('display', '');
      list.find('tr.aocCostOk').removeClass('aocCostOk costMet').addClass('costMissing');
      var entries = view.get('building_cost') || [];
      var rows = list.find('tr');
      var n = Math.min(rows.length, entries.length);
      var idx = null, built = false;
      var firstBad = null, bad = 0;
      for (var i = 0; i < n; i++) {
         var e = entries[i], row = rows[i];
         if (!e || !e.uri || e.requirementsMet) { continue; }
         var duri = row.getAttribute('data-uri');
         if (duri && duri !== e.uri) { continue; }
         if (!built) { idx = api.index(); built = true; }
         var st = api.status(e, view.usableInventoryTracker, idx);
         if (!st) { continue; }
         if (!st.ok) { bad++; if (!firstBad) { firstBad = row; } }
         var line = document.createElement('div');
         line.className = 'aocCostStatus';
         line.textContent = st.text;
         line.style.cssText = LINE_CSS + (st.ok ? ' opacity: 0.7;' : '');
         if (st.icon) {
            var img = document.createElement('img');
            img.src = st.icon;
            img.style.cssText = ICON_CSS;
            line.insertBefore(img, line.firstChild);
         }
         var name = row.querySelector('td.name');
         if (!name) { continue; }
         name.appendChild(line);
         if (st.ok) { $(row).removeClass('costMissing').addClass('costMet aocCostOk').find('.issuesIcon').css('display', 'none'); }
         if (api.cell_active) { continue; }
         api.counters.rows++;
         if (st.ok) { api.counters.ok++; } else { api.counters.bad++; }
         if (api.counters.delivered === 0) {
            api.counters.delivered = 1;
            jslog('[aoc] V1517 DELIVERED #1 the building cost list said why an item cannot be had or that it will be crafted (' + st.text + ')');
         }
      }
      // Codex G-1473: a blocked item can sit below the fold (the lantern's level line was found only after scrolling): one line
      // over the list counts them and its click brings the first into view
      if (bad > 0 && firstBad) {
         var sum = document.createElement('div');
         sum.className = 'aocCostSummary';
         var says = document.createElement('span');
         says.textContent = (bad === 1 ? '1 item cannot be had yet' : bad + ' items cannot be had yet') + ' \u2013 show';
         says.style.cssText = 'border-bottom: 1px solid;';
         sum.appendChild(says);
         sum.style.cssText = 'cursor: pointer; font-size: 13px; line-height: 18px; margin: 2px 0 4px 4px; color: #ffb14a;';
         var target = firstBad;
         sum.onclick = function () {
            try { target.scrollIntoView(false); } catch (e1) {}
            var old = target.style.outline;
            target.style.outline = '2px solid #ffb14a';
            setTimeout(function () { target.style.outline = old; }, 1500);
         };
         list.before(sum);
      }
   }
   api.annotate = annotate;

   function install() {
      var V = window.App && App.StonehearthBuildingCostListView;
      if (!V || !V.reopen) { return false; }
      V.reopen({
         _aocV1517Status: function () {
            var self = this;
            Ember.run.scheduleOnce('afterRender', this, function () {
               try { annotate(self); } catch (e) {
                  api.counters.faults++;
                  if (api.counters.faults <= 3) { jslog(TAG + ' FAULT ' + errText(e)); }
               }
            });
         }.observes('building_cost')
      });
      return true;
   }

   function skip(reason) { jslog(TAG + ' SKIPPED (' + reason + ')'); }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function arm(tries) {
      if (!(window.App && App.StonehearthBuildingCostListView && window.Ember && typeof Function.prototype.observes === 'function')) {
         if (tries >= 90) { skip('the building cost list class did not become available'); return; }
         setTimeout(function () { arm(tries + 1); }, 1000);
         return;
      }
      try {
         if (!install()) { skip('the building cost list class cannot be reopened'); return; }
         api.on = true;
         jslog(TAG + ' INSTALLED (the building cost list says under each missing item why it cannot be had, and does not warn about one that will be crafted)');
      } catch (e) { skip(errText(e)); }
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
         query('mods.aoc.v1517_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1517_fix=false'); return; }
            arm(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 727221a8 */
