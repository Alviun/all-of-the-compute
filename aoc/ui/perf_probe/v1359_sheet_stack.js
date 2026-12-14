(window._aocUiEntries = window._aocUiEntries || []).push('v1359_sheet_stack');
// V-1359 (Codex G-1358/G-1401, CR-634/CR-722; client page only, no save state; kill switch mods.aoc.v1359_fix). ACE's
// citizen character sheet (citizen_character_sheet.js show :87-91) pushes itself on App.stonehearth.modalStack at every
// show, and the client shows the same sheet again for every other citizen (stonehearth_client.js showCharacterSheet),
// while dismiss (:76-85) and the base destroy (view.js:36-38) take out only the first slot. So the stack fills with the
// same sheet (24 slots after 23 citizens), and a citizen switch under a confirmation dialog puts the sheet above the
// dialog: Esc then closes the sheet before the dialog. After the final destroy 22 slots point at a destroyed view.
// Fix (one reopen layer on the sheet class, Codex's sheet-local contract): a show of a sheet that already has a slot
// keeps its oldest slot and takes out every later slot of the same sheet (ACE's own push included), so it never moves
// above a dialog opened after it; a show without a slot is pushed on top as before. Dismiss and destroy take out every
// slot of this sheet, never another view's. Global Esc handling, the same-citizen toggle and the pet sheet are untouched.
// Installed only when the sheet's show is ACE's shape (push after _super); one bounded DELIVERED row the first time a
// slot was kept or scrubbed outside a cell (window._aocV1359.cell_active). ES5.
(function () {
   var TAG = '[aoc] PATCH ';
   var counters = { install_state: 'none', kept: 0, scrubbed: 0, faults: 0, delivered: 0, cell: 0 };
   var api = window._aocV1359 = { counters: counters, on: false, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function norm(s) { return String(s).replace(/\s+/g, ' '); }
   function protoOf(View) {
      try { if (typeof View.proto === 'function') { return View.proto(); } } catch (e) {}
      return View.prototype;
   }
   function stack() { return (window.App && App.stonehearth && App.stonehearth.modalStack) || null; }

   function booked(kind, n) {
      if (n <= 0) { return; }
      if (api.cell_active === true) { counters.cell += n; return; }
      counters[kind] += n;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V1359 DELIVERED #1 the character sheet kept one place on the Esc stack (' + kind + ' ' + n + ')');
      }
   }
   // every slot of v above index `keep` (keep = -1: every slot)
   function scrub(st, v, keep) {
      var n = 0;
      for (var j = st.length - 1; j > keep; j--) {
         if (st[j] === v) { st.splice(j, 1); n++; }
      }
      return n;
   }

   function fix(View) {
      var p = protoOf(View);
      // Ember 1.8 wraps a method that calls _super in a superWrapper; ACE's body is its wrappedFunction
      var ssrc = norm(p.show && p.show.wrappedFunction ? p.show.wrappedFunction : p.show);
      if (ssrc.indexOf('this._super(); App.stonehearth.modalStack.push(this);') < 0) {
         throw 'show() is not ACE\'s shape (push after _super)';
      }
      View.reopen({
         show: function () {
            var st = stack();
            var had = st ? st.indexOf(this) : -1;
            var r = this._super.apply(this, arguments);
            try {
               if (st) {
                  if (this.isDestroying || this.isDestroyed) { booked('scrubbed', scrub(st, this, -1)); }
                  else if (had > -1) { booked('kept', scrub(st, this, had)); }
               }
            } catch (e) { counters.faults++; }
            return r;
         },
         dismiss: function () {
            var r = this._super.apply(this, arguments);
            try { var st = stack(); if (st) { booked('scrubbed', scrub(st, this, -1)); } } catch (e) { counters.faults++; }
            return r;
         },
         destroy: function () {
            try { var st = stack(); if (st) { booked('scrubbed', scrub(st, this, -1)); } } catch (e) { counters.faults++; }
            return this._super.apply(this, arguments);
         }
      });
   }

   function skip(reason) {
      counters.install_state = 'skipped';
      jslog(TAG + 'v1359_fix SKIPPED (' + reason + ')');
   }
   function arm(tries) {
      var View = window.App && App.StonehearthCitizenCharacterSheetView;
      if (!View || !View.reopen || typeof Ember === 'undefined') {
         if (tries >= 60) { skip('the character sheet class did not become available'); return; }
         setTimeout(function () { arm(tries + 1); }, 1000);
         return;
      }
      try {
         fix(View);
         api.on = true;
         counters.install_state = 'installed';
         jslog(TAG + 'v1359_fix INSTALLED (the character sheet keeps one place on the Esc stack when it switches citizens)');
      } catch (e) { skip(errText(e)); }
   }

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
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
         query('mods.aoc.v1359_fix', function (ok2, a) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (a === false) { skip('kill switch mods.aoc.v1359_fix=false'); return; }
            arm(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 76564dff */
