(window._aocUiEntries = window._aocUiEntries || []).push('v941_compinfo');
// V-941 (gate mods.aoc.v941_fix, default on, kill switch mods.aoc.v941_fix=false; client page only, no save state).
// ACE's component info panel (component_info.js; ACE's "Show Detailed Entity Info" is on by default) traces the selected
// entity, and every update of that trace (:174-195) opens one more trace of the same component-info object (:183): each
// lives until the next selection, and every update of the info object reaches every one of them. Its _updateData
// (:201-257) also builds every detail entry and its HTML while the panel is hidden, only to tell the unit frame whether
// to show the info button.
// Fix (both bodies pinned, normalized FNV-1a 32 + length; through the class reopen):
// - _onEntitySelected: the same body, but the component-info object is traced once per selection; an update naming the
//   same object keeps the existing trace, another object (or one that comes back after it went away) gets a new one;
// - _updateData: while the panel is hidden it only counts the selected entity's described components and sends the
//   same selection_has_component_info_changed answer; the entries are built when the panel is shown (the toggle shows
//   it and then calls _updateData, :118-126). Visible panels run the original. R-044's _destroyTraces is untouched. ES5.
(function () {
   var TAG = '[aoc] PATCH v941_fix';
   var counters = { install_state: 'none', installed: 0, info_traces: 0, reused: 0, deferred: 0, built: 0 };
   var api = window._aocV941 = { counters: counters };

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
   // ACE 0.9.6.22 component_info.js :148-199 and :201-257
   var PINS = { _onEntitySelected: 'c4205545/1010', _updateData: '070e09e6/1294' };
   api.pins = PINS;
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }

   // ACE :148-199; the one change is marked
   var ON_SELECTED = function (e) {
      var self = this;
      var entity;

      self._destroyTraces();
      self._aocV941Uri = null;

      if (e) {
         entity = e.selected_entity;
         self.selectedEntity = entity;
      }
      else {
         entity = self.selectedEntity;
      }

      if (!entity || !_componentInfoShown) {
         self.hide();
         // only need to trigger the event if we still have a selected entity
         if (entity) {
            $(top).trigger('selection_has_component_info_changed', {
               has_component_info: false
            });
         }
         return;
      }

      self._tracer = new RadiantTrace();
      self.selectedEntityTrace = self._tracer.traceUri(entity, {})
         .progress(function(result) {
            if (self.isDestroying || self.isDestroyed) {
               return;
            }

            self.set('selectedGeneral', result);
            var infoUri = result['stonehearth_ace:component_info'];
            if (infoUri)
            {
               // V-941: one trace per component-info object of this selection
               if (self._aocV941Uri === infoUri && self.selectedEntityInfoTrace) {
                  counters.reused++;
                  return;
               }
               self._aocV941Uri = infoUri;
               counters.info_traces++;
               self.selectedEntityInfoTrace = self._tracer.traceUri(infoUri, {})
                  .progress(function(compResult) {
                     if (self.isDestroying || self.isDestroyed) {
                        return;
                     }

                     self.set('selectedDetails', compResult.components || {});
                  });
            }
            else {
               self._aocV941Uri = null;
               self.set('selectedDetails', {});
            }
         })
         .fail(function(e) {
            console.log(e);
         });
   };
   api.onSelected = ON_SELECTED;

   // while hidden: the unit frame's answer only (ACE :248-255 computes it from the same entries); visible: the original
   var UPDATE = function () {
      var self = this;
      if (typeof self.visible === 'function' && self.visible() === false) {
         var general = self.get('generalDetails');
         if (!general) {
            return;
         }
         var selected = self.get('selectedGeneral') || {};
         var n = 0;
         radiant.each(general, function(_, component) {
            if (selected[component.name]) { n++; }
         });
         counters.deferred++;
         $(top).trigger('selection_has_component_info_changed', {
            has_component_info: n > 0
         });
         return;
      }
      counters.built++;
      return this._super.apply(this, arguments);
   };
   api.update = UPDATE;

   function install() {
      var V = App.ComponentInfoView;
      var p = V.proto();
      for (var k in PINS) {
         if (PINS.hasOwnProperty(k)) {
            var sig = signatureOf(p[k]);
            if (sig !== PINS[k]) { return skip(k + ' is not the pinned ACE body (' + sig + ', pinned ' + PINS[k] + ')', 'drift'); }
         }
      }
      if (typeof RadiantTrace !== 'function' || typeof _componentInfoShown === 'undefined') {
         return skip('RadiantTrace or ACE\'s _componentInfoShown missing', 'drift');
      }
      try {
         V.reopen({ _onEntitySelected: ON_SELECTED, _updateData: UPDATE.observes('selectedDetails') });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var q = V.proto();
      function landed(fn, want) { return fn === want || (fn && fn.wrappedFunction === want); }   // Ember 1.8 wraps every override
      if (!landed(q._onEntitySelected, ON_SELECTED) || !landed(q._updateData, UPDATE)) {
         return skip('reopen did not land', 'failed');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the component info panel traces each info object once per selection and builds its entries when shown; _onEntitySelected '
         + PINS._onEntitySelected + ', _updateData ' + PINS._updateData + ' through the class reopen; default on, kill switch mods.aoc.v941_fix=false)');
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
      if (window.App && App.ComponentInfoView && typeof App.ComponentInfoView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('component info view class never became available'); return; }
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
         query('mods.aoc.v941_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v941_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cf340218 */
