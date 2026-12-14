(window._aocUiEntries = window._aocUiEntries || []).push('v736_pickerpending');
// V-736 (gate mods.aoc.v736_fix, default on, kill switch mods.aoc.v736_fix=false; client page only, no save state).
// ACE's periodic interaction panel (periodic_interaction.js, showAssignOwner :188-224) toggles its owner picker: a live
// picker is closed by the click, otherwise the click asks the server for the valid users and creates the picker in the
// answer. A second click while that request is pending asks again, so two pickers are created; an answer that arrives
// after the panel closed or moved to another object still creates one.
// Fix (CR-216 policy; the body pinned, normalized FNV-1a 32 + length; through the class reopen): a pending request counts
// as an open picker. A click while it is pending cancels it the way the toggle closes a picker (the stock close sound);
// an answer is dropped when its request was cancelled or replaced, the panel is destroyed or its uri is no longer the
// request's. Creation is only prevented: no destroy call is added, so PeoplePicker.destroy and other pickers are
// untouched. A failed request clears the pending state, as stock retries on the next click. ES5.
(function () {
   var TAG = '[aoc] PATCH v736_fix';
   var counters = { install_state: 'none', installed: 0, requests: 0, created: 0, canceled: 0, dropped: 0, failed: 0 };
   var api = window._aocV736 = { counters: counters };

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
   // ACE 0.9.6.22 periodic_interaction.js :188-224
   var PIN = 'b18fb8ef/1136';
   api.pin = PIN;
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }

   // ACE :188-224; the changes are marked
   var SHOW = function () {
      var self = this;
      var entity = self.get('uri');
      var piComp = self.get('model.stonehearth_ace:periodic_interaction');

      // V-736: a pending request is an open picker; this click closes it
      if (self._aocV736Pending) {
         self._aocV736Pending = null;
         counters.canceled++;
         radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:start_menu:jobs_close' });
         return;
      }

      if (!self._peoplePicker || self._peoplePicker.isDestroyed) {
         radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:start_menu:popup'} );
         var request = { uri: entity };
         self._aocV736Pending = request;
         counters.requests++;
         radiant.call_obj(piComp, 'get_valid_users_command')
         .done(function(result) {
            // V-736: only the current request of a live panel on the same object creates a picker
            if (self._aocV736Pending !== request) {
               counters.dropped++;
               return;
            }
            self._aocV736Pending = null;
            if (self.isDestroying || self.isDestroyed || self.get('uri') !== request.uri) {
               counters.dropped++;
               return;
            }
            var filterFn = function(object, person) {
               if (Array.isArray(result.users)) {
                  var isValid = result.users.includes(person.__self);
                  return isValid && self._canBeOwnerCallback(object, person);
               }
               else {
                  return false;
               }
            };

            counters.created++;
            self._peoplePicker = App.gameView.addView(App.StonehearthPeoplePickerView, {
                  uri: entity,
                  onlyShowCitizens: true,
                  callback: self._ownerAssignmentCallback,
                  personFilter: filterFn,
                  tooltipGenerator: self._getOwnershipTooltip,
                  sortFunction: self._ownerSortFunction,
                  hasCitizenOwner: self._hasCitizenOwner,
                  noOwnerCallback: self._ownerAssignmentCallback,
                  noOwnerTooltip: self._noReservation,
               });
         })
         .fail(function() {
            if (self._aocV736Pending === request) {
               self._aocV736Pending = null;
               counters.failed++;
            }
         });
      } else {
         self._peoplePicker.destroy();
         radiant.call('radiant:play_sound', {'track' : 'stonehearth:sounds:ui:start_menu:jobs_close' });
         self._peoplePicker = null;
      }
   };
   api.show = SHOW;

   function actionsOf(p) { return (p && (p._actions || p.actions)) || {}; }
   function install() {
      var V = App.AcePeriodicInteractionView;
      var sig = signatureOf(actionsOf(V.proto()).showAssignOwner);
      if (sig !== PIN) { return skip('showAssignOwner is not the pinned ACE body (' + sig + ', pinned ' + PIN + ')', 'drift'); }
      try {
         V.reopen({ actions: { showAssignOwner: SHOW } });
         V.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var fn = actionsOf(V.proto()).showAssignOwner;
      if (!(fn === SHOW || (fn && fn.wrappedFunction === SHOW))) {   // Ember 1.8 wraps every override
         return skip('reopen did not land', 'failed');
      }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (a pending owner request counts as an open picker: a second click closes it and a late or stale answer creates none; showAssignOwner '
         + PIN + ' through the class reopen; default on, kill switch mods.aoc.v736_fix=false)');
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
      if (window.App && App.AcePeriodicInteractionView && typeof App.AcePeriodicInteractionView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('periodic interaction view class never became available'); return; }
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
         query('mods.aoc.v736_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v736_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 00eac4ba */
