(window._aocUiEntries = window._aocUiEntries || []).push('v210_recipe_overlay');
// V-210 client half (default ON since 2026-10-02 with the server half, G-1009; kill switch mods.aoc.v210_fix=false; master
// mods.aoc.patches_enabled). The server keeps every recipe tree in a
// transient per-player aggregate datastore; this module proves the local UI
// owns a complete replacement before the server removes the trees from
// saved/remoted JobInfo state:
//   1. fetch the store (session-owned endpoint) and trace it;
//   2. for every root JobInfo alias (StonehearthJobController's global
//      {jobs:{'*':{}}} trace) require a store entry with the same generation
//      and canonical digest, then send ONE epoch/token ACK;
//   3. after cutover the root arrives without recipe_list: the overlay puts
//      the store's tree (same object) into the root job objects BEFORE
//      onJobControllerDataChanged fans out, and into the Team Workshop model
//      before its original _setModel; every other consumer reads the stock
//      field shape through getJobControllerData;
//   4. root before store: the fanout is deferred until the store arrives (5 s
//      cap, then stock + one fallback request); endpoint reject/throw/silence
//      = stock. ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v210_recipe_overlay';
   var DEFER_MS = 5000;
   var C = { store_payloads: 0, refetches: 0, republished: 0, stale_ack_replies: 0, held_bare: 0, v360_holes: 0, root_updates: 0, overlays: 0, workshop_overlays: 0, acks: 0, ack_ok: 0, ack_rejected: 0,
             deferred: 0, released: 0, fallback: 0, recovery_requests: 0, unavailable: 0, late_replies: 0, digest_mismatch: 0, err: 0,
             rebound: 0, ack_releases: 0, late_fanouts: 0, workshop_catchups: 0, fast_digests: 0, slow_digests: 0 };
   // trees: the recipe trees from the store_for reply (generation-tagged); the
   // traced datastore carries generations only, because a datastore is saved
   // with the world whether or not _sv references it (batch64).
   var STATE = { fastDigest: true, mode: 'pending', epoch: null, token: null, store: null, trees: {}, lastTrace: null, refetchKey: null, acked: {}, trace: null, pendingRoot: false, timer: null, fallbackSent: false, awaitRoot: null, awaitAliases: [], repubTimer: null, repubPending: false, repubAttempt: 0, repubDone: false, unavailable: false };
   var REPUB_MS = 6000;    // bound on ONE republish request (longer than DEFER_MS)
   var RECOVERY_MAX = 5;   // retries after an unconfirmed republish request; then explicitly unavailable
   var MISMATCH_LOGGED = {};
   window._aocV210 = { counters: C, state: STATE };   // digestOf/canonical are attached below for the parity test
   // Bounded in-memory event transcript for the UI cell (never logged): the last 80 overlay decisions, numbered.
   var TRACE = [];
   var TRN = 0;
   var T0 = Date.now();
   function tr(ev, info) { TRN++; TRACE.push(TRN + ':' + (Date.now() - T0) + ' ' + ev + (info ? ' ' + info : '')); if (TRACE.length > 80) { TRACE.shift(); } }
   window._aocV210.trace = TRACE;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   function isEmberMetaKey(k) { return k === '__nextSuper' || k.indexOf('__ember') === 0; }
   function isEmpty(v) {
      if (v === null || typeof v !== 'object') { return false; }
      if (Object.prototype.toString.call(v) === '[object Array]') { return v.length === 0; }
      for (var k in v) { if (v.hasOwnProperty(k) && !isEmberMetaKey(k)) { return false; } }
      return true;
   }
   // Canonical form shared with nothing else: only ever compared against
   // another JS canonical of the same remoted data. Empty tables are skipped
   // (the remoting encoder omits them) and Ember metadata is ignored.
   function canonical(v) {
      if (v === undefined || v === null) { return 'null'; }
      if (typeof v !== 'object') { return JSON.stringify(v); }
      if (Object.prototype.toString.call(v) === '[object Array]') {
         var parts = [];
         for (var i = 0; i < v.length; i++) { parts.push(canonical(v[i])); }
         return '[' + parts.join(',') + ']';
      }
      var keys = [];
      for (var k in v) {
         if (!v.hasOwnProperty(k) || isEmberMetaKey(k)) { continue; }
         if (isEmpty(v[k])) { continue; }
         keys.push(k);
      }
      keys.sort();
      var out = [];
      for (var j = 0; j < keys.length; j++) { out.push(JSON.stringify(keys[j]) + ':' + canonical(v[keys[j]])); }
      return '{' + out.join(',') + '}';
   }
   function fnv1a(s) {
      var h = 2166136261;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h += (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24);
      }
      return ('00000000' + (h >>> 0).toString(16)).slice(-8);
   }
   function refDigest(tree) { return fnv1a(canonical(tree)); }
   // The store's own tree is digested as before; its text and fnv1a over one flat string are what the game's browser
   // does fastest (V-1465's first build fed the hash piece by piece: 1.36 s against 0.85 s in the game, its V8 calls
   // small functions slowly).
   function digestOf(tree) { return refDigest(tree); }
   function isArr(v) { return Object.prototype.toString.call(v) === '[object Array]'; }
   // V-1465: the root's tree projected onto the store tree's shape is turned into its canonical text directly,
   // without first building the projected copy (projectOnto allocated a second tree per alias, 0.2-0.4 s of the UI
   // thread between the world and the HUD on a large town). canonProj(shape, obj) === canonical(projectOnto(shape,
   // obj)) for every input; a '__proto__' key, which projectOnto's copy turns into a prototype, takes the reference.
   // Switch mods.aoc.v1465_fix.
   var SLOW = {};
   // isEmpty(projectOnto(shape, obj)) without building the projection
   function projEmpty(shape, obj) {
      if (shape === undefined || shape === null || typeof shape !== 'object') { return isEmpty(obj); }
      if (obj === undefined || obj === null || typeof obj !== 'object') { return isEmpty(obj); }
      if (isArr(shape)) { return !(isArr(obj) && obj.length > 0); }
      for (var k in shape) {
         if (shape.hasOwnProperty(k) && !isEmberMetaKey(k) && !isEmpty(shape[k])) { return false; }
      }
      return true;
   }
   // the same getProp reads as projectOnto (each key once; a level's keys before its children, where projectOnto goes
   // depth first)
   function canonProj(shape, obj) {
      if (shape === undefined || shape === null || typeof shape !== 'object') { return canonical(obj); }
      if (obj === undefined || obj === null || typeof obj !== 'object') { return canonical(obj); }
      if (isArr(shape)) {
         var n = isArr(obj) ? obj.length : 0, parts = [];
         for (var i = 0; i < n; i++) { parts.push(canonProj(shape[i], obj[i])); }
         return '[' + parts.join(',') + ']';
      }
      var keys = [], vals = [];
      for (var k in shape) {
         if (!shape.hasOwnProperty(k) || isEmberMetaKey(k)) { continue; }
         if (isEmpty(shape[k])) { continue; }
         if (k === '__proto__') { throw SLOW; }
         var val = getProp(obj, k);
         if (projEmpty(shape[k], val)) { continue; }
         keys.push(k);
         vals.push(val);
      }
      var order = [];
      for (var x = 0; x < keys.length; x++) { order.push(x); }
      order.sort(function (p, q) { return keys[p] < keys[q] ? -1 : (keys[p] > keys[q] ? 1 : 0); });
      var out = [];
      for (var j = 0; j < order.length; j++) { out.push(JSON.stringify(keys[order[j]]) + ':' + canonProj(shape[keys[order[j]]], vals[order[j]])); }
      return '{' + out.join(',') + '}';
   }
   function refProjectedDigest(shape, obj) { return refDigest(projectOnto(shape, obj)); }
   function projectedDigest(shape, obj) {
      if (!STATE.fastDigest) { return refProjectedDigest(shape, obj); }
      var text;
      try { text = canonProj(shape, obj); } catch (e) { if (e !== SLOW) { throw e; } C.slow_digests++; return refProjectedDigest(shape, obj); }
      C.fast_digests++;
      return fnv1a(text);
   }
   window._aocV210.digestOf = digestOf;
   window._aocV210.canonical = canonical;
   window._aocV210.refDigest = refDigest;
   window._aocV210.projectedDigest = projectedDigest;
   window._aocV210.refProjectedDigest = refProjectedDigest;
   // The root object projected onto the reply tree's shape: for every key the
   // server sent, the root's value at the same path (arrays element-wise, the
   // full root array so a length difference still shows). Keys only the UI
   // added to the root are dropped; a missing or different value stays visible.
   function projectOnto(shape, obj) {
      if (shape === undefined || shape === null || typeof shape !== 'object') { return obj; }
      if (obj === undefined || obj === null || typeof obj !== 'object') { return obj; }
      if (Object.prototype.toString.call(shape) === '[object Array]') {
         var arr = [];
         var n = Object.prototype.toString.call(obj) === '[object Array]' ? obj.length : 0;
         for (var i = 0; i < n; i++) { arr.push(projectOnto(shape[i], obj[i])); }
         return arr;
      }
      var out = {};
      for (var k in shape) {
         if (!shape.hasOwnProperty(k) || isEmberMetaKey(k)) { continue; }
         if (isEmpty(shape[k])) { continue; }
         out[k] = projectOnto(shape[k], getProp(obj, k));
      }
      return out;
   }

   function getProp(o, k) { return (typeof Ember !== 'undefined' && Ember.get) ? Ember.get(o, k) : o[k]; }
   function setProp(o, k, v) { if (typeof Ember !== 'undefined' && Ember.set) { Ember.set(o, k, v); } else { o[k] = v; } }
   function eachOwn(o, fn) { for (var k in o) { if (o.hasOwnProperty(k) && !isEmberMetaKey(k)) { fn(k, o[k]); } } }
   function count(o) { var n = 0; eachOwn(o, function () { n++; }); return n; }

   // Reconcile root and store: overlay cut-over aliases, collect the ACK set.
   // ready=false means some cut-over alias has no verified store copy yet.
   function reconcile() {
      var jc = window.App && App.jobController;
      var root = jc && jc._jobControllerData;
      var jobs = root && root.jobs;
      if (!jobs) { return { ready: true, acks: {} }; }
      if (!STATE.store || !STATE.store.jobs) {
         // No store yet. Before the server has answered at all (mode 'pending') a
         // bare alias is undecided: a non-crafter job or a tree the server already
         // cut over for this player (F5/re-entry). It is held until the authority
         // answers (G-817 point 1); afterwards only an alias the server reports as
         // cut over (acked) needs its tree from the store.
         var missingTree = [];
         eachOwn(jobs, function (alias, job) {
            if (getProp(job, 'recipe_list')) { return; }
            if (STATE.mode === 'pending') { missingTree.push(alias); C.held_bare++; }
            else if (STATE.mode === 'active' && STATE.acked[alias]) { missingTree.push(alias); }
         });
         return { ready: missingTree.length === 0, acks: {}, missing: missingTree };
      }
      var acks = {}, missing = [], injected = 0;
      eachOwn(jobs, function (alias, job) {
         var entry = STATE.store.jobs[alias];
         var rootTree = getProp(job, 'recipe_list');
         if (rootTree) {
            if (entry && entry.recipe_list && !(STATE.acked[alias] && STATE.acked[alias].generation === entry.generation)) {
               // The client object store is shared per uri, so the root tree carries every
               // UI addition (ACE show_team_workshop.js:904 writes workshop.equivalents into
               // it; batch69: even a private trace returned the mutated graph). Parity is
               // therefore the root PROJECTED onto the reply tree's shape: every key the
               // server sent must be present in the root with the same value; keys the UI
               // added are outside the server's data and ignored.
               var dR = projectedDigest(entry.recipe_list, rootTree), dS = digestOf(entry.recipe_list);
               if (dR === dS) { acks[alias] = { generation: entry.generation, digest: dS }; }
               else {
                  C.digest_mismatch++;
                  // Bounded diagnostic (once per alias@generation): where the two
                  // canonical forms first diverge. batch65: 0 ACKs with the
                  // reply-carried trees while the trace-carried trees matched.
                  var mk = alias + '@' + entry.generation;
                  if (!MISMATCH_LOGGED[mk]) {
                     MISMATCH_LOGGED[mk] = true;
                     try {
                        var cR = canonical(projectOnto(entry.recipe_list, rootTree)), cS = canonical(entry.recipe_list);
                        var i = 0, n = Math.min(cR.length, cS.length);
                        while (i < n && cR.charCodeAt(i) === cS.charCodeAt(i)) { i++; }
                        var lo = Math.max(0, i - 60);
                        // V-360 signature: the remoted root carries null exactly where the
                        // server sent a boolean (batch71 load leg: 11 aliases, equal lengths).
                        var hole = cR.substr(i, 4) === 'null' && (cS.substr(i, 4) === 'true' || cS.substr(i, 5) === 'false');
                        if (hole) { C.v360_holes++; }
                        jslog(TAG + ' mismatch ' + mk + (hole ? ' [V-360 boolean hole in the remoted root]' : '') + ' lenR=' + cR.length + ' lenS=' + cS.length + ' at=' + i +
                           ' R=<' + cR.substr(lo, 140) + '> S=<' + cS.substr(lo, 140) + '>');
                     } catch (e) { C.err++; }
                  }
               }
            }
            return;
         }
         if (!entry || !entry.recipe_list) {
            // Not a crafter tree: nothing to overlay. A cut-over alias the store
            // does not (yet) carry stays missing until the store catches up.
            if (STATE.acked[alias]) { missing.push(alias); }
            return;
         }
         var acked = STATE.acked[alias];
         // The overlaid tree is the UI's own object from then on and the UI writes into it (show_team_workshop.js:904
         // workshop.equivalents), so its digest drifts after the first overlay. The digest proves the generation's
         // tree ONCE; afterwards the verified object itself is the proof (identity), and a refetched copy of the same
         // generation is verified by digest again before it is pinned.
         if (acked && acked.generation === entry.generation && (acked.tree === entry.recipe_list || digestOf(entry.recipe_list) === acked.digest)) {
            acked.tree = entry.recipe_list;
            if (getProp(job, 'recipe_list') !== entry.recipe_list) { injected++; }
            setProp(job, 'recipe_list', entry.recipe_list);
            C.overlays++;
         } else {
            missing.push(alias);
         }
      });
      if (!DELIVERED_1465 && C.fast_digests > 0 && count(acks) > 0) {
         DELIVERED_1465 = true;
         jslog('[aoc] V1465 DELIVERED #1 root recipe trees digested without a projected copy (' + count(acks) + ' trees, ' + C.fast_digests + ' digests, ' + C.slow_digests + ' by the reference path)');
      }
      return { ready: missing.length === 0, acks: acks, missing: missing, injected: injected };
   }
   var DELIVERED_1465 = false;

   function sendAcks(acks) {
      if (count(acks) === 0) { return; }
      C.acks++;
      tr('ack', Object.keys(acks).map(function (a) { return a.replace(/^.*:/, '') + '@' + acks[a].generation; }).join('/'));
      var tok = STATE.token, ep = STATE.epoch;
      try {
         radiant.call('aoc:v210_ack', ep, tok, acks)
            .done(function (r) {
               // Generation-owned receipt: a reply that answers an older token (a refetch
               // happened meanwhile) or arrives after the token moved is not applied.
               if (STATE.token !== tok || (r && r.token !== undefined && r.token !== tok)) { C.stale_ack_replies++; return; }
               if (r && replyOk(r)) {
                  C.ack_ok++;
                  tr('ackr', Object.keys(acks).map(function (a) { return a.replace(/^.*:/, '') + '@' + acks[a].generation; }).join('/'));
                  eachOwn(acks, function (alias, e) {
                     // the acked generation's verified tree object (identity pin, see reconcile)
                     var ent = STATE.store && STATE.store.jobs && STATE.store.jobs[alias];
                     STATE.acked[alias] = { generation: e.generation, digest: e.digest,
                        tree: (ent && ent.generation === e.generation && digestOf(ent.recipe_list) === e.digest) ? ent.recipe_list : null };
                  });
                  // The server cuts over while it answers, so a job's bare field update can arrive BEFORE this
                  // reply and be held for lack of an ACK; the reply is what makes that root ready (G-1003).
                  if (STATE.pendingRoot && !STATE.fallbackSent) {
                     var res;
                     try { res = reconcile(); } catch (e) { C.err++; fallback('reconcile threw ' + e); return; }
                     if (res.ready) { C.ack_releases++; release(); sendAcks(res.acks); }
                  }
               } else {
                  C.ack_rejected++;
                  jslog(TAG + ' ACK rejected: ' + (r && r.reason));
               }
            })
            .fail(function () { C.ack_rejected++; });
      } catch (e) { C.err++; }
   }

   // Stock for the rest of the page. A root with a bare alias may be the
   // already-cut state, so it is held until the server confirms that every cut
   // tree is back in _sv (G-817 point 1); the root carrying those trees is the
   // release. An unconfirmed request (throw, fail, silence, bad reply,
   // outstanding restore debt) never releases a bare root as "restored stock":
   // it is retried, bounded by RECOVERY_MAX, after which the page is explicitly
   // unavailable for bare roots and the last fanned-out model stands (G-818
   // point 1). Roots that carry every tree pass through meanwhile.
   function fallback(reason) {
      if (STATE.fallbackSent) { return; }
      STATE.fallbackSent = true;
      STATE.mode = 'stock';
      C.fallback++;
      if (STATE.trace) { try { STATE.trace.destroy(); } catch (e) { C.err++; } STATE.trace = null; }
      jslog(TAG + ' FALLBACK -> stock (' + reason + ')');
      STATE.repubPending = true;   // bare roots arriving meanwhile are held
      requestRepublish(reason);
   }
   function clearRepubTimer() { if (STATE.repubTimer) { clearTimeout(STATE.repubTimer); STATE.repubTimer = null; } }
   function releaseHeld(why) {
      STATE.repubPending = false;
      STATE.awaitRoot = null;
      if (why) { jslog(TAG + ' root released (' + why + ')'); }
      release();
   }
   function requestRepublish(reason) {
      var attempt = STATE.repubAttempt++;
      var settled = false;
      // Confirmed: the reply's alias list is CUMULATIVE (every alias republished
      // for this player since the latch), so a retried or reordered reply still
      // binds the release to the whole set. Debt left -> not confirmed yet.
      function confirmed(r) {
         if (settled || STATE.repubDone) { return; }
         settled = true; clearRepubTimer();
         C.republished += r.republished;
         STATE.awaitAliases = String(r.aliases || '').split(',').filter(function (a) { return a.length > 0; });
         var debt = (typeof r.restore_debt === 'number') ? r.restore_debt : 0;
         if (debt > 0) { retryOrUnavailable('restore debt ' + debt + ' on the server', false); return; }
         STATE.repubDone = true;
         // Nothing was ever cut for this player: its bare aliases are non-crafters.
         if (STATE.awaitAliases.length === 0) { releaseHeld(null); return; }
         if (rootHasTrees(STATE.awaitAliases)) { releaseHeld('root already carries the republished trees'); return; }
         STATE.awaitRoot = releaseHeld;   // the root update carrying these trees is the release
      }
      function retryOrUnavailable(why, immediate) {
         if (STATE.repubDone) { return; }
         if (attempt < RECOVERY_MAX) {
            C.recovery_requests++;
            jslog(TAG + ' republish ' + why + '; retry ' + (attempt + 1) + '/' + RECOVERY_MAX + ' (bare root stays held)');
            if (immediate) { requestRepublish(reason); }
            else { STATE.repubTimer = setTimeout(function () { requestRepublish(reason); }, REPUB_MS); }
            return;
         }
         if (!STATE.unavailable) {
            STATE.unavailable = true;
            C.unavailable++;
            jslog(TAG + ' UNAVAILABLE: republication never confirmed (' + why + ') after ' + attempt + ' retries; bare roots stay held, the last fanned-out model stands');
         }
      }
      function unconfirmed(why, immediate) {
         if (settled) { return; }
         settled = true; clearRepubTimer();
         retryOrUnavailable(why, immediate);
      }
      STATE.repubTimer = setTimeout(function () { unconfirmed('timeout', true); }, REPUB_MS);
      var p;
      try { p = radiant.call('aoc:v210_stock', reason); } catch (e) { C.err++; unconfirmed('request threw', false); return; }
      p.done(function (r) {
         if (!r || !replyOk(r) || typeof r.republished !== 'number') { unconfirmed('unconfirmed reply', false); return; }
         confirmed(r);
      }).fail(function () { unconfirmed('endpoint failed', false); });
   }

   var origFanout = null;
   // A root alias without a tree: a non-crafter job, or a crafter the server
   // already cut over for this player; undecidable without the server.
   function hasBareAlias() {
      var jc = window.App && App.jobController;
      var jobs = jc && jc._jobControllerData && jc._jobControllerData.jobs;
      var bare = false;
      if (jobs) { eachOwn(jobs, function (alias, job) { if (!getProp(job, 'recipe_list')) { bare = true; } }); }
      return bare;
   }
   // True when the root carries a tree for every alias in the list (empty list:
   // any root with no bare crafter guess -> require no bare alias at all). An
   // alias no longer in the root (job removed) is not a bare one.
   function rootHasTrees(list) {
      var jc = window.App && App.jobController;
      var jobs = jc && jc._jobControllerData && jc._jobControllerData.jobs;
      if (!jobs) { return false; }
      if (!list || list.length === 0) { return !hasBareAlias(); }
      for (var i = 0; i < list.length; i++) {
         var job = jobs[list[i]];
         if (job && !getProp(job, 'recipe_list')) { return false; }
      }
      return true;
   }
   function release() {
      if (!STATE.pendingRoot) { return; }
      STATE.pendingRoot = false;
      if (STATE.timer) { clearTimeout(STATE.timer); STATE.timer = null; }
      C.released++;
      tr('rel');
      var jc = window.App && App.jobController;
      if (jc && origFanout) { try { origFanout.call(jc); } catch (e) { C.err++; } }
   }

   function lateFanout() {
      var jc = window.App && App.jobController;
      if (!jc || !origFanout) { return; }
      C.late_fanouts++;
      tr('late');
      try { origFanout.call(jc); } catch (e) { C.err++; }
   }

   function wrappedFanout() {
      C.root_updates++;
      if (STATE.mode === 'stock') {
         // A root held for the server's republication is released by this very
         // update (it carries the republished trees); this fanout is the release.
         if (STATE.awaitRoot) {
            if (!rootHasTrees(STATE.awaitAliases)) {
               // Not the republished root yet (an older bare update): keep holding.
               if (!STATE.pendingRoot) { STATE.pendingRoot = true; C.deferred++; tr('hold', 'stock'); }
               return undefined;
            }
            var go = STATE.awaitRoot;
            STATE.awaitRoot = null;
            STATE.pendingRoot = false;
            if (STATE.timer) { clearTimeout(STATE.timer); STATE.timer = null; }
            go('republished root arrived');
            return origFanout.apply(this, arguments);
         }
         // Republication requested but not yet confirmed (or never confirmable):
         // a bare root cannot fan out (it may be the already-cut state); a root
         // with every tree can, and it supersedes any held bare one.
         if (STATE.repubPending && hasBareAlias()) {
            if (!STATE.pendingRoot) { STATE.pendingRoot = true; C.deferred++; tr('hold', 'stock'); }
            return undefined;
         }
         STATE.pendingRoot = false;
         if (STATE.timer) { clearTimeout(STATE.timer); STATE.timer = null; }
         return origFanout.apply(this, arguments);
      }
      var res;
      // A throwing reconcile goes stock; the same update is then judged by the
      // stock branch above (a bare root is held, never fanned out on a throw).
      try { res = reconcile(); } catch (e) { C.err++; fallback('reconcile threw ' + e); return wrappedFanout.apply(this, arguments); }
      if (!res.ready) {
         if (!STATE.pendingRoot) {
            STATE.pendingRoot = true;
            C.deferred++;
            tr('hold', (res.missing || []).map(function (a) { return a.replace(/^.*:/, ''); }).join('/'));
            STATE.timer = setTimeout(function () {
               if (!STATE.pendingRoot) { return; }
               // fallback owns the release: it asks the server to republish and
               // lets the root go only on confirmation (or its own bound).
               fallback('store never verified the cut-over aliases: ' + (res.missing || []).join(','));
            }, DEFER_MS);
         }
         return undefined;
      }
      STATE.pendingRoot = false;
      if (STATE.timer) { clearTimeout(STATE.timer); STATE.timer = null; }
      tr('fan', 'inj=' + (res.injected || 0) + ' acks=' + Object.keys(res.acks).map(function (a) { return a.replace(/^.*:/, ''); }).join('/'));
      var r = origFanout.apply(this, arguments);
      sendAcks(res.acks);
      return r;
   }

   // Merge the traced generations with the reply's trees. A generation without
   // a matching tree (rebuild after the last reply) triggers ONE refetch per
   // distinct missing set; until it lands the alias simply is not ready.
   function mergeStore(data) {
      var src = (data && data.jobs) || {};
      var jobs = {}, missing = [];
      Object.keys(src).forEach(function (alias) {
         var e = src[alias] || {};
         var g = e.generation;
         var tree = e.recipe_list;   // legacy shape: trees inside the trace
         if (!tree && STATE.trees[alias] && STATE.trees[alias].generation === g) { tree = STATE.trees[alias].recipe_list; }
         if (!tree) { missing.push(alias + '@' + g); }
         jobs[alias] = { generation: g, recipe_list: tree };
      });
      return { epoch: data && data.epoch, jobs: jobs, missing: missing };
   }

   // V-360: booleans can reach the page empty; the numeric mirror is authoritative.
   function replyOk(r) { return r.ok === true || r.ok_n === 1; }
   // Trees arrive as one JSON string (immune to the boolean hole); the legacy
   // object form is still accepted. null = unparsable (caller goes stock).
   function parseTrees(r) {
      if (typeof r.trees_json === 'string') {
         try { var t = JSON.parse(r.trees_json); return (t && typeof t === 'object') ? t : {}; } catch (e) { C.err++; return null; }
      }
      return r.trees || {};
   }

   function refetch() {
      C.refetches++;
      var p;
      try { p = radiant.call('aoc:v210_store'); } catch (e) { C.err++; return; }
      p.done(function (r) {
         if (STATE.fallbackSent) { C.late_replies++; return; }   // a fallbacked page never reactivates
         if (!r || !replyOk(r)) { return; }
         var trees = parseTrees(r);
         if (trees === null) { fallback('trees_json unparsable on refetch'); return; }
         STATE.token = r.token;
         STATE.trees = trees;
         if (r.acked) { STATE.acked = r.acked; }
         onStore(STATE.lastTrace);
      }).fail(function () { C.err++; });
   }

   // Workshop views built before this page's overlay installed (a reloaded page builds them at load) kept a model
   // without recipe_list, and their trace does not set it again: give each its verified tree once (ACE's
   // _buildRecipeArray observes model.recipe_list, show_team_workshop.js:865-974).
   function catchUpWorkshops() {
      var wm = window.App && App.workshopManager && App.workshopManager.workshops;
      if (!wm || STATE.mode !== 'active') { return; }
      eachOwn(wm, function (key, view) {
         try {
            if (!view || view.isDestroyed || view.isDestroying || typeof view.get !== 'function') { return; }
            var model = view.get('model');
            if (!model || getProp(model, 'recipe_list')) { return; }
            var alias = getProp(model, 'alias');
            var entry = STATE.store && STATE.store.jobs && STATE.store.jobs[alias];
            var acked = STATE.acked[alias];
            if (entry && entry.recipe_list && acked && acked.generation === entry.generation) {
               setProp(model, 'recipe_list', entry.recipe_list);
               C.workshop_catchups++;
            }
         } catch (e) { C.err++; }
      });
   }

   function onStore(data) {      if (STATE.fallbackSent) { C.late_replies++; return; }   // late trace payload after the fallback
      C.store_payloads++;
      try {
         var prevJobs = (STATE.store && STATE.store.jobs) || {}, gens = [];
         eachOwn((data && data.jobs) || {}, function (a, e) { var p = prevJobs[a]; if (!p || p.generation !== (e && e.generation)) { gens.push(a.replace(/^.*:/, '') + '@' + (e && e.generation)); } });
         tr('store', gens.join('/'));
      } catch (eT) { C.err++; }
      STATE.lastTrace = data;
      var merged = mergeStore(data);
      STATE.store = merged;
      if (merged.missing.length) {
         var key = merged.missing.join(',');
         if (STATE.refetchKey !== key) { STATE.refetchKey = key; refetch(); }
      }
      if (STATE.pendingRoot) {
         var res;
         // fallback owns the held root: it is released only by a confirmed republication.
         try { res = reconcile(); } catch (e) { C.err++; fallback('reconcile threw ' + e); return; }
         if (res.ready) { release(); sendAcks(res.acks); }
         catchUpWorkshops();
         return;
      }
      try {
         var r2 = reconcile();
         // Trees put into a root that was already fanned out (a reloaded page's first root arrives before the overlay
         // installs): the consumers built their lists from the bare root and rebuild only on a fanout, so give them one.
         if (r2.injected > 0) { lateFanout(); }
         if (r2.ready) { sendAcks(r2.acks); }
      } catch (e2) { C.err++; }
      catchUpWorkshops();
   }

   function installWorkshopHook() {
      var V = window.App && App.StonehearthTeamCrafterView;
      if (!V || typeof V.reopen !== 'function' || typeof V.proto !== 'function') { return false; }
      var proto = V.proto();
      if (proto.uriProperty !== 'model' || !proto.components || !proto.components.recipe_list) { return false; }
      if (V._aocV210) { return true; }
      V._aocV210 = true;
      V.reopen({
         _setModel: function (model) {
            try {
               if (STATE.mode === 'active' && model && !getProp(model, 'recipe_list')) {
                  var alias = getProp(model, 'alias');
                  var entry = STATE.store && STATE.store.jobs && STATE.store.jobs[alias];
                  var acked = STATE.acked[alias];
                  if (entry && entry.recipe_list && acked && acked.generation === entry.generation) {
                     setProp(model, 'recipe_list', entry.recipe_list);
                     C.workshop_overlays++;
                  }
               }
            } catch (e) { C.err++; }
            return this._super.apply(this, arguments);
         }
      });
      return true;
   }

   // ACE's getter trace adds one observer per job with the fanout method current at its root update
   // (job_controller.js:158-160), and trace.js notifies the root only once (trace.js:157-168), so a later
   // change of one job -- the cut-over job without recipe_list -- reaches the page only through those
   // observers. Observers registered before this install hold the original method: point exactly those at
   // the wrapper (ACE's own remove/add on the next root then uses the wrapper too).
   function rebindObservers(jc) {
      var jobs = jc && jc._jobControllerData && jc._jobControllerData.jobs;
      if (!jobs || typeof jobs.removeObserver !== 'function' || typeof jobs.addObserver !== 'function') { return 0; }
      var n = 0;
      eachOwn(jobs, function (alias) {
         try { jobs.removeObserver(alias, jc, origFanout); jobs.addObserver(alias, jc, wrappedFanout); n++; } catch (e) { C.err++; }
      });
      C.rebound += n;
      return n;
   }

   function install() {
      var jc = window.App && App.jobController;
      var JC = window.StonehearthJobController;
      if (!jc || !JC || !JC.prototype || typeof JC.prototype.onJobControllerDataChanged !== 'function') { return false; }
      var src = String(JC.prototype.onJobControllerDataChanged);
      if (src.indexOf('_jobControllerData.jobs') < 0 || src.indexOf('_callbacks') < 0) {
         jslog(TAG + ' SKIPPED (unsupported shape, fail-open by design: job controller fanout body)');
         STATE.mode = 'stock';
         return true;
      }
      if (!installWorkshopHook()) { return false; }
      origFanout = JC.prototype.onJobControllerDataChanged;
      JC.prototype.onJobControllerDataChanged = wrappedFanout;
      rebindObservers(jc);
      radiant.call('aoc:v210_store')
         .done(function (r) {
            if (STATE.fallbackSent) {
               // The deferred root already went stock (silence past DEFER_MS): a late
               // store reply must not reactivate the fallbacked page generation.
               C.late_replies++;
               jslog(TAG + ' late store reply ignored (page already stock)');
               return;
            }
            if (!r || !replyOk(r)) {
               jslog(TAG + ' SKIPPED (server: ' + (r && r.reason) + ' -> stock)');
               fallback('store endpoint: ' + (r && r.reason));   // holds a bare root until the server republishes
               return;
            }
            var trees = parseTrees(r);
            if (trees === null) {
               jslog(TAG + ' SKIPPED (trees_json unparsable -> stock)');
               fallback('trees_json unparsable');
               return;
            }
            STATE.epoch = r.epoch; STATE.token = r.token; STATE.acked = r.acked || {};
            STATE.trees = trees;
            STATE.mode = 'active';
            try {
               STATE.trace = new RadiantTrace(r.store, {}).progress(onStore);
            } catch (e) { C.err++; fallback('store trace threw ' + e); return; }
            jslog(TAG + ' INSTALLED (epoch ' + r.epoch + ', token ' + r.token + '; overlay before fanout and workshop model; ACK after digest parity)');
         })
         .fail(function () { jslog(TAG + ' SKIPPED (store endpoint failed -> stock)'); fallback('store endpoint failed'); });
      return true;
   }

   $(document).ready(function () {
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 2000); return; }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
            .done(function (o) {
               var cfg = (o && o['mods.aoc']) || {};
               if (cfg.patches_enabled === false) { return; }
               if (cfg.v210_fix === false) { jslog(TAG + ' SKIPPED (kill switch mods.aoc.v210_fix=false)'); return; }
               STATE.fastDigest = cfg.v1465_fix !== false;
               var waited = 0;
               (function wait() {
                  var done = false;
                  try { done = install(); } catch (e) { jslog(TAG + ' installfel: ' + e); done = true; }
                  if (done) { return; }
                  waited += 1000;
                  if (waited <= 120000) { setTimeout(wait, 1000); } else { jslog(TAG + ' SKIPPED (job controller never appeared)'); }
               })();
            })
            .fail(function () {});
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c3a0ca6a */
