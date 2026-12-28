(window._aocUiEntries = window._aocUiEntries || []).push('v1003_shadow_setting');
// V-1003 AOC shadows, Graphics settings (Alviun 2026-11-06): an "AOC shadows" checkbox under the Shadow Detail slider,
// the same switch as AOC Advanced Settings (mods.aoc.v1003_fix; on by default since 0.96.5, so a missing key reads as
// on, as aoc/patches/v1003_hshadow.lua reads it: V1003.DEFAULT_ON). While it is ticked the slider offers off,
// Low, Medium and High only (AOC shadows have three levels, so the two Ultra steps are hidden); on Apply the page
// writes the switch and the height map's size for the chosen level (renderer.fow_buffer_size: Low 1024, Medium 2048,
// High 4096; the engine reads it at start, so a new size applies after a restart; turning AOC shadows off puts back
// the stock 1024) and calls aoc:v1003_apply, which switches the render stages at once. Nothing is written before
// Apply. Shown whenever AOC's patches are on, so the switch can always be turned back on.
// V-1425 (addendum on V-1003, 2026-12-02): AOC shadows run only with ACE and the high-quality renderer on AOC's
// certified pipeline (patches/v1003_hshadow.lua V1003.settings). Where this window cannot use them (no ACE, the fallback
// renderer box ticked or forced, or a running HQ pipeline that is not AOC's) the box keeps the saved choice but is
// disabled with a hint, the slider keeps the game's whole range and Apply writes neither the clamp, the switch nor the
// height map size; ticking the fallback box off again in the same window gives the box back before Apply.
// mods.aoc.v1425_fix=false is a control bit for the control cell (no settings row): the box behaves as before.
// Patched through App.SettingsView.reopen with _super, like the other Settings fixes: a direct write to the class
// prototype is undone by the next reopen (Ember 1.8 re-applies the mixins at the next proto()), which is what kept the
// checkbox from ever appearing in the first build (2026-11-07 cells). ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1003_shadow_setting';
   var KEY = 'mods.aoc.v1003_fix';
   var SIZES = { 1: 1024, 2: 2048, 3: 4096 };
   var LABELS = { 0: 'off', 1: 'Low (AOC)', 2: 'Medium (AOC)', 3: 'High (AOC)' };
   var AOC_MAX = 3;
   var HINT = 'soft, steady shadows from the sun, lamps and fires at a fraction of the cost';
   var STOCK_MAX = 5;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // The level the slider stands at, as AOC shadow detail (1..3) or 0 when shadows are off.
   function level(v) {
      v = parseInt(v, 10) || 0;
      return v <= 0 ? 0 : Math.min(v, AOC_MAX);
   }

   function sizeFor(on, v) {
      if (!on) { return 1024; }
      return SIZES[level(v)] || null;
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.SettingsView || !App.SettingsView.reopen
            || typeof App.SettingsView.proto !== 'function') {
         return false;
      }
      if (App.SettingsView._aocV1003) { return true; }
      var proto = App.SettingsView.proto();
      var missing = [];
      var need = ['show', 'didInsertElement', 'applyConfig', '_updateGfxTabPage'];
      for (var i = 0; i < need.length; i++) {
         if (typeof proto[need[i]] !== 'function') { missing.push(need[i]); }
      }
      App.SettingsView._aocV1003 = true;
      if (missing.length) {
         jslog(TAG + ' SKIPPED (SettingsView lacks ' + missing.join(', ') + ' -- unexpected shape)');
         return true;
      }

      App.SettingsView.reopen({
         // a view precreated hidden is only shown again
         show: function () {
            var r = this._super.apply(this, arguments);
            try { this._aocV1003Kick(); } catch (e) { jslog(TAG + ' show error: ' + e.message); }
            return r;
         },

         // a view created when Settings opens is never "shown"
         didInsertElement: function () {
            var r = this._super.apply(this, arguments);
            try { this._aocV1003Kick(); } catch (e) { jslog(TAG + ' insert error: ' + e.message); }
            return r;
         },

         // ACE builds the slider (max 5) here once its own config call returns, which can come after the checkbox:
         // set AOC's range again right after every build
         _updateGfxTabPage: function () {
            var r = this._super.apply(this, arguments);
            try {
               var b = this.$('#aocShadowsCheckbox');
               if (b && b.length) { this._aocV1003Refresh(); }
            } catch (e) {
               jslog(TAG + ' slider sync error: ' + e.message);
            }
            return r;
         },

         applyConfig: function (persistConfig) {
            // AOC levels first, so the stock config written by the stock body carries the clamped shadow quality
            try {
               if (this._aocV1003On()) { this._aocV1003Mode(true); }
            } catch (e0) {}
            var r = this._super.apply(this, arguments);
            try { this._aocV1003Apply(persistConfig === true); } catch (e) { jslog(TAG + ' apply error: ' + e.message); }
            return r;
         },

         // Reads the saved switch and whether AOC shadows can run, then creates or resets the checkbox.
         _aocV1003Kick: function () {
            var self = this;
            self._aocV1003Gen = (self._aocV1003Gen || 0) + 1;
            var gen = self._aocV1003Gen;
            radiant.call('radiant:get_config', KEY).done(function (o) {
               var on = !(o && o[KEY] === false);
               function sync(sup) {
                  try {
                     if (self.isDestroyed || self.isDestroying || self._aocV1003Gen !== gen) { return; }
                     self._aocV1003Sup = sup;
                     self._aocV1003Sync(on);
                  } catch (e) {
                     jslog(TAG + ' inject error: ' + e.message);
                  }
               }
               // a reply without the fields (an older client) leaves the box as before (available)
               radiant.call('radiant:get_config', 'mods.aoc.v1425_fix').always(function (c) {
                  self._aocV1003Ctl = !!(c && c['mods.aoc.v1425_fix'] === false);
                  radiant.call('aoc:v1003_support').done(function (sup) { sync(sup || null); }).fail(function () { sync(null); });
               });
            });
         },

         // V-1425: whether this window can use AOC shadows (see the header).
         _aocV1003Avail: function () {
            if (this._aocV1003Ctl) { return true; }
            var sup = this._aocV1003Sup;
            if (sup && sup.ace === false) { return false; }
            // the window's own fallback choice: its bound value until the box is changed here (the binding fills the
            // box after the game's config call, without a change event), then the box
            var fb = this.$('#opt_disableDeferredRenderer');
            var touched = !!(fb && fb.length && fb.data('aocV1003Changed'));
            var fallback = touched ? fb.is(':checked') : (this.get('context.disable_high_quality') === true || !!(fb && fb.length && fb.is(':checked')));
            if (fallback) { return false; }
            if (this.get('context.high_quality_forbidden') === true) { return false; }
            // the HQ pipeline running now is not AOC's: AOC shadows stay off (a renderer change in this window swaps it)
            if (sup && sup.hq_now === true && sup.cert === false && !touched) { return false; }
            return true;
         },

         // The box ticked in a window that can use it.
         _aocV1003On: function () {
            var b = this.$('#aocShadowsCheckbox');
            return !!(b && b.length && b.is(':checked') && !b.prop('disabled'));
         },

         // The box's enabled state and hint for this window, then the slider for the result.
         _aocV1003Refresh: function () {
            var box = this.$('#aocShadowsCheckbox');
            if (!box || !box.length) { return; }
            var avail = this._aocV1003Avail();
            box.prop('disabled', !avail);
            var sup = this._aocV1003Sup;
            var why = sup && sup.ace === false ? 'needs ACE' : 'needs the normal renderer (not the fallback renderer)';
            this.$('#aocShadowsHint').css('color', avail ? '#aaa' : '#888').html(avail ? HINT : 'not available here: ' + why);
            this._aocV1003Mode(this._aocV1003On());
         },

         // Limits the slider to AOC's three levels (or gives the stock range back) and relabels its description.
         // "Maximum Number of Shadows" stays usable: it still applies whenever AOC shadows are off.
         _aocV1003Mode: function (on) {
            var slider = this.$('#shadowResSlider');
            if (!slider || !slider.length || !slider.hasClass('ui-slider')) {
               return;
            }
            slider.slider('option', 'max', on ? AOC_MAX : STOCK_MAX);
            if (on && slider.slider('value') > AOC_MAX) {
               slider.slider('value', AOC_MAX);
            }
            if (on) {
               this._aocV1003Label();
            } else {
               this.$('#shadowResDescription').html(i18n.t('stonehearth:ui.shell.settings.shadow_' + slider.slider('value')));
            }
            // an earlier build greyed this slider out under AOC shadows: give it back
            var ms = this.$('#maxShadowsSlider');
            if (ms && ms.length && ms.hasClass('ui-slider') && ms.slider('option', 'disabled')) {
               ms.slider('enable');
               this.$('#maxShadowsDescription').html(ms.slider('value'));
            }
         },

         _aocV1003Label: function () {
            if (!this._aocV1003On()) { return; }
            var v = this.$('#shadowResSlider').slider('value');
            this.$('#shadowResDescription').html(LABELS[level(v)]);
         },

         // Creates the checkbox on first use, then resets it to the saved switch every time Settings opens.
         _aocV1003Sync: function (on) {
            var self = this;
            var box = self.$('#aocShadowsCheckbox');
            if (!box || !box.length) {
               var anchor = self.$('#shadowResSlider').closest('.setting');
               if (!anchor || !anchor.length) { return; }
               var div = $('<div>').addClass('setting settingsCheckbox');
               box = $('<input>').attr({ type: 'checkbox', id: 'aocShadowsCheckbox' });
               var label = $('<label>').addClass('chkSetting').attr('for', 'aocShadowsCheckbox').html('AOC shadows');
               var hint = $('<div>').attr('id', 'aocShadowsHint')
                  .css({ 'margin': '2px 0 0 30px', 'font-size': '12px', 'color': '#aaa' })
                  .html(HINT);
               div.append(box).append(label).append(hint);
               anchor.after(div);
               box.on('change', function () {
                  self._aocV1003Mode(self._aocV1003On());
                  // the same switch's row in Gameplay > Individual fixes follows (it writes first on OK, G-1331)
                  try {
                     var A = window.AOCAdvancedSettings;
                     if (A && typeof A.chooseFrom === 'function') { A.chooseFrom('v1003_fix', box.is(':checked')); }
                  } catch (e) {}
               });
               // after ACE's own slide callback has written its description (jQuery UI runs event handlers first)
               self.$('#shadowResSlider').on('slide slidechange', function () {
                  setTimeout(function () { try { self._aocV1003Label(); } catch (e) {} }, 0);
               });
               // the fallback renderer box in the same window (the player's click or the AOC page's setFallback)
               self.$('#opt_disableDeferredRenderer').on('change', function () {
                  try { $(this).data('aocV1003Changed', true); self._aocV1003Refresh(); } catch (e) {}
               });
               jslog(TAG + ' checkbox injected (switch ' + (on ? 'on' : 'off') + ')');
            }
            box.prop('checked', on);
            self._aocV1003Refresh();
            if (!self._aocV1003Avail()) {
               jslog(TAG + ' not available in this window (' + JSON.stringify(self._aocV1003Sup) + '): the game\'s shadow range, nothing written on Apply');
            }
         },

         _aocV1003Apply: function (persist) {
            var self = this;
            var box = self.$('#aocShadowsCheckbox');
            if (!box || !box.length) { return; }
            // Codex G-1481: the fallback renderer chosen in this Apply. AOC had switched the game's Light stage off for
            // its own light; the forward pipeline needs it back, even though the shadow box is now disabled (the world
            // was black). The client is told the mode explicitly, since the saved setting can still read HD here.
            var fallback = false;
            try { fallback = self.$('#opt_disableDeferredRenderer').is(':checked'); } catch (ef) { fallback = false; }
            if (fallback) {
               radiant.call('aoc:v1003_apply', false, false, 0, null, null, null, null, false).done(function (res) {
                  jslog(TAG + ' fallback renderer: the game\'s light given back: ' + JSON.stringify(res));
               }).fail(function (e) {
                  jslog(TAG + ' fallback renderer: give-back call failed: ' + JSON.stringify(e));
               });
            }
            // V-1425: a window that cannot use AOC shadows keeps the saved choice and writes nothing of AOC's
            if (box.prop('disabled')) { return; }
            var on = box.is(':checked');
            var v = self.$('#shadowResSlider').slider('value');
            // the renderer mode is not passed: the client reads the engine's own (a mode change in the same Apply swaps
            // the pipeline, and the forward one has its own "Light" stage that must never be switched off)
            // V-1260: the item-shadow mode the page holds in ACE's row (null: the client reads the saved one)
            var items = null;
            try { items = self.$('#opt__aoc__shadows_items').attr('data-key') || null; } catch (ei) { items = null; }
            // V-1726: the corner-shadow box as the engine just got it; Apply does not save it
            var ssao = null;
            try { var sb = self.$('#opt_enableSsao'); if (sb && sb.length) { ssao = sb.is(':checked'); } } catch (es) { ssao = null; }
            radiant.call('aoc:v1003_apply', on, v > 0, v, null, null, null, null, null, items, ssao).done(function (res) {
               jslog(TAG + ' applied live: ' + JSON.stringify(res));
            }).fail(function (e) {
               jslog(TAG + ' live apply failed: ' + JSON.stringify(e));
            });
            if (!persist) { return; }
            radiant.call('radiant:set_config', KEY, on);
            var size = sizeFor(on, v);
            if (size) {
               radiant.call('radiant:get_config', 'renderer.fow_buffer_size').done(function (o) {
                  var cur = o && o['renderer.fow_buffer_size'];
                  if (cur === size || (cur === undefined && size === 1024)) { return; }
                  radiant.call('radiant:set_config', 'renderer.fow_buffer_size', size).done(function () {
                     jslog(TAG + ' shadow detail saved: renderer.fow_buffer_size ' + cur + ' -> ' + size + ' (applies after restart)');
                     self.$('#aocShadowsHint').css('color', '#ffcc66').html('saved: the new shadow detail applies after a restart');
                  });
               });
            }
         }
      });
      App.SettingsView.proto();   // flush the lazy reopen
      jslog(TAG + ' INSTALLED (AOC shadows checkbox under Shadow Detail + applyConfig hook, via reopen)');
      kickOpen();
      return true;
   }

   // A Settings window already on screen when the hooks arrive never runs show/didInsertElement again, so the box would
   // only appear the next time Settings opens: give every SettingsView in the DOM its box now.
   function kickOpen() {
      try {
         var views = (typeof Ember !== 'undefined' && Ember.View && Ember.View.views) || {};
         for (var id in views) {
            var v = views[id];
            if (v instanceof App.SettingsView && v.state === 'inDOM' && typeof v._aocV1003Kick === 'function') {
               v._aocV1003Kick();
            }
         }
      } catch (e) {
         jslog(TAG + ' open-view kick error: ' + e.message);
      }
   }

   // Loading a save reloads the UI, so this runs again after every load; it polls every half second (it used to wait
   // 3 s and then try every 5 s, and the box was missing for the first 8 to 13 s after a load, Alviun 2026-11-07).
   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 500);
            return;
         }
         radiant.call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               if (tryInstall()) { return; }
               var t = setInterval(function () {
                  if (tryInstall()) { clearInterval(t); }
               }, 500);
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 500);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 626f3c1f */
