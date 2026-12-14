(window._aocUiEntries = window._aocUiEntries || []).push('v395_tooltip_semkey');
// V-395 (blue C): ACE UnitFrame's _updateHealth observes the WHOLE
// expendable_resources object, so hunger/energy/guts deltas destroy
// and recreate an UNCHANGED health tooltip on every pulse
// (unit_frame.js:1068-1110). Fix: replica of the method that updates
// all numbers exactly as stock but caches the tooltip's semantic key
// (null or maxHealableHealth) plus the live DOM node; Tooltipster is
// destroyed/recreated only when the key or the element actually
// changed. A generation token rejects stale afterRender callbacks
// after selection change, DOM swap or destroy. ES5. Kill switch:
// mods.aoc.v395_fix=false.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v395_tooltip_semkey';
   var counters = { rebuilds: 0, skipped: 0, stale_afterrender: 0, calls: 0 };
   window._aocV395 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthUnitFrameView) {
         return false;
      }
      var proto = App.StonehearthUnitFrameView.proto();
      if (proto._aocV395) {
         return true;
      }
      // Form check: the stock body must still be the one the replica
      // mirrors -- key phrases from unit_frame.js:1093-1104.
      var stock = proto._updateHealth;
      var src = stock && stock.toString();
      if (!src || src.indexOf("tooltipster('destroy')") === -1
         || src.indexOf('max_healable_health.tooltip_description') === -1
         || src.indexOf('maxHealableHealth') === -1) {
         jslog(TAG + ' SKIPPED (stockform driftad -- replica installeras inte)');
         return true;
      }

      App.StonehearthUnitFrameView.reopen({
         _aocV395: true,
         _updateHealth: function () {
            counters.calls++;
            var self = this;
            var currentHealth = self.get('model.stonehearth:expendable_resources.resources.health');
            if (currentHealth == null) {
               return;
            }

            self.set('currentHealth', Math.floor(currentHealth));

            var maxHealth = self.get('model.stonehearth:attributes.attributes.max_health.user_visible_value');
            var maxHealableHealth;

            if (self._game_mode_json) {
               var maxRedux = self._game_mode_json.max_percent_health_redux || 0;
               var effMaxHealthPercent = self.get('model.stonehearth:attributes.attributes.effective_max_health_percent.user_visible_value') || 100;
               var modifier = Math.max(effMaxHealthPercent, 100 - maxRedux) * 0.01;
               maxHealableHealth = Math.ceil(maxHealth * modifier);
            }
            maxHealth = Math.ceil(maxHealth);
            var hasDiffMaxHealth = maxHealableHealth && maxHealableHealth != maxHealth;

            self.set('maxHealth', maxHealth);
            self.set('maxHealableHealth', hasDiffMaxHealth ? maxHealableHealth : null);

            // Semantic key + live element: rebuild only on real change.
            var key = hasDiffMaxHealth ? maxHealableHealth : null;
            var bubble = self.$('#healthBubble');
            var node = bubble && bubble.length ? bubble[0] : null;
            var alive = node && bubble.hasClass('tooltipstered') && bubble.data('tooltipster');
            if (key !== null && alive && self._aocV395Key === key && self._aocV395Node === node) {
               counters.skipped++;
               return;
            }

            // Stock's guard is hasClass alone (:1093) and THROWS on a
            // marker-class element without live plugin data (the same
            // stale-marker fragility as V-399, reachable here through
            // a DOM swap that copies attributes but not data). Destroy
            // only a live plugin; scrub the bare marker instead.
            if (bubble && bubble.hasClass('tooltipstered')) {
               if (bubble.data('tooltipster')) {
                  bubble.tooltipster('destroy');
               } else {
                  bubble.removeClass('tooltipstered');
                  counters.scrubbed_stale = (counters.scrubbed_stale || 0) + 1;
               }
            }
            self._aocV395Key = null;
            self._aocV395Node = null;
            var gen = (self._aocV395Gen = (self._aocV395Gen || 0) + 1);
            if (hasDiffMaxHealth) {
               Ember.run.scheduleOnce('afterRender', self, function () {
                  if (self._aocV395Gen !== gen || self.isDestroyed || self.isDestroying) {
                     counters.stale_afterrender++;
                     return;
                  }
                  var healthBubble = self.$('#healthBubble');
                  if (healthBubble) {
                     var tooltipString = i18n.t('stonehearth_ace:ui.game.unit_frame.max_healable_health.tooltip_description', { max_health: maxHealableHealth });
                     var maxHealthTooltip = App.tooltipHelper.createTooltip(
                        i18n.t('stonehearth_ace:ui.game.unit_frame.max_healable_health.tooltip_title'),
                        tooltipString);
                     healthBubble.tooltipster({
                        content: $(maxHealthTooltip)
                     });
                     self._aocV395Key = maxHealableHealth;
                     self._aocV395Node = healthBubble[0];
                     counters.rebuilds++;
                  }
               });
            }
         }.observes('model.stonehearth:expendable_resources', 'model.stonehearth:attributes.attributes.max_health')
      });
      App.StonehearthUnitFrameView.proto();   // M12: flush lazy reopen
      jslog(TAG + ' INSTALLED (semantisk nyckel + generationstoken)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 3000);
      }
      // FAIL-CLOSED gate (G-438): patches_enabled AND v395_fix must
      // both answer and neither be false; RPC failure or timeout
      // leaves stock untouched with a loud SKIPPED line.
      var attempts = 0;
      function query(key, cb) {
         var settled = false;
         (window._aocConfig || radiant).call('radiant:get_config', key)
            .done(function (o) { if (!settled) { settled = true; cb(true, o[key]); } })
            .fail(function () { if (!settled) { settled = true; cb(false); } });
         setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         attempts++;
         query('mods.aoc.patches_enabled', function (ok1, master) {
            if (!ok1) {
               if (attempts < 3) { setTimeout(gate, 1000); return; }
               jslog(TAG + ' SKIPPED (mastergate obesvarad -- fail-closed)');
               return;
            }
            if (master === false) { jslog(TAG + ' SKIPPED (patches_enabled=false)'); return; }
            query('mods.aoc.v395_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch)'); return; }
               arm();
            });
         });
      }
      setTimeout(gate, 2500);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb08c5a9 */
