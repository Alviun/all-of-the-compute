(window._aocUiEntries = window._aocUiEntries || []).push('v577_status_pulse_fix');
// V-577 (default on since its fix/control cells, C-720; kill switch mods.aoc.v577_fix=false; client page only): a removed status icon stops pulsing. status_helper.js removeStatus
// (:46-53) only detaches the icon, while pulseRepeat (jquery.stonehearth.effects.js :19-40) re-arms its 800 ms
// animation from every completion, so the detached icon pulses in jQuery's ticker for the rest of the page; a Town or
// StartMenu view torn down with its warning icon leaks the same way. The fix owns an id -> {helper, parent, node}
// ledger (the helper's _activeStatusEffects stays the parent map it always was): addStatus is the stock body with the
// direct node recorded before the pulse starts; removeStatus and the two views' destroy stop that exact node with
// stop(true, false) -- the running animation is rejected, so its completion never re-arms -- and remove it. Any
// unknown shape or an icon that cannot be owned leaves the page stock. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v577_fix';
   // whitespace-free djb2 of the bodies the game loads (status_helper.js, jquery.stonehearth.effects.js,
   // radiant/js/external/jquery-2.1.4.min.js); tools/tests/v577_status_pulse_fix.test.js recomputes them from the files
   var PINS = {
      addStatus: '7ff201e5',
      removeStatus: '208c72c4',
      pulseRepeat: '9ee8861c',
      stop: '92322199'
   };
   var MAX_TRIES = 30;
   var RETRY_MS = 1000;
   var RETRY_MAX = 3;

   var C = { added: 0, retired: 0, adopted: 0, stock_removes: 0, destroy_retired: 0, retry_scheduled: 0, retry_exhausted: 0, errors: 0, delivered: 0 };
   var records = [];   // { helper, id, parent, node, retiring, retries, retry }
   var tries = 0;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function djb2(t) { var h = 5381; for (var i = 0; i < t.length; i++) { h = ((h * 33) + t.charCodeAt(i)) >>> 0; } return ('00000000' + h.toString(16)).slice(-8); }
   function bodyPin(fn) {
      try { return djb2(Function.prototype.toString.call(fn).replace(/\s+/g, '')); } catch (e) { return 'unreadable'; }
   }

   function find(helper, id) {
      for (var i = 0; i < records.length; i++) {
         if (records[i].helper === helper && records[i].id === id) { return records[i]; }
      }
      return null;
   }

   function forget(rec) {
      var i = records.indexOf(rec);
      if (i >= 0) { records.splice(i, 1); }
   }

   // jQuery 2.1.4 keeps one tick per running animation in $.timers, tagged with its element
   function pulsing(node) {
      var el = node && node[0];
      var timers = $.timers || [];
      for (var i = 0; i < timers.length; i++) {
         if (timers[i] && timers[i].elem === el) { return true; }
      }
      return false;
   }

   // Stops and removes the exact owned node. Only a completed stop + remove releases the record; a failure keeps it,
   // with one owned retry handle, and never throws into the caller.
   function retire(rec, why) {
      if (!rec || rec.retiring) { return false; }
      rec.retiring = true;
      var was = pulsing(rec.node);
      try {
         rec.node.stop(true, false);   // never gotoEnd: the completion that re-arms must not run
         rec.node.remove();
      } catch (e) {
         rec.retiring = false;
         C.errors++;
         schedule(rec, why, e);
         return false;
      }
      if (rec.retry) { try { clearTimeout(rec.retry); } catch (eC) {} rec.retry = null; }
      forget(rec);
      var map = rec.helper && rec.helper._activeStatusEffects;
      if (map && map[rec.id] === rec.parent) { delete map[rec.id]; }
      C.retired++;
      if (was && C.delivered === 0 && !window._aocV577InCell) {
         C.delivered = 1;
         jslog('[aoc] V577 DELIVERED #1 a removed status icon (' + why + ') stopped its re-arming 800 ms pulse (stock keeps it pulsing detached)');
      }
      return true;
   }

   function schedule(rec, why, err) {
      if (rec.retry) { return; }
      if (rec.retries >= RETRY_MAX) {
         C.retry_exhausted++;
         jslog(TAG + ' RETAINED status ' + rec.id + ' (' + why + '): stop/remove failed ' + rec.retries + ' times, last ' + String(err));
         return;
      }
      rec.retries++;
      C.retry_scheduled++;
      rec.retry = setTimeout(function () {
         rec.retry = null;
         retire(rec, why + ' retry');
      }, RETRY_MS);
   }

   // A view's own icon: the record whose parent element lies inside the view (the id alone is per helper).
   function retireForView(view, id, why) {
      if (id === null || id === undefined) { return; }
      var el = view && view.element;
      for (var i = records.length - 1; i >= 0; i--) {
         var rec = records[i];
         var p = rec.parent && rec.parent[0];
         if (rec.id === id && p && el && (el === p || $.contains(el, p))) {
            if (retire(rec, why)) { C.destroy_retired++; }
            return;
         }
      }
   }

   function install() {
      var Helper = window.StonehearthStatusHelper;
      var helper = (typeof App !== 'undefined') && App.statusHelper;
      var Town = (typeof App !== 'undefined') && App.StonehearthTownView;
      var Menu = (typeof App !== 'undefined') && App.StonehearthStartMenuView;
      if (!Helper || !Helper.prototype || !helper || !Town || !Town.reopen || !Menu || !Menu.reopen || !$.fn || !$.fn.pulseRepeat) {
         if (++tries < MAX_TRIES) { setTimeout(install, 2000); }
         else { jslog(TAG + ' SKIPPED (status helper, pulse or the Town/StartMenu classes never appeared)'); }
         return;
      }
      var proto = Helper.prototype;
      if (proto._aocV577) { return; }
      var origAdd = proto.addStatus, origRemove = proto.removeStatus;
      var got = { addStatus: bodyPin(origAdd), removeStatus: bodyPin(origRemove), pulseRepeat: bodyPin($.fn.pulseRepeat), stop: bodyPin($.fn.stop) };
      for (var k in PINS) {
         if (PINS.hasOwnProperty(k) && got[k] !== PINS[k]) {
            jslog(TAG + ' SKIPPED (' + k + ' is not the pinned body: ' + got[k] + ')');
            return;
         }
      }
      if ($.fn.jquery !== '2.1.4' || helper.addStatus !== origAdd || helper.removeStatus !== origRemove) {
         jslog(TAG + ' SKIPPED (jQuery ' + $.fn.jquery + ' or an instance-level helper method)');
         return;
      }
      var dA = Object.getOwnPropertyDescriptor(proto, 'addStatus'), dR = Object.getOwnPropertyDescriptor(proto, 'removeStatus');
      if (!dA || !dR || !dA.writable || !dR.writable) {
         jslog(TAG + ' SKIPPED (helper methods are not writable own properties)');
         return;
      }

      // late install: every live entry must be exactly one direct icon under its recorded parent; an entry whose icon
      // was already removed (stock keeps the map entry) may still be pulsing detached and cannot be owned -> page stays stock
      var adopt = [];
      var map = helper._activeStatusEffects || {};
      for (var sid in map) {
         if (!map.hasOwnProperty(sid)) { continue; }
         var parent = map[sid];
         var kids = parent && parent.children ? parent.children('[statusId=' + sid + ']') : null;
         if (!kids || kids.length !== 1) {
            jslog(TAG + ' SKIPPED (status ' + sid + ' has ' + (kids ? kids.length : 'no') + ' direct icons; an earlier removal cannot be owned, stock until F5)');
            return;
         }
         adopt.push({ helper: helper, id: Number(sid), parent: parent, node: kids.first(), retiring: false, retries: 0, retry: null });
      }

      proto.addStatus = function (element, status_icon, offset_top, offset_left, absolute) {
         this._statusIds = this._statusIds + 1;
         var status_id = this._statusIds;
         this._activeStatusEffects[status_id] = element;

         var status = $('<div>')
            .attr('statusId', status_id)
            .addClass('statusIcon')
            .appendTo(element);

         if (offset_top != null && offset_top != undefined) {
            status.offset({ top: offset_top, left: offset_left });
         }

         if (absolute) {
            status.css('position', 'absolute');
         } else {
            status.css('display', 'inline-block');
         }

         var fullIconPath = '/stonehearth/ui/common/status_helper/images/' + status_icon;
         var statusImage = $('<img>').attr('src', fullIconPath)
                .addClass('statusIconImage')
                .appendTo(status);

         // owned before the pulse starts: animate runs its first step synchronously
         records.push({ helper: this, id: status_id, parent: element, node: status, retiring: false, retries: 0, retry: null });
         C.added++;

         status.show();
         status.pulseRepeat();

         return status_id;
      };
      try {
         proto.removeStatus = function (status_id) {
            var rec = find(this, status_id);
            if (!rec) {
               C.stock_removes++;
               return origRemove.call(this, status_id);
            }
            retire(rec, 'removeStatus');
         };
      } catch (eP) {
         if (proto.addStatus !== origAdd) { proto.addStatus = origAdd; }
         jslog(TAG + ' SKIPPED (publication failed: ' + String(eP) + ')');
         return;
      }
      proto._aocV577 = true;
      for (var a = 0; a < adopt.length; a++) { records.push(adopt[a]); C.adopted++; }

      Town.reopen({
         destroy: function () {
            try { retireForView(this, this._inventoryTabStatus, 'town destroy'); } catch (e) { C.errors++; }
            finally { return this._super.apply(this, arguments); }
         }
      });
      Menu.reopen({
         destroy: function () {
            try { retireForView(this, this._townMenuStatus, 'start menu destroy'); } catch (e) { C.errors++; }
            finally { return this._super.apply(this, arguments); }
         }
      });
      window._aocV577 = { counters: C, records: records };
      jslog(TAG + ' INSTALLED (removed status icons stop their pulse; adopted ' + adopt.length + ')');
   }

   // G-972: the AOC master is read successfully first; an explicit false or an unreadable answer leaves the page stock,
   // and only then the module's own default/kill switch decides. Nothing is wrapped before both answers.
   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (m) {
               if (!m || typeof m !== 'object') { jslog(TAG + ' SKIPPED (master answer unreadable)'); return; }
               if (m['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)'); return; }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v577_fix')
                  .done(function (o) {
                     if (!o || typeof o !== 'object') { jslog(TAG + ' SKIPPED (own config answer unreadable)'); return; }
                     if (o['mods.aoc.v577_fix'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v577_fix=false)'); return; }
                     install();
                  })
                  .fail(function () { jslog(TAG + ' SKIPPED (own config request failed)'); });
            })
            .fail(function () { jslog(TAG + ' SKIPPED (master config request failed)'); });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b1d5241 */
