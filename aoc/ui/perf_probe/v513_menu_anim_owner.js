(window._aocUiEntries = window._aocUiEntries || []).push('v513_menu_anim_owner');
// V-513 (default ON since 0.88.0, kill switch mods.aoc.v513_fix=false; master patches_enabled). The start-menu widget
// (ACE stonehearth_menu.js) registers a new anonymous webkitAnimationEnd handler on every .menuItemGroup each time
// showMenu runs (:33-39) and again in the custom-menu close branch of its click handler (:211-216). Nothing removes
// them, so every menu use leaves one more handler per group.
//
// All those handlers are the same function text: they read e.target, test the 'down' class and hide it, so one or
// many give the same result. This module (v2, CR-16; the parked v1 owner/adoption design is retired) wraps the widget's
// showMenu: after the original body runs, each group keeps ONE handler whose source, without comments and whitespace,
// is exactly the stock handler's, and the other copies of that same text are removed by their own function reference.
// A handler with any other text (another mod's, or a changed stock body) is never touched, and a namespaced binding
// is never touched. The custom close branch does not call showMenu; the next showMenu (every open does) removes
// its copy, so a group holds at most two. An unreadable jQuery event registry or an unknown showMenu body keeps stock.
// Client-local; no server, save or gameplay state. ES5.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v513_fix';
   var GATE = 'mods.aoc.v513_fix';
   // the stock handler, normalised (comments and whitespace removed): both registration sites give this text
   var STOCK_SIG = "function(e){varel=$(e.target);if(el&&el.hasClass('down')){el.hide();}}";
   var C = { calls: 0, groups: 0, removed: 0, remove_failed: 0, kept: 0, foreign_seen: 0, unreadable: 0, faults: 0,
             delivered: 0 };
   var M = { counters: C, inCell: false, STOCK_SIG: STOCK_SIG };
   window._aocV513 = M;

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function norm(fn) {
      var s = String(fn);
      s = s.replace(/\/\/[^\n]*/g, '');   // line comments (the stock body has one)
      return s.replace(/\s+/g, '');
   }
   M.norm = norm;

   function stockHandlers(el) {
      var events = $._data(el, 'events');
      if (events === undefined) { return []; }
      if (!events || typeof events !== 'object') { return null; }
      var list = events.webkitAnimationEnd, out = [];
      if (!list || !list.length) { return out; }
      for (var k = 0; k < list.length; k++) {
         var h = list[k];
         if (!h || typeof h.handler !== 'function' || h.namespace || h.selector) { C.foreign_seen++; continue; }
         if (norm(h.handler) !== STOCK_SIG) { C.foreign_seen++; continue; }
         out.push(h.handler);
      }
      return out;
   }

   // One pass over the widget's groups. The LAST stock-text handler is kept, so the final hide of a dispatch still
   // runs after any foreign handler bound before it, as in stock. Removal counts only once a re-read confirms it.
   function dedupe(widget) {
      var groups;
      try { groups = widget.menu.find('.menuItemGroup'); } catch (e) { C.faults++; return; }
      for (var i = 0; i < groups.length; i++) {
         var el = groups[i], own;
         try { own = stockHandlers(el); } catch (eRead) { own = null; }
         if (own === null) { C.unreadable++; continue; }
         if (!own.length) { continue; }
         C.groups++;
         C.kept++;
         var extra = own.slice(0, own.length - 1);
         for (var x = 0; x < extra.length; x++) {
            try { $(el).off('webkitAnimationEnd', extra[x]); } catch (eOff) { C.faults++; }
         }
         if (extra.length) {
            var after;
            try { after = stockHandlers(el); } catch (eRe) { after = null; }
            if (after === null) { C.unreadable++; }
            else {
               var gone = 0;
               for (var y = 0; y < extra.length; y++) { if (after.indexOf(extra[y]) === -1) { gone++; } }
               C.removed += gone;
               C.remove_failed += extra.length - gone;
            }
         }
         if (C.removed > 0 && !M.inCell && C.delivered === 0) {
            C.delivered = 1;
            jslog(TAG + ' DELIVERED #1 the start menu kept one animation-end handler per group (stock adds one per use)');
         }
      }
   }
   M.dedupe = dedupe;

   // The widget factory keeps the functions a definition was given in its constructor's _proto. A mod that
   // re-extends the widget ($.widget(name, $.stonehearth.stonehearthMenu, { unlockItem: ... }), Swamp Goblins) gets
   // a new constructor whose _proto holds only its additions; the method is then the one of the definition before
   // it, whose constructor is the `constructor` of the prototype one step up the chain. Returns the body as the
   // nearest definition wrote it, or null when no definition in the chain has one.
   function definedBody(ctor, name) {
      for (var depth = 0; ctor && depth < 8; depth++) {
         if (ctor._proto && Object.prototype.hasOwnProperty.call(ctor._proto, name)) {
            return typeof ctor._proto[name] === 'function' ? ctor._proto[name] : null;
         }
         var up = ctor.prototype ? Object.getPrototypeOf(ctor.prototype) : null;
         var next = up ? up.constructor : null;
         if (typeof next !== 'function' || next === ctor) { return null; }
         ctor = next;
      }
      return null;
   }
   M.definedBody = definedBody;

   function tryInstall() {
      if (typeof $ === 'undefined' || !$.stonehearth || !$.stonehearth.stonehearthMenu
            || !$.stonehearth.stonehearthMenu.prototype) {
         return false;
      }
      var proto = $.stonehearth.stonehearthMenu.prototype;
      if (proto._aocV513) { return true; }
      if (typeof $._data !== 'function') { jslog(TAG + ' SKIPPED (jQuery event registry unreadable; stock kept)'); return true; }
      var orig = proto.showMenu;
      // the factory's own body (jQuery UI keeps it in _proto), else the effective method
      var ctor = $.stonehearth.stonehearthMenu;
      var body = definedBody(ctor, 'showMenu') || orig;
      if (typeof orig !== 'function' || typeof body !== 'function' || norm(body).indexOf(STOCK_SIG) === -1
            || norm(body).indexOf("find('.menuItemGroup').on('webkitAnimationEnd'") === -1) {
         jslog(TAG + ' SKIPPED (showMenu body drifted from the stock registration; stock kept)');
         return true;
      }
      proto._aocV513 = { original: orig };
      proto.showMenu = function () {
         var r = orig.apply(this, arguments);
         C.calls++;
         try { dedupe(this); } catch (e) { C.faults++; }
         return r;
      };
      jslog(TAG + ' INSTALLED (start menu keeps one animation-end handler per group; foreign handlers untouched; kill switch ' + GATE + '=false)');
      return true;
   }
   M.tryInstall = tryInstall;

   $(document).ready(function () {
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () { if (tryInstall()) { clearInterval(t); } }, 1000);
      }
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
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
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v513_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 30dd7636 */
