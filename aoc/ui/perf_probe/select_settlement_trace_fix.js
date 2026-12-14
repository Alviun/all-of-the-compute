(window._aocUiEntries = window._aocUiEntries || []).push('select_settlement_trace_fix');
// Own every SelectSettlement biome trace through a prototype accessor.
// Pending mode records displaced handles until the config gate resolves, so
// disabled baselines keep stock behavior. Existing views are adopted safely.
// ES5 only; page evaluation must not call the Radiant bridge.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH z18_select_settlement_trace';
   var MAX_TRIES = 30;

   // Pending mode records displaced handles until the config gate resolves.
   var _mode = 'pending';
   var _orphans = [];

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function _displaced(held) {
      if (_mode === 'active') {
         try { held.destroy(); } catch (e) {}
      } else if (_mode === 'pending') {
         _orphans.push(held);
      }
      // Off mode preserves stock overwrite behavior for baseline runs.
   }

   function _accessorSpec() {
      return {
         configurable: true,
         enumerable: true,
         get: function () { return this._spHeld || null; },
         set: function (v) {
            var held = this._spHeld;
            if (held && held !== v) {
               _displaced(held);
            }
            this._spHeld = v;
         }
      };
   }

   function installGuard(self) {
      if (self._spTraceGuard) { return; }
      self._spTraceGuard = true;
      var cur = null;
      if (Object.prototype.hasOwnProperty.call(self, 'trace')) {
         cur = self.trace;
         try { delete self.trace; } catch (e) {}
      } else {
         // a trace set before the view was inserted went through the prototype accessor into _spHeld: adopt it
         // (G-1332: it was overwritten with null and never destroyed)
         cur = self._spHeld || null;
      }
      self._spHeld = cur;
      Object.defineProperty(self, 'trace', _accessorSpec());
   }

   // releases the view's trace once: the accessor's handle is cleared before its destroy, so the setter does not
   // destroy it a second time
   function killTrace(self) {
      var held = self._spHeld;
      if (held) {
         self._spHeld = null;
         try { held.destroy(); } catch (e) {}
         return;
      }
      var d = Object.getOwnPropertyDescriptor(self, 'trace');
      if (d && 'value' in d && d.value) {
         try { d.value.destroy(); } catch (e2) {}
         self.trace = null;
      }
   }

   function _getView() {
      return typeof App !== 'undefined' && App.StonehearthSelectSettlementView;
   }

   function _armPrototype(View) {
      try {
         var proto = View.proto ? View.proto() : null;
         if (proto && !proto._spProtoGuard) {
            proto._spProtoGuard = true;
            Object.defineProperty(proto, 'trace', _accessorSpec());
         }
      } catch (e) {
         jslog(TAG + ' prototype accessor failed (fail-open): ' + e);
      }
   }

   function _sweepLiveInstances(View) {
      var n = 0;
      try {
         var reg = (typeof Ember !== 'undefined' && Ember.View && Ember.View.views) || {};
         for (var k in reg) {
            var v = reg[k];
            if (v && ((View.detectInstance && View.detectInstance(v)) || v instanceof View)) {
               if (Object.prototype.hasOwnProperty.call(v, 'trace')) {
                  var cur = v.trace;
                  try { delete v.trace; v._spHeld = cur; n++; } catch (e2) {}
               } else if (!v._spTraceGuard) {
                  try { installGuard(v); n++; } catch (e3) {}
               }
            }
         }
      } catch (e) {}
      return n;
   }

   // Arm as soon as the class exists; pending mode keeps baselines unchanged.
   var preTries = 0;
   function preArm() {
      var View = _getView();
      if (!View) {
         preTries++;
         if (preTries < 150) { setTimeout(preArm, 200); }
         return;
      }
      _armPrototype(View);
      _sweepLiveInstances(View);
   }

   function apply() {
      var View = _getView();
      if (!View || !View.reopen) {
         setTimeout(apply, 2000);
         return;
      }
      _armPrototype(View);
      var retro = _sweepLiveInstances(View);

      _mode = 'active';
      var flushed = _orphans.length;
      for (var i = 0; i < _orphans.length; i++) {
         try { _orphans[i].destroy(); } catch (e) {}
      }
      _orphans = [];

      // Cooperation markers (V-182 pattern): publish the pre-reopen
      // originals so later AOC bodyguards (v385) can verify the REAL
      // underlying stock/ACE bodies even after our wrapper won the
      // install race.
      var protoSS = View.proto();
      protoSS._aocSSOrigInsert = protoSS.didInsertElement;
      protoSS._aocSSOrigDestroy = protoSS.destroy;
      View.reopen({
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            try { installGuard(this); } catch (e) {
               jslog(TAG + ' accessor error (fail-open): ' + e);
            }
            return r;
         },
         destroy: function () {
            killTrace(this);
            return this._super.apply(this, arguments);
         }
      });

      jslog(TAG + ' INSTALLED v5 (prototype accessor, pre-armed pending; retrofit=' + retro
         + ' flushed_orphans=' + flushed + ')');
   }

   $(document).ready(function () {
      preArm();
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  _mode = 'off';
                  _orphans = [];
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode; pending drops released untouched)');
                  return;
               }
               apply();
            })
            .fail(function () { try { console.log('[aoc] configuration request failed; patch not applied (fail-closed)'); } catch (e) {} });
      }
      gate();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 443a160c */
