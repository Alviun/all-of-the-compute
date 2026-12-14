(window._aocUiEntries = window._aocUiEntries || []).push('v1398_town_overview');
// V-1398 The town overview opens early without an error and shows its biome and game mode as text (gate
// mods.aoc.v1398_fix, default on; master mods.aoc.patches_enabled; ACE 0.9.6.22 only; client page).
// ACE 0.9.6.22's StonehearthTownView.init (ui/game/town/town.js:16-25) does three things before it attaches any
// listener: it reads App.population.getPopulationData().kingdom.display_name, although the population object starts
// empty, so an early open throws and the view never gets its job counters, scores, journals or town data; and it
// stores the two request objects of radiant.call_obj(... 'get_biome') and (... 'get_game_mode') as `biome` and
// `game_mode`, which the template binds as they are (town.html:11-17), so both fields never show text.
// Fix, around ACE's own init (run unchanged): while the population has no kingdom yet, its getter answers an empty
// kingdom name for the length of that one call, and the real name is set when the population arrives; the two request
// objects are replaced by the names ACE's own calls give (stonehearth_ace:get_biome_data and get_game_mode_json).
// Every late answer checks that the view is still alive. Another init body is left alone. One bounded
// `V1398 DELIVERED #1` row. ES5 for Chromium 55.
// ACE 0.9.6.22b (Workshop, 2026-11-28; Codex G-1384) fetches the biome and difficulty names itself
// (get_game_world_options_commands, set in its own callback) but still reads the kingdom's name unguarded first. On
// that body only the early-open part runs (the empty name for that call, the real one when the population arrives);
// the two fields are ACE's, with no second request.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1398_fix';
   var MAX_TRIES = 60, RETRY_MS = 1000;
   var tries = 0, seq = 0;
   var C = { opens: 0, cold: 0, kingdom_late: 0, biome: 0, game_mode: 0, faults: 0, delivered: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   // which of the bodies this was written for, '22', '22b' or null; Ember keeps an overriding body as the wrapper's
   // wrappedFunction
   function aceInit(fn) {
      var s;
      try {
         if (typeof fn !== 'function') { return null; }
         s = String(fn.wrappedFunction || fn);
      } catch (e) { return null; }
      if (s.indexOf('getPopulationData().kingdom.display_name') < 0) { return null; }
      if (s.indexOf("radiant.call_obj('stonehearth.world_generation', 'get_biome')") >= 0
         && s.indexOf("radiant.call_obj('stonehearth.game_creation', 'get_game_mode')") >= 0) { return '22'; }
      if (s.indexOf("radiant.call_obj('stonehearth.game_creation', 'get_game_world_options_commands')") >= 0
         && s.indexOf('get_biome') < 0) { return '22b'; }
      return null;
   }
   function alive(v) { return !!v && !v.isDestroyed && !v.isDestroying; }
   function isRequest(o) { return !!o && typeof o === 'object' && typeof o.done === 'function'; }
   function hasKingdom(d) { return !!(d && d.kingdom && typeof d.kingdom.display_name === 'string'); }
   function label(s) {
      try { return (typeof s === 'string' && s) ? i18n.t(s) : ''; } catch (e) { return ''; }
   }
   function delivered(early) {
      if (C.delivered) { return; }
      if (early) {
         C.delivered = 1;
         jslog('[aoc] V1398 DELIVERED #1 the town overview opened before the population had arrived');
         return;
      }
      if (!(C.biome && C.game_mode)) { return; }
      C.delivered = 1;
      jslog('[aoc] V1398 DELIVERED #1 the town overview shows its biome and game mode as text');
   }
   // the kingdom's name, once the population has one
   function lateKingdom(view) {
      seq = seq + 1;
      var name = 'aoc_v1398_' + seq;
      var done = false;
      var finish = function () {
         done = true;
         try { App.population.removeChangeCallback(name); } catch (e) {}
      };
      App.population.addChangeCallback(name, function () {
         if (done) { return; }
         if (!alive(view)) { finish(); return; }
         var d = App.population.getPopulationData();
         if (!hasKingdom(d)) { return; }
         view.set('kingdom', label(d.kingdom.display_name));
         C.kingdom_late = C.kingdom_late + 1;
         finish();
      }, false);
   }
   // the two fields ACE filled with request objects
   function fields(view) {
      if (isRequest(view.get('biome'))) {
         view.set('biome', '');
         radiant.call('stonehearth_ace:get_biome_data').done(function (o) {
            if (!alive(view)) { return; }
            view.set('biome', label(o && o.biome_data && o.biome_data.display_name));
            C.biome = C.biome + 1;
            delivered();
         });
      }
      if (isRequest(view.get('game_mode'))) {
         view.set('game_mode', '');
         radiant.call('stonehearth_ace:get_game_mode_json').done(function (o) {
            if (!alive(view)) { return; }
            view.set('game_mode', label(o && o.game_mode_json && o.game_mode_json.display_name));
            C.game_mode = C.game_mode + 1;
            delivered();
         });
      }
   }

   function install() {
      var TV = (typeof App !== 'undefined') && App.StonehearthTownView;
      if (!TV || !TV.reopen || !TV.proto || !App.population) {
         if (++tries < MAX_TRIES) { setTimeout(install, RETRY_MS); }
         else { jslog(TAG + ' SKIPPED (the town overview class never appeared)'); }
         return;
      }
      if (TV._aocV1398) { return; }
      var shape = aceInit(TV.proto().init);
      if (!shape) {
         jslog(TAG + ' SKIPPED (the town overview\'s init is neither ACE 0.9.6.22\'s nor 0.9.6.22b\'s)');
         return;
      }
      C.shape = shape;
      TV._aocV1398 = true;
      TV.reopen({
         init: function () {
            var self = this, pop = App.population, cold = false, r;
            C.opens = C.opens + 1;
            try { cold = !hasKingdom(pop.getPopulationData()); } catch (e) { cold = true; }
            if (cold) {
               var real = pop.getPopulationData;
               var own = Object.prototype.hasOwnProperty.call(pop, 'getPopulationData');
               pop.getPopulationData = function () {
                  var d = real.apply(pop, arguments);
                  if (hasKingdom(d)) { return d; }
                  var o = Object.create(d || {});
                  o.kingdom = { display_name: '' };
                  return o;
               };
               try {
                  r = this._super.apply(this, arguments);
               } finally {
                  if (own) { pop.getPopulationData = real; } else { delete pop.getPopulationData; }
               }
               C.cold = C.cold + 1;
               try { lateKingdom(self); } catch (e2) { C.faults = C.faults + 1; }
               if (shape === '22b') { delivered(true); }
            } else {
               r = this._super.apply(this, arguments);
            }
            if (shape === '22') {
               try { fields(self); } catch (e3) { C.faults = C.faults + 1; }
            }
            return r;
         }
      });
      window._aocV1398 = { counters: C };
      jslog(TAG + (shape === '22b'
         ? ' INSTALLED (ACE 0.9.6.22b: the town overview opens before the population has arrived; the biome and difficulty are ACE\'s own)'
         : ' INSTALLED (the town overview opens before the population has arrived and shows its biome and game mode as text)'));
   }

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc').done(function (o) {
            var c = (o && typeof o === 'object' && o['mods.aoc']) || null;
            if (!c || c.patches_enabled === false) { jslog(TAG + ' SKIPPED (master off or unreadable)'); return; }
            if (c.v1398_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v1398_fix=false)'); return; }
            install();
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1e4ce44 */
