(window._aocUiEntries = window._aocUiEntries || []).push('v889_unitframe_width');
// V-889 (gate mods.aoc.v889_fix, default on, kill switch mods.aoc.v889_fix=false; client page only, no save state; Codex
// G-1228 SP07, Alviun 2026-10-30 "allt som går att göra ifrån codex"). ACE's StonehearthUnitFrameView.
// _updateUnitFrameWidth (unit_frame.js:627-681) observes model.uri, model.stonehearth:unit_info and job_uri and queues an
// afterRender pass per call; every pass reads the description, command and portrait widths (each read forces a layout
// when the page changed), but only a pass called with considerCommands == true while _bestWidth is unset uses them.
// Every other pass ends by setting the frame width to 540px. A selection change runs about four passes.
//
// Fix (body pinned, normalized FNV-1a 32 + length, and its three observed paths): the same method through the class's
// own reopen, with the same observed paths, whose pass reads the sizes only when it takes the measuring branch. Passes
// are neither merged nor reordered (Codex's counterexample: merging them changes the measured width when another
// layout change lies between them); the measuring branch is stock's text, and every pass still sets the 540px width.
// One bounded `V889 DELIVERED #1` the first time a natural pass skipped its unused reads; cell traffic
// (window._aocV889.cell_active) is booked separately. ES5.
(function () {
   var TAG = '[aoc] PATCH v889_fix';
   var counters = { install_state: 'none', installed: 0, passes: 0, measuring_passes: 0, reads_skipped: 0, cell_skipped: 0,
                    delivered: 0 };
   var api = window._aocV889 = { counters: counters, cell_active: false, pins: null };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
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
   function signatureOf(fn) {
      if (typeof fn !== 'function' || fn.wrappedFunction) { return null; }
      var b = normText(fn);
      return fnv1a(b) + '/' + b.length;
   }
   // ACE 0.9.6.22 unit_frame.js :627-681
   var PIN = 'caa24cf3/1816';
   var OBSERVES = ['model.uri', 'model.stonehearth:unit_info', 'job_uri'];
   api.pins = { updateUnitFrameWidth: PIN, observes: OBSERVES };
   api.signatureOf = signatureOf;

   function readsSkipped() {
      if (api.cell_active === true) { counters.cell_skipped++; return; }
      counters.reads_skipped++;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V889 DELIVERED #1 a unit frame width pass that does not measure set the frame width without reading the element sizes (stock read them and discarded them)');
      }
   }

   // unit_frame.js:627-681 with the size reads moved into the branch that uses them
   var BODY = function (considerCommands) {
      var self = this;

      Ember.run.scheduleOnce('afterRender', this, function() {
         var unitFrame = this.$('#unitFrame');
         if (unitFrame) {
            var maxWidth = 540;
            counters.passes++;

            if (considerCommands == true && self._bestWidth == null) {
               counters.measuring_passes++;
               var infoDiv = this.$('#info');
               var commandButtons = this.$('#commandButtons');
               var moreCommandsIndicator = this.$('#moreCommandsIndicator');

               var width = Math.max(this.$('#descriptionDiv').width() + commandButtons.width() + 19); // + 19 to account for margins
               if (this.get('hasPortrait')) {
                  width += this.$('#portrait-frame').width();
               }

               self._bestWidth = Math.max(maxWidth, width);
               self._commandWidth = commandButtons.width();
               self._commandsPos = maxWidth - 3 - self._commandWidth;

               var diff = self._bestWidth - maxWidth;
               if (diff > 0) {
                  self._bestWidth += 12;
                  self._commandsPos += diff;
                  infoDiv.hover(function(e) {
                     unitFrame.css('width', self._bestWidth + 'px');
                     commandButtons.css('width', self._commandWidth + 'px');
                     moreCommandsIndicator.hide();
                  },
                  function(e) {
                     unitFrame.css('width', maxWidth + 'px');
                     commandButtons.css('width', (self._commandWidth - diff) + 'px');
                     moreCommandsIndicator.show();
                  });

                  commandButtons.css('width', (self._commandWidth - diff) + 'px');
                  moreCommandsIndicator.show();
               }
               else {
                  moreCommandsIndicator.hide();
                  if (width < self._bestWidth) {
                     self._commandsPos += Math.max(-12, width - self._bestWidth);
                  }
               }
               commandButtons.css('left', (self._commandsPos + 12) + 'px');
            } else {
               readsSkipped();
            }

            unitFrame.css('width', maxWidth + 'px');
         }
      });
   };
   api.replica = BODY;

   function skip(reason, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + reason + ')');
      return false;
   }
   function install() {
      if (counters.install_state === 'installed') { return skip('already applied on this page', 'installed'); }
      var V = window.App && App.StonehearthUnitFrameView;
      if (!V || typeof V.proto !== 'function' || typeof V.reopen !== 'function') { return skip('UnitFrame view is not an Ember class'); }
      if (!window.Ember || typeof Ember.observer !== 'function' || !Ember.run || typeof Ember.run.scheduleOnce !== 'function') { return skip('Ember API missing'); }
      var live = V.proto()._updateUnitFrameWidth;
      if (live === BODY || (live && live.wrappedFunction === BODY)) { return skip('already applied', 'installed'); }
      if (signatureOf(live) !== PIN) { return skip('_updateUnitFrameWidth differs: read ' + signatureOf(live)); }
      var obs = live.__ember_observes__;
      if (!obs || obs.length !== 3 || obs[0] !== OBSERVES[0] || obs[1] !== OBSERVES[1] || obs[2] !== OBSERVES[2]) {
         return skip('_updateUnitFrameWidth observes other paths');
      }
      try {
         V.reopen({ _updateUnitFrameWidth: Ember.observer(OBSERVES[0], OBSERVES[1], OBSERVES[2], BODY) });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = V.proto()._updateUnitFrameWidth;
      if (now !== BODY && !(now && now.wrappedFunction === BODY)) { return skip('reopen did not land', 'failed'); }
      api.original = live;
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (unit frame width passes read element sizes only when they measure; _updateUnitFrameWidth '
         + PIN + ' through the class reopen, same observed paths; default on, kill switch mods.aoc.v889_fix=false)');
      return true;
   }
   api.install = install;

   function query(key, cb) {
      var settled = false;
      (window._aocConfig || radiant).call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.StonehearthUnitFrameView && typeof App.StonehearthUnitFrameView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 90) { skip('UnitFrame class never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 1000);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 30) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 1000);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query('mods.aoc.v889_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v889_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1493cc75 */
