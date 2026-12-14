(window._aocUiEntries = window._aocUiEntries || []).push('persist_matrix');
(function () {
   'use strict';

   var TAG = '[aoc] PERSISTMATRIX-JS';
   var polls = 0;
   // 60 x 5 s: early RPC failures during startup also count as idle
   // polls (same guard as v324_matrix.js).
   var MAX_IDLE_POLLS = 60;
   var saving = false;
   var done = false;

   function jslog(msg) {
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }

   function doSave(saveId) {
      if (saving || done) {
         return;
      }
      saving = true;
      jslog(TAG + ' saving to ' + saveId);
      var meta = {
         name: 'persistmatrix',
         town_name: 'persistmatrix',
         game_date: null,
         timestamp: Date.now(),
         time: new Date().toLocaleString(),
         jobs: {}
      };
      radiant.call('radiant:client:save_game', saveId, meta)
         .done(function () {
            done = true;
            jslog(TAG + ' save ok');
            radiant.call('aoc:sperf_persist_event', 'saved');
         })
         .fail(function (e) {
            done = true;
            jslog(TAG + ' save FAILED ' + JSON.stringify(e));
            radiant.call('aoc:sperf_persist_event',
               'save_failed:' + JSON.stringify(e));
         });
   }

   function poll() {
      if (done) {
         return;
      }
      radiant.call('aoc:sperf_persist_state')
         .done(function (o) {
            if (!o || !o.active) {
               polls = polls + 1;
               if (polls < MAX_IDLE_POLLS) {
                  setTimeout(poll, 5000);
               }
               return;
            }
            if (o.state === 'save' && o.save_id) {
               doSave(o.save_id);
               return;
            }
            if (o.state === 'done') {
               done = true;
               return;
            }
            setTimeout(poll, 5000);
         })
         .fail(function () {
            polls = polls + 1;
            if (polls < MAX_IDLE_POLLS) {
               setTimeout(poll, 5000);
            }
         });
   }

   // Poll only when the server matrix is configured (mods.aoc.persist_matrix_mode set): an unconfigured session answers
   // one config read instead of 60 state polls, each a cross-thread JSON round trip in the client-init window (V-446).
   $(document).ready(function () {
      setTimeout(function () {
         try {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.persist_matrix_mode')
               .done(function (o) { if (o && o['mods.aoc.persist_matrix_mode']) { poll(); } });
         } catch (e) {}
      }, 15000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c17fdc12 */
