// V-1580 (default on; kill switch mods.aoc.v1580_fix=false): the Craft button comes back when a full queue empties.
// ACE's StonehearthTeamCrafterView._onOrderCountUpdated (show_team_workshop.js:3229-3246) skips its whole body on
// `if (orderCount)`, so a count of 0 never lifts the disabled state a full queue set, and craft() (:1303-1310) returns on
// that leftover class until the window is built again. The view's own observer and _reactToVisibilityChanged call the
// method; after ACE's body runs, a count that is the number 0 gets the stock "not full" branch (filter, class, text).
// Any other count, an unknown model (undefined) and a hidden view keep ACE's behaviour exactly.
(window._aocUiEntries = window._aocUiEntries || []).push('v1580_craftzero');
$(document).ready(function () {
   var jslog = function (msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   };
   var api = window._aocV1580 = { on: false, counters: { zero: 0, calls: 0 } };

   // the stock "not full" branch of ACE's body, for a count of exactly 0
   api.lift = function (view) {
      var craftButton = view.$('#craftButtonLabel');
      var craftButtonImage = view.$('#craftButtonImage');
      if (!craftButton || !craftButtonImage) { return false; }
      craftButtonImage.css('-webkit-filter', 'grayscale(0%)');
      craftButton.removeClass('disabled');
      view.set('craft_button_text', 'stonehearth:ui.game.show_workshop.craft');
      return true;
   };

   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof App !== 'undefined' && App.StonehearthTeamCrafterView && App.StonehearthTeamCrafterView.reopen) {
            var proto = App.StonehearthTeamCrafterView.proto();
            var body = proto._onOrderCountUpdated && proto._onOrderCountUpdated.toString();
            if (!body || body.indexOf('if (orderCount)') < 0 || body.indexOf('craft_queue_full') < 0 || body.indexOf('maxActiveOrders') < 0) {
               jslog('[aoc] PATCH v1580_fix SKIPPED (ACE\'s _onOrderCountUpdated drifted; stock retained)');
               return;
            }
            App.StonehearthTeamCrafterView.reopen({
               _onOrderCountUpdated: function () {
                  var r = this._super.apply(this, arguments);
                  api.counters.calls++;
                  if (api.on && this.get('isVisible') && this.get('model.order_list.orders.length') === 0) {
                     if (api.lift(this)) { api.counters.zero++; }
                  }
                  return r;
               }.observes('model.order_list.orders.length')
            });
            App.StonehearthTeamCrafterView.proto();
            api.on = true;
            jslog('[aoc] PATCH v1580_fix INSTALLED (an empty craft queue lifts the Craft button a full queue disabled)');
            return;
         }
      } catch (e) {
         jslog('[aoc] PATCH v1580_fix SKIPPED err=' + e);
         return;
      }
      if (tries < 60) { setTimeout(arm, 1000); }
   };

   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(gate, 2000);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var sub = o && o['mods.aoc'];
            if (sub && typeof sub === 'object' && (sub.patches_enabled === false || sub.v1580_fix === false)) {
               jslog('[aoc] PATCH v1580_fix SKIPPED (kill switch mods.aoc.v1580_fix=false)');
               return;
            }
            arm();
         })
         .fail(function () {});
   }
   gate();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e729b98f */
