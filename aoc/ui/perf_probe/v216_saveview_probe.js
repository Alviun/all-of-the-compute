(window._aocUiEntries = window._aocUiEntries || []).push('v216_saveview_probe');
// V-216 investigation probe (harness gate mods.aoc.v216_probe, default off; measurement only, never a product path).
// The hidden SaveView (ACE save_view.js) runs refreshSavesList in init (:11) and again in didInsertElement (:27); each
// asks radiant:client:get_save_games and, on the reply, _setSaves formats every save and sets 'saves', which re-renders
// the whole list in the next run loop. The view is created hidden at in-game boot (stonehearth_client.js:1158-1180,
// getSaveView from root_view.js). Per refresh this records the RPC round trip and the synchronous _setSaves plus the
// render it schedules (closed by an afterRender callback joined to the same run loop), and after the view settles the
// number of saves and DOM nodes under its element. One `V216PROBE` row per SaveView instance. The original methods run
// once each with the same arguments; only an afterRender callback is added. ES5.
(function () {
   var W = window;
   var now = (W.performance && W.performance.now) ? function () { return W.performance.now(); } : function () { return +new Date(); };
   var seq = 0;
   function log(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function install() {
      var C = W.App && App.SaveView;
      if (!C || typeof C.reopen !== 'function') { log('[aoc] V216PROBE SKIPPED (App.SaveView not an Ember class)'); return; }
      var P = C.proto();
      var oRefresh = P.refreshSavesList, oSet = P._setSaves, oInsert = P.didInsertElement;
      if (typeof oRefresh !== 'function' || typeof oSet !== 'function') { log('[aoc] V216PROBE SKIPPED (refreshSavesList/_setSaves missing)'); return; }
      C.reopen({
         init: function () {
            this._aocV216 = { id: ++seq, t_init: now(), refresh: [], sets: [] };
            return this._super.apply(this, arguments);
         },
         refreshSavesList: function () {
            var st = this._aocV216 || (this._aocV216 = { id: ++seq, t_init: now(), refresh: [], sets: [] });
            st.refresh.push(now());
            return this._super.apply(this, arguments);
         },
         _setSaves: function (json) {
            var st = this._aocV216 || (this._aocV216 = { id: ++seq, t_init: now(), refresh: [], sets: [] });
            var t0 = now();
            var rpcStart = st && st.refresh.length ? st.refresh[st.refresh.length - 1] : t0;
            var r = this._super.apply(this, arguments);
            var self = this;
            if (st) {
               var rec = { rpc_ms: t0 - rpcStart, set_ms: now() - t0, render_ms: -1, saves: 0 };
               try { rec.saves = json ? Object.keys(json).length : 0; } catch (e) {}
               st.sets.push(rec);
               Ember.run.schedule('afterRender', function () { rec.render_ms = now() - t0; });
               if (st.sets.length === 1) {
                  setTimeout(function () { report(self); }, 15000);
               }
            }
            return r;
         }
      });
      log('[aoc] V216PROBE INSTALLED (measurement only)');
   }
   function report(view) {
      var st = view._aocV216;
      if (!st || st.reported) { return; }
      st.reported = true;
      var nodes = -1, visible = '?';
      try { nodes = view.$() ? view.$().find('*').length : -1; visible = String(view.get('isVisible')); } catch (e) {}
      var parts = st.sets.map(function (s, i) { return 'set' + (i + 1) + '=' + s.saves + 'saves/rpc' + Math.round(s.rpc_ms) + '/set' + Math.round(s.set_ms) + '/render' + Math.round(s.render_ms) + 'ms'; });
      var total = 0;
      st.sets.forEach(function (s) { if (s.render_ms >= 0) { total += s.render_ms; } });
      log('[aoc] V216PROBE view=' + st.id + ' screen=' + String(W.App && App.getCurrentScreenName && App.getCurrentScreenName()) + ' visible=' + visible
         + ' refreshes=' + st.refresh.length + ' ' + parts.join(' ') + ' main_thread_ms=' + Math.round(total) + ' dom_nodes=' + nodes);
   }
   function waitReady(tries) {
      if (W.App && App.SaveView && W.Ember) { try { install(); } catch (e) { log('[aoc] V216PROBE SKIPPED (install fault ' + e + ')'); } return; }
      if (tries > 120) { return; }
      setTimeout(function () { waitReady(tries + 1); }, 250);
   }
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v216_probe')
         .done(function (o) { if (o && o['mods.aoc.v216_probe'] === true) { waitReady(0); } });
   }
   if (W.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3452fdef */
