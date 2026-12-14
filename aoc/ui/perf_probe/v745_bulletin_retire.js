(window._aocUiEntries = window._aocUiEntries || []).push('v745_bulletin_retire');
// V-745 (G1165 contract; default ON since 0.88.0, kill switch mods.aoc.v745_fix=false; master patches_enabled).
// The bulletin board (ACE bulletin_board.js) caches every dialog it hides in _unclosedBulletinDialogViews (:209, :244)
// so the same instance can be shown again. _updateBulletinList (:108-125) only destroys the CURRENT dialog when its
// bulletin leaves the board; a hidden dialog whose bulletin expired or was removed stays in the cache, in
// App.gameView's children and in its model trace for the rest of the session. onDialogViewDestroyed (:321-327) and
// recreateDialogView (:339) also leave null entries behind.
//
// Fix: after the stock _updateBulletinList for the alerts (the second of the two calls per board update, so both maps
// are from the same update), once both maps are known, one sweep over the cache. A null entry is deleted. A view is
// retired only when all of these hold at that moment: the cache still holds that exact view under that id, it is not
// the current dialog, it is hidden (isVisible false), its own model id is the key, the id is in neither map, its class
// inherits the base dialog's destroy/willDestroyElement/hideByDestroying unchanged, and it holds no <input> (App.View's
// destroy would re-enable hotkeys). The retired view also leaves App.stonehearth.modalStack (view.js:35-39), so an Esc
// press no longer closes it before reaching the next modal. Retirement removes the cache entry first (CAS), then calls the view's own hideByDestroying(): the stock
// path for destroying a dialog without its closed_callback and without notifying the board, so the current dialog is
// never nulled and no server callback runs for a bulletin the server already removed (stock never calls it for a
// hidden dialog). A destroy that throws or does not finish keeps the view for a bounded retry at the next sweep. Live
// hidden dialogs, the current dialog, notifications and the alert policy are untouched. Client-local. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v745_fix';
   var GATE = 'mods.aoc.v745_fix';
   var MAX_RETRY = 3;
   var C = { sweeps: 0, unknown_map: 0, tombstones: 0, retired: 0, kept_live: 0, kept_current: 0, kept_visible: 0,
             kept_class: 0, kept_identity: 0, retire_faults: 0, retried: 0, abandoned: 0, faults: 0, delivered: 0 };
   var M = { counters: C, inCell: false, debt: [] };
   window._aocV745 = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }

   // pins: normalised function text (ui_page_gate.normalise) -> djb2 hash:length, computed by
   // tools/tests/v745_bulletin_retire.test.js from the loaded ACE source
   var PINS = { update: '6cc5b83b:383', showDialog: '96038142:1086', onDestroyed: 'fac3e4c1:143', destroy: 'ba5aed1f:91',
                willDestroy: '13e9d649:327', hideByDestroying: '5c4a298c:53' };
   M.PINS = PINS;
   function h32(s) {
      var h = 5381;
      for (var i = 0; i < s.length; i++) { h = ((h << 5) + h + s.charCodeAt(i)) | 0; }
      return (h >>> 0).toString(16) + ':' + s.length;
   }
   function raw(fn) { return (typeof fn === 'function' && typeof fn.wrappedFunction === 'function') ? fn.wrappedFunction : fn; }
   function pinOf(fn) { return typeof fn === 'function' ? h32(window._aocPageGate.normalise(raw(fn))) : null; }
   M.pinOf = pinOf;

   var BASE = null;   // the base dialog prototype the admitted classes inherit from
   function isObj(o) { return !!o && typeof o === 'object'; }
   function done(v) { return !!(v.isDestroyed || v.isDestroying); }

   function admitted(v) {
      if (!BASE || !isObj(v) || typeof v.get !== 'function') { return false; }
      if (Object.prototype.hasOwnProperty.call(v, 'destroy') || Object.prototype.hasOwnProperty.call(v, 'hideByDestroying')
            || Object.prototype.hasOwnProperty.call(v, 'willDestroyElement')) { return false; }
      if (!(v.destroy === BASE.destroy && v.willDestroyElement === BASE.willDestroyElement
            && v.hideByDestroying === BASE.hideByDestroying && v.SHOULD_DESTROY_ON_HIDE_DIALOG !== true)) { return false; }
      // App.View.destroy re-enables hotkeys for a view holding an <input> (ACE view.js:28-33), which would turn them back
      // on while the player types elsewhere; such a dialog keeps stock
      var n = 1;
      try { n = typeof v.$ === 'function' ? v.$('input').length : 1; } catch (e) { n = 1; }
      return n === 0;
   }

   function receipt() {
      if (M.inCell || C.delivered !== 0) { return; }
      C.delivered = 1;
      jslog(TAG + ' DELIVERED #1 a hidden bulletin dialog was retired after its bulletin left the board (stock keeps it)');
   }

   // One attempt; true when the view reached destroyed/destroying.
   function retireView(v) {
      try { v.hideByDestroying(); } catch (e) {
         C.retire_faults++;
         jslog(TAG + ' ERROR retiring a hidden bulletin dialog threw (' + (e && e.message ? e.message : e) + '); kept for retry');
      }
      return done(v);
   }

   function retryDebt() {
      var d = M.debt;
      if (!d.length) { return; }
      M.debt = [];
      for (var i = 0; i < d.length; i++) {
         var rec = d[i];
         if (done(rec.view)) { continue; }
         rec.tries++;
         C.retried++;
         if (retireView(rec.view)) { C.retired++; continue; }
         if (rec.tries >= MAX_RETRY) {
            C.abandoned++;
            jslog(TAG + ' ERROR a hidden bulletin dialog did not destroy after ' + rec.tries + ' attempts; left to stock');
            continue;
         }
         M.debt.push(rec);
      }
   }

   function sweep(board) {
      retryDebt();
      var cache = board._unclosedBulletinDialogViews;
      if (!isObj(cache)) { return; }
      if (!isObj(board._bulletins) || !isObj(board._alerts)) { C.unknown_map++; return; }
      C.sweeps++;
      var keys = [];
      for (var k in cache) { if (Object.prototype.hasOwnProperty.call(cache, k)) { keys.push(k); } }
      for (var i = 0; i < keys.length; i++) {
         var id = keys[i];
         var v = cache[id];
         if (v === null) { delete cache[id]; C.tombstones++; continue; }
         if (!isObj(v) || done(v)) { continue; }
         if (v === board._bulletinDialogView) { C.kept_current++; continue; }
         if (v.get('isVisible') !== false) { C.kept_visible++; continue; }
         if (board._bulletins[id] || board._alerts[id]) { C.kept_live++; continue; }
         if (String(v.get('model.id')) !== String(id)) { C.kept_identity++; continue; }
         if (!admitted(v)) { C.kept_class++; continue; }
         // the entry moves to this sweep before the destroy; a view that reentrantly took the slot is never touched
         if (cache[id] !== v) { continue; }
         delete cache[id];
         if (retireView(v)) { C.retired++; receipt(); }
         else { M.debt.push({ view: v, tries: 1 }); }
      }
   }
   M.sweep = sweep;

   function preflight() {
      if (!window._aocPageGate || typeof window._aocPageGate.normalise !== 'function') { return 'page gate normaliser missing'; }
      var B = window.StonehearthBulletinBoard;
      var D = window.App && window.App.StonehearthBaseBulletinDialog;
      if (!B || !B.prototype || !D || typeof D.proto !== 'function') { return 'not ready'; }
      var P = B.prototype, bp = D.proto();
      if (pinOf(P._updateBulletinList) !== PINS.update) { return '_updateBulletinList drifted (' + pinOf(P._updateBulletinList) + ')'; }
      if (pinOf(P.showDialogView) !== PINS.showDialog) { return 'showDialogView drifted (' + pinOf(P.showDialogView) + ')'; }
      if (pinOf(P.onDialogViewDestroyed) !== PINS.onDestroyed) { return 'onDialogViewDestroyed drifted (' + pinOf(P.onDialogViewDestroyed) + ')'; }
      if (pinOf(bp.destroy) !== PINS.destroy) { return 'dialog destroy drifted (' + pinOf(bp.destroy) + ')'; }
      if (pinOf(bp.willDestroyElement) !== PINS.willDestroy) { return 'dialog willDestroyElement drifted (' + pinOf(bp.willDestroyElement) + ')'; }
      if (pinOf(bp.hideByDestroying) !== PINS.hideByDestroying) { return 'dialog hideByDestroying drifted (' + pinOf(bp.hideByDestroying) + ')'; }
      if (P._aocV745) { return 'already installed'; }
      var b = window.App.bulletinBoard;
      if (b && Object.prototype.hasOwnProperty.call(b, '_updateBulletinList')) { return 'instance override on _updateBulletinList'; }
      return true;
   }
   M.preflight = preflight;

   function install() {
      var P = window.StonehearthBulletinBoard.prototype;
      BASE = window.App.StonehearthBaseBulletinDialog.proto();
      var orig = P._updateBulletinList;
      P._aocV745 = { original: orig };
      P._updateBulletinList = function (map, list, type) {
         var r = orig.apply(this, arguments);
         // the trace updates bulletins first, then alerts (bulletin_board.js:76-85): only after the alerts call do both
         // maps come from the same update, so a bulletin moving between them is never read as gone
         if (type === 'alerts') {
            try { sweep(this); } catch (e) { C.faults++; }
         }
         return r;
      };
      jslog(TAG + ' INSTALLED (hidden bulletin dialogs retire after their bulletin leaves the board; kill switch ' + GATE + '=false)');
   }
   M._internals = { install: install, admitted: admitted };

   $(document).ready(function () {
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function arm() {
         var tries = 0;
         (function tick() {
            var pre;
            try { pre = preflight(); } catch (e) { pre = 'preflight threw: ' + e; }
            if (pre === true) { install(); return; }
            if (pre === 'not ready' && ++tries < 120) { setTimeout(tick, 1000); return; }
            jslog(TAG + ' SKIPPED (' + pre + '; stock untouched)');
         })();
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (master gate unanswered; fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query(GATE, function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (config unanswered; fail-closed)');
                  return;
               }
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v745_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 520089bb */
