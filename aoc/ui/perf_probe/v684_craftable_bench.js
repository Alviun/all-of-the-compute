(window._aocUiEntries = window._aocUiEntries || []).push('v684_craftable_bench');
// V-684 (P12, blue contract G1001): ACE's recipe craftability marker (show_team_workshop.js _areRequirementsMet
// :2460-2513) checks the workbench only through self.workshopData (:2471), which no first-party code writes, so a
// recipe whose bench is not placed shows as craftable (is_craftable 1, HTML :124, LESS :308-310) while the preview
// (_setPreviewStyling :2383-2397) marks the bench as missing. Server crafting authority is not involved.
//
// Fix (gate mods.aoc.v684_fix, default on since its fix/control cells (C720), kill switch mods.aoc.v684_fix=false;
// client-local, no server body, no save state): a guarded postfilter on the prototype's _areRequirementsMet.
//   * ACE's body runs exactly once with the same this/arguments. Its false, its throw and its ingredient identifier
//     writes (:2491-2501) stay ACE's own; only a true answer is examined, and nothing is ever written.
//   * Admitted: a plain recipe with own data hasWorkshop === true, no truthy is_auto_craft, an own plain workshop with
//     a string uri and absent or string-array equivalents, and an absent or falsy data self.workshopData. No
//     workshop, auto-craft, a truthy or accessor workshopData, accessor or inherited fields and unknown shapes keep
//     ACE's answer.
//   * The map is the manager's live workbench tracker data (App.workshopManager.workbenchItemTrackerData; its only
//     writer is ACE's trace :21-39, pinned). Nil keeps ACE's answer. A plain object (the manager's initial {} :9) or
//     the Ember.Object the radiant trace builds (ACE's trace.js:157) answers true only when the exact uri or, in the
//     preview's order, the first truthy equivalent is an own data entry; otherwise false, as the preview shows.
//     Accessor or inherited entries and any other map shape keep ACE's answer.
//   * Server authority, queue-anyway, auto-crafter enabled recipes and sorting are untouched (none reads the marker).
// Install: ACE's _areRequirementsMet (raw or inside Ember 1.8.1's superWrapper, both builds pinned), the preview whose
// order is mirrored and the manager's tracker writer must match their pins; otherwise SKIPPED and ACE stays as is.
// V-683/V-686 own _build_workshop_ui; this module never reads or writes that slot.
// Bounded receipt: one `V684 DELIVERED #1` row the first time a natural correction on a visible workshop row is
// confirmed in the recipe model and both DOM markers. Cell traffic (window._aocV684.cell_active, or an own
// _aocV684Cell === true on the view) is booked as cell_corrected and never emits it. ES5.
(function () {
   var TAG = '[aoc] PATCH v684_fix';
   var MAX_FAULT_ROWS = 3;
   var MAX_RECEIPT_CHECKS = 5;
   var counters = { install_state: 'none', installed: 0, calls: 0, ace_false: 0, ace_threw: 0,
                    kept_no_workshop: 0, kept_auto: 0, kept_foreign_data: 0, kept_shape: 0, kept_nil_map: 0,
                    kept_map_shape: 0, map_plain: 0, map_ember: 0, present: 0, corrected: 0, stub_corrected: 0,
                    cell_corrected: 0, judge_faults: 0, receipt_checks: 0, delivered: 0 };
   var api = window._aocV684 = { counters: counters, cell_active: false, wrapper: null, original: null, pins: null };
   var ORIGINAL = null;
   var faultRows = 0;
   var receiptPending = false;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }

   // ---- full-body guard (the v683_focus_owner form: normalized text, FNV-1a 32 + length) ---------------------------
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
   // Ember 1.8.1's superWrapper in both shipped forms (ember-1.8.1.min.js as loaded: 67af46d8/196; ember-1.8.1.js:
   // ee49ae14/308). A wrappedFunction marker alone is never admission.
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

   // ACE 0.9.6.22 show_team_workshop.js 65BD76690720BFE84E022724CFF53E847E7E848142040B354163A9231D0B9D1F.
   var ACE_REQ = { fnv: 'f259606a', len: 1253 };       // _areRequirementsMet :2460-2513 (wrapped)
   var ACE_PREVIEW = { fnv: '19025c42', len: 3040 };   // _setPreviewStyling :2363-2458 (bench order mirrored)
   var ACE_INIT = { fnv: '7b41365e', len: 970 };       // App.workshopManager.init :17-48 (the map's only writer)

   // ---- admission: data reads only, no getter is ever invoked ----------------------------------------------------
   var ABSENT = { absent: true };
   // Own data value, ABSENT when the key is nowhere on the chain, null for an accessor or an inherited key.
   function slot(o, k) {
      var d = Object.getOwnPropertyDescriptor(o, k);
      if (d) { return hasOwn(d, 'value') ? { value: d.value } : null; }
      return (k in o) ? null : ABSENT;
   }
   // The first descriptor on the prototype chain (self.workshopData may legitimately be absent everywhere).
   function chainSlot(o, k) {
      for (var p = o; p !== null && p !== undefined; p = Object.getPrototypeOf(p)) {
         var d = Object.getOwnPropertyDescriptor(p, k);
         if (d) { return hasOwn(d, 'value') ? { value: d.value } : null; }
      }
      return ABSENT;
   }
   function isPlain(o) { return o !== null && typeof o === 'object' && Object.getPrototypeOf(o) === Object.prototype; }
   function emberObjectProto() {
      var E = window.Ember;
      return (E && typeof E.Object === 'function' && E.Object.prototype) || null;
   }
   function mapShape(m) {
      if (!m) { return 'nil'; }
      if (typeof m !== 'object') { return 'other'; }
      var p = Object.getPrototypeOf(m);
      if (p === Object.prototype) { return 'plain'; }
      if (p !== null && p === emberObjectProto()) { return 'ember'; }
      return 'other';
   }
   // Returns { v: 'present' | 'absent' | keep reason, map: shape, uri }.
   function judge(self, recipe) {
      var out = { v: 'shape', map: '', uri: '' };
      if (!isPlain(recipe)) { return out; }
      var hw = slot(recipe, 'hasWorkshop');
      if (!hw) { return out; }
      if (hw === ABSENT || hw.value === false) { out.v = 'no_workshop'; return out; }
      if (hw.value !== true) { return out; }
      var ac = slot(recipe, 'is_auto_craft');
      if (!ac) { return out; }
      if (ac !== ABSENT && ac.value) { out.v = 'auto'; return out; }
      var ws = slot(recipe, 'workshop');
      if (!ws || ws === ABSENT || !isPlain(ws.value)) { return out; }
      var uri = slot(ws.value, 'uri');
      if (!uri || uri === ABSENT || typeof uri.value !== 'string' || uri.value === '') { return out; }
      var keys = [uri.value];
      out.uri = uri.value;
      var eq = slot(ws.value, 'equivalents');
      if (!eq) { return out; }
      if (eq !== ABSENT && eq.value !== undefined && eq.value !== null) {
         if (!Array.isArray(eq.value)) { return out; }
         for (var i = 0; i < eq.value.length; i++) {
            var e = slot(eq.value, String(i));
            if (!e || e === ABSENT || typeof e.value !== 'string') { return out; }
            keys.push(e.value);
         }
      }
      if (self === null || (typeof self !== 'object' && typeof self !== 'function')) { return out; }
      var wd = chainSlot(self, 'workshopData');
      if (!wd || (wd !== ABSENT && wd.value)) { out.v = 'foreign_data'; return out; }
      var app = window.App;
      if (!app || typeof app !== 'object') { return out; }
      var mg = slot(app, 'workshopManager');
      if (!mg || mg === ABSENT || !isPlain(mg.value)) { return out; }
      var md = slot(mg.value, 'workbenchItemTrackerData');
      if (!md || md === ABSENT) { return out; }
      var shape = mapShape(md.value);
      out.map = shape;
      if (shape === 'nil') { out.v = 'nil_map'; return out; }
      if (shape === 'other') { out.v = 'map_shape'; return out; }
      // the preview's order: exact uri first, then the first truthy equivalent
      for (var k = 0; k < keys.length; k++) {
         var s = slot(md.value, keys[k]);
         if (!s) { out.v = 'map_shape'; return out; }
         if (s !== ABSENT && s.value) { out.v = 'present'; return out; }
      }
      out.v = 'absent';
      return out;
   }

   function fault(e) {
      counters.judge_faults++;
      if (faultRows < MAX_FAULT_ROWS) { faultRows++; jslog(TAG + ' admission fault (ACE answer kept): ' + errText(e)); }
   }
   function isCellView(view) {
      if (!view || typeof view !== 'object' || !hasOwn(view, '_aocV684Cell')) { return false; }
      var d = Object.getOwnPropertyDescriptor(view, '_aocV684Cell');
      return !!d && hasOwn(d, 'value') && d.value === true;
   }
   function isLiveView(view) {
      var C = window.App && App.StonehearthTeamCrafterView;
      return !!C && typeof C === 'function' && view instanceof C && !view.isDestroying && !view.isDestroyed;
   }
   function rowOf(view, key) {
      var $c = view.$('.itemContainer');
      if (!$c) { return null; }
      for (var i = 0; i < $c.length; i++) {
         if ($($c[i]).attr('recipe_key') === key) { return $c[i]; }
      }
      return null;
   }
   // Runs after ACE's :1150-1151 writes and the template's binding flush: the model and both DOM markers must show
   // the corrected 0 and the bench must still be missing in the live map.
   function confirmReceipt(view, recipe, key) {
      if (counters.delivered > 0 || api.cell_active === true || isCellView(view) || !isLiveView(view)) { return; }
      if (!view.get('isVisible') || !view.allRecipes || view.allRecipes[key] !== recipe) { return; }
      if (Ember.get(recipe, 'is_craftable') !== 0) { return; }
      var j = judge(view, recipe);
      if (j.v !== 'absent') { return; }
      var row = rowOf(view, key);
      if (!row || String($(row).attr('is_craftable')) !== '0') { return; }
      if (String($(row).find('.item').attr('is_craftable')) !== '0') { return; }
      counters.delivered = 1;
      var alias = '?';
      try { alias = String(view.get('model.alias')); } catch (e) {}
      jslog('[aoc] V684 DELIVERED #1 craftability marker 1 -> 0 (recipe ' + key + ' of ' + alias + ': workshop ' + j.uri
         + ' and its equivalents not placed, preview agrees; ACE would show it craftable; map ' + j.map + ')');
   }
   function booked(view, recipe) {
      if (api.cell_active === true || isCellView(view)) { counters.cell_corrected++; return; }
      if (!isLiveView(view)) { counters.stub_corrected++; return; }
      counters.corrected++;
      if (counters.delivered > 0 || receiptPending || counters.receipt_checks >= MAX_RECEIPT_CHECKS) { return; }
      var key;
      try {
         key = recipe.recipe_key;
         if (typeof key !== 'string' || !view.get('isVisible') || !view.allRecipes || view.allRecipes[key] !== recipe) { return; }
      } catch (e) { return; }
      receiptPending = true;
      counters.receipt_checks++;
      setTimeout(function () {
         receiptPending = false;
         try { confirmReceipt(view, recipe, key); } catch (e2) {}
      }, 250);
   }

   // The postfilter. ACE's answer is final unless it is true for an admitted recipe whose bench the map shows missing.
   var WRAP = function (recipe, highestLevel) {
      counters.calls++;
      var r;
      try { r = ORIGINAL.apply(this, arguments); }
      catch (e) { counters.ace_threw++; throw e; }
      if (r !== true) { counters.ace_false++; return r; }
      var j;
      try { j = judge(this, recipe); }
      catch (e2) { fault(e2); return r; }
      if (j.map === 'plain') { counters.map_plain++; } else if (j.map === 'ember') { counters.map_ember++; }
      if (j.v === 'present') { counters.present++; return r; }
      if (j.v !== 'absent') { counters['kept_' + j.v]++; return r; }
      booked(this, recipe);
      return false;
   };

   api.wrapper = WRAP;
   api.signatureOf = signatureOf;
   api.pins = { requirements: ACE_REQ.fnv + '/' + ACE_REQ.len, preview: ACE_PREVIEW.fnv + '/' + ACE_PREVIEW.len,
                init: ACE_INIT.fnv + '/' + ACE_INIT.len };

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
      var live = P._areRequirementsMet;
      if (live === WRAP) { return skip('already applied (the prototype carries this postfilter)', 'installed'); }
      if (!matches(ACE_REQ, live)) { return skip('_areRequirementsMet body signature differs: read ' + describeBody(live)); }
      if (!matches(ACE_PREVIEW, P._setPreviewStyling)) {
         return skip('_setPreviewStyling body signature differs (the mirrored bench order is unproven): read ' + describeBody(P._setPreviewStyling));
      }
      var M = App.workshopManager;
      if (!isPlain(M)) { return skip('App.workshopManager is not the plain ACE manager object'); }
      if (!matches(ACE_INIT, M.init)) { return skip('App.workshopManager.init body signature differs (the map writer is unproven): read ' + describeBody(M.init)); }
      var md = Object.getOwnPropertyDescriptor(M, 'workbenchItemTrackerData');
      if (!md || !hasOwn(md, 'value')) { return skip('workbenchItemTrackerData is not a plain data slot of the manager'); }
      if (!emberObjectProto()) { return skip('Ember.Object missing'); }
      var d = Object.getOwnPropertyDescriptor(P, '_areRequirementsMet');
      if (!d || !hasOwn(d, 'value') || d.writable !== true) { return skip('the prototype _areRequirementsMet slot is not a plain writable value'); }
      try {
         ORIGINAL = live;
         P._areRequirementsMet = WRAP;
         if (C.proto()._areRequirementsMet !== WRAP) { throw new Error('assignment did not land'); }
      } catch (e) {
         try { if (P._areRequirementsMet === WRAP) { P._areRequirementsMet = live; } } catch (e2) {}
         ORIGINAL = null;
         return skip('install fault, prototype restored: ' + errText(e), 'rolled_back');
      }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (postfilter on ACE _areRequirementsMet ' + ACE_REQ.fnv + '/' + ACE_REQ.len + ' ('
         + (live.wrappedFunction ? 'ember-wrapped' : 'plain') + '); bench presence read from the manager map in the '
         + 'preview order (_setPreviewStyling ' + ACE_PREVIEW.fnv + '/' + ACE_PREVIEW.len + ', writer init '
         + ACE_INIT.fnv + '/' + ACE_INIT.len + '); ACE runs once, nothing written; default on since its fix/control '
         + 'cells (C720); kill switch mods.aoc.v684_fix=false)');
      return true;
   }
   api.install = install;   // the offline suite and the CEF cell read it; one install per page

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
      if (window.App && App.StonehearthTeamCrafterView && App.workshopManager && window.Ember) {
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
         query('mods.aoc.v684_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v684_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 41566e97 */
