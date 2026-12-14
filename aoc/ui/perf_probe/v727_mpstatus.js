(window._aocUiEntries = window._aocUiEntries || []).push('v727_mpstatus');
// V-727 (gate mods.aoc.v727_fix, default on, kill switch mods.aoc.v727_fix=false; client page only, no save state).
// The multiplayer status line (multiplayer_status_text.js) gives every message a new id and keeps it in _activeStatuses;
// removeStatus (:157-164) removes the element and then writes null under that id, so the widget keeps one key for every
// message shown in the session. Nothing reads the map.
// Fix (body pinned, normalized FNV-1a 32 + length): removeStatus through the class reopen runs the stock body and then
// deletes the key it just set to null. The element removal, the fade, the order and timing of messages are unchanged;
// a second remove of the same id is a no-op as before. ES5.
(function () {
   var TAG = '[aoc] PATCH v727_fix';
   var counters = { install_state: 'none', installed: 0, removed: 0, deleted: 0 };
   var api = window._aocV727 = { counters: counters };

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
   // stonehearth multiplayer_status_text.js :157-164
   var PIN = '7cebac91/158';
   api.pin = PIN;
   api.signatureOf = signatureOf;

   function skip(why, state) {
      counters.install_state = state || 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
      return false;
   }

   var REPLICA = function (id) {
      var r = this._super.apply(this, arguments);
      counters.removed++;
      var map = this._activeStatuses;
      if (map && Object.prototype.hasOwnProperty.call(map, id) && map[id] === null) {
         delete map[id];
         counters.deleted++;
      }
      return r;
   };
   api.replica = REPLICA;

   function install() {
      var W = App.StonehearthMpStatusTextWidget;
      var live = W.proto().removeStatus;
      var sig = signatureOf(live);
      if (sig !== PIN) { return skip('removeStatus is not the pinned stock body (' + sig + ', pinned ' + PIN + ')', 'drift'); }
      try {
         W.reopen({ removeStatus: REPLICA });
         W.proto();   // flush the lazy reopen now
      } catch (e) {
         return skip('reopen threw: ' + errText(e), 'failed');
      }
      var now = W.proto().removeStatus;
      if (now !== REPLICA && !(now && now.wrappedFunction === REPLICA)) { return skip('reopen did not land', 'failed'); }
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the multiplayer status line forgets a message id once its message is removed; removeStatus '
         + PIN + ' through the class reopen; default on, kill switch mods.aoc.v727_fix=false)');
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
      if (window.App && App.StonehearthMpStatusTextWidget && typeof App.StonehearthMpStatusTextWidget.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e), 'failed'); }
         return;
      }
      if (tries >= 120) { skip('status widget class never became available'); return; }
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
         query('mods.aoc.v727_fix', function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch mods.aoc.v727_fix=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed4df129 */
