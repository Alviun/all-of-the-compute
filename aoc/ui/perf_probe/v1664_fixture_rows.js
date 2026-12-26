(window._aocUiEntries = window._aocUiEntries || []).push('v1664_fixture_rows');
// V-1664 The building window's list of doors, windows, furniture and decorations (client UI only; ES5 for Chromium 55;
// kill switch mods.aoc.v1664_fix=false; default on; with and without ACE).
//
// _updateView writes only the categories that have something in them. When the last item of a category is used and nobody
// can make one, its old rows stay: the list offers what the town does not have, and ACE's "in stock / craftable" filter
// stops on it with "Cannot read property 'count' of undefined", so the rows after it are not filtered.
// It also writes every category at every change in stock (twice a second while things are made or carried), so Ember
// throws away and draws again hundreds of rows, and the chosen one loses its mark.
//
// Here the shipped function is given only the categories whose rows changed, an emptied category is emptied, a row's
// count is written into the row that is there, and the chosen item keeps its mark when its category was drawn again.
(function () {
   'use strict';
   var MAX_FAULT_ROWS = 3;
   var api = window._aocV1664 = { cell_active: false,
      counters: { updates: 0, drawn: 0, kept: 0, kept_rows: 0, emptied: 0, counts: 0, marks: 0, missing: 0, icons: 0, faults: 0, delivered: 0 } };
   var c = api.counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(e) {
      c.faults++;
      if (c.faults <= MAX_FAULT_ROWS) { jslog('[aoc] V1664 fault (as shipped): ' + errText(e)); }
   }
   function source(f) { return typeof f === 'function' ? String(f.wrappedFunction || f) : ''; }

   // what a row shows, without its count
   function rowKey(d) { return [d.uri, d.item_quality || 1, d.icon, d.display_name].join('\n'); }

   // the categories to hand on; the kept ones have their counts written
   function split(view, all) {
      var by = {}, state = view._aocV1664 || (view._aocV1664 = {}), changed = {}, names = [];
      _.forEach(all, function (d, key) {
         var g = by[d.category] || (by[d.category] = { sig: [], data: [], keys: [] });
         g.sig.push(rowKey(d)); g.data.push(d); g.keys.push(key);
      });
      Object.keys(by).forEach(function (cat) {
         var g = by[cat], old = state[cat], rows = view.get(cat), sig = g.sig.join('\n\n');
         if (old && old.sig === sig && old.rows === rows && rows.length === g.data.length) {
            c.kept++;
            c.kept_rows += rows.length;
            g.data.forEach(function (d, i) {
               if (rows[i].count !== d.count) { Ember.set(rows[i], 'count', d.count); c.counts++; }
            });
            return;
         }
         names.push(cat);
         g.newSig = sig;
         g.keys.forEach(function (key, i) { changed[key] = g.data[i]; });
      });
      return { by: by, changed: changed, names: names, state: state };
   }

   function chosen(view) {
      var $s = view.$ && view.$() ? view.$('#fixtures .fixture.selected').first() : null;
      return $s && $s.length ? { uri: String($s.attr('data-fixture_uri')), quality: String($s.attr('data-item_quality')) } : null;
   }
   function mark(view, was) {
      if (!was || view.isDestroyed || view.isDestroying || !view.$ || !view.$()) { return; }
      var $all = view.$('#fixtures .fixture');
      if ($all.filter('.selected').length) { return; }
      $all.filter(function () {
         return this.getAttribute('data-fixture_uri') === was.uri && this.getAttribute('data-item_quality') === was.quality;
      }).first().each(function () { $(this).addClass('selected'); c.marks++; });
   }

   // LostEms puts its skin icon on every row at every change, which is one each only while every row is drawn again
   function icons(view) {
      if (view.$ && view.$()) { c.icons += view.$('#fixtures .skin-changer-icon ~ .skin-changer-icon').remove().length; }
   }

   function update(view, all, shipped) {
      c.updates++;
      icons(view);
      var s = split(view, all), was = chosen(view), emptied = 0;
      shipped.call(view, s.changed);
      s.names.forEach(function (cat) { s.state[cat] = { sig: s.by[cat].newSig, rows: view.get(cat) }; });
      Object.keys(s.state).forEach(function (cat) {
         if (!s.by[cat]) {
            if (s.state[cat].rows === view.get(cat)) { view.set(cat, []); emptied++; }
            delete s.state[cat];
         }
      });
      c.drawn += s.names.length;
      c.emptied += emptied;
      if (was && s.names.length) { Ember.run.schedule('afterRender', null, function () { try { mark(view, was); } catch (e) { fault(e); } }); }
      if (!c.delivered && !api.cell_active && (emptied || c.kept)) {
         c.delivered = 1;
         jslog('[aoc] V1664 DELIVERED #1 ' + (emptied ? 'a category with nothing left was emptied' : 'an unchanged category kept its rows'));
      }
   }

   // ACE's filter and tooltip read the entry of every drawn row: one without an entry counts as not in stock
   function fill(view) {
      var all = view._allFixtures;
      if (!all || !view._fixtureKind || (view._showCraftableFixtures && view._showInventoryFixtures)) { return; }
      view.$('#' + view._fixtureKind).find('.fixture').each(function () {
         var key = $(this).data('fixture_uri') + '+' + Math.abs($(this).data('item_quality'));
         if (!all[key]) { all[key] = {}; c.missing++; }
      });
   }

   function install() {
      var View = window.App && App.StonehearthBuildingFixtureListView;
      if (!View || typeof View.reopen !== 'function') { return null; }
      var p = View.proto(), body = source(p._updateView);
      if (p._aocV1664Installed) { return 'INSTALLED (already)'; }
      if (body.indexOf('fixturesByCategory') < 0 || body.indexOf('self._addItem(data)') < 0 || body.indexOf('self.set(category, items)') < 0 ||
            source(p._updateItems).indexOf('self._updateView(') < 0) {
         return 'SKIPPED (the list is not the one this was made for)';
      }
      var ext = {
         _aocV1664Installed: true,
         _updateView: function (all) {
            var shipped = this._super, done = false;
            try { update(this, all, function (some) { done = true; return shipped.call(this, some); }); }
            catch (e) {
               fault(e);
               this._aocV1664 = {};
               if (!done) { return shipped.call(this, all); }
            }
         }
      };
      if (source(p._filterFixtureTypes).indexOf('self._allFixtures[uri') >= 0) {
         ext._filterFixtureTypes = function () {
            try { fill(this); } catch (e) { fault(e); }
            return this._super.apply(this, arguments);
         };
      }
      View.reopen(ext);
      View.proto();   // the view exists already; Ember applies a reopen at the next proto()
      return 'INSTALLED (only changed categories of the building list are drawn, an emptied one is emptied)';
   }
   api.install = install;

   function report(text) { jslog('[aoc] PATCH v1664_fix ' + text); }
   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function wait(tries) {
      var got = null;
      try { got = install(); } catch (e) { got = 'SKIPPED (error: ' + errText(e) + ')'; }
      if (got) { report(got); return; }
      if (tries >= 60) { report('SKIPPED (the building list never appeared)'); return; }
      setTimeout(function () { wait(tries + 1); }, 1000);
   }
   var attempts = 0, bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { report('SKIPPED (radiant bridge never became ready)'); return; }
         setTimeout(gate, 1000);
         return;
      }
      attempts++;
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1 && attempts < 3) { setTimeout(gate, 1000); return; }
         if (!ok1 || master === false) {
            report(ok1 ? 'SKIPPED (patches_enabled=false -- disabled via config)' : 'SKIPPED (master gate unanswered -- fail-closed)');
            return;
         }
         query('mods.aoc.v1664_fix', function (ok2, val) {
            if (!ok2) { report('SKIPPED (config reply missing -- fail-closed)'); }
            else if (val === false) { report('SKIPPED (kill switch mods.aoc.v1664_fix=false)'); }
            else { wait(0); }
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ebb4fec1 */
