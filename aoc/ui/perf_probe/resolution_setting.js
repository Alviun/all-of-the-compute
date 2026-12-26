(window._aocUiEntries = window._aocUiEntries || []).push('resolution_setting');
// Player feature (2026-08-25, operator-ordered, default ON): the engine
// exposes render resolution as xres/yres in radiant:get_config_options
// and honors the four renderer.window_/screen_ config keys at STARTUP
// (proven: writing 1280x720 via radiant:set_config booted at
// xres=1280), but stock/ACE never surface a resolution control. This
// injects a "Resolution" dropdown into the System tab next to the
// fullscreen checkbox. Selections are written on Apply and take effect
// at the next game start (live set_config_options ignores xres/yres).
// Windowed mode only: fullscreen always uses the desktop resolution.
//
// v2 hardening (G-511/V-411, defaults kept ON per operator decision):
// - writes only when persistConfig === true;
// - all five writes are awaited and read back before the saved state
//   moves; any partial failure keeps the dirty state so the next
//   Apply retries idempotently;
// - every show() re-reads current values and resets the dropdown, so
//   Cancel/Escape can never leave a stale pending selection;
// - async callbacks are generation-gated against reopen races;
// - AOC's Graphics tab draws its own row for it (aoc_gfx_menu.js): the control is there before that tab is first drawn,
//   and the tab is drawn again when it is filled (2026-12-25: the row came a fifth of a second after everything else).
// Kill switch: mods.aoc.resolution_ui=false. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH resolution_setting';

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   var RESOLUTIONS = [
      [3840, 2160], [2560, 1440], [1920, 1200], [1920, 1080],
      [1600, 900], [1366, 768], [1280, 720]
   ];

   function tryInstall() {
      if (typeof App === 'undefined' || !App.SettingsView
            || typeof App.SettingsView.proto !== 'function') {
         return false;
      }
      var proto = App.SettingsView.proto();
      if (proto._aocResolutionInstalled) {
         return true;
      }
      var origShow = proto.show;
      var origApply = proto.applyConfig;
      if (typeof origShow !== 'function' || typeof origApply !== 'function') {
         jslog(TAG + ' SKIPPED (show/applyConfig missing -- unexpected shape)');
         return true;
      }
      proto._aocResolutionInstalled = true;

      // The view is often precreated hidden at boot (before this hook
      // exists), so injection rides show() -- it runs at every open and
      // the System tab DOM is guaranteed to exist by then. Each show
      // re-reads the engine values and resets the dropdown, so a
      // cancelled selection never survives into the next open.
      proto.show = function () {
         var self = this;
         var r = origShow.apply(this, arguments);
         try {
            self._aocResGeneration = (self._aocResGeneration || 0) + 1;
            var gen = self._aocResGeneration;
            radiant.call('radiant:get_config_options').done(function (o) {
               try {
                  if (self.isDestroyed || self.isDestroying) { return; }
                  if (self._aocResGeneration !== gen) { return; }
                  self._aocSyncResolutionControl(o);
               } catch (e) {
                  jslog(TAG + ' inject error: ' + e.message);
               }
            });
         } catch (e) {
            jslog(TAG + ' show error: ' + e.message);
         }
         return r;
      };

      // Creates the control on first show, then refreshes the current
      // value and resets the selection on every later show.
      proto._aocSyncResolutionControl = function (o) {
         var self = this;
         var curX = o && o.xres ? o.xres.value : 0;
         var curY = o && o.yres ? o.yres.value : 0;
         self._aocResCurrent = curX + 'x' + curY;

         var sel = self.$('#aocResolutionSelect');
         if (sel && sel.length) {
            sel.find('option[value="current"]')
               .html('Current (' + curX + '×' + curY + ')');
            sel.val('current');
            self.$('#aocResolutionHint')
               .css('color', '#aaa')
               .html('windowed mode; applies after restart');
            if (typeof self._aocGfxRender === 'function') { self._aocGfxRender(); }
            return;
         }

         var anchor = self.$('#opt_enableFullscreen').closest('.setting');
         if (!anchor || !anchor.length) {
            return;
         }
         var div = $('<div>').addClass('setting');
         var label = $('<label>')
            .attr('for', 'aocResolutionSelect')
            .css({ 'margin-right': '8px' })
            .html('Resolution');
         var select = $('<select>')
            .attr('id', 'aocResolutionSelect')
            .css({
               'background': '#222', 'color': '#eee',
               'border': '1px solid #555', 'padding': '2px 6px',
               'font-size': '14px'
            });
         select.append($('<option>')
            .attr('value', 'current')
            .html('Current (' + curX + '×' + curY + ')'));
         for (var i = 0; i < RESOLUTIONS.length; i++) {
            var w = RESOLUTIONS[i][0], h = RESOLUTIONS[i][1];
            select.append($('<option>')
               .attr('value', w + 'x' + h)
               .html(w + ' × ' + h));
         }
         var hint = $('<span>')
            .attr('id', 'aocResolutionHint')
            .css({ 'margin-left': '10px', 'font-size': '12px', 'color': '#aaa' })
            .html('windowed mode; applies after restart');
         div.append(label).append(select).append(hint);
         anchor.after(div);
         if (typeof self._aocGfxRender === 'function') { self._aocGfxRender(); }
         jslog(TAG + ' dropdown injected (current ' + self._aocResCurrent + ')');
      };

      proto.applyConfig = function (persistConfig) {
         var self = this;
         var r = origApply.apply(this, arguments);
         try {
            if (persistConfig === true) {
               self._aocApplyResolution();
            }
         } catch (e) {
            jslog(TAG + ' apply error: ' + e.message);
         }
         return r;
      };

      // Writes the four renderer keys plus window_maximized, awaits all
      // five acknowledgements, reads the two size keys back, and only
      // then moves the saved state. On any failure the dirty selection
      // stays, so pressing Apply again retries the identical writes.
      proto._aocApplyResolution = function () {
         var self = this;
         var sel = self.$('#aocResolutionSelect');
         if (!sel || !sel.length) { return; }
         var v = sel.val();
         if (!v || v === 'current' || v === self._aocResCurrent) { return; }
         var parts = v.split('x');
         var w = parseInt(parts[0], 10), h = parseInt(parts[1], 10);
         if (!(w > 0 && h > 0)) { return; }

         var hint = self.$('#aocResolutionHint');
         var gen = self._aocResGeneration || 0;
         var pending = 5, failed = false;

         function fail(stage) {
            if (failed) { return; }
            failed = true;
            jslog(TAG + ' APPLY FAILED at ' + stage + ' for ' + v + ' (selection kept; Apply retries)');
            hint.css('color', '#ff8866')
               .html('could not save resolution — press Apply to retry');
         }

         function oneDone() {
            pending--;
            if (pending > 0 || failed) { return; }
            // All writes acknowledged: read back both size keys and
            // require the exact positive numbers before committing.
            radiant.call('radiant:get_config', 'renderer.window_width').done(function (a) {
               radiant.call('radiant:get_config', 'renderer.window_height').done(function (b) {
                  if (self.isDestroyed || self.isDestroying) { return; }
                  if ((self._aocResGeneration || 0) !== gen) { return; }
                  if (a['renderer.window_width'] === w && b['renderer.window_height'] === h) {
                     self._aocResCurrent = v;
                     hint.css('color', '#ffcc66')
                        .html('saved — restart the game to apply ' + w + ' × ' + h);
                     jslog(TAG + ' APPLIED ' + v + ' (five writes acked, readback exact; restart required)');
                  } else {
                     fail('readback (' + JSON.stringify(a) + '/' + JSON.stringify(b) + ')');
                  }
               }).fail(function () { fail('readback height'); });
            }).fail(function () { fail('readback width'); });
         }

         function write(key, value) {
            radiant.call('radiant:set_config', key, value)
               .done(oneDone)
               .fail(function () { fail(key); });
         }
         write('renderer.screen_width', w);
         write('renderer.screen_height', h);
         write('renderer.window_width', w);
         write('renderer.window_height', h);
         write('renderer.window_maximized', false);
      };

      jslog(TAG + ' INSTALLED (dropdown on System tab + applyConfig hook)');
      return true;
   }

   $(document).ready(function () {
      function poll() {
         if (tryInstall()) { return; }
         var t = setInterval(function () {
            if (tryInstall()) { clearInterval(t); }
         }, 500);
      }
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         radiant.call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               radiant.call('radiant:get_config', 'mods.aoc.resolution_ui')
                  .done(function (o2) {
                     if (o2['mods.aoc.resolution_ui'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     poll();
                  })
                  .fail(function () {
                     poll();
                  });
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 33071bdd */
