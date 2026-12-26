(window._aocUiEntries = window._aocUiEntries || []).push('v1651_jobviews');
// Three fixes on the views that show jobs, perks and recipes (client UI only; ES5 for Chromium 55). Found, prototyped and
// measured by Codex (CX-1, CX-2/CX-5, CX-3 of 2026-12-22). Each has its own kill switch, default on:
//
// V-1651 (mods.aoc.v1651_fix) The character sheet and the promotion tree draw every perk of every job with one Ember view
//   per level, per perk and per text (over 4 000 views once both have been open; they stay for the session). The rows of
//   a job never change after it is drawn, so its inner lists are drawn as Ember's own grouped lists: the same markup and
//   the same observers on icon, level and name, without a view for each row. The list of jobs itself stays as shipped.
//   Ember 1.8.1's grouped list forgets its target when it removes two observers; only the instances made here remove
//   them properly.
// V-1652 (mods.aoc.v1652_fix) Choosing a job in the promotion tree rebuilt the tooltip of every perk of every job in the
//   document, each with two or three translations and an HTML parse; only the shown job's (and an open one) are built now.
//   The character sheet bound every perk's tooltip twice at every refresh; one that is still bound is kept. Its text is
//   made when the mouse is over it, from the row as it is then, as before.
// V-1653 (mods.aoc.v1653_fix) ACE's setting "Show Selected Workshop Crafting" marks the recipes the selected workshop can
//   make, but the frame was styled on the element inside the marked one, and the observer that renews the marks read
//   Ember's (sender, key) as (workshop, on), so every new recipe list took them away. The frame shows now and stays.
//   The setting is the player's and is not changed.
//
// Every part checks the shapes it was made for and leaves the view as shipped otherwise.
(function () {
   'use strict';
   var MAX_FAULT_ROWS = 3;
   var api = window._aocV1651 = { parts: {}, cell_active: false, state: {},
      counters: { sheet: 0, tree: 0, wrapped: 0, plain: 0, tips: 0, built: 0, kept: 0, bound: 0, renewed: 0, faults: 0, delivered: {} } };
   var c = api.counters;
   var faultRows = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      c.faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog('[aoc] ' + where + ' fault (as shipped): ' + errText(e)); }
   }
   function delivered(id, text) {
      if (c.delivered[id] || api.cell_active) { return; }
      c.delivered[id] = 1;
      jslog('[aoc] ' + id + ' DELIVERED #1 ' + text);
   }
   // a function's text without its spacing (Chromium 55 prints "function (" for "function("), length and hash
   function shape(f) {
      if (typeof f !== 'function') { return '-'; }
      f = f.wrappedFunction || f;
      var s = String(f).replace(/\s+/g, ' ').replace(/^function \(/, 'function('), h = 0;
      for (var i = 0; i < s.length; i++) { h = (h * 31 + s.charCodeAt(i)) >>> 0; }
      return s.length + '/' + h;
   }
   api.shape = shape;
   function view(name) {
      var C = window.App && App[name];
      return (C && typeof C.proto === 'function' && typeof C.reopen === 'function') ? C : null;
   }

   // ---- V-1651 -----------------------------------------------------------------------------------------------------
   // a job of this view whose rows are plain observable arrays, reached by the template's own {{#each}} without options
   function eligible(job, jobs, opts) {
      if (!job || !job.description || jobs.indexOf(job) < 0 || !opts || !opts.fn || !opts.data || opts.data.insideGroup ||
          !opts.data.keywords || !opts.hash || Object.keys(opts.hash).length) { return false; }
      var levels = job.description.levelArray;
      if (!Array.isArray(levels) || !levels.addArrayObserver || !levels.objectAt) { return false; }
      for (var n = 0; n < levels.length; ++n) {
         var row = levels[n], perks = row && row.perks;
         if (!row || (perks && (!Array.isArray(perks) || !perks.addArrayObserver || !perks.objectAt))) { return false; }
      }
      return true;
   }
   function releaseContent() {
      Ember.removeBeforeObserver(this.normalizedRoot, this.normalizedPath, this, this.contentWillChange);
      Ember.removeObserver(this.normalizedRoot, this.normalizedPath, this, this.contentDidChange);
   }
   function grouped(original, key) {
      function render(ctx, opt) {
         var jobs = opt && opt.data && opt.data.view && !opt.helpers && !opt.partial ? opt.data.view.get('allJobData') : null;
         if (!Array.isArray(jobs)) { c.plain++; return original.apply(this, arguments); }
         // the compiled template merges own properties only, so the inherited helpers are copied in
         var helpers = {}, source = Ember.Handlebars.helpers;
         for (var k in source) { helpers[k] = source[k]; }
         var each = helpers.each, token = {};
         helpers.each = function (path, o) {
            if (path === 'description.levelArray' && arguments.length === 2 && eligible(this, jobs, o)) {
               var data = Object.create(o.data);
               data.insideGroup = true;
               data._aocPerkGroup = token;
               data.keywords = Object.create(o.data.keywords);
               o.data = data;
               c[key]++;
               delivered('V1651', 'the perks of a job were drawn as one group (' + key + ')');
            }
            if (arguments.length === 2 && o && o.data && o.data._aocPerkGroup === token &&
                  (path === 'description.levelArray' || path === 'perks') && o.hash && !Object.keys(o.hash).length) {
               o.hash.dataSourceBinding = path;
               o.helperName = o.helperName || 'each ' + path;
               var group = new Ember.Handlebars.GroupedEach(this, path, o);
               group.removeContentObservers = releaseContent;
               return group.render();
            }
            return each.apply(this, arguments);
         };
         var local = Object.create(opt);
         local.helpers = helpers;
         return original.call(this, ctx, local);
      }
      render.isTop = original.isTop;
      render.isMethod = false;
      return render;
   }
   function groupView(name, templateName, key) {
      var C = view(name), expected = Ember.TEMPLATES[templateName];
      if (!C || C.proto().templateName !== templateName || typeof expected !== 'function' || !expected.isTop ||
          typeof C.proto()._unlockPerksToLevel !== 'function') { return false; }
      var init = function () {
            var ret = this._super.apply(this, arguments);
            try {
               if (this.get('templateName') === templateName && this.get('template') === expected &&
                     Ember.TEMPLATES[templateName] === expected && !this.get('layout')) {
                  this.set('template', grouped(expected, key));
                  c.wrapped++;
               } else { c.plain++; }
            } catch (e) { fault('V1651', e); }
            return ret;
      };
      init._aocWraps = C.proto().init;   // for a neighbour that checks the shipped init (V-161)
      C.reopen({ init: init });
      return true;
   }
   api.parts.v1651_fix = function () {
      if (Ember.VERSION !== '1.8.1' || !Ember.Handlebars || !Ember.Handlebars.GroupedEach || !Ember.Handlebars.helpers || !Ember.Handlebars.helpers.each) {
         return 'SKIPPED (another Ember: ' + Ember.VERSION + ')';
      }
      var done = [];
      if (groupView('StonehearthCitizenCharacterSheetView', 'citizenCharacterSheet', 'sheet')) { done.push('character sheet'); }
      if (groupView('StonehearthPromotionTree', 'promotionTree', 'tree')) { done.push('promotion tree'); }
      return done.length ? 'INSTALLED (the perks of a job are drawn as one group: ' + done.join(', ') + ')' : 'SKIPPED (neither view has the expected template)';
   };

   // ---- V-1652 -----------------------------------------------------------------------------------------------------
   api.PINS = { treeTips: '628/3357968273', sheetTips: '693/3767422323', dynamic: '938/2515225752' };
   function lockedTitle(e) {
      var title = i18n.t(e.attr('name'));
      if (e.attr('locked') == 'true') {
         title += '<span class="lockedTooltipLabel">' + i18n.t('stonehearth:ui.game.citizen_character_sheet.locked_status') + '</span>';
      }
      return $('<div class="perkTooltip"> <h2>' + title + '</h2>' + i18n.t(e.attr('description')) + '</div>');
   }
   function treeTips() {
      var jobs = this.$('.jobData');
      if (!jobs || !jobs.length) { return this._super.apply(this, arguments); }
      c.tips++;
      var current = jobs.filter(function () { return this.style.display !== 'none'; }).find('.perkDiv');
      $('.tooltip').not('.perkDiv').add(current.filter('.tooltip')).tooltipster();
      var open = this.$('.perkDiv').filter(function () {
         var tip = $.data(this, 'tooltipster');
         return tip && tip.status !== 'hidden';
      });
      current.add(open).each(function () {
         var e = $(this);
         e.tooltipster('content', lockedTitle(e));
         c.built++;
      });
      delivered('V1652', 'only the shown job\'s tooltips were built (' + current.length + ')');
   }
   function sheetTips(bind) {
      var last = new WeakMap();
      function handler(el) {
         var ev = $._data(el, 'events'), over = ev && ev.mouseover;
         return over && over.length === 1 && over[0].namespace === 'createDynamicTooltip' && over[0].handler;
      }
      return function () {
         if (App.tooltipHelper.createDynamicTooltip !== bind) { return this._super.apply(this, arguments); }
         c.tips++;
         App.tooltipHelper.createDynamicTooltip($('.tooltip').not('.perkDiv'));
         $('.perkDiv').each(function () {
            var was = last.get(this);
            if (was && was === handler(this)) { c.kept++; return; }
            var e = $(this);
            App.tooltipHelper.createDynamicTooltip(e, function () { return lockedTitle(e); });
            c.bound++;
            last.set(this, handler(this));
         });
      };
   }
   api.parts.v1652_fix = function () {
      var done = [], left = [];
      var tree = view('StonehearthPromotionTree'), sheet = view('StonehearthCitizenCharacterSheetView');
      if (!window.jQuery || !$.fn.tooltipster || !$._data || !window.WeakMap) { return 'SKIPPED (tooltipster or WeakMap is missing)'; }
      var perks = tree ? String(tree.proto()._updateJobPerks) : '';
      if (tree && shape(tree.proto()._updateJobTooltips) === api.PINS.treeTips && perks.indexOf("self.$('.jobData').hide()") >= 0 && perks.indexOf('this._updateJobTooltips()') >= 0) {
         tree.reopen({ _updateJobTooltips: treeTips }); tree.proto(); done.push('promotion tree');
      } else { left.push('promotion tree ' + (tree ? shape(tree.proto()._updateJobTooltips) : 'missing')); }
      var bind = window.App && App.tooltipHelper && App.tooltipHelper.createDynamicTooltip;
      if (sheet && shape(sheet.proto()._updateJobTooltips) === api.PINS.sheetTips && shape(bind) === api.PINS.dynamic) {
         sheet.reopen({ _updateJobTooltips: sheetTips(bind) }); sheet.proto(); done.push('character sheet');
      } else { left.push('character sheet ' + (sheet ? shape(sheet.proto()._updateJobTooltips) : 'missing') + ' ' + shape(bind)); }
      return done.length ? 'INSTALLED (perk tooltips are built once and only where they are shown: ' + done.join(', ') + (left.length ? '; left as shipped: ' + left.join('; ') : '') + ')'
         : 'SKIPPED (' + left.join('; ') + ')';
   };

   // ---- V-1653 -----------------------------------------------------------------------------------------------------
   api.PINS.bench = '822/648332161';
   api.parts.v1653_fix = function () {
      var C = view('StonehearthTeamCrafterView');
      if (!C || !App.workshopManager) { return 'SKIPPED (not ACE\'s workshop window)'; }
      var body = C.proto()._updateSelectedWorkshopEntity;
      if (shape(body) !== api.PINS.bench) { return 'SKIPPED (another _updateSelectedWorkshopEntity: ' + shape(body) + ')'; }
      if (document.getElementById('aoc-v1653')) { return 'SKIPPED (already applied on this page)'; }
      C.reopen({
         _updateSelectedWorkshopEntity: Ember.observer('recipes', function (sender, key) {
            if (sender === this && key === 'recipes' && window._showSelectedWorkshopCrafting === true) {
               c.renewed++;
               delivered('V1653', 'a new recipe list kept the marks of the selected workshop');
               return this._super(null, true);
            }
            return this._super.apply(this, arguments);
         })
      });
      C.proto();
      var style = document.createElement('style');
      style.id = 'aoc-v1653';
      style.textContent = '#craftingWindow #recipeList #recipeItems .itemContainer.is-workshop-selected > .item {box-shadow:0px 0px 0px 2px rgb(180, 180, 180);}';
      document.head.appendChild(style);
      return 'INSTALLED (the recipes of the selected workshop get their frame and keep it, with ACE\'s setting on)';
   };

   // ---- install: master, then each part's switch (default on), fail-closed on a missing reply ----------------------
   var KEYS = ['v1651_fix', 'v1652_fix', 'v1653_fix'];
   function report(key, text) {
      api.state[key] = text;
      jslog('[aoc] PATCH ' + key + ' ' + text);
   }
   function installPart(key) {
      if (api.state[key]) { return; }
      var text;
      try { text = api.parts[key](); } catch (e) { text = 'SKIPPED (install fault: ' + errText(e) + ')'; }
      report(key, text);
   }
   api.install = installPart;
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function ready() {
      return window.App && window.Ember && view('StonehearthCitizenCharacterSheetView') && view('StonehearthPromotionTree') && App.tooltipHelper;
   }
   function waitReady(on, tries) {
      // the workshop window is ACE's; without ACE it never comes
      if ((ready() && (view('StonehearthTeamCrafterView') && App.workshopManager || tries >= 20)) || tries >= 60) {
         on.forEach(installPart);
         return;
      }
      setTimeout(function () { waitReady(on, tries + 1); }, 1000);
   }
   var attempts = 0, bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { KEYS.forEach(function (k) { report(k, 'SKIPPED (radiant bridge never became ready)'); }); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1 && attempts < 3) { setTimeout(gate, 1000); return; }
         if (!ok1 || master === false) {
            KEYS.forEach(function (k) { report(k, ok1 ? 'SKIPPED (patches_enabled=false -- disabled via config)' : 'SKIPPED (master gate unanswered -- fail-closed)'); });
            return;
         }
         var left = KEYS.length, on = [];
         KEYS.forEach(function (k) {
            query('mods.aoc.' + k, function (ok2, val) {
               if (!ok2) { report(k, 'SKIPPED (config reply missing -- fail-closed)'); }
               else if (val === false) { report(k, 'SKIPPED (kill switch mods.aoc.' + k + '=false)'); }
               else { on.push(k); }
               if (--left === 0 && on.length) { waitReady(KEYS.filter(function (x) { return on.indexOf(x) >= 0; }), 0); }
            });
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5ff5c5ba */
