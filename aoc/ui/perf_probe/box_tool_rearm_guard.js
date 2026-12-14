(window._aocUiEntries = window._aocUiEntries || []).push('box_tool_rearm_guard');
// Fix for ACE's box-tool re-arm race (Move Items banner sticking).
//
// ACE's boxMove/boxHarvestAndReplant/boxUndeploy/boxCancelPlacement re-arm
// themselves in their .done handlers (stonehearth_client.js:1264-1313). The
// re-arm path in _callTool runs deactivateAllTools().always(activateTool)
// (:255-263); deactivateAllTools clears _activeTool synchronously (:211-218),
// so a tool the player activates during the async deactivate RPC is silently
// REPLACED when the stale always-callback finally fires -- the old tool's tip
// and mode stick (player repro 2026-08-18: move all items, click the place
// icon, the move banner stays).
//
// Fix: monotonic activation sequence. Every _callTool invocation takes a new
// sequence number; a queued activateTool only fires if no newer invocation
// happened. A stale invocation hides its own tip (guarded -- hideTip(tip)
// only hides if that exact tip is still showing, :313-321) and rejects its
// deferred. Normal re-arm cycles are unaffected: with no interleaving click
// the sequence is unchanged and activateTool runs exactly as stock.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH box_tool_rearm_guard';
   var tries = 0;
   var MAX_TRIES = 30;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function src(fn) {
      try { return Function.prototype.toString.call(fn); } catch (e) { return ''; }
   }

   function apply() {
      var client = (typeof App !== 'undefined') && App.stonehearthClient;
      if (!client || typeof client._callTool !== 'function') {
         tries++;
         if (tries < MAX_TRIES) {
            setTimeout(apply, 2000);
         } else {
            jslog(TAG + ' SKIPPED (stonehearthClient never appeared)');
         }
         return;
      }
      if (client._sperfRearmGuard) { return; }

      // Shape guard: the replica below mirrors the exact stock body; a
      // foreign _callTool or deactivateAllTools means full stock.
      var csrc = src(client._callTool);
      var dsrc = src(client.deactivateAllTools);
      if (csrc.indexOf('deactivateAllTools().always(activateTool)') < 0
            || csrc.indexOf('self._activeTool = toolFunction()') < 0
            || dsrc.indexOf("radiant.call('stonehearth:deactivate_all_tools')") < 0) {
         jslog(TAG + ' SKIPPED (_callTool/deactivateAllTools body is not the expected stock shape)');
         return;
      }
      client._sperfRearmGuard = true;

      client._callTool = function (toolName, toolFunction, preCall) {
         var self = this;
         var deferred = new $.Deferred();

         var seq = (self._sperfToolSeq || 0) + 1;
         self._sperfToolSeq = seq;
         var tipAtQueue = self._currentTip;

         var activateTool = function () {
            if (preCall) {
               preCall();
            }
            self._activeTool = toolFunction()
               .done(function (response) {
                  if (self._activeTool && self._activeTool.state() == 'resolved') {
                     self._activeTool = null;
                  }
                  deferred.resolve(response);
               })
               .fail(function (response) {
                  if (self._activeTool && self._activeTool.state() == 'rejected') {
                     self._activeTool = null;
                  }
                  deferred.reject(response);
               });
         };

         if (self._activeTool) {
            self.deactivateAllTools().always(function () {
               if (self._sperfToolSeq !== seq) {
                  // A newer tool was activated during the deactivate RPC:
                  // this re-activation is stale. Clean up its tip (guarded)
                  // and reject instead of replacing the newer tool.
                  jslog(TAG + ' DIAG stale re-arm suppressed: ' + toolName);
                  if (tipAtQueue) {
                     try { self.hideTip(tipAtQueue); } catch (eT) {}
                  }
                  deferred.reject({ sperf_stale_tool: toolName });
                  return;
               }
               activateTool();
            });
         } else {
            activateTool();
         }

         return deferred;
      };
      jslog(TAG + ' INSTALLED (stale tool re-activation suppressed)');
   }

   var menuTries = 0;
   function applyMenuRelease() {
      if (typeof App === 'undefined' || !App.StonehearthStartMenuView
            || !App.StonehearthStartMenuView.reopen) {
         menuTries++;
         if (menuTries < MAX_TRIES) {
            setTimeout(applyMenuRelease, 2000);
         } else {
            jslog(TAG + ' part 2 SKIPPED (the start-menu class never appeared)');
         }
         return;
      }
      App.StonehearthStartMenuView.reopen({
         _onMenuClick: function (menuId, nodeData) {
            try {
               var client = App.stonehearthClient;
               if (client) {
                  client._sperfToolSeq = (client._sperfToolSeq || 0) + 1;
                  var hadTool = client.getActiveTool && client.getActiveTool();
                  var hadTip = client._currentTip;
                  if (hadTool) {
                     client.deactivateAllTools();
                  }
                  if (hadTip && typeof client.hideTip === 'function') {
                     client.hideTip();
                  }
                  if (hadTool || hadTip) {
                     jslog(TAG + ' DIAG menu click releases mode (' + menuId + ') tool=' + (hadTool ? 1 : 0) + ' tip=' + (hadTip ? 1 : 0));
                  }
               }
            } catch (eR) {}
            return this._super(menuId, nodeData);
         }
      });
      jslog(TAG + ' part 2 INSTALLED (menu click releases box mode)');
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.box_rearm_guard')
                  .done(function (o2) {
                     if (o2['mods.aoc.box_rearm_guard'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     apply();
                     applyMenuRelease();
                  })
                  .fail(function () { apply(); applyMenuRelease(); });
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8207b1f0 */
