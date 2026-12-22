(window._aocUiEntries = window._aocUiEntries || []).push('tooltip_snappy');
// Apply faster Tooltipster defaults while preserving explicit caller options.
// Use the plugin's default path instead of mutating option objects that ACE
// reads after initialization. Existing tooltips remain unchanged. ES5 for Chromium 55.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH ts1_tooltip_snappy';
   var tries = 0;
   var MAX_TRIES = 30;
   var C = { inits_obj: 0, inits_bare: 0 };

   var SNAPPY_DELAY = 50;
   var SNAPPY_SPEED = 100;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // ---- V-719 (default on since its fix/control cells; kill switch mods.aoc.v719_fix=false) ------------------------
   // Tooltipster's setCheckInterval (jquery.tooltipster.js:416-465) stores a new 200 ms interval in this.checkInterval
   // without clearing the previous one. With the 100 ms hide above, a re-hover can start a new interval while the old
   // one is still pending; the old callback then cancels the NEW id (cancelCheckInterval clears the field) and keeps
   // running for the life of the page, also after destroy. The plugin prototype, reached through the first instance an
   // initialization returns, gets a clear-before-set wrapper: only the pinned stock body, once; each call clears only
   // this instance's own previous interval. Nothing global is cleared; intervals lost before the install stay lost.
   var V719_PIN = { fnv: '30648312', len: 1399 };   // setCheckInterval of the shipped jquery.tooltipster.js (5AC4663A)
   var V719 = { enabled: false, state: 'off', cleared: 0, delivered: 0, cell: false };
   window._aocV719 = V719;
   function normText(s) {
      return String(s).replace(/\s+/g, ' ')
         .replace(/function\s*(\w*)\s*\(/g, function (m, name) { return name ? 'function ' + name + '(' : 'function('; })
         .replace(/^\s+|\s+$/g, '');
   }
   function fnv1a(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }
   function v719Guard(inst) {
      if (!V719.enabled || V719.state !== 'waiting' || !inst) { return; }
      var proto = null;
      try { proto = Object.getPrototypeOf(inst); } catch (eP) { proto = null; }
      if (!proto || typeof proto.setCheckInterval !== 'function') {
         V719.state = 'skipped';
         jslog(TAG + ' V719 SKIPPED (no setCheckInterval on the instance prototype)');
         return;
      }
      if (Object.prototype.hasOwnProperty.call(proto, '_aocV719')) {
         V719.state = 'skipped';
         jslog(TAG + ' V719 SKIPPED (setCheckInterval already wrapped)');
         return;
      }
      var orig = proto.setCheckInterval;
      var t = normText(Function.prototype.toString.call(orig));
      var got = fnv1a(t) + '/' + t.length;
      if (got !== V719_PIN.fnv + '/' + V719_PIN.len) {
         V719.state = 'skipped';
         jslog(TAG + ' V719 SKIPPED (setCheckInterval is not the pinned stock body: ' + got + ')');
         return;
      }
      proto.setCheckInterval = function () {
         if (this.checkInterval) {
            clearInterval(this.checkInterval);
            this.checkInterval = null;
            V719.cleared++;
            if (V719.delivered === 0 && !V719.cell) {
               V719.delivered = 1;   // one bounded receipt: the first previous interval retired before a new one
               jslog(TAG + ' V719 DELIVERED #1 a still-pending tooltip check interval was cleared before its replacement (stock loses it)');
            }
         }
         return orig.apply(this, arguments);
      };
      proto._aocV719 = true;
      V719.state = 'installed';
      jslog(TAG + ' V719 INSTALLED (setCheckInterval clears its own previous interval before setting a new one)');
   }

   // ---- V-1151 (default on; kill switch mods.aoc.v1151_fix=false) ---------------------------------------------------
   // The plugin's method path (jquery.tooltipster.js:1015-1110) throws 'You called Tooltipster's "destroy" method on an
   // unitialized element' for the first element of the set that carries no instance (:1106). A view that calls
   // .tooltipster('destroy') from willDestroyElement on such an element aborts Ember's teardown of its whole view tree.
   // Inside the wrapper below, a 'destroy' call reaches the plugin only for the elements that carry an instance (the
   // plugin's own test, $(el).data('tooltipster'), :1022); a set with none returns itself, as the plugin's destroy does
   // (:1110). Every other method, every initialization and an empty set go to the plugin unchanged. Only the pinned
   // plugin entry function is filtered.
   var V1151_PIN = { fnv: '15038759', len: 3662 };   // $.fn.tooltipster of the shipped jquery.tooltipster.js (5AC4663A) :973-1123
   var V1151 = { enabled: false, state: 'off', filtered_calls: 0, skipped_elements: 0, delivered: 0, cell: false };
   window._aocV1151 = V1151;
   // The elements of the set that carry an instance, or null when all of them do.
   function v1151Live(set) {
      var keep = [];
      for (var i = 0; i < set.length; i++) {
         if ($(set[i]).data('tooltipster')) { keep.push(set[i]); }
      }
      return keep.length === set.length ? null : $(keep);
   }
   function v1151Arm(plugin) {
      if (!V1151.enabled) { return; }
      var t = normText(Function.prototype.toString.call(plugin));
      var got = fnv1a(t) + '/' + t.length;
      if (got !== V1151_PIN.fnv + '/' + V1151_PIN.len) {
         V1151.enabled = false;
         V1151.state = 'skipped';
         jslog(TAG + ' V1151 SKIPPED ($.fn.tooltipster is not the pinned plugin entry: ' + got + ')');
         return;
      }
      V1151.state = 'installed';
      jslog(TAG + ' V1151 INSTALLED (a destroy call reaches Tooltipster only for the elements that have a tooltip; a set with none returns itself)');
   }

   // ---- V-1642 (default on; kill switch mods.aoc.v1642_fix=false) ---------------------------------------------------
   // The same plugin error for 'disable', 'enable' and the 'content' setter. The shop dialog's _disableButton and
   // _enableButton (stock shop_bulletin_dialog.js:292-305, ACE's copy alike) look their buttons up through the global
   // self, the window, so a button id of an older dialog whose tooltips are gone can be the one found; 'disable' then
   // throws and didInsertElement stops before the lists are built (e3b6d31c). These calls reach the plugin only for the
   // elements that carry an instance, as V-1151 does for 'destroy'; the 'content' getter and every other method are
   // unchanged. Same pinned plugin entry as V-1151.
   var V1642_METHODS = { disable: 1, enable: 1, content: 2 };   // fewest arguments of a filtered call ('content' only as a setter)
   var V1642 = { enabled: false, state: 'off', filtered_calls: 0, skipped_elements: 0, delivered: 0, cell: false };
   window._aocV1642 = V1642;
   function v1642Arm(plugin) {
      if (!V1642.enabled) { return; }
      var t = normText(Function.prototype.toString.call(plugin));
      var got = fnv1a(t) + '/' + t.length;
      if (got !== V1151_PIN.fnv + '/' + V1151_PIN.len) {
         V1642.enabled = false;
         V1642.state = 'skipped';
         jslog(TAG + ' V1642 SKIPPED ($.fn.tooltipster is not the pinned plugin entry: ' + got + ')');
         return;
      }
      V1642.state = 'installed';
      jslog(TAG + ' V1642 INSTALLED (disable, enable and a content change reach Tooltipster only for the elements that have a tooltip)');
   }
   function v1642Call(method, args) {
      var n = V1642_METHODS.hasOwnProperty(method) ? V1642_METHODS[method] : 0;
      return n > 0 && args.length >= n && (method !== 'content' || args[1] !== undefined);
   }

   function apply() {
      if (typeof $ === 'undefined' || !$.fn || typeof $.fn.tooltipster !== 'function') {
         tries++;
         if (tries < MAX_TRIES) { setTimeout(apply, 2000); }
         else { jslog(TAG + ' SKIPPED (Tooltipster did not become available)'); }
         return;
      }
      if ($.fn._sperfTs1) { return; }
      $.fn._sperfTs1 = true;

      // Tooltipster's canonical default path covers argumentless initialization.
      // Do not mutate init objects: ACE reads the same object after initialization
      // and uses missing values to select its immediate-show path.
      var okDefaults = false;
      try {
         $.fn.tooltipster('setDefaults', {
            delay: SNAPPY_DELAY,
            speed: SNAPPY_SPEED,
            updateAnimation: false
         });
         okDefaults = true;
      } catch (eD) {}
      if (!okDefaults) {
         jslog(TAG + ' SKIPPED (setDefaults failed; unsupported Tooltipster version)');
         return;
      }

      // Count initialization forms without changing the arguments.
      var old = $.fn.tooltipster;
      try { v1151Arm(old); } catch (eA) { V1151.enabled = false; V1151.state = 'skipped'; jslog(TAG + ' V1151 SKIPPED (install error ' + String((eA && eA.message) || eA) + ')'); }
      try { v1642Arm(old); } catch (eB) { V1642.enabled = false; V1642.state = 'skipped'; jslog(TAG + ' V1642 SKIPPED (install error ' + String((eB && eB.message) || eB) + ')'); }
      $.fn.tooltipster = function (arg) {
         var init = false;
         if (arg === undefined) {
            C.inits_bare++;
            init = true;
         } else if (arg !== null && typeof arg === 'object' && !(arg instanceof Array)) {
            C.inits_obj++;
            init = true;
         }
         if (arg === 'destroy' && V1151.enabled && this.length > 0) {
            var live = null;
            try { live = v1151Live(this); } catch (eL) { live = null; }
            if (live !== null) {
               V1151.filtered_calls++;
               V1151.skipped_elements += this.length - live.length;
               if (V1151.delivered === 0 && !V1151.cell) {
                  V1151.delivered = 1;   // one bounded receipt: the first destroy call that would have thrown
                  jslog(TAG + ' V1151 DELIVERED #1 a Tooltipster destroy call skipped ' + (this.length - live.length) + ' of ' + this.length
                     + ' element(s) that had no tooltip (stock throws there and the caller\'s teardown stops)');
               }
               if (live.length > 0) { old.apply(live, arguments); }
               return this;
            }
         }
         if (V1642.enabled && this.length > 0 && typeof arg === 'string' && v1642Call(arg, arguments)) {
            var live2 = null;
            try { live2 = v1151Live(this); } catch (eL2) { live2 = null; }
            if (live2 !== null) {
               V1642.filtered_calls++;
               V1642.skipped_elements += this.length - live2.length;
               if (V1642.delivered === 0 && !V1642.cell) {
                  V1642.delivered = 1;   // one bounded receipt: the first such call that would have thrown
                  jslog(TAG + ' V1642 DELIVERED #1 a Tooltipster ' + arg + ' call skipped ' + (this.length - live2.length) + ' of ' + this.length
                     + ' element(s) that had no tooltip (stock throws there and the caller stops)');
               }
               if (live2.length > 0) { old.apply(live2, arguments); }
               return this;
            }
         }
         var ret = old.apply(this, arguments);
         if (init && V719.state === 'waiting') {
            try { v719Guard(this.first && this.first().data('tooltipster')); } catch (eG) { V719.state = 'skipped'; jslog(TAG + ' V719 SKIPPED (install error ' + String((eG && eG.message) || eG) + ')'); }
         }
         return ret;
      };
      // Preserve plugin metadata exposed on the original function object.
      for (var k in old) {
         if (old.hasOwnProperty(k)) { $.fn.tooltipster[k] = old[k]; }
      }

      jslog(TAG + ' INSTALLED v2 setDefaults (delay 200->' + SNAPPY_DELAY + ', speed 350->' + SNAPPY_SPEED + ', updateAnimation off; explicit options preserved)');

      // Report summaries only during telemetry or benchmark sessions.
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
         .done(function (ot) {
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
               .done(function (ob) {
                  if (ot['mods.aoc.telemetry_enabled'] !== true
                        && ob['mods.aoc.benchmark'] !== true) { return; }
                  var lastLogged = '';
                  var ticks = 0;
                  setInterval(function () {
                     ticks++;
                     var line = 'TS1COUNTERS SUMMARY inits_obj=' + C.inits_obj + ' inits_bare=' + C.inits_bare;
                     if (line !== lastLogged || ticks <= 2) {
                        lastLogged = line;
                        jslog(TAG + ' ' + line);
                     }
                  }, 60000);
               });
         });
   }

   // V-1151 is read after V-719 and before the wrapper is installed. Default on (kill switch mods.aoc.v1151_fix=false);
   // a failed read leaves it off (fail-closed). The snappy defaults are applied either way.
   function v1151Gate() {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1151_fix')
         .done(function (o4) {
            V1151.enabled = !!(o4 && o4['mods.aoc.v1151_fix'] !== false);
            V1151.state = V1151.enabled ? 'waiting' : 'off';
            if (!V1151.enabled) { jslog(TAG + ' V1151 SKIPPED (kill switch mods.aoc.v1151_fix=false)'); }
            v1642Gate();
         })
         .fail(function () {
            V1151.enabled = false;
            V1151.state = 'off';
            jslog(TAG + ' V1151 SKIPPED (configuration request failed)');
            v1642Gate();
         });
   }

   // V-1642 is read after V-1151, the same way (default on, fail-closed).
   function v1642Gate() {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1642_fix')
         .done(function (o5) {
            V1642.enabled = !!(o5 && o5['mods.aoc.v1642_fix'] !== false);
            V1642.state = V1642.enabled ? 'waiting' : 'off';
            if (!V1642.enabled) { jslog(TAG + ' V1642 SKIPPED (kill switch mods.aoc.v1642_fix=false)'); }
            apply();
         })
         .fail(function () {
            V1642.enabled = false;
            V1642.state = 'off';
            jslog(TAG + ' V1642 SKIPPED (configuration request failed)');
            apply();
         });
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
               // the switch (default on): a checkbox in AOC's settings until 0.97.4, a row in AOC Advanced Settings since
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_snappy_tooltips')
                  .done(function (o2) {
                     if (o2['mods.aoc.ui_snappy_tooltips'] === false) {
                        jslog(TAG + ' SKIPPED (ui_snappy_tooltips=false)');
                        return;
                     }
                     // V-719 is read before the defaults change so the first initialization can already install it.
                     // Default on (kill switch mods.aoc.v719_fix=false); a failed read leaves it off (fail-closed).
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v719_fix')
                        .done(function (o3) {
                           V719.enabled = !!(o3 && o3['mods.aoc.v719_fix'] !== false);
                           V719.state = V719.enabled ? 'waiting' : 'off';
                           if (!V719.enabled) { jslog(TAG + ' V719 SKIPPED (kill switch mods.aoc.v719_fix=false)'); }
                           v1151Gate();
                        })
                        .fail(function () {
                           V719.enabled = false;
                           V719.state = 'off';
                           jslog(TAG + ' V719 SKIPPED (configuration request failed)');
                           v1151Gate();
                        });
                  })
                  .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e43496b */
