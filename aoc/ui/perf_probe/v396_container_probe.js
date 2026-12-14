(window._aocUiEntries = window._aocUiEntries || []).push('v396_container_probe');
// V-396 (yellow D, PROVE-OR-CLOSE): `_viewLookup: {}` and
// `_routeLookup: {}` sit on App.ContainerView's PROTOTYPE
// (container_view.js:71-72) and are mutated through `this`
// (:93,:116,:134,:139-148). If Game, Shell and Debug containers really
// share those objects, one container's addView is visible to another
// and removeView can delete a sibling's entry. The dossier binds the
// fix to proving that collision first -- this probe does exactly that
// and nothing else. Read-only: it observes identity and counts, never
// changes lookup contents. Gate: mods.aoc.v396_probe=true (default
// off, so a normal session is untouched).
(function () {
   'use strict';

   var TAG = '[aoc] PROBE v396_container';
   var state = { instances: 0, shared_view: 0, shared_route: 0,
                 own_view: 0, own_route: 0, collisions: 0, reported: false };
   window._aocV396 = state;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function survey() {
      if (typeof App === 'undefined' || !App.ContainerView) {
         return false;
      }
      var protoView = App.ContainerView.proto()._viewLookup;
      var protoRoute = App.ContainerView.proto()._routeLookup;
      if (!protoView) {
         jslog(TAG + ' SKIPPED (ingen _viewLookup pa prototypen -- formen driftad)');
         return true;
      }

      // Every live container instance we can reach through the known
      // roots. Ember gives no registry, so enumerate App's own views.
      var seen = [];
      for (var key in App) {
         if (!App.hasOwnProperty(key)) { continue; }
         var v = App[key];
         if (v && v.constructor && v._viewLookup && v.addView) {
            seen.push({ name: key, view: v });
         }
      }
      state.instances = seen.length;

      // Identity test: does the instance read the PROTOTYPE object, or
      // did something give it its own?
      var keysPerLookup = {};
      for (var i = 0; i < seen.length; i++) {
         var inst = seen[i].view;
         var ownView = inst.hasOwnProperty('_viewLookup');
         var ownRoute = inst.hasOwnProperty('_routeLookup');
         if (inst._viewLookup === protoView) { state.shared_view++; } else if (ownView) { state.own_view++; }
         if (inst._routeLookup === protoRoute) { state.shared_route++; } else if (ownRoute) { state.own_route++; }

         // Collision evidence: the same view type registered by more
         // than one container inside the shared table.
         for (var t in inst._viewLookup) {
            if (!inst._viewLookup.hasOwnProperty(t)) { continue; }
            if (keysPerLookup[t]) {
               keysPerLookup[t]++;
            } else {
               keysPerLookup[t] = 1;
            }
         }
      }

      var protoKeys = 0;
      for (var pk in protoView) {
         if (protoView.hasOwnProperty(pk)) { protoKeys++; }
      }

      // The decisive line: shared_view > 1 means several containers
      // write into ONE table -- the collision the dossier demands
      // before any fix. shared_view <= 1 closes V-396 as a BOM.
      jslog(TAG + ' RESULTAT instanser=' + state.instances
         + ' delad_view=' + state.shared_view
         + ' delad_route=' + state.shared_route
         + ' egen_view=' + state.own_view
         + ' egen_route=' + state.own_route
         + ' nycklar_i_prototyptabellen=' + protoKeys
         + ' -> ' + (state.shared_view > 1 ? 'KOLLISION BEVISAD' : 'ingen kollision (BOM-kandidat)'));
      state.reported = true;
      return true;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         // Probe stays opt-in, but honors the master gate too
         // (G-438): patches_enabled=false silences it entirely.
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (m) {
               if (m['mods.aoc.patches_enabled'] === false) { return; }
               gateProbe();
            })
            .fail(function () {});
      }
      function gateProbe() {
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v396_probe')
            .done(function (o) {
               if (o['mods.aoc.v396_probe'] !== true) {
                  return;
               }
               jslog(TAG + ' INSTALLED (bevisa-eller-stang, read-only)');
               // Survey late: containers are created during boot, and
               // several views only register once a game screen exists.
               var n = 0;
               var t = setInterval(function () {
                  n++;
                  if (survey() || n > 20) { clearInterval(t); }
               }, 5000);
            })
            .fail(function () {});
      }
      setTimeout(gate, 4000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 299eeb7d */
