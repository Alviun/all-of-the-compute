(window._aocUiEntries = window._aocUiEntries || []).push('v476_titanstorm_bar');
// V-476 (blue D, G-723/research/V476_SOURCECELL_PROMOTION_2026-09-03.md):
// the stock Titanstorm healthbar view creates one unowned 2.5 s timeout
// per damage update and never retains it (titanstorm.js:56-63); weather
// exit and destroy tear down only the traces (:10-20,:67-73), so queued
// delays start FX after exit and even against a destroyed view, and old
// width targets join the damage bar's jQuery FX queue.
//
// Form (Codex's 16/16 source cell candidate, unchanged semantics): one owned
// timeout, one latest width, one view generation and one titan-state
// generation per view. Damage: stop only .healthbarFill and
// .healthbarDamageIndicator, set the fill width immediately, replace the
// owned delay, animate the damage bar to the LATEST width after 2.5 s.
// Heal, weather exit and destroy clear the owned delay and both owned
// queues (.stop(true, false) scoped to the two bars). Every delayed or
// trace callback checks both generations and live view ownership before
// touching the DOM. The full-health 12.0/12.1 s opening animation is
// preserved and base destroy is delegated exactly once. All-or-none exact-
// body guard on the pinned didInsertElement/destroy; unsupported shape,
// missing class or foreign wrapper -> loud skip, stock untouched.
//
// An update with UNCHANGED health is not a hit. The controller marks itself
// changed when the titan spawns, 20 game minutes into the storm
// (titanstorm.lua:157,254-294); above normal game speed that is well inside
// the 12 s opening fill. Stock writes the fill width without stopping
// anything, so the running fill wins and the opening completes; this module
// stopped both bars there and the fill jumped to full (seen in the real page:
// benchmarks/logs/lsb_leg1_fix_20260903_220214, storm_on row). Such an
// update now does what stock does: the width write without a stop, and at
// most one owned delay whose animation joins the queue instead of cutting it.
// ES5. Kill switch: mods.aoc.v476_fix=false (fail-closed master+gate).
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v476_fix';
   // cell_active: set by a harness cell for its window; the receipt is then not spent.
   var counters = { damage_updates: 0, delays_replaced: 0, delayed_animations: 0, heals: 0,
                    exits: 0, destroys: 0, stale_callbacks: 0, unchanged_updates: 0,
                    cell_active: 0, delivered: 0 };
   window._aocV476 = counters;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function realBody(fn) {
      var real = fn && (fn.wrappedFunction || fn);
      return real ? real.toString() : null;
   }

   function orderedTokens(src, tokens) {
      if (!src) { return false; }
      var pos = 0;
      for (var i = 0; i < tokens.length; i++) {
         var at = src.indexOf(tokens[i], pos);
         if (at === -1) { return false; }
         pos = at + tokens[i].length;
      }
      return true;
   }

   function bars(view) {
      return { fill: view.$('.healthbarFill'), damage: view.$('.healthbarDamageIndicator') };
   }
   function clearOwned(view) {
      if (view._aocTitanDelay != null) {
         clearTimeout(view._aocTitanDelay);
         view._aocTitanDelay = null;
      }
      var b = bars(view);
      if (b.fill && b.fill.stop) { b.fill.stop(true, false); }
      if (b.damage && b.damage.stop) { b.damage.stop(true, false); }
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.StonehearthTitanstormView) {
         return false;
      }
      var proto = App.StonehearthTitanstormView.proto();
      if (proto._aocV476) { return true; }
      var insSrc = realBody(proto.didInsertElement);
      var desSrc = realBody(proto.destroy);
      if (!orderedTokens(insSrc, ["'stonehearth:get_service', 'weather'", 'current_weather_state', "'stonehearth:weather:titanstorm'",
                                  "'#titanstorm').show()", '_titanStateTrace', "'.healthbarFill').css('width', '0%')",
                                  "'.healthbarDamageIndicator').css('width', '0%')", 'script_controller', 'titan_title', 'custom_name',
                                  'titan_health / titanState.max_titan_health', 'titan_health > self._previousTitanHealth',
                                  'titan_health == titanState.max_titan_health', '12000, "linear"', '12100, "linear"',
                                  'setTimeout(function()', '700, "linear"', '2500', '_previousTitanHealth = titanState.titan_health',
                                  "'#titanstorm').hide()", '_titanStateTrace.destroy()'])) {
         jslog(TAG + ' SKIPPED (didInsertElement-kroppen driftad -- stock behalls)');
         return true;
      }
      if (!orderedTokens(desSrc, ['_weatherTrace', 'destroy()', '_weatherTrace = null', '_titanStateTrace', 'destroy()',
                                  '_titanStateTrace = null', '_super()'])) {
         jslog(TAG + ' SKIPPED (destroy-kroppen driftad -- stock behalls)');
         return true;
      }
      App.StonehearthTitanstormView.reopen({
         _aocV476: true,
         destroy: function () {
            counters.destroys++;
            this._aocTitanViewEpoch = (this._aocTitanViewEpoch || 0) + 1;
            this._aocTitanStateEpoch = (this._aocTitanStateEpoch || 0) + 1;
            try { clearOwned(this); } catch (e) {}
            return this._super();
         },
         didInsertElement: function () {
            var self = this;
            var viewEpoch = (self._aocTitanViewEpoch || 0) + 1;
            self._aocTitanViewEpoch = viewEpoch;
            radiant.call('stonehearth:get_service', 'weather')
               .done(function (response) {
                  if (self._aocTitanViewEpoch !== viewEpoch || !self.$()) { counters.stale_callbacks++; return; }
                  self._weatherTrace = new RadiantTrace(response.result, { 'current_weather_state': {} })
                     .progress(function (weatherService) {
                        if (self._aocTitanViewEpoch !== viewEpoch || !self.$()) { counters.stale_callbacks++; return; }
                        if (!weatherService.current_weather_state) {
                           // No weather yet. Could happen during initialization.
                           return;
                        }
                        if (weatherService.current_weather_state.uri == 'stonehearth:weather:titanstorm') {
                           self.$('#titanstorm').show();
                           if (!self._titanStateTrace) {
                              clearOwned(self);
                              self.$('.healthbarFill').css('width', '0%');
                              self.$('.healthbarDamageIndicator').css('width', '0%');
                              var stateEpoch = (self._aocTitanStateEpoch || 0) + 1;
                              self._aocTitanStateEpoch = stateEpoch;
                              self._titanStateTrace = new RadiantTrace(weatherService.current_weather_state.script_controller, { 'titan': { 'stonehearth:unit_info': {} } })
                                 .progress(function (titanState) {
                                    if (self._aocTitanViewEpoch !== viewEpoch || self._aocTitanStateEpoch !== stateEpoch || !self.$()) { counters.stale_callbacks++; return; }
                                    self.set('display_name', titanState.titan_title);
                                    self.set('titan', { 'stonehearth:unit_info': { 'custom_name': titanState.titan_name } });
                                    var widthString = (100 * titanState.titan_health / titanState.max_titan_health) + '%';
                                    var b = bars(self);
                                    if (titanState.titan_health > self._previousTitanHealth) {
                                       counters.heals++;
                                       clearOwned(self);
                                       if (titanState.titan_health == titanState.max_titan_health) {
                                          // Full health: the stock menacing fill (12.0 / 12.1 s).
                                          b.fill.animate({ 'width': widthString }, 12000, "linear");
                                          b.damage.animate({ 'width': widthString }, 12100, "linear");
                                       } else {
                                          b.fill.css('width', widthString);
                                          b.damage.css('width', widthString);
                                       }
                                    } else {
                                       var hit = titanState.titan_health < self._previousTitanHealth;
                                       var armDelay = !hit && self._aocTitanDelay == null;
                                       if (hit) {
                                          // Damage: purple shrinks now; ONE owned delay animates the
                                          // yellow bar to the LATEST width after 2.5 s.
                                          counters.damage_updates++;
                                          b.fill.stop(true, false).css('width', widthString);
                                          b.damage.stop(true, false);
                                          if (self._aocTitanDelay != null) {
                                             clearTimeout(self._aocTitanDelay); counters.delays_replaced++;
                                             // One bounded receipt per page generation at the first real delivery.
                                             if (!counters.cell_active && !counters.delivered) {
                                                counters.delivered = 1;
                                                jslog('[aoc] V476 DELIVERED #1 a titanstorm damage delay replaced the pending one (stock keeps one per update and queues their animations)');
                                             }
                                          }
                                          armDelay = true;
                                       } else {
                                          // Unchanged health: the stock width write, with nothing stopped. A
                                          // pending owned delay already ends at this width and is kept.
                                          counters.unchanged_updates++;
                                          b.fill.css('width', widthString);
                                       }
                                       self._aocTitanLatestWidth = widthString;
                                       if (armDelay) {
                                          var delayEpoch = (self._aocTitanDelayEpoch || 0) + 1;
                                          self._aocTitanDelayEpoch = delayEpoch;
                                          self._aocTitanDelay = setTimeout(function () {
                                             if (self._aocTitanViewEpoch !== viewEpoch || self._aocTitanStateEpoch !== stateEpoch
                                                || self._aocTitanDelayEpoch !== delayEpoch || !self.$()) { counters.stale_callbacks++; return; }
                                             self._aocTitanDelay = null;
                                             counters.delayed_animations++;
                                             var bar = self.$('.healthbarDamageIndicator');
                                             // After a hit the bar was stopped and owns its queue; after an
                                             // unchanged update the animation waits its turn, as in stock.
                                             if (hit) { bar.stop(true, false); }
                                             bar.animate({ 'width': self._aocTitanLatestWidth }, 700, "linear");
                                          }, 2500);
                                       }
                                    }
                                    self._previousTitanHealth = titanState.titan_health;
                                 });
                           }
                        } else {
                           self.$('#titanstorm').hide();
                           counters.exits++;
                           self._aocTitanStateEpoch = (self._aocTitanStateEpoch || 0) + 1;
                           clearOwned(self);
                           if (self._titanStateTrace) {
                              self._titanStateTrace.destroy();
                              self._titanStateTrace = null;
                           }
                        }
                     });
               });
         }
      });
      App.StonehearthTitanstormView.proto();   // M12: flush lazy reopen
      jslog(TAG + ' INSTALLED (en agd fordrojning + generationer per Titanstorm-vy; exit/destroy rensar FX-koerna)');
      return true;
   }

   $(document).ready(function () {
      function arm() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 1000);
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
            query('mods.aoc.v476_fix', function (ok2, val) {
               if (!ok2) {
                  if (attempts < 3) { setTimeout(gate, 1000); return; }
                  jslog(TAG + ' SKIPPED (configsvar uteblev -- fail-closed)');
                  return;
               }
               // Default ON since 2026-09-05; an explicit false is the kill switch.
               if (val === false) { jslog(TAG + ' SKIPPED (kill switch: v476_fix=false)'); return; }
               arm();
            });
         });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 992a36ba */
