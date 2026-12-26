(window._aocUiEntries = window._aocUiEntries || []).push('v1676_noticeclose');
/*
   V-1676 A notice closed with the right mouse button lets the next one through (default on; kill switch
   mods.aoc.v1676_fix=false; the game's own code, with and without ACE).

   Notices are shown one at a time. The board shows the next one only when the container's list of shown notices is empty
   (bulletin_board.js _tryShowNextBulletin, isShowingBulletinNotification). A notice that fades out, or that is clicked, is
   taken off that list first. The right button only destroys the picture (base_notification.js, both contextmenu handlers),
   so the list still says that a notice is showing and no other notice comes up until the server removes the closed one,
   which it does not do for a notice that is only put away. They pile up in the list of bulletins, unseen.

   Fix: after a notice's picture is gone, its entry is taken off the list if it is still there and nothing is drawn for it,
   and the board is asked again. It stays among the bulletins, as before. The two contextmenu handlers are also released
   with the picture; they kept every notice closed by hand in memory (the game releases only the click handler).
   Alarms stand several at a time. The container walks its own list forward while taking away the ones the server has
   removed (destroyMissingViews), so the one after a removed alarm is skipped and an old alarm can stay on the screen: it
   walks again until nothing more goes.
   Found by Codex (CX-23, CX-21, CX-22). ES5 for Chromium 55.
*/
(function () {
   'use strict';
   if (window.__aocV1676) { return; }
   var api = window.__aocV1676 = { on: false, freed: 0, released: 0, alarms: 0, faults: 0, delivered: false };
   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // the list still holds a notice that has no picture: as the fade does it (removeNotificationView), then the next one
   api.tidy = function (id, uri) {
      var board = window.App && App.bulletinBoard, host = board && board.notificationContainerView;
      if (!api.on || !host || host.isDestroyed || host.isDestroying) { return; }
      var rows = host.get('bulletins') || [], shown = host.$ && host.$('.bulletinNotification');
      if (!shown || shown.length) { return; }
      for (var i = 0; i < rows.length; i++) {
         if (!rows[i] || !(id !== undefined && rows[i].id === id || uri && rows[i].__self === uri)) { continue; }
         host.removeNotificationView(rows[i]);
         api.freed++;
         if (!api.delivered) { api.delivered = true; jslog('[aoc] V1676 DELIVERED #1 a notice closed with the right button let the next one through'); }
         board._tryShowNextBulletin();
         return;
      }
   };
   function release(view) {
      var el = view.$ && view.$(view._getTemplateDivClass());
      if (el && el.length) { el.off('contextmenu'); api.released++; }
   }

   function install() {
      App.StonehearthBulletinNotificationView.reopen({
         willDestroyElement: function () {
            if (api.on) {
               try {
                  var id = this.get('model.id'), uri = this.get('uri');
                  release(this);
                  setTimeout(function () { try { Ember.run(function () { api.tidy(id, uri); }); } catch (e) { api.faults++; } }, 0);
               } catch (e2) { api.faults++; }
            }
            return this._super.apply(this, arguments);
         }
      });
      App.StonehearthAlertNotificationView.reopen({
         willDestroyElement: function () {
            if (api.on) { try { release(this); } catch (e) { api.faults++; } }
            return this._super.apply(this, arguments);
         }
      });
      App.StonehearthNotificationContainer.reopen({
         destroyMissingViews: function (notifications, key) {
            var before = api.on && key === 'alerts' && this.get(key), n = before ? before.length : 0;
            var out = this._super.apply(this, arguments);
            while (n && this.get(key).length && this.get(key).length < n) {
               n = this.get(key).length;
               this._super.apply(this, arguments);
               api.alarms += n - this.get(key).length;
            }
            return out;
         }
      });
      App.StonehearthNotificationContainer.proto();
      App.StonehearthBulletinNotificationView.proto();
      App.StonehearthAlertNotificationView.proto();
      api.on = true;
      return 'INSTALLED (a notice closed with the right button lets the next one through)';
   }
   api.install = install;

   function report(text) { jslog('[aoc] PATCH v1676_fix ' + text); }
   if (window._aocPageGate && typeof window._aocPageGate.register === 'function') {
      var reg = window._aocPageGate.register({
         name: 'v1676_noticeclose', gate: 'mods.aoc.v1676_fix', default_on: true,
         preflight: function () {
            var A = window.App, ok = A && window.StonehearthBulletinBoard && A.StonehearthNotificationContainer;
            [A && A.StonehearthBulletinNotificationView, A && A.StonehearthAlertNotificationView].forEach(function (V) {
               ok = ok && V && typeof V.reopen === 'function' && typeof V.proto().willDestroyElement === 'function';
            });
            return ok ? true : 'notice views absent';
         },
         install: function () { report(install()); },
         uninstall: function () { api.on = false; },
         skipped: function (why) { report('SKIPPED (' + (why === 'gate_off' ? 'kill switch mods.aoc.v1676_fix=false' : why) + ')'); }
      });
      if (!reg.accepted) { report('SKIPPED (' + reg.why + ')'); }
   }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a360d956 */
