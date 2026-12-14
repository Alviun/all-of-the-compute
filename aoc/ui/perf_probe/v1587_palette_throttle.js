(window._aocUiEntries = window._aocUiEntries || []).push('v1587_palette_throttle');
// V-1587 (UI/input; kill switch mods.aoc.v1587_fix=false, default on; client UI only). ACE's item palette widget
// (item_palette.js:400) defines its search filter as $.throttle(500, function () {...}) once in the widget's prototype,
// so every palette on the page shares one throttle: one clock, one pending call. A palette that filters within 500 ms
// of another's call cancels that palette's pending filter and runs only its own, so after typing "chair" a search can
// keep showing the beds of "be" until the next key (Codex G-1441: 39/39 with a second palette updating 110-490 ms
// later). Fix: every palette gets its own $.throttle(500, ...) around ACE's own filter function (the same library,
// delay and body; created at the palette's first filter call), and a palette destroyed before its pending filter runs
// skips it. ACE's filter function is read once at install: the shared throttle runs it synchronously for a stand-in
// palette (an empty detached list, no search), whose search box reads the function that calls it. The function must
// match its pin, else SKIPPED and every palette keeps the shared throttle. V-680/V-681/V-694 call the filter through the
// same slot and are unchanged; V-681 pins the shared throttle in the widget's original prototype (_proto), which stays.
// Bounded receipt: one `V1587 DELIVERED #1` row the first time a palette filters while another palette's filter is
// still pending (the case where the shared throttle dropped it), outside a cell. ES5 for Chromium 55.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1587_fix';
   var DELAY = 500;
   // ACE 0.9.6.23 item_palette.js :400-431, the function inside $.throttle (normalized text, FNV-1a 32 + length)
   var PIN = '42590a94/1002';
   var counters = { install_state: 'none', installed: 0, palettes: 0, calls: 0, overlaps: 0, skipped_destroyed: 0, faults: 0, delivered: 0 };
   var api = window._aocV1587 = { counters: counters, cell_active: false, pin: PIN, signatureOf: null, filter: null };
   var FILTER = null;
   var pending = [];   // palettes whose own filter is waiting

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
      if (typeof fn !== 'function') { return null; }
      var t = normText(fn);
      return fnv1a(t) + '/' + t.length;
   }
   api.signatureOf = signatureOf;

   // ACE's filter function, read through a stand-in palette: the shared throttle calls it synchronously when no palette
   // filtered within its delay; the stand-in's search box (a sloppy function, so it may read its caller) records it.
   function readFilter(shared) {
      var probe = new Function('var f = arguments.callee; f.found = f.caller; return "";');
      var standIn = { searchInput: { val: probe }, palette: $('<div>') };
      shared.call(standIn);
      return probe.found || null;
   }

   function remove(inst) {
      for (var i = 0; i < pending.length; i++) { if (pending[i] === inst) { pending.splice(i, 1); return; } }
   }
   // the palette's own throttle (created at its first filter call) around ACE's filter
   function dispatch() {
      var inst = this;
      counters.calls++;
      var own = inst._aocV1587Throttle;
      if (!own) {
         counters.palettes++;
         own = inst._aocV1587Throttle = $.throttle(DELAY, function () {
            remove(inst);
            if (inst.isDestroyed) { counters.skipped_destroyed++; return; }
            return FILTER.apply(inst, arguments);
         });
      }
      try {
         if (pending.length > (pending.indexOf(inst) >= 0 ? 1 : 0)) {
            counters.overlaps++;
            if (counters.delivered === 0 && !api.cell_active) {
               counters.delivered = 1;
               jslog('[aoc] V1587 DELIVERED #1 a palette filtered while another palette\'s filter was waiting; both ran');
            }
         }
         if (pending.indexOf(inst) < 0) { pending.push(inst); }
      } catch (e) { counters.faults++; }
      return own.apply(inst, arguments);
   }
   api.dispatch = dispatch;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var W = window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette;
      if (typeof W !== 'function' || !W.prototype || !W._proto) { return skip('the item palette is not a jQuery UI widget class'); }
      if (typeof $.throttle !== 'function') { return skip('$.throttle is missing'); }
      var shared = W._proto._updateAllItemsSearchFilter;
      if (typeof shared !== 'function') { return skip('the palette has no _updateAllItemsSearchFilter'); }
      var fn = null;
      try { fn = readFilter(shared); } catch (e) { return skip('reading ACE\'s filter failed: ' + errText(e)); }
      if (!fn) { return skip('the shared filter did not run at once (a palette filtered within ' + DELAY + ' ms)'); }
      if (signatureOf(fn) !== PIN) { return skip('ACE\'s filter body signature differs: read ' + signatureOf(fn)); }
      var d = Object.getOwnPropertyDescriptor(W.prototype, '_updateAllItemsSearchFilter');
      if (!d || !Object.prototype.hasOwnProperty.call(d, 'value') || d.writable !== true) { return skip('the prototype slot is not a plain writable value'); }
      FILTER = fn;
      api.filter = fn;
      W.prototype._updateAllItemsSearchFilter = dispatch;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (each item palette has its own 500 ms search filter throttle around ACE\'s filter ' + PIN
         + '; default on, kill switch mods.aoc.v1587_fix=false)');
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
      if (window.jQuery && jQuery.stonehearth && jQuery.stonehearth.stonehearthItemPalette) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 60) { skip('the item palette widget never became ready'); return; }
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
         query('mods.aoc.v1587_fix', function (ok2, val) {
            if (!ok2) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               skip('config reply missing -- fail-closed');
               return;
            }
            if (val === false) { skip('kill switch mods.aoc.v1587_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d237090c */
