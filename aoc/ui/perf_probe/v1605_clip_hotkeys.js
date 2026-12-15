(window._aocUiEntries = window._aocUiEntries || []).push('v1605_clip_hotkeys');
// V-1605 (Codex G-1481; client page only, no save state; kill switch mods.aoc.v1605_fix=false): the slice hotkeys ([ and ]
// and their Ctrl forms) click the terrain widget's #clipUp/#clipDown buttons, whose methods (stock and ACE
// ui/game/widgets/terrain_vision/terrain_vision.js, ACE :312-362: moveUp, moveUpSingle, moveDown, moveDownSingle) switch
// the slice on with set_clip_enabled_command directly and never set the widget's clip_enabled. With the panel closed
// the town was cut away (Codex P01-P02: clip_enabled false to true on the server, height 34 to 29) while the slice
// button still read "no clip" and its palette stayed hidden, so the world seemed to vanish. Fix: the four methods switch
// the slice on through the widget's own setClip(true), which sets clip_enabled (button and palette follow), then take
// their one height step; a late answer after the slice was switched off or the widget torn down changes nothing.
// Installed only while the four methods have the game's shape (a direct set_clip_enabled_command and the matching move
// command); any other body is kept. Hotkeys are not blocked. ES5.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1605_fix';
   var STEPS = { moveUp: 'move_clip_height_up_command', moveUpSingle: 'move_clip_height_up_single_command',
                 moveDown: 'move_clip_height_down_command', moveDownSingle: 'move_clip_height_down_single_command' };
   var api = window._aocClipHotkeys = { on: false, counters: { steps: 0, late: 0, faults: 0, delivered: 0 }, cell_active: false };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function gone(v) { return !v || v.isDestroyed || v.isDestroying; }
   function step(view, cmd) {
      return view.setClip(true).done(function (response) {
         if (!response || !response.enabled) { return; }
         if (gone(view) || !view.get('clip_enabled')) { api.counters.late++; return; }
         radiant.call_obj('stonehearth.subterranean_view', cmd).done(function (e) {
            if (gone(view) || !view.get('clip_enabled')) { api.counters.late++; return; }
            view.set('clip_height', e.new_height);
            api.counters.steps++;
            if (!api.cell_active && api.counters.delivered === 0) {
               api.counters.delivered = 1;
               jslog('[aoc] V1605 DELIVERED #1 a slice hotkey showed the slice it switched on');
            }
         });
      });
   }
   // the game's (and ACE's) shape: the slice switched on directly, then the method's own move command
   api.shapeOk = function (proto) {
      if (!proto || typeof proto.setClip !== 'function') { return false; }
      for (var name in STEPS) {
         if (!STEPS.hasOwnProperty(name)) { continue; }
         var fn = proto[name];
         if (typeof fn !== 'function') { return false; }
         var s = String(fn);
         if (s.indexOf("'set_clip_enabled_command', true") < 0 || s.indexOf(STEPS[name]) < 0 || s.indexOf('setClip') >= 0) { return false; }
      }
      return true;
   };
   api.install = function (proto) {
      if (!api.shapeOk(proto)) { return false; }
      Object.keys(STEPS).forEach(function (name) {
         var cmd = STEPS[name];
         proto[name] = function () {
            try { return step(this, cmd); } catch (e) { api.counters.faults++; }
         };
      });
      return true;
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
      if (typeof radiant === 'undefined' || !radiant.call || !window.App || !App.StonehearthTerrainVisionWidget) {
         if (++bridgeWaits > 30) { skip('terrain widget or radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v1605_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v1605_fix=false'); return; }
            var proto;
            try { proto = App.StonehearthTerrainVisionWidget.proto(); } catch (e) { proto = null; }
            if (!api.install(proto)) { skip('unknown terrain widget shape; the game\'s methods are kept'); return; }
            api.on = true;
            jslog(TAG + ' INSTALLED (the slice hotkeys switch the slice on through the widget, so its button and palette show it)');
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 433d2c74 */
