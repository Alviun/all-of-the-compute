(window._aocUiEntries = window._aocUiEntries || []).push('v547_dispatch_abandon');
// V-547 client half (default on, kill switch mods.aoc.v547_fix=false; the server half is
// patches/v547_dispatch_abandon.lua). For the four first-party dispatch quests whose definitions carry no
// abandon_out_edge (matched by their text key), the dispatch dialog's Abandon button is hidden and disabled, and the
// dialog's own _callCallback drops 'on_abandon' for them -- the stock button handler calls self._callCallback at click
// time, so an already bound handler is covered without removing it. Any other dialog, callback or definition runs
// the stock code. The button follows the model through one observer on the dialog instance (model and
// model.data.abandon_out_edge); it is restored only where this module hid it. Pinned to the shipped (stock = ACE)
// bodies; unknown bodies keep stock. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v547_client';
   var PINS = { dispatchInsert: '61c2f7c1', callCallback: 'aacb6f3b', wireButton: 'bb532f98' };
   var KNOWN_TEXT = {
      'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.30_geomancy.30_geomancy_quest.text)': true,
      'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.40_recipe_sharing.40_recipe_sharing_quest.text)': true,
      'i18n(stonehearth:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.50_titan.50_titan_weapon_quest.text)': true,
      'i18n(stonehearth_ace:data.gm.campaigns.amberstone.arcs.trigger.discovery.encounters.11_shook_down.11_shook_down_quest_c.text)': true
   };
   var MAX_TRIES = 30;
   var tries = 0;
   var C = { hidden: 0, restored: 0, suppressed: 0 };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function djb2(t) { var h = 5381; for (var i = 0; i < t.length; i++) { h = ((h * 33) + t.charCodeAt(i)) >>> 0; } return ('00000000' + h.toString(16)).slice(-8); }
   function bodyPin(fn) { try { return djb2(Function.prototype.toString.call((fn && fn.wrappedFunction) || fn).replace(/\s+/g, '')); } catch (e) { return 'unreadable'; } }

   // a known definition whose abandon has no edge to follow
   function keeps(model) {
      var d = model && model.data;
      return !!(d && (d.abandon_out_edge === undefined || d.abandon_out_edge === null) && KNOWN_TEXT[d.text] === true);
   }

   function install() {
      var View = (typeof App !== 'undefined') && App.StonehearthDispatchQuestBulletinDialog;
      if (!View || !View.reopen || !View.proto) {
         if (++tries < MAX_TRIES) { setTimeout(install, 2000); }
         else { jslog(TAG + ' SKIPPED (the dispatch quest dialog class never appeared)'); }
         return;
      }
      if (View._aocV547) { return; }
      var p = View.proto();
      var got = { dispatchInsert: bodyPin(p.didInsertElement), callCallback: bodyPin(p._callCallback), wireButton: bodyPin(p._wireButtonToCallback) };
      for (var k in PINS) {
         if (PINS.hasOwnProperty(k) && got[k] !== PINS[k]) {
            jslog(TAG + ' SKIPPED (' + k + ' is not the pinned body: ' + got[k] + ')');
            return;
         }
      }
      View._aocV547 = true;
      View.reopen({
         _callCallback: function (key) {
            if (key === 'on_abandon' && keeps(this.get('model'))) {
               C.suppressed++;
               return;
            }
            return this._super.apply(this, arguments);
         },
         didInsertElement: function () {
            this._super.apply(this, arguments);
            try { this._aocV547Apply(); } catch (e) {}
         },
         _aocV547Apply: function () {
            if (this.isDestroyed || this.isDestroying || !this.$) { return; }
            var btn = this.$('#abandonButton');
            if (!btn || !btn.length) { return; }
            if (keeps(this.get('model'))) {
               if (!this._aocV547Hidden) {
                  btn.hide().addClass('disabled');
                  this._aocV547Hidden = true;
                  C.hidden++;
               }
            } else if (this._aocV547Hidden) {
               btn.show().removeClass('disabled');
               this._aocV547Hidden = false;
               C.restored++;
            }
         },
         _aocV547ModelChanged: function () {
            if (this.isDestroyed || this.isDestroying) { return; }
            Ember.run.scheduleOnce('afterRender', this, '_aocV547Apply');
         }.observes('model', 'model.data.abandon_out_edge')
      });
      window._aocV547 = { counters: C, keeps: keeps };
      jslog(TAG + ' INSTALLED (dispatch dialog hides Abandon and drops on_abandon for the four quests without an abandon edge)');
   }

   window._aocV547Keeps = keeps;

   $(document).ready(function () {
      (function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 500); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled').done(function (m) {
            if (!m || typeof m !== 'object' || m['mods.aoc.patches_enabled'] === false) { jslog(TAG + ' SKIPPED (master off or unreadable)'); return; }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v547_fix').done(function (o) {
               if (o && typeof o === 'object' && o['mods.aoc.v547_fix'] === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v547_fix=false)'); }
               else { install(); }
            });
         });
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9e668220 */
