(window._aocUiEntries = window._aocUiEntries || []).push('v1233_overwrite');
// V-1233 Overwriting a save keeps the old one until the new one is read back whole (gate mods.aoc.v1233_fix, default
// on, kill switch mods.aoc.v1233_fix=false; this page only).
// The game's save view (ui/game/save_view/save_view.js:266-282; ACE's copy :354-370) overwrites a save by making a new
// one under a new time-based id and, when the engine answers that the save went through, deleting the old one. The
// engine answers yes and writes the save's metadata also when the save file could not be written (a full disk, a locked
// file, missing rights: 0x77F200 -> 0x40FD40), so the old save is deleted and the new one does not load: the player is
// left without a save of that town.
// Fix: the overwrite makes its new save under an id it chooses (the same time-based form), waits until V-1572's own
// round on that save has ended (it may pad and save it again), reads the new file whole through the engine's file route
// (V-1572's reader) and walks its object directory and every record's length to the exact end of the file. Only then is
// the old save deleted. A file that is missing, short, longer, unreadable, not answered in time, the same id as the old
// one, or a second overwrite while one is checked keeps the old save, and the player is told that the new one could
// not be checked. The 32-bit game never reads a whole save file into the page (V-1572), so there an overwrite runs as
// the game's. Plain saves and autosaves are not touched.
(function () {
   'use strict';
   var TAG = '[aoc] PATCH v1233_fix';
   var MOD = 'mods.aoc', KEY = 'v1233_fix';
   var BUSY_WAIT_MS = 60000, POLL_MS = 250, CALL_WAIT_MS = 4000;
   var counters = { install_state: '', overwrites: 0, verified: 0, kept: 0, deleted: 0, faults: 0, delivered: 0, last_why: '' };
   var api = window._aocOverwrite = { counters: counters, on: false };
   var fullMode = false;
   var checking = false;
   var FALLBACK = {
      title: 'The old save was kept',
      message: 'Your new save could not be checked, so your old save was not deleted. Both are in the list; load the new one to make sure it works before you delete the old one.',
      btn_ok: 'OK'
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function state(installed, why) {
      counters.install_state = installed ? 'INSTALLED' : 'SKIPPED';
      jslog(TAG + ' ' + counters.install_state + ' (' + why + ')');
   }
   function tr(key) {
      var k = 'aoc:ui.v1233.' + key;
      try { var t = i18n.t(k); if (t && t !== k) { return t; } } catch (e) {}
      return FALLBACK[key];
   }

   // the whole file: object directory, record count, every record's length, ending exactly at the end of the file
   function whole(buf) {
      var lg = window._aocLoadGuard;
      if (!lg || typeof lg.directory !== 'function' || !buf || !buf.byteLength) { return false; }
      var d = lg.directory(buf);   // throws on a file that is not a save
      var size = buf.byteLength, dv = new DataView(buf), p = d.records;
      if (p + 4 > size) { return false; }
      var n = dv.getUint32(p, true);
      p += 4;
      if (!(n > 0)) { return false; }
      for (var i = 0; i < n; i++) {
         if (p + 4 > size) { return false; }
         p += 4 + dv.getUint32(p, true);
         if (p > size) { return false; }
      }
      return p === size && d.objects > 0;
   }
   api.whole = whole;

   // cb(true) when the save `id` reads back whole after V-1572's round on it has ended
   function verify(id, cb) {
      var lg = window._aocLoadGuard;
      if (!fullMode) { cb(false, '32-bit game: the whole file is not read'); return; }
      if (!lg || typeof lg.readFile !== 'function') { cb(false, 'the reader is missing'); return; }
      var t0 = Date.now();
      (function wait() {
         var busy = lg.counters && lg.counters.busy > 0;
         if (busy && Date.now() - t0 < BUSY_WAIT_MS) { setTimeout(wait, POLL_MS); return; }
         if (busy) { cb(false, 'the load guard did not finish with the save'); return; }
         lg.readFile(id, function (buf) {
            var ok = false;
            try { ok = whole(buf); } catch (e) { ok = false; }
            cb(ok, ok ? '' : (buf ? 'the file does not read back whole' : 'the file could not be read'));
         });
      })();
   }
   api.verify = verify;

   function notify(self) {
      var host = (self && typeof self.addView === 'function') ? self : (App && App.gameView);
      if (!host || !App.StonehearthConfirmView) { return; }
      host.addView(App.StonehearthConfirmView, { title: tr('title'), message: tr('message'), buttons: [
         { id: 'aocOverwriteOk', label: tr('btn_ok'), click: function () {} }
      ] });
   }

   function overwrite(self, saveid, saveName, orig) {
      counters.overwrites++;
      var newId = String(new Date().getTime());
      if (checking || newId === String(saveid)) {
         // a second overwrite while one is checked, or the same id: save, keep the old one
         self._showSaveModal();
         self._saveGame(newId === String(saveid) ? null : newId, saveName)
            .done(function () { keep(self, 'another overwrite was being checked or the id was the same'); })
            .fail(function () { self._hideSaveModal(); self.refreshSavesList(); });
         return;
      }
      checking = true;
      self._showSaveModal();
      self._saveGame(newId, saveName)
         .done(function () {
            verify(newId, function (ok, why) {
               checking = false;
               if (ok) {
                  counters.verified++;
                  counters.deleted++;
                  radiant.call('radiant:client:delete_save_game', saveid)
                     .always(function () {
                        self._hideSaveModal();
                        self.refreshSavesList(true);
                     });
               } else {
                  keep(self, why);
               }
            });
         })
         .fail(function () {
            checking = false;
            self._hideSaveModal();
            self.refreshSavesList();
         });
   }
   function keep(self, why) {
      counters.kept++;
      counters.last_why = why;
      if (counters.delivered === 0) {
         counters.delivered = 1;
         jslog('[aoc] V1233 DELIVERED #1 an overwrite kept the old save: ' + why);
      }
      try { self._hideSaveModal(); self.refreshSavesList(true); } catch (e) { fault('refresh', e); }
      try { notify(self); } catch (e2) { fault('notify', e2); }
   }

   function install() {
      var View = App.SaveView;
      var P = View && (typeof View.proto === 'function' ? View.proto() : View.prototype);
      if (!View || typeof View.reopen !== 'function' || !P || typeof P._overwriteSaveGame !== 'function' || typeof P._saveGame !== 'function') {
         state(false, 'the save view has no _overwriteSaveGame/_saveGame: overwrites run as they are');
         return;
      }
      View.reopen({
         _overwriteSaveGame: function (saveid, saveName) {
            if (!api.on || !fullMode) { return this._super(saveid, saveName); }
            try { return overwrite(this, saveid, saveName); } catch (e) { fault('overwrite', e); return this._super(saveid, saveName); }
         }
      });
      api.on = true;
      state(true, fullMode ? 'an overwrite deletes the old save only after the new one reads back whole; otherwise both are kept and the player is told'
         : '32-bit game: overwrites run as the game\'s (the whole file is not read here)');
   }

   function run() {
      var settled = false;
      function finish(ok, reply, about) {
         if (settled) { return; }
         settled = true;
         if (!ok || !reply || typeof reply !== 'object') { state(false, 'the mod settings could not be read: overwrites run as they are'); return; }
         var t = (reply[MOD] && typeof reply[MOD] === 'object') ? reply[MOD] : {};
         if (t[KEY] === false) { state(false, 'kill switch ' + MOD + '.' + KEY + '=false'); return; }
         if (t.patches_enabled === false) { state(false, 'patches disabled -- baseline mode'); return; }
         fullMode = String((about && about.architecture) || '').toLowerCase().indexOf('64') >= 0;
         try { install(); } catch (e) { state(false, 'install fault: ' + errText(e)); }
      }
      try {
         (window._aocConfig || radiant).call('radiant:get_config', MOD)
            .done(function (o) {
               radiant.call('radiant:client_about_info')
                  .done(function (a) { finish(true, o, a); })
                  .fail(function () { finish(true, o, null); });
            })
            .fail(function () { finish(false); });
      } catch (e) { fault('settings', e); finish(false); return; }
      setTimeout(function () { finish(false); }, CALL_WAIT_MS * 2);
   }

   var tries = 0;
   var ready = setInterval(function () {
      var have = typeof App !== 'undefined' && typeof radiant !== 'undefined' && App && App.SaveView && radiant.call;
      if (!have) {
         if (++tries > 600) { clearInterval(ready); state(false, 'the game page never became ready'); }
         return;
      }
      clearInterval(ready);
      try { run(); } catch (e) { state(false, 'start fault: ' + errText(e)); }
   }, 500);
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 30d1ca6c */
