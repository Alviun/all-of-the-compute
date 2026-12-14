(window._aocUiEntries = window._aocUiEntries || []).push('v077_takeover');
// V-077 client takeover: Team Workshop remotes a FULL JobController per
// crafter although the view reads only three fields
// (show_team_workshop.js:976-1062, :1027-1042). With the server summary
// producer on (mods.aoc.v077_fix), each view walks three states:
//   stock    -- original per-member StonehearthDataTraces, untouched.
//   settle   -- summary trace runs in parallel; identity, member set
//               and all three fields must match the view state for the
//               same generation after the async settle period.
//   takeover -- stock traces destroyed; the summary drives the exact
//               ACE update semantics (structural loop preserved,
//               _membersUpdated once for membership/level/disabled,
//               never for pure proficiency).
// Any RPC reject, trace failure, schema/identity mismatch, missing
// entry or member-set diff fails OPEN to stock for the view epoch; an
// order diff during takeover reverts immediately to stock+settle via
// the original _updateMembers (which rebuilds its own traces).
// Nothing touches the radiant bridge during page evaluation.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v077_takeover';

   var C = {
      armed: 0, payloads: 0, settle_checks: 0, settle_match: 0,
      takeovers: 0, applies: 0, reverts: 0, fail_open: 0,
      stock_rebuilds: 0, rpc_fail: 0, trace_err: 0
   };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // Counter snapshot at every state transition instead of a
   // process-lifetime timer: normal play gets zero standing diagnostics.
   function emitCounters(trigger) {
      jslog(TAG + ' COUNTERS ' + trigger + ' ' + JSON.stringify(C));
   }

   function shallowEq(a, b) {
      a = a || {}; b = b || {};
      var k;
      for (k in a) { if (a.hasOwnProperty(k) && a[k] !== b[k]) { return false; } }
      for (k in b) { if (b.hasOwnProperty(k) && !(k in a)) { return false; } }
      return true;
   }

   function copyMap(m) {
      var out = {};
      if (m) { for (var k in m) { if (m.hasOwnProperty(k)) { out[k] = m[k]; } } }
      return out;
   }

   function failOpen(view, reason) {
      C.fail_open++;
      var wasTakeover = view._sperfV077State === 'takeover';
      view._sperfV077State = 'stock_failed';   // permanent for this view epoch
      jslog(TAG + ' FAIL-OPEN (' + reason + ') alias=' + view.get('model.alias'));
      if (view._sperfV077SummaryTrace) {
         try { view._sperfV077SummaryTrace.destroy(); } catch (e) {}
         view._sperfV077SummaryTrace = null;
      }
      // Post-takeover the stock traces are already destroyed; the saved
      // original body must run exactly once here to rebuild them.
      // Stock/settle faults still own live traces and must not
      // double-build, so the rebuild is gated on the takeover state.
      if (wasTakeover && typeof view._sperfV077Original === 'function') {
         C.stock_rebuilds++;
         try {
            view._sperfV077Original.call(view);
         } catch (e3) {
            jslog(TAG + ' FAIL-OPEN rebuild error ' + e3);
         }
      }
      emitCounters('fail_open');
   }

   // Payload validation per contract: schema, completeness, strictly
   // increasing generation, player identity on BOTH sides and the alias
   // triangle payload === model === requested.
   function validPayload(view, alias, data) {
      if (!data || data.schema !== 1 || data.complete !== true) { return false; }
      var last = view._sperfV077LastGen || 0;
      if (!(typeof data.gen === 'number' && data.gen > last)) { return false; }
      var myId = null;
      try { myId = App.stonehearthClient.getPlayerId(); } catch (e) { return false; }
      if (data.player_id !== myId) { return false; }
      if (view.get('model.player_id') !== myId) { return false; }
      if (data.job_alias !== alias || view.get('model.alias') !== alias) { return false; }
      if (!data.members) { return false; }
      return true;
   }

   function memberSetsEqual(view, data) {
      var model = view.get('model.members') || {};
      var a = {}, n = 0, m = 0, id;
      for (id in model) { if (model.hasOwnProperty(id)) { a[String(id)] = true; n++; } }
      for (id in data.members) {
         if (!data.members.hasOwnProperty(id)) { continue; }
         if (!a[id]) { return false; }
         m++;
      }
      return n === m;
   }

   function settleMatches(view, data) {
      var lookup = view._memberLookup || {};
      for (var id in data.members) {
         if (!data.members.hasOwnProperty(id)) { continue; }
         var s = data.members[id];
         var v = lookup[id];
         if (!v) { return false; }
         if (v.level !== s.last_gained_lv) { return false; }
         if (!shallowEq(v.disabledCategories, s.disabled_crafting_categories)) { return false; }
         if (!shallowEq(v.category_profiencies, s.category_profiencies)) { return false; }
      }
      return true;
   }

   // Takeover application: exact ACE consumer semantics from :1027-1045.
   function applySummary(view, data) {
      var changed = false;
      var lookup = view._memberLookup || {};
      for (var id in data.members) {
         if (!data.members.hasOwnProperty(id)) { continue; }
         var s = data.members[id];
         var m = lookup[id];
         if (!m) { return failOpen(view, 'missing memberStruct ' + id); }
         m.category_profiencies = copyMap(s.category_profiencies);
         var level = s.last_gained_lv;
         var disabled = copyMap(s.disabled_crafting_categories);
         if (level != m.level || !shallowEq(disabled, m.disabledCategories)) {
            m.level = level;
            m.disabledCategories = disabled;
            changed = true;
         }
      }
      C.applies++;
      if (changed) {
         view._membersUpdated();
      }
   }

   function enterTakeover(view) {
      var traces = view._crafterTraces || {};
      for (var id in traces) {
         if (traces.hasOwnProperty(id) && traces[id]) {
            try { traces[id].destroy(); } catch (e) {}
            traces[id] = null;
            delete traces[id];
         }
      }
      view._sperfV077State = 'takeover';
      C.takeovers++;
      jslog(TAG + ' TAKEOVER alias=' + view.get('model.alias'));
      emitCounters('takeover');
   }

   function revertToStock(view, reason) {
      C.reverts++;
      view._sperfV077State = 'settle';
      jslog(TAG + ' REVERT (' + reason + ') alias=' + view.get('model.alias'));
      emitCounters('revert');
      // The original body rebuilds its own per-member traces for every
      // member whose trace slot is empty.
      view._sperfV077Original.call(view);
   }

   function onPayload(view, alias, data) {
      C.payloads++;
      if (!validPayload(view, alias, data)) {
         // Unknown schema/identity problems are epoch-fatal; a merely
         // non-increasing gen is skipped silently (late replay).
         if (data && data.schema === 1 && typeof data.gen === 'number'
            && data.gen <= (view._sperfV077LastGen || 0)) {
            return;
         }
         return failOpen(view, 'payload validation');
      }
      view._sperfV077LastGen = data.gen;
      if (!memberSetsEqual(view, data)) {
         if (view._sperfV077State === 'takeover') {
            return revertToStock(view, 'member set diff');
         }
         return;   // stock/settle: stock pipeline owns membership churn
      }
      if (view._sperfV077State === 'takeover') {
         return applySummary(view, data);
      }
      // settle: bind the check to THIS generation after the async
      // settle window, then take over on a full match.
      var gen = data.gen;
      C.settle_checks++;
      setTimeout(function () {
         if (view.isDestroying || view.isDestroyed) { return; }
         if (view._sperfV077State !== 'settle') { return; }
         if ((view._sperfV077LastGen || 0) !== gen) { return; }
         if (settleMatches(view, data) && memberSetsEqual(view, data)) {
            C.settle_match++;
            enterTakeover(view);
            applySummary(view, data);
         }
      }, 3000);
   }

   function armView(view) {
      if (view._sperfV077FixArmed) { return; }
      var alias = view.get('model.alias');
      if (!alias) { return; }
      view._sperfV077FixArmed = true;
      view._sperfV077State = 'settle';
      view._sperfV077LastGen = 0;
      C.armed++;
      radiant.call('aoc:sperf_get_crafter_summary', alias)
         .done(function (resp) {
            if (view.isDestroying || view.isDestroyed) { return; }
            if (!resp || !resp.store) { return failOpen(view, 'no store'); }
            try {
               var t = new RadiantTrace();
               var chain = t.traceUri(resp.store, { members: { '*': {} } })
                  .progress(function (data) {
                     if (view.isDestroying || view.isDestroyed) { return; }
                     try {
                        onPayload(view, alias, data);
                     } catch (e) {
                        failOpen(view, 'payload error ' + e);
                     }
                  });
               if (chain && typeof chain.fail === 'function') {
                  chain.fail(function (err) {
                     C.trace_err++;
                     failOpen(view, 'trace failure ' + err);
                  });
               }
               view._sperfV077SummaryTrace = t;
               var oldWillDestroy = view.willDestroyElement;
               view.willDestroyElement = function () {
                  try {
                     if (view._sperfV077SummaryTrace) {
                        view._sperfV077SummaryTrace.destroy();
                        view._sperfV077SummaryTrace = null;
                     }
                  } catch (eD) {}
                  return oldWillDestroy.apply(this, arguments);
               };
               jslog(TAG + ' ARMED alias=' + alias);
            } catch (e) {
               C.trace_err++;
               failOpen(view, 'trace error ' + e);
            }
         })
         .fail(function () {
            C.rpc_fail++;
            failOpen(view, 'rpc reject');
         });
   }

   function install() {
      if (typeof App === 'undefined' || !App.StonehearthTeamCrafterView) {
         return false;
      }
      var proto = App.StonehearthTeamCrafterView.proto();
      if (typeof proto._updateMembers !== 'function'
         || typeof proto._destroyCrafterTraces !== 'function'
         || typeof proto._membersUpdated !== 'function') {
         jslog(TAG + ' SKIPPED (bodyguard: ACE view shape changed)');
         return true;
      }
      if (proto.__sperfV077) { return true; }

      var original = proto._updateMembers;
      // The stock method is an .observes('model.members') member;
      // a plain replacement loses the observer annotation and the view
      // never rebuilds its member lookup. The wrapper must carry the
      // SAME annotation.
      App.StonehearthTeamCrafterView.reopen({
         __sperfV077: true,
         _updateMembers: function () {
            this._sperfV077Original = original;
            if (this._sperfV077State === 'takeover') {
               // Membership churn is a structural change: hand it back
               // to the stock pipeline and re-settle.
               return revertToStock(this, 'model.members changed');
            }
            var r = original.apply(this, arguments);
            try { armView(this); } catch (e) { failOpen(this, 'arm error ' + e); }
            return r;
         }.observes('model.members')
      });
      jslog(TAG + ' INSTALLED (three-state summary takeover)');
      return true;
   }

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v077_fix')
         .done(function (o) {
            if (!o || o['mods.aoc.v077_fix'] !== true) { return; }
            var tries = 0;
            var timer = setInterval(function () {
               tries++;
               var done = false;
               try { done = install(); } catch (e) {
                  jslog(TAG + ' install error: ' + e);
                  done = true;
               }
               if (done || tries > 120) {
                  clearInterval(timer);
               }
            }, 1000);
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f26e5f42 */
