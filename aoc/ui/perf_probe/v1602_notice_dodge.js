(window._aocUiEntries = window._aocUiEntries || []).push('v1602_notice_dodge');
// V-1602 (Codex G-1473, a play session: a notice covered the Citizens list's work boxes and the build menu's templates;
// client page only, no save state; kill switch mods.aoc.v1602_fix=false): the game's notices (#notificationPanel, the
// bulletin and alert toasts top right) are placed without regard to open windows. While a notice is shown and it overlaps
// an open window (div.gui > div.window, or the building designer's template list), the panel moves down to just below the lowest such window when it fits in the
// view; otherwise it stays where the game put it. It goes back the moment nothing overlaps. Nothing else of the panel
// is touched (its own top/right, its contents, clicks). Checked twice a second; with no notice shown the check ends at once. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1602_fix';
   var api = window._aocNoticeDodge = { on: false, counters: { checks: 0, moved: 0, back: 0, faults: 0, delivered: 0 }, cell_active: false };
   var GAP = 8;
   var _shift = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function rect(el) { try { return el.getBoundingClientRect(); } catch (e) { return null; } }
   function shown(el) {
      if (!el || !el.offsetWidth || !el.offsetHeight) { return false; }
      try { var cs = window.getComputedStyle(el); return cs.display !== 'none' && cs.visibility !== 'hidden' && cs.opacity !== '0'; } catch (e) { return false; }
   }
   function overlaps(a, b) { return a && b && a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom; }

   // the panel's box as the game places it (without this module's own shift)
   function baseBox(panel) {
      var r = rect(panel);
      if (!r) { return null; }
      return { left: r.left, right: r.right, top: r.top - _shift, bottom: r.bottom - _shift };
   }
   // the toasts' own boxes: .bulletinNotification / .alertNotification are absolutely placed (base_notification.less), so the
   // panels that hold them have no height of their own (the first cell measured the panels and saw no notice)
   function toastBox(panel) {
      var kids = panel.querySelectorAll('.bulletinNotification, .alertNotification');
      var box = null;
      for (var i = 0; i < kids.length; i++) {
         if (!shown(kids[i])) { continue; }
         var r = rect(kids[i]);
         if (!r || !r.width || !r.height) { continue; }
         box = box ? { left: Math.min(box.left, r.left), right: Math.max(box.right, r.right), top: Math.min(box.top, r.top - _shift),
                       bottom: Math.max(box.bottom, r.bottom - _shift) } : { left: r.left, right: r.right, top: r.top - _shift, bottom: r.bottom - _shift };
      }
      return box;
   }
   function setShift(panel, dy) {
      if (dy === _shift) { return; }
      _shift = dy;
      panel.style.transform = dy ? 'translateY(' + dy + 'px)' : '';
   }
   api.check = function () {
      var panel = document.getElementById('notificationPanel');
      if (!panel) { return; }
      var box = toastBox(panel);
      if (!box) { if (_shift) { setShift(panel, 0); api.counters.back++; } return; }
      api.counters.checks++;
      // the game's windows, and the building designer's template list, a .paper panel inside #buildingDesigner.gui
      // (building_designer_3/template_list; Codex G-1477: a notice over it, 67_buildings)
      var wins = document.querySelectorAll('.gui > .window, #templateListRoot');
      var lowest = null;
      for (var i = 0; i < wins.length; i++) {
         if (!shown(wins[i])) { continue; }
         var w = rect(wins[i]);
         if (overlaps(box, w)) { lowest = lowest === null ? w.bottom : Math.max(lowest, w.bottom); }
      }
      if (lowest === null) {
         if (_shift) { setShift(panel, 0); api.counters.back++; }
         return;
      }
      var dy = Math.ceil(lowest + GAP - box.top);
      var viewH = window.innerHeight || document.documentElement.clientHeight || 0;
      if (dy <= 0 || box.bottom + dy > viewH - GAP) {
         if (_shift) { setShift(panel, 0); api.counters.back++; }
         return;
      }
      if (dy !== _shift) {
         setShift(panel, dy);
         api.counters.moved++;
         if (!api.cell_active && api.counters.delivered === 0) {
            api.counters.delivered = 1;
            jslog('[aoc] V1602 DELIVERED #1 a notice moved below an open window it covered');
         }
      }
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
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1602_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1602_fix=false'); return; }
            api.on = true;
            setInterval(function () { try { api.check(); } catch (e) { api.counters.faults++; } }, 500);
            jslog(TAG + ' INSTALLED (a notice that covers an open window moves just below it while it fits in the view)');
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ecb8c814 */
