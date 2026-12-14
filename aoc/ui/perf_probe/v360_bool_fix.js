(window._aocUiEntries = window._aocUiEntries || []).push('v360_bool_fix');
// V-360 boolean read-back for traced Lua entity components (gate mods.aoc.v360_bool_fix,
// default on per C-720 / Codex G-1050; remoted, player-visible output). Client half of
// patches/v360_bool_fix.lua; client-local, ES5.
//
// Class: in a degraded session the native encoder writes every boolean as an empty value
// ('"k":,') for the whole session. v360_getevents_fix.js repairs the poll text so it parses
// and every hole becomes null. null is falsy: a command's `enabled` hole grays the unit-frame
// and roster buttons (ACE unit_frame.html:180,190; citizens.html:39-50) and makes doCommand
// return early (ACE stonehearth_client.js:158) -- move, undeploy, show_workshop and
// show_workshop_from_crafter alike; a `visible_to_all_players` hole hides commands of foreign
// entities (unit_frame.js:474,706); the component's `disabled` hole shows disabled ones (:176).
//
// Contract (G-739 class: a missing boolean is UNKNOWN; nothing is ever defaulted):
//  - Work starts only after v360_getevents_fix reported holes (window._aocV360GeState). A
//    healthy session costs one url compare and one state read per poll, nothing else.
//  - Hole paths come from the raw poll text (xhr.responseText); each must be null in the
//    object stock dispatched, or the object is left alone.
//  - Scope: radiant_call_progress generations of a traced Lua component whose entity is
//    traced too (the entity JSON's key K holds the component uri). The server reads
//    entity:get_component(K).__saved_variables, requires its id to equal the uri id and
//    answers only values that are booleans at the exact path, inside one json_full string.
//  - One request per object generation (tracer._progress identity), one request in flight.
//    A reply is applied only while that generation is still current: the generation is
//    rebuilt from its raw text with the holes filled (unknown ones stay null, as the repair
//    layer made them) and delivered through stock's radiant_call_progress handler
//    (object.js:150-169), so every trace of the uri updates as on a server push.
//  - RPC failure, timeout, bad reply, unknown object, id mismatch or a stale generation
//    change nothing. Server 'off' or 'mp' latches the page off.
(function () {
   'use strict';
   if (window._aocV360Bool) { return; }

   var TAG = '[aoc] PATCH v360_bool_fix';
   var NS = '.aocV360Bool';
   var POLL_URL = '/r/call/?fn=radiant:get_events';   // object.js:176, the only poll url
   var READ_FN = 'aoc:v360_bool_read';
   var GAME_URI = /^object:\/\/game\/(\d+)$/;
   var B = {
      maxText: 8388608, maxHolesBatch: 8192, maxDepth: 64, maxPath: 24, maxKey: 200,
      maxItems: 32, maxPathsItem: 128, maxPathsReq: 1024, maxQueue: 256, maxIndex: 20000,
      maxNeg: 20000, reqTimeoutMs: 15000, rebuildMs: 2000, gateTimeoutMs: 20000, diagMs: 60000
   };
   var C = {
      polls_degraded: 0, batches_repaired: 0, batches_skipped: 0, scanned: 0, scan_abort: 0,
      holes_seen: 0, objects: 0, superseded: 0, mismatch: 0, envelope_hole: 0, too_many: 0,
      queued: 0, queue_full: 0, requests: 0, replies: 0, rpc_fail: 0, timeouts: 0, late: 0,
      bad_reply: 0, unresolved: 0, stale: 0, unknown: 0, unknown_only: 0, restored_true: 0,
      restored_false: 0, redelivered: 0, redeliver_lost: 0, cell_redelivered: 0, rebuilds: 0,
      ambiguous: 0, err: 0
   };
   var SRV = {};   // server item status -> count
   // Server answers that cannot change for a uri (entity ids and datastore ids are never reused):
   // that uri is not asked again on this page.
   var STABLE = { no_entity: true, entity_mismatch: true, not_lua_component: true, no_datastore: true,
                  id_mismatch: true, bad_item: true };
   var S = {
      mode: 'pending', why: '', dead: false, attached: false, lastRepairs: 0,
      queue: {}, order: [], queueN: 0, inflight: null, reqSeq: 0, pumpTimer: null,
      index: {}, indexN: 0, neg: {}, negN: 0, epoch: 0, lastRebuild: -1e15, delivered: false,
      refused: {}, refusedN: 0,
      diag: false, diagTimer: null, diagLast: '', gateTimer: null, cellAllowed: false,
      cellClaimed: false, cellActive: false
   };
   var api = window._aocV360Bool = { counters: C, server: SRV, bounds: B };

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function nowMs() { return new Date().getTime(); }
   function hasOwn(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
   function isArray(v) { return Object.prototype.toString.call(v) === '[object Array]'; }
   function geState() {
      try {
         var f = window._aocV360GeState;
         return typeof f === 'function' ? f() : null;
      } catch (e) { return null; }
   }
   function tracerMap() {
      return (typeof radiant !== 'undefined' && radiant && radiant._tracerMap) || null;
   }
   function tracerOf(uri) {
      var m = tracerMap();
      return (m && hasOwn(m, uri)) ? m[uri] : null;
   }
   function live() { return !S.dead && (S.mode === 'on' || S.mode === 'server'); }

   // ---- raw-text hole scanner --------------------------------------------------------------
   // The grammar the repair layer accepts: valid JSON except object members whose value is
   // empty. Records each hole's full path, its insertion offset and the comma the repair
   // drops ('"k":,}'), plus the text span of every batch event's `data` envelope. Anything
   // else (array holes, depth, size) returns null and the batch is left alone.
   var SCAN_ABORT = { scanAbort: true };
   function isWs(c) { return c === 32 || c === 9 || c === 10 || c === 13; }
   function scanHoles(s) {
      var n = s.length, i = 0, depth = 0, path = [], holes = [], spans = {};
      function ws() { while (i < n && isWs(s.charCodeAt(i))) { i++; } }
      function str() {
         var j = i + 1;
         for (;;) {
            var q = s.indexOf('"', j);
            if (q < 0) { throw SCAN_ABORT; }
            var k = q - 1, bs = 0;
            while (k > i && s.charCodeAt(k) === 92) { bs++; k--; }
            if ((bs & 1) === 0) {
               var raw = s.substring(i + 1, q);
               i = q + 1;
               return raw;
            }
            j = q + 1;
         }
      }
      function hole() {
         if (holes.length >= B.maxHolesBatch) { throw SCAN_ABORT; }
         var drop = -1;
         if (s.charCodeAt(i) === 44) {
            var j = i + 1;
            while (j < n && isWs(s.charCodeAt(j))) { j++; }
            var cj = s.charCodeAt(j);
            if (cj === 125 || cj === 93) { drop = i; }
         }
         holes.push({ path: path.slice(), at: i, drop: drop });
      }
      function value() {
         ws();
         if (i >= n) { throw SCAN_ABORT; }
         var c = s.charCodeAt(i);
         if (c === 123) { obj(); return; }
         if (c === 91) { arr(); return; }
         if (c === 34) { str(); return; }
         var st = i;
         while (i < n) {
            c = s.charCodeAt(i);
            if (c === 44 || c === 125 || c === 93 || isWs(c)) { break; }
            i++;
         }
         if (i === st) { throw SCAN_ABORT; }
      }
      function obj() {
         if (++depth > B.maxDepth) { throw SCAN_ABORT; }
         i++;
         ws();
         if (s.charCodeAt(i) === 125) { i++; depth--; return; }
         for (;;) {
            ws();
            if (s.charCodeAt(i) !== 34) { throw SCAN_ABORT; }
            var raw = str();
            var key = raw;
            if (raw.indexOf('\\') >= 0) {
               try { key = JSON.parse('"' + raw + '"'); } catch (eK) { throw SCAN_ABORT; }
            }
            ws();
            if (s.charCodeAt(i) !== 58) { throw SCAN_ABORT; }
            i++;
            ws();
            path.push(key);
            var c = s.charCodeAt(i);
            if (c === 44 || c === 125) {
               hole();
            } else {
               var start = (path.length === 2 && typeof path[0] === 'number' && path[1] === 'data') ? i : -1;
               value();
               if (start >= 0) { spans[path[0]] = { s: start, e: i }; }
            }
            path.pop();
            ws();
            c = s.charCodeAt(i);
            if (c === 44) {
               i++;
               ws();
               if (s.charCodeAt(i) === 125) { i++; depth--; return; }   // the comma after a hole
               continue;
            }
            if (c === 125) { i++; depth--; return; }
            throw SCAN_ABORT;
         }
      }
      function arr() {
         if (++depth > B.maxDepth) { throw SCAN_ABORT; }
         i++;
         ws();
         if (s.charCodeAt(i) === 93) { i++; depth--; return; }
         var idx = 0;
         for (;;) {
            path.push(idx);
            value();
            path.pop();
            ws();
            var c = s.charCodeAt(i);
            if (c === 44) { i++; idx++; continue; }
            if (c === 93) { i++; depth--; return; }
            throw SCAN_ABORT;
         }
      }
      try {
         value();
         ws();
         if (i !== n) { throw SCAN_ABORT; }
      } catch (e) {
         if (e === SCAN_ABORT) { return null; }
         throw e;
      }
      return { holes: holes, spans: spans };
   }

   // Fills the holes of one span; `holes` are in text order with offsets relative to it.
   function rebuild(text, holes, lits) {
      var out = '', last = 0;
      for (var h = 0; h < holes.length; h++) {
         out += text.substring(last, holes[h].at) + lits[h];
         last = holes[h].drop >= 0 ? holes[h].drop + 1 : holes[h].at;
      }
      return out + text.substring(last);
   }

   // Own-property walk; `found` is false when any step is missing.
   function walk(root, path) {
      var node = root;
      for (var i = 0; i < path.length; i++) {
         if (node === null || typeof node !== 'object') { return { found: false }; }
         var k = path[i];
         if (typeof k === 'number' ? !(isArray(node) && k < node.length) : !hasOwn(node, k)) { return { found: false }; }
         node = node[k];
      }
      return { found: true, value: node };
   }

   // ---- entity anchors ---------------------------------------------------------------------
   // child component uri -> [{ p: entity uri, k: key }]. Built from entity JSON seen in polls
   // and, on a miss, from every traced entity (at most once per rebuildMs). Validated against
   // the live tracer data at use; the server re-checks everything. A miss is cached only for
   // the index epoch it was proven in (a new link or a rebuild starts a new epoch).
   function isEntityJson(o, uri) {
      return o !== null && typeof o === 'object' && typeof o.__self === 'string' &&
         (uri === undefined || o.__self === uri) && GAME_URI.test(o.__self) && typeof o.uri === 'string';
   }
   function addLink(child, parent, key) {
      var cur = hasOwn(S.index, child) ? S.index[child] : null;
      if (cur === null) {
         if (S.indexN >= B.maxIndex) { S.index = {}; S.indexN = 0; }
         S.index[child] = [{ p: parent, k: key }];
         S.indexN++;
      } else {
         for (var i = 0; i < cur.length; i++) { if (cur[i].p === parent && cur[i].k === key) { return; } }
         if (cur.length >= 4) { return; }
         cur.push({ p: parent, k: key });
      }
      S.epoch++;
   }
   function indexEntity(o) {
      for (var k in o) {
         if (!hasOwn(o, k) || k.charAt(0) === '_') { continue; }
         var v = o[k];
         if (typeof v === 'string' && v !== o.__self && GAME_URI.test(v)) { addLink(v, o.__self, k); }
      }
   }
   function indexBatch(batch) {
      for (var i = 0; i < batch.length; i++) {
         var ev = batch[i];
         if (ev && ev.type === 'radiant_call_progress' && ev.data && isEntityJson(ev.data.data)) { indexEntity(ev.data.data); }
      }
   }
   function rebuildIndex() {
      S.index = {};
      S.indexN = 0;
      S.neg = {};
      S.negN = 0;
      S.epoch++;
      S.lastRebuild = nowMs();
      C.rebuilds++;
      var map = tracerMap();
      if (!map) { return; }
      for (var uri in map) {
         if (!hasOwn(map, uri)) { continue; }
         var t = map[uri];
         if (t && isEntityJson(t._progress, uri)) { indexEntity(t._progress); }
      }
   }
   function resolveLinks(links, uri) {
      if (!links) { return undefined; }
      var ok = [];
      for (var i = 0; i < links.length; i++) {
         var t = tracerOf(links[i].p), p = t && t._progress;
         if (p && typeof p === 'object' && hasOwn(p, links[i].k) && p[links[i].k] === uri) { ok.push(links[i]); }
      }
      if (ok.length > 1) {
         // Prefer component-shaped keys ('mod:name'); two survivors are ambiguous.
         var named = [];
         for (var j = 0; j < ok.length; j++) { if (ok[j].k.indexOf(':') > 0) { named.push(ok[j]); } }
         if (named.length !== 1) { C.ambiguous++; return null; }
         ok = named;
      }
      if (ok.length === 0) { return undefined; }
      return { eid: +GAME_URI.exec(ok[0].p)[1], key: ok[0].k };
   }
   function findAnchor(uri) {
      if (hasOwn(S.neg, uri) && S.neg[uri] === S.epoch) { return null; }
      var a = resolveLinks(hasOwn(S.index, uri) ? S.index[uri] : null, uri);
      if (a !== undefined) { return a; }
      if (nowMs() - S.lastRebuild < B.rebuildMs) { return null; }   // retried later, not cached
      rebuildIndex();
      a = resolveLinks(hasOwn(S.index, uri) ? S.index[uri] : null, uri);
      if (a !== undefined) { return a; }
      if (S.negN >= B.maxNeg) { S.neg = {}; S.negN = 0; }
      if (!hasOwn(S.neg, uri)) { S.negN++; }
      S.neg[uri] = S.epoch;
      return null;
   }

   // ---- batch processing -------------------------------------------------------------------
   function candidate(ev) {
      var obj = ev.data.data;
      if (obj === null || typeof obj !== 'object') { return null; }
      var uri = obj.__self;
      var m = typeof uri === 'string' ? GAME_URI.exec(uri) : null;
      if (!m || hasOwn(S.refused, uri)) { return null; }
      var t = tracerOf(uri);
      if (!t || t._call_id !== ev.data.call_id || t._progress !== obj) { return null; }
      var anchor = findAnchor(uri);
      if (!anchor) { return null; }
      return { uri: uri, id: +m[1], tracer: t, anchor: anchor };
   }

   function processBatch(text, batch, synthetic) {
      var lastByCall = {}, cand = {}, nc = 0, i;
      for (i = 0; i < batch.length; i++) {
         var ev = batch[i];
         if (!ev || ev.type !== 'radiant_call_progress' || !ev.data || typeof ev.data !== 'object') { continue; }
         var id = ev.data.call_id;
         if (typeof id !== 'number') { continue; }
         if (hasOwn(lastByCall, id)) { C.superseded++; }
         lastByCall[id] = i;
      }
      for (var key in lastByCall) {
         if (!hasOwn(lastByCall, key)) { continue; }
         var c = candidate(batch[lastByCall[key]]);
         if (c) { cand[lastByCall[key]] = c; nc++; }
      }
      if (nc === 0) { C.batches_skipped++; return; }
      if (typeof text !== 'string' || text.length > B.maxText) { C.scan_abort++; return; }
      var scan = scanHoles(text);
      if (scan === null) { C.scan_abort++; return; }
      C.scanned++;
      var per = {};
      for (i = 0; i < scan.holes.length; i++) {
         var h = scan.holes[i], p = h.path;
         C.holes_seen++;
         if (p.length < 3 || typeof p[0] !== 'number' || p[1] !== 'data' || !hasOwn(cand, p[0])) { continue; }
         (per[p[0]] = per[p[0]] || []).push(h);
      }
      for (var e in per) {
         if (hasOwn(per, e)) { consider(batch[+e], cand[e], per[e], scan.spans[e], text, synthetic); }
      }
   }

   function consider(ev, cd, holes, span, text, synthetic) {
      C.objects++;
      if (!span) { C.err++; return; }
      if (holes.length > B.maxPathsItem) { C.too_many++; return; }
      var obj = ev.data.data, paths = [], hs = [];
      for (var i = 0; i < holes.length; i++) {
         var h = holes[i];
         if (h.path.length < 4 || h.path[2] !== 'data') { C.envelope_hole++; return; }
         var rel = h.path.slice(3);
         if (rel.length > B.maxPath) { C.too_many++; return; }
         for (var k = 0; k < rel.length; k++) {
            if (typeof rel[k] === 'string' && rel[k].length > B.maxKey) { C.too_many++; return; }
         }
         var w = walk(obj, rel);
         if (!w.found || w.value !== null || h.at < span.s || h.at >= span.e) { C.mismatch++; return; }
         paths.push(rel);
         hs.push({ at: h.at - span.s, drop: h.drop >= 0 ? h.drop - span.s : -1 });
      }
      enqueue({ uri: cd.uri, id: cd.id, e: cd.anchor.eid, c: cd.anchor.key, paths: paths, holes: hs,
                text: text.substring(span.s, span.e), callId: ev.data.call_id, target: obj,
                tracer: cd.tracer, synthetic: synthetic === true });
   }

   function enqueue(item) {
      if (hasOwn(S.queue, item.uri)) {
         C.superseded++;
         S.queue[item.uri] = item;   // the newest generation keeps the older one's place
         schedulePump();
         return;
      }
      if (S.queueN >= B.maxQueue) { C.queue_full++; return; }
      S.queue[item.uri] = item;
      S.order.push(item.uri);
      S.queueN++;
      C.queued++;
      schedulePump();
   }

   function schedulePump() {
      if (S.pumpTimer !== null || S.inflight !== null || !live()) { return; }
      S.pumpTimer = setTimeout(pump, 0);
   }

   function pump() {
      S.pumpTimer = null;
      if (S.inflight !== null || !live()) { return; }
      var items = [], wire = [], paths = 0;
      while (S.order.length && items.length < B.maxItems) {
         var uri = S.order[0], it = hasOwn(S.queue, uri) ? S.queue[uri] : null;
         if (!it) { S.order.shift(); continue; }
         if (items.length > 0 && paths + it.paths.length > B.maxPathsReq) { break; }
         S.order.shift();
         delete S.queue[uri];
         S.queueN--;
         items.push(it);
         paths += it.paths.length;
         wire.push({ u: it.uri, e: it.e, c: it.c, p: it.paths });
      }
      if (!items.length) { return; }
      var token = ++S.reqSeq;
      S.inflight = { token: token, items: items, timer: null };
      C.requests++;
      S.inflight.timer = setTimeout(function () { finish(token, null, 'timeout'); }, B.reqTimeoutMs);
      var d;
      try { d = radiant.call(READ_FN, wire); } catch (eC) { finish(token, null, 'throw'); return; }
      d.done(function (r) { finish(token, r, null); })
       .fail(function () { finish(token, null, 'rpc'); });
   }

   function parseReply(r) {
      if (!r || typeof r !== 'object' || typeof r.json !== 'string') { return null; }
      try {
         var o = JSON.parse(r.json);
         return (o && typeof o === 'object' && o.v === 1 && typeof o.s === 'string') ? o : null;
      } catch (e) { return null; }
   }

   function finish(token, r, failure) {
      var fl = S.inflight;
      if (fl === null || fl.token !== token) { C.late++; return; }
      S.inflight = null;
      if (fl.timer !== null) { clearTimeout(fl.timer); }
      var i, n = 0;
      for (i = 0; i < fl.items.length; i++) { n += fl.items[i].paths.length; }
      if (failure !== null) {
         if (failure === 'timeout') { C.timeouts++; } else { C.rpc_fail++; }
         C.unknown += n;
         schedulePump();
         return;
      }
      C.replies++;
      var o = parseReply(r);
      if (o === null) { C.bad_reply++; C.unknown += n; schedulePump(); return; }
      if (o.s === 'off' || o.s === 'mp') { latchOff('server answered ' + o.s + ' -- latched for this page'); return; }
      if (o.s !== 'ok' || !isArray(o.items)) { C.bad_reply++; C.unknown += n; schedulePump(); return; }
      if (o.diag === true && !S.diag) { S.diag = true; startDiag(); }
      var work = [];
      for (i = 0; i < fl.items.length; i++) {
         var it = fl.items[i], rep = o.items[i];
         if (!rep || typeof rep !== 'object' || rep.u !== it.uri || typeof rep.s !== 'string') {
            C.bad_reply++; C.unknown += it.paths.length; continue;
         }
         if (rep.s !== 'ok' || !isArray(rep.r) || rep.r.length !== it.paths.length) {
            C.unresolved++;
            C.unknown += it.paths.length;
            var key = String(rep.s).substring(0, 24);
            SRV[key] = (SRV[key] || 0) + 1;
            if (STABLE[rep.s] === true && !hasOwn(S.refused, it.uri)) {
               if (S.refusedN >= B.maxNeg) { S.refused = {}; S.refusedN = 0; }
               S.refused[it.uri] = rep.s;
               S.refusedN++;
            }
            continue;
         }
         work.push({ item: it, r: rep.r });
      }
      if (work.length) {
         // Outside the poll's dispatch loop: the reply arrives inside it.
         setTimeout(function () { for (var w = 0; w < work.length; w++) { apply(work[w].item, work[w].r); } }, 0);
      }
      schedulePump();
   }

   function apply(it, r) {
      if (!live()) { return; }
      var t = tracerOf(it.uri);
      if (t !== it.tracer || t._call_id !== it.callId || t._progress !== it.target) { C.stale++; return; }
      var lits = [], wants = [], nt = 0, nf = 0, nu = 0;
      for (var k = 0; k < it.paths.length; k++) {
         var v = r[k];
         if (v === true) { lits.push('true'); wants.push(true); nt++; }
         else if (v === false) { lits.push('false'); wants.push(false); nf++; }
         else { lits.push('null'); wants.push(null); nu++; }
      }
      C.unknown += nu;
      if (nt + nf === 0) { C.unknown_only++; return; }
      var env;
      try { env = JSON.parse(rebuild(it.text, it.holes, lits)); } catch (eP) { C.err++; return; }
      if (!env || env.call_id !== it.callId || !env.data || env.data.__self !== it.uri) { C.err++; return; }
      for (k = 0; k < it.paths.length; k++) {
         var w = walk(env.data, it.paths[k]);
         if (!w.found || w.value !== wants[k]) { C.err++; return; }
      }
      try { $(top).trigger('radiant_call_progress', env); } catch (eT) { C.err++; return; }
      if (t._progress !== env.data) { C.redeliver_lost++; return; }
      C.restored_true += nt;
      C.restored_false += nf;
      if (it.synthetic) { C.cell_redelivered++; return; }
      C.redelivered++;
      if (!S.delivered) {
         S.delivered = true;
         jslog(TAG + ' V360BOOL DELIVERED #1 component=' + it.c + ' restored=' + (nt + nf) + ' (true=' + nt +
            ' false=' + nf + ' unknown=' + nu + '): a boolean the encoder dropped was read back from the' +
            ' server datastore and the generation redelivered; shipped, it stays null');
      }
   }

   // ---- lifecycle --------------------------------------------------------------------------
   function onSuccess(e, xhr, settings, batch) {
      if (!live() || !settings || settings.url !== POLL_URL) { return; }
      var st = geState();
      if (!st || !(st.holes > 0)) { return; }   // healthy session: nothing at all
      C.polls_degraded++;
      var repaired = st.repairs > S.lastRepairs;
      S.lastRepairs = st.repairs;
      if (!isArray(batch)) { return; }
      try {
         indexBatch(batch);
         if (repaired) {
            C.batches_repaired++;
            processBatch(xhr && xhr.responseText, batch, false);
         }
      } catch (err) { C.err++; }
   }

   function detach() {
      S.attached = false;
      try { $(document).off('ajaxSuccess' + NS); } catch (e) {}
   }
   function clearWork() {
      S.queue = {};
      S.order = [];
      S.queueN = 0;
      if (S.inflight !== null && S.inflight.timer !== null) { clearTimeout(S.inflight.timer); }
      S.inflight = null;
      if (S.pumpTimer !== null) { clearTimeout(S.pumpTimer); S.pumpTimer = null; }
      if (S.diagTimer !== null) { clearInterval(S.diagTimer); S.diagTimer = null; }
   }
   function latchOff(why) {
      S.mode = 'off';
      S.why = why;
      detach();
      clearWork();
      // Called from a reply inside the poll's dispatch loop: the log call leaves that stack first.
      setTimeout(function () { jslog(TAG + ' SKIPPED (' + why + ')'); }, 0);
   }
   function onUnload() {
      S.dead = true;
      detach();
      clearWork();
   }
   function attach() {
      var st = geState();
      S.lastRepairs = st ? st.repairs : 0;
      $(document).on('ajaxSuccess' + NS, onSuccess);
      $(window).on('unload' + NS, onUnload);
      S.attached = true;
   }
   function summary() {
      return 'requests=' + C.requests + ' redelivered=' + C.redelivered + ' true=' + C.restored_true +
         ' false=' + C.restored_false + ' unknown=' + C.unknown + ' stale=' + C.stale + ' unresolved=' +
         C.unresolved + ' rpc_fail=' + C.rpc_fail + ' timeouts=' + C.timeouts + ' bad_reply=' + C.bad_reply;
   }
   function startDiag() {
      // Recurring rows only when the server's own read of mods.aoc.v360_bool_diag is true.
      if (S.diagTimer !== null) { return; }
      S.diagTimer = setInterval(function () {
         var s = summary();
         if (s !== S.diagLast) { S.diagLast = s; jslog(TAG + ' V360BOOL AGG ' + s); }
      }, B.diagMs);
   }

   function decide(mode, why) {
      if (S.mode !== 'pending') { return; }
      if (S.gateTimer !== null) { clearTimeout(S.gateTimer); S.gateTimer = null; }
      S.why = why;
      if (mode === 'off') { S.mode = 'off'; jslog(TAG + ' SKIPPED (' + why + ')'); return; }
      if (typeof window._aocV360GeState !== 'function') {
         S.mode = 'off';
         jslog(TAG + ' SKIPPED (v360_getevents_fix absent: holes never reach the page)');
         return;
      }
      S.mode = mode;
      attach();
      jslog(TAG + (mode === 'on' ? ' INSTALLED (' : ' ARMED-PENDING (') + why + '; passive until' +
         ' v360_getevents_fix reports holes; entity Lua components only; nothing defaulted)');
   }

   // Narrow keys: a 'mods.aoc' subtree reply would count as a second gate terminal for
   // v360_getevents_fix's self-bootstrap. A switch value lost to the hole itself is unknown,
   // never false, and an absent one is the server's default: in both cases the server's own read
   // decides at the first repair. Only an explicit false (or master off) skips here.
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(gate, 1000); return; }
      var got = {}, present = {}, pending = 3, failed = false;
      S.gateTimer = setTimeout(function () {
         S.gateTimer = null;
         decide('server', 'config unanswered after ' + B.gateTimeoutMs + ' ms; the server decides');
      }, B.gateTimeoutMs);
      function after() {
         if (--pending > 0) { return; }
         S.cellAllowed = (got.cell === true);
         if (got.master === false) { decide('off', 'patches disabled'); return; }
         if (got.own === false) { decide('off', 'kill switch mods.aoc.v360_bool_fix=false'); return; }
         if (got.own === true) { decide('on', 'mods.aoc.v360_bool_fix=true'); return; }
         if (failed) { decide('server', 'config read failed; the server decides'); return; }
         if (present.own && got.own === null) { decide('server', 'switch value arrived empty; the server decides'); return; }
         decide('server', 'default on: mods.aoc.v360_bool_fix not set; the server decides');
      }
      function read(key, slot) {
         var d;
         try { d = (window._aocConfig || radiant).call('radiant:get_config', key); } catch (e) { failed = true; after(); return; }
         d.done(function (o) {
            if (o && typeof o === 'object' && hasOwn(o, key)) { got[slot] = o[key]; present[slot] = true; }
         }).fail(function () { failed = true; }).always(after);
      }
      read('mods.aoc.patches_enabled', 'master');
      read('mods.aoc.v360_bool_fix', 'own');
      read('mods.aoc.v360_bool_cell', 'cell');
   }

   // ---- read-only surface; the mutating cell surface only behind mods.aoc.v360_bool_cell ------
   api.state = function () {
      return { mode: S.mode, why: S.why, attached: S.attached, dead: S.dead, queued: S.queueN,
               inflight: S.inflight !== null, indexN: S.indexN, delivered: S.delivered, diag: S.diag };
   };
   api.scanHoles = scanHoles;
   api.rebuild = rebuild;
   api.claimCell = function (token) {
      if (!S.cellAllowed || S.cellClaimed || token !== 'v360_bool_cell' || !live()) { return null; }
      S.cellClaimed = true;
      return {
         // SYNTHETIC carrier: raw poll text with holes, repaired and dispatched exactly as
         // object.js:184-186 does, then read back. Never emits the DELIVERED receipt.
         inject: function (rawText) {
            var rep = (typeof window._aocV360GeRepair === 'function') ? window._aocV360GeRepair(rawText) : null;
            if (!rep || !rep.changed) { return { ok: false, why: 'no holes' }; }
            var batch = JSON.parse(rep.text);
            S.cellActive = true;
            for (var i = 0; i < batch.length; i++) { $(top).trigger(batch[i].type, batch[i].data); }
            indexBatch(batch);
            processBatch(rawText, batch, true);
            return { ok: true, holes: rep.repairs };
         },
         state: api.state,
         counters: C
      };
   };

   $(document).ready(function () { gate(); });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e57078c5 */
