(window._aocUiEntries = window._aocUiEntries || []).push('aoc_diag');
// AOC voluntary diagnostics, UI half (kill switch mods.aoc.diag; client half lib/diag.lua keeps the answer, the install id and
// the undelivered queue; receiver server/aoc-diag-cloudflare). Alviun 2026-11-12, research Codex G-1303.
//
// The title screen asks once per installation, after AOC's other title notices: Yes, No, or Show a report (the real
// first report, built from this game). Closing the question counts as no answer given and it is not asked again. The
// answer is also the on/off row in AOC's settings (mods.aoc.diag_share, data/modded_settings/modded_settings.json),
// which can turn it on or off at any time. Nothing is collected or sent before Yes, and nothing while the answer is
// anything else: an answer other than Yes ends collection at the click, before the client half has stored it, and
// drops what was collected; a later Yes starts again from nothing (the consent generation, live).
//
// After Yes: one start report per client VM (game, AOC and ACE versions, x86/x64, 64-bit Windows, enabled mods by
// namespace and Workshop id, AOC patch states (V-1267: with where they were read, the whole reason of a skipped fix,
// the receipt keys of the fixes that did their work so far, the path display setting and, in a world, whether the save
// is open to other players), whether the previous run ended without a normal exit (and then the
// page's last once-a-minute note of what the game was doing and the Lua memory), the game's
// language, CPU threads and the processor's script speed score (a few milliseconds of fixed Lua work timed once per
// session, aoc:diag_cpu), graphics card, driver and graphics settings, AOC's own settings rows, and in a loaded world
// its size, the player's citizens, its human players, single- or multiplayer, game days played and the save's load
// time, aoc:diag_world), two speed reports per session in a world (frames per second and how close the simulation
// keeps to the chosen speed) and, while the
// game runs, grouped script errors from the game's own error browsers (client, server) and uncaught page errors:
// message and stack with file and line inside the mod; folders are cut to the mod-relative part or replaced, and the
// town's and citizens' names (aoc:diag_names) become <name>, and so does the name in every entity print the game
// writes as "(<id> <name>)", whoever the entity is (V-1268); an error text leaves only behind a name list fetched
// for that report, and waits when the lookup fails. A report that cannot be delivered (offline, timeout,
// busy, the receiver's daily budget) is kept by the client half and sent at a later start; a report the receiver
// refuses (400/413) is dropped. Reports go over a WebSocket (the only way out of the game's page), at most one round
// of error reports per two minutes, split to stay under the receiver's size limit. On by default (Alviun 2026-11-12;
// kill switch mods.aoc.diag=false). Harness sessions (cells_boot's drive_rpc / telemetry_enabled) never ask and never
// send unless mods.aoc.diag_test=true, which also allows mods.aoc.diag_endpoint. The developer's machine
// (saved_objects/aoc/diag/developer.json) never asks and never sends, except a test session to a local receiver.
// ES5 for Chromium 55.
$(document).ready(function () {
   'use strict';
   var TAG = '[aoc] PATCH aoc_diag';
   var ENDPOINT = 'wss://aoc-diag.alviun123.workers.dev/ws';
   var PROTO = 1;
   var TIMEOUT_MS = 15000;
   var IDLE_MS = 5000;
   var REPORT_MAX = 40000;
   // the only address a developer machine may send to, in a test session (aoc/lib/diag.lua dev_n)
   var LOCAL_RX = /^wss?:\/\/(127\.0\.0\.1|localhost)(:\d+)?\//;
   var FLUSH_DELAY_MS = 60000;
   var FLUSH_GAP_MS = 120000;
   var MAX_GROUPS = 40;
   var MAX_MSG = 300;
   var MAX_FRAME = 160;
   var MAX_FRAMES = 12;
   var ASK_DELAY_MS = 3000;
   var ASK_WAIT_MS = 120000;
   var t0 = Date.now();
   var phase = '';
   var st = null;
   var sessionId = randomId();
   var versions = { aoc: '', ace: '' };
   var groups = {}, groupCount = 0, groupSeq = 0;
   var flushTimer = null, lastFlush = 0;
   var asking = false;
   var traces = [];
   // The consent generation: 0 while the answer is anything but Yes, a new number for every Yes that took effect
   // (start). Collectors, timers and callbacks keep the number they began under and do nothing under another, and a
   // report keeps it up to the socket. gap: the game has been without a Yes since it was started, so what its error
   // browsers already hold may be from then; a collector started after that begins behind it (traceBrowser). It is
   // kept in sessionStorage because the browsers can outlive a page (a new game keeps the title screen's server) and
   // sessionStorage outlives the pages too (LOAD_KEY below).
   var live = 0, gens = 0, gap = false;
   // What the game is doing, noted once a minute while sharing is on (ctxTick) and kept in the crash guard's session
   // record: when a run ends without Exit, the next start reports the last note. stallMax: the longest this page went
   // without running its one-second timer since the last note; lastErr: the newest script error's signature.
   var CTX_MS = 60000;
   var ctxTimer = null, stallTimer = null, stallLast = 0, stallMax = 0, lastErr = null;
   var GAP_KEY = 'aoc_diag_gap';
   function markGap() {
      gap = true;
      try { window.sessionStorage.setItem(GAP_KEY, '1'); } catch (e) { }
   }
   function hadGap() {
      try { return window.sessionStorage.getItem(GAP_KEY) === '1'; } catch (e) { return false; }
   }
   var C = { asked: 0, chosen: '', sent: 0, failed: 0, rejected: 0, queued: 0, resent: 0, groups: 0, entries: 0, faults: 0,
             paused: 0, parts: 0, names: 0, toggled: 0, perfSent: 0, perfFailed: 0, forgets: 0, held: 0, ctx: 0, echoes: 0,
             crash_asked: 0, crash_answered: 0 };
   // note: another AOC module's record of a defect it found (V-1625's registration stack), taken in like an error and
   // only with a Yes in force (addEntry refuses otherwise)
   var api = window._aocDiag = { counters: C, ask: function () { ask(true); }, state: function () { return st; },
                                 note: function (side, e) { addEntry(side, e); } };

   function jslog(msg) {
      try { console.log(msg); } catch (e) { }
      try { radiant.call('radiant:browser_log', msg); } catch (e2) { }
   }
   function tr(key, data) {
      try { return i18n.t('aoc:diag.' + key, data || {}); } catch (e) { return key; }
   }
   function secs() { return Math.floor((Date.now() - t0) / 1000); }

   // 16 random bytes as base64url (22 characters)
   function randomId() {
      var a = new Uint8Array(16);
      window.crypto.getRandomValues(a);
      var s = '';
      for (var i = 0; i < a.length; i++) { s += String.fromCharCode(a[i]); }
      return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
   }

   // FNV-1a 32 as 8 hex digits
   function fnv(s) {
      var h = 0x811c9dc5;
      for (var i = 0; i < s.length; i++) {
         h ^= s.charCodeAt(i);
         h = (h + (h << 1) + (h << 4) + (h << 7) + (h << 8) + (h << 24)) >>> 0;
      }
      var x = h.toString(16);
      while (x.length < 8) { x = '0' + x; }
      return x;
   }

   // A local path (drive, UNC or a Unix home; folders may hold spaces, the last part may not) keeps only its part
   // inside the game's mod tree (after the last /mods/, or from a lower-case mod root); anything else becomes <path>.
   var PATH_RX = /(?:[A-Za-z]:[\\\/]|\\\\|\/(?:Users|home)\/)(?:[^\\\/\n\x22\x27<>|:*?]*[\\\/])*[^\s\\\/\x22\x27<>|:*?]*/g;
   function relPath(m) {
      var norm = m.replace(/\\/g, '/');
      var i = norm.toLowerCase().lastIndexOf('/mods/');
      if (i >= 0) { return norm.slice(i + 6); }
      var r = /\/((?:stonehearth_ace|stonehearth|aoc|radiant)\/.*)$/.exec(norm);
      return r ? r[1] : '<path>';
   }
   function tidy(s) {
      s = String(s === undefined || s === null ? '' : s).replace(/https?:\/\/radiant\//g, '');
      return s.replace(PATH_RX, relPath);
   }
   function clean(s, max) {
      s = tidy(s);
      return s.length > max ? s.slice(0, max) : s;
   }
   // V-1268. The game prints an entity as "(<id> <name>)": the name is the entity's uri when nobody named it, and
   // otherwise the name the player or the game gave it. An error can print any entity (an enemy, a trader, a pet, a
   // citizen), so the name part of every such print is cut, whoever it belongs to; a uri stays. A print the game cut
   // short at the end of a text ("(12 Tessa Rai") is cut the same way. Done before a text is cut to length, so no
   // print is halved here with its name left in.
   var ENTITY_RX = new RegExp('\\((\\d+) (\\([^()]*\\)|[^()]+)\\)', 'g');
   var ENTITY_TAIL_RX = new RegExp('\\((\\d+) (\\(?[^()]*)$');
   var ENTITY_URI_RX = new RegExp('^\\(?(?:[a-z0-9_]+:[A-Za-z0-9_:.\\/-]+|\\/[A-Za-z0-9_.\\/-]+)\\)?$');
   var ENTITY_URI_HEAD_RX = new RegExp('^\\(?(?:[a-z0-9_]+:[A-Za-z0-9_:.\\/-]*|\\/[A-Za-z0-9_.\\/-]*)$');
   function cutEntities(s) {
      s = s.replace(ENTITY_RX, function (all, id, text) { return ENTITY_URI_RX.test(text) ? all : '(' + id + ' <name>)'; });
      return s.replace(ENTITY_TAIL_RX, function (all, id, text) { return ENTITY_URI_HEAD_RX.test(text) ? all : '(' + id + ' <name>'; });
   }
   // an error text or stack frame: paths, then entity names, then the length
   function cleanErr(s, max) {
      s = cutEntities(tidy(s));
      return s.length > max ? s.slice(0, max) : s;
   }

   function call(name, args, cb, waitMs) {
      var done = false;
      function finish(v) { if (!done) { done = true; cb(v); } }
      try {
         radiant.call.apply(radiant, [name].concat(args || [])).done(finish).fail(function () { finish(null); });
      } catch (e) { finish(null); }
      setTimeout(function () { finish(null); }, waitMs || 10000);
   }
   function getJson(url, cb) {
      var done = false;
      function finish(v) { if (!done) { done = true; cb(v); } }
      try {
         $.ajax({ url: url, dataType: 'json', timeout: 8000 }).done(finish).fail(function () { finish(null); });
      } catch (e) { finish(null); }
   }

   function arch(a) {
      a = String(a || '').toLowerCase();
      if (a.indexOf('64') >= 0) { return 'x64'; }
      if (a.indexOf('86') >= 0 || a.indexOf('32') >= 0) { return 'x86'; }
      return '';
   }
   function os64() {
      var ua = (typeof navigator !== 'undefined' && navigator.userAgent) || '';
      if (/wow64|win64|x64/i.test(ua)) { return 1; }
      if (/Windows NT/i.test(ua)) { return 0; }
      return -1;
   }
   function ver(v) { return clean(v, 40).replace(/[^A-Za-z0-9._+ -]/g, ''); }

   // mods.aoc fix states from the client and, in a game, the server: installed and skipped counts, skipped keys with
   // a short reason
   // V-1267: also the UI fixes' own rows (fix_status_tap.js), where the status was read (a title-screen status holds
   // no server rows), each reason without AOC's own file positions and up to SKIP_KEY_MAX characters (96 cut the name
   // of the mod whose code a guard had met), and `delivered`: the keys of the receipt rows written so far, each by a
   // fix the first time it does its work
   var SKIP_KEY_MAX = 200;
   var SKIP_ROOM = 16000;
   function shortWhy(r) {
      return String(r || '').replace(/aoc\/patches\/[\w.\-]+\.lua:\d+:\s*/g, '').replace(/\berr=\s*/, '')
         .replace(/[^A-Za-z0-9_:.()=, -]/g, ' ').replace(/\s+/g, ' ').replace(/^\s+|\s+$/g, '');
   }
   function fixStatus(cb) {
      var rows = {}, got = {}, left = phase === 'world' ? 2 : 1;
      function receipts(text) {
         String(text || '').split(',').forEach(function (k) { if (/^[A-Za-z0-9_]{1,24}$/.test(k)) { got[k] = 1; } });
      }
      function take(r) {
         if (r && r.rows) { for (var k in r.rows) { if (r.rows.hasOwnProperty(k)) { rows[k] = r.rows[k]; } } }
         if (r && typeof r.delivered === 'string') { receipts(r.delivered); }
         if (--left === 0) {
            var js = window.AOCFixStatusJs;
            if (js && js.on) {
               for (var jk in js.rows) { if (js.rows.hasOwnProperty(jk) && !rows.hasOwnProperty(jk)) { rows[jk] = js.rows[jk]; } }
               receipts(Object.keys(js.receipts || {}).join(','));
            }
            var out = { installed: 0, skipped: 0, skipped_keys: [], phase: phase === 'world' ? 'world' : 'menu',
                        delivered: Object.keys(got).sort().slice(0, 300) };
            var room = SKIP_ROOM;
            Object.keys(rows).sort().forEach(function (k) {
               var row = rows[k] || {};
               if (row.s === 'I') { out.installed++; }
               else if (row.s === 'S') {
                  out.skipped++;
                  var why = shortWhy(row.r);
                  var key = (k + (why ? ':' + why : '')).replace(/[^A-Za-z0-9_:.()=, -]/g, '');
                  key = key.slice(0, SKIP_KEY_MAX);
                  // the keys together stay within SKIP_ROOM characters, so the report stays under the receiver's limit
                  if (out.skipped_keys.length < 400 && room >= key.length) { out.skipped_keys.push(key); room -= key.length + 3; }
               }
            });
            cb(out);
         }
      }
      call('aoc:get_fix_status_client', [], take);
      if (phase === 'world') { call('aoc:get_fix_status', [], take); }
   }

   // the server half's raw answer (aoc:diag_world), in a loaded world only
   function serverWorld(cb) {
      if (phase !== 'world') { cb(null); return; }
      call('aoc:diag_world', [], function (o) { cb(o && o.ok_n === 1 ? o : null); });
   }
   function num(v, hi) { v = Math.floor(Number(v) || 0); return v < 0 ? -1 : Math.min(v, hi); }
   // the world as numbers: size in blocks, the player's citizens, the world's human players, multiplayer 1/0
   // (-1 unknown) and game days played
   function worldOf(o) {
      if (!o) { return null; }
      return { w: num(o.w, 1000000), d: num(o.d, 1000000), citizens: num(o.citizens, 1000000), players: num(o.players, 256),
               mp: o.mp === 1 ? 1 : o.mp === 0 ? 0 : -1, days: num(o.days, 10000000),
               // host of the session or a guest, and the human players connected at that moment (-1 = unknown)
               host: o.host === 1 ? 1 : o.host === 0 ? 0 : -1, conn: o.conn === undefined ? -1 : num(o.conn, 256) };
   }
   // megabytes: this page's script memory, and a Lua VM's from its kilobytes (-1 = unknown)
   function heapMb() {
      try { var m = window.performance && window.performance.memory; return m && m.usedJSHeapSize > 0 ? Math.round(m.usedJSHeapSize / 1048576) : -1; } catch (e) { return -1; }
   }
   function mb(kb) { return kb > 0 ? Math.round(kb / 1024) : -1; }
   // The note, as numbers under fixed short names: t seconds since the page started, p 1 in a world / 0 in a menu,
   // sp game speed, c citizens, pl human players, mp, h host, cn connected, ls the server's Lua memory and js this
   // page's memory in MB, st the longest stall in ms, e the newest error's signature and ea its age in seconds. In a
   // world also what was on the screen (readView): gm, v, sl; f 1 while the town is in a fight (the autosave's own
   // question, -1 unknown); and the share of this visit in percent spent in build mode (bt), with the walls or the
   // ground cut away (vt) and in a fight (ft), so that a crash in build mode can be held against the time spent there.
   var MODES = { normal: 0, build: 1, place: 2, zones: 3, mining: 4 }, VISIONS = { normal: 0, xray: 1, rpg: 2 };
   var VIEW_NOTE_MS = 5000;
   var view = null, seen = null, viewDirty = false, noteAt = 0, lastWorld = null, lastFight = -1;
   function code(map, k, other) { return !k ? 0 : map.hasOwnProperty(k) ? map[k] : other; }
   // gm the game's mode (0 normal, 1 build, 2 placing, 3 zones, 4 mining, 5 another), v the building vision (0 normal,
   // 1 see-through, 2 cut walls, 3 another), sl the ground (0 whole, 1 sliced, 2 underground view); -1 = unknown. Read
   // from the game's own page, no call.
   function readView() {
      var o = { gm: -1, v: -1, sl: -1 };
      try { o.gm = code(MODES, App.getGameMode(), 5); } catch (e) { }
      try { o.v = code(VISIONS, App.getVisionMode(), 3); } catch (e) { }
      try {
         var w = App.gameView.getView(App.StonehearthTerrainVisionWidget);
         if (w) { o.sl = w.get('clip_enabled') ? 1 : w.get('xray_mode') ? 2 : 0; }
      } catch (e) { }
      return o;
   }
   // once a second in a world; a change is noted at once, at most every five seconds
   function viewTick() {
      if (phase !== 'world' || !seen) { return; }
      var w = readView();
      seen.n++;
      if (w.gm === 1) { seen.b++; }
      if (w.v > 0 || w.sl > 0) { seen.w++; }
      if (view && (view.gm !== w.gm || view.v !== w.v || view.sl !== w.sl)) { viewDirty = true; }
      view = w;
      if (viewDirty && Date.now() - noteAt >= VIEW_NOTE_MS) { putNote(lastWorld, true); }
   }
   function share(a, n) { return n > 0 ? Math.round(100 * a / n) : 0; }
   function ctxNote(o, soon) {
      var c = { t: secs(), p: phase === 'world' ? 1 : 0, js: heapMb(), st: Math.round(stallMax) };
      if (o) {
         c.sp = num(o.speed, 99); c.c = num(o.citizens, 1000000); c.pl = num(o.players, 256); c.mp = o.mp === 1 ? 1 : o.mp === 0 ? 0 : -1;
         c.h = o.host === 1 ? 1 : o.host === 0 ? 0 : -1; c.cn = o.conn === undefined ? -1 : num(o.conn, 256); c.ls = mb(o.lua_s_kb);
      }
      if (phase === 'world') {
         var w = view || readView();
         c.gm = w.gm; c.v = w.v; c.sl = w.sl; c.f = lastFight;
         if (seen) { c.bt = share(seen.b, seen.n); c.vt = share(seen.w, seen.n); c.ft = share(seen.f, seen.fn); }
      }
      if (lastErr) { c.e = lastErr.sig; c.ea = Math.floor((Date.now() - lastErr.at) / 1000); }
      // a note between the minutes leaves the minute's longest stall to the minute's own note
      if (!soon) { stallMax = 0; }
      return JSON.stringify(c);
   }
   function putNote(o, soon) {
      if (!live || !st || st.choice !== 'yes' || blocked()) { return; }
      viewDirty = false; noteAt = Date.now();
      try { radiant.call('aoc:crashguard_ack', 'session', 'ctx', ctxNote(o, soon)); C.ctx++; } catch (e) { C.faults++; }
   }
   function fightNow(cb) {
      if (phase !== 'world') { cb(-1); return; }
      call('aoc:autosave_clock', [], function (r) { cb(r && r.ok_n === 1 && typeof r.fight_n === 'number' ? (r.fight_n === 1 ? 1 : 0) : -1); });
   }
   function ctxTick() {
      var g = live;
      if (!g || !st || st.choice !== 'yes' || blocked()) { return; }
      serverWorld(function (o) {
         fightNow(function (f) {
            if (g !== live) { return; }
            lastWorld = o; lastFight = f;
            if (seen && f >= 0) { seen.fn++; seen.f += f; }
            putNote(o, false);
         });
      });
   }
   function stopCtx() {
      clearInterval(ctxTimer); clearInterval(stallTimer);
      ctxTimer = stallTimer = null; lastErr = null; seen = view = lastWorld = null; lastFight = -1;
   }
   function startCtx() {
      stopCtx();
      stallLast = Date.now(); stallMax = 0; viewDirty = false;
      seen = { n: 0, b: 0, w: 0, f: 0, fn: 0 };
      stallTimer = setInterval(function () { var n = Date.now(), over = n - stallLast - 1000; stallLast = n; if (over > stallMax) { stallMax = over; } viewTick(); }, 1000);
      ctxTimer = setInterval(ctxTick, CTX_MS);
      ctxTick();
   }
   // the run before's last note back as numbers under the fixed names and the signature as hex; anything else is dropped
   var CTX_KEYS = ['t', 'p', 'sp', 'c', 'pl', 'mp', 'h', 'cn', 'ls', 'js', 'st', 'ea', 'gm', 'v', 'sl', 'f', 'bt', 'vt', 'ft'];
   function prevCtx(text) {
      var o = null;
      try { o = JSON.parse(String(text || '')); } catch (e) { o = null; }
      if (!o || typeof o !== 'object') { return null; }
      var out = {}, n = 0;
      CTX_KEYS.forEach(function (k) { if (typeof o[k] === 'number' && isFinite(o[k])) { out[k] = Math.max(-1, Math.min(Math.floor(o[k]), 100000000)); n++; } });
      if (typeof o.e === 'string' && /^[0-9a-f]{1,16}$/.test(o.e)) { out.e = o.e; n++; }
      return n ? out : null;
   }
   function worldFacts(cb) { serverWorld(function (o) { cb(worldOf(o)); }); }

   // The save's load time: seconds from the load being asked for (radiant:client:load_game: the load window, the
   // title screen) to this page showing the world, by the page's wall clock. The game loads a new page for every load
   // and for the title screen, and sessionStorage outlives them (measured 2026-11-13, tools/cells/diagmeas.ps1), so
   // the asking page leaves the time there and the world's page takes it once; a title page drops a leftover. A new
   // game is not a load and has none. The server's clock is no measure: its realtime is the save's own play time,
   // restored by the load (0.96.8 reported 46-59 minutes from it).
   var LOAD_KEY = 'aoc_diag_load_at';
   var LOAD_MAX_S = 900;
   var loadS = -1;
   // G-1495: what the game is doing, noted in the crash guard's record at each change the page sees (its own start, a
   // load, a save the player asks for, a return to the menu); no polling and no names. The autosave is the server's
   // and is not seen here.
   var activityNow = '';
   function setActivity(a) {
      if (a === activityNow) { return; }
      activityNow = a;
      try { (real0 || radiant.call).call(radiant, 'aoc:crashguard_ack', 'session', 'activity', a); C.activity = (C.activity || 0) + 1; } catch (e) { C.faults++; }
   }
   var real0 = null;
   function hookLoad() {
      var real = radiant.call;
      if (typeof real !== 'function' || real._aocDiagLoad) { return; }
      real0 = real;
      var hook = function () {
         var name = String(arguments[0]);
         if (name.indexOf('radiant:client:load_game') === 0) {
            try { window.sessionStorage.setItem(LOAD_KEY, String(Date.now())); } catch (e) { }
            setActivity('loading');
         } else if (name.indexOf('radiant:client:return_to_main_menu') === 0) {
            setActivity('return_menu');
         } else if (name.indexOf('radiant:client:save_game') === 0) {
            setActivity('saving');
            var d = real.apply(this, arguments);
            try { if (d && typeof d.always === 'function') { d.always(function () { setActivity(phase === 'world' ? 'world' : 'menu'); }); } } catch (e) { C.faults++; }
            return d;
         }
         return real.apply(this, arguments);
      };
      hook._aocDiagLoad = true;
      radiant.call = hook;
   }
   function takeLoad() {
      var at = 0;
      try { at = Number(window.sessionStorage.getItem(LOAD_KEY)) || 0; window.sessionStorage.removeItem(LOAD_KEY); } catch (e) { at = 0; }
      if (phase !== 'world' || !(at > 0)) { return; }
      var s = (Date.now() - at) / 1000;
      if (s > 0 && s <= LOAD_MAX_S) { loadS = Math.round(s * 10) / 10; }
   }

   // short safe text: letters, digits and a few signs, cut to max
   function word(s, max) { return clean(s, max).replace(/[^A-Za-z0-9 ._()+\/@,-]/g, '').replace(/\s+/g, ' ').replace(/^\s+|\s+$/g, ''); }
   function bit(v) { return v === true ? 1 : v === false ? 0 : -1; }
   // the game's graphics settings and card (radiant:get_config_options, what its Settings page reads)
   function graphicsOf(o) {
      if (!o || typeof o !== 'object') { return null; }
      function val(k) { var x = o[k]; return (x && typeof x === 'object' && x.hasOwnProperty('value')) ? x.value : x; }
      // the Settings page's preset numbers (stonehearth/ui/shell/settings/settings.js graphics_presets)
      var p = val('graphics_preset');
      var preset = { '-1': 'custom', '0': 'minimum', '1': 'low', '2': 'medium', '3': 'high', '4': 'ultra' }[String(p)] || word(p, 20);
      return { preset: preset, shadows: bit(val('enable_shadows')), shadow_q: num(val('shadow_quality'), 100),
               msaa: num(val('msaa_samples'), 64), ssao: bit(val('enable_ssao')), draw: num(val('draw_distance'), 100000),
               lights: num(val('max_lights'), 10000), max_shadows: num(val('max_shadows'), 1000), fullscreen: bit(val('fullscreen')),
               vsync: bit(val('enable_vsync')), hq: bit(val('use_high_quality')),
               win_w: num(window.innerWidth, 100000), win_h: num(window.innerHeight, 100000) };
   }
   // AOC's own settings rows (data/modded_settings/modded_settings.json "aoc", besides perf_preset and diag_share):
   // 1 on, 0 off, -1 not set (the default applies); a list row as its word, '' not set. Every row is reported
   // (tools/tests/diag_settings_rows.test.js keeps this list, the settings file and the receiver in step).
   var AOC_SETTINGS = ['ui_loading_music', 'ui_digital_clock', 'quiet_flies', 'perf_shadows', 'perf_offscreen_figures',
      'perf_far_lamps', 'perf_lamp_particles', 'shadows_classic_edges', 'block_mining_golems', 'civilian_move_orders',
      'miners_finish_sweep', 'mp_all_fixes', 'raid_pause_longer', 'shepherd_animals_first', 'shorter_dragon_sight', 'show_wild_game_sightings', 'camera_edge_scroll', 'food_times'];
   var AOC_SETTING_LISTS = ['undergrowth_raids', 'shadows_items', 'fight_speed',
      'camera_low_angle', 'camera_invert', 'downed_speed', 'alert_speed', 'build_speed'];
   function aocSettingsOf(reply) {
      var t = (reply && reply['mods.aoc'] && typeof reply['mods.aoc'] === 'object') ? reply['mods.aoc'] : {};
      var out = { perf_preset: word(t.perf_preset || '', 20) };
      AOC_SETTINGS.forEach(function (k) { out[k] = bit(t[k]); });
      AOC_SETTING_LISTS.forEach(function (k) { out[k] = word(typeof t[k] === 'string' ? t[k] : '', 20); });
      return out;
   }

   function gather(cb) {
      var g = { rc: -1, paths: -1 }, left = 11;
      function done() { if (--left === 0) { cb(g); } }
      // V-1267: two states that keep single-player-only fixes on the game's own code by design: the path display
      // (Show Hearthling / NPC paths, here) and the save's own switch for remote connections (rc, with the world below)
      call('radiant:get_config', ['mods.stonehearth'], function (o) {
         if (o && typeof o === 'object') {
            var t = o['mods.stonehearth'];
            g.paths = (t && typeof t === 'object' && (t.show_hearthling_paths === true || t.show_npc_paths === true)) ? 1 : 0;
         }
         done();
      });
      call('radiant:client_about_info', [], function (o) { g.about = o || {}; done(); });
      call('radiant:get_all_mods', [], function (m) { g.mods = m || []; done(); });
      getJson('/aoc/manifest.json', function (m) { g.aoc = m && m.info && m.info.mod_version; done(); });
      getJson('/stonehearth_ace/version.json', function (v) { g.ace = v && v.version; done(); });
      fixStatus(function (p) { g.patches = p; done(); });
      serverWorld(function (o) { g.world = worldOf(o); g.rc = o ? (o.rc === 1 ? 1 : o.rc === 0 ? 0 : -1) : -1; done(); });
      call('radiant:get_config_options', [], function (o) { g.options = o; done(); });
      call('radiant:get_config', ['language'], function (o) { g.lang = (o && o.language) || 'en'; done(); });
      call('radiant:get_config', ['mods.aoc'], function (o) { g.aocSet = o; done(); });
      // the processor's script speed score (client Lua, lib/diag.lua Diag.cpu)
      call('aoc:diag_cpu', [], function (o) { g.cpu = (o && o.ok_n === 1) ? o : null; done(); });
   }

   function modList(list) {
      var out = [];
      $.each(list || [], function (_, m) {
         if (!m || !m.name) { return; }
         var n = String(m.name);
         if (!/^[A-Za-z0-9_.-]{1,64}$/.test(n)) { return; }
         var on = (m.userEnabled && !(m.status && m.status !== 0)) ? 1 : 0;
         var w = m.steamFileId ? String(m.steamFileId).replace(/\D/g, '').slice(0, 20) : '';
         if (out.length < 400) { out.push({ n: n, w: w, on: on }); }
      });
      return out;
   }

   function startReport(g) {
      var a = g.about || {};
      versions.aoc = ver(g.aoc);
      versions.ace = ver(g.ace);
      var r = { v: PROTO, kind: 'start', install: (st && st.install) || 'not-yet-chosen-preview', session: sessionId, t: secs(),
                aoc: versions.aoc, ace: versions.ace,
                game: { version: ver(a.product_version_string), build: ver(a.product_build_number), branch: ver(a.product_branch),
                        arch: arch(a.architecture) },
                os64: os64(), mods: modList(g.mods), patches: g.patches || { installed: 0, skipped: 0, skipped_keys: [] } };
      r.patches.rc = g.rc === 1 ? 1 : g.rc === 0 ? 0 : -1;
      r.patches.paths = g.paths === 1 ? 1 : g.paths === 0 ? 0 : -1;
      if (g.world) { r.world = g.world; }
      if (loadS >= 0) { r.load_s = loadS; }
      r.lang = word(g.lang || '', 12);
      var opt = g.options || {};
      r.sys = { threads: num(navigator.hardwareConcurrency, 1024), gpu: word(opt.gfx_card_renderer || '', 80), driver: word(opt.gfx_card_driver || '', 80) };
      if (g.cpu) {
         var cpuUs = num(g.cpu.us, 10000000);
         if (cpuUs > 0) { r.sys.speed_us = cpuUs; r.sys.bench = num(g.cpu.bench, 100); }
      }
      r.gfx = graphicsOf(g.options);
      r.aoc_set = aocSettingsOf(g.aocSet);
      if (st && st.prev_abnormal_n === 1) {
         r.prev = { abnormal: 1, phase: st.prev_phase === 'world' ? 'world' : 'menu', minutes: st.prev_minutes || 0,
                    arch: arch(st.prev_arch) };
         // its last note and the client's Lua memory; how it ended only when the client half knows (a closed window
         // and a crash leave the same record today: tools/cells/winclose.ps1, cells_fix_20261115_202507)
         if (st.prev_how === 'window') { r.prev.how = 'window'; }
         var pc = prevCtx(st.prev_ctx);
         if (pc) { r.prev.ctx = pc; r.prev.ctx_age = num(st.prev_ctx_age, 10000000); }
         if (st.prev_lua_c_kb > 0) { r.prev.lua_c = mb(st.prev_lua_c_kb); }
         // G-1495: that run's own diagnostics session and what the game was doing when it ended
         if (prevSid(st.prev_sid, sessionId)) { r.prev.sid = st.prev_sid; }
         if (ACTIVITIES.indexOf(st.prev_activity) >= 0) { r.prev.activity = st.prev_activity; }
      } else if (st && st.end_n === 1 && prevSid(st.end_sid, sessionId)) {
         // G-1495: the run before ended in order (Exit, or a load or return to the menu inside the same process): its
         // session is marked as ended with its minutes, with no extra call or wait at the Exit itself
         r.prev = { abnormal: 0, sid: st.end_sid, how: st.end_how === 'exit' ? 'exit' : 'shutdown', minutes: num(st.end_minutes, 1000000) };
      }
      return r;
   }
   // a session id the receiver takes as another run's (its own session refused: the whole report would be)
   function prevSid(sid, own) { return typeof sid === 'string' && /^[A-Za-z0-9_-]{16,40}$/.test(sid) && sid !== own; }
   var ACTIVITIES = ['menu', 'loading', 'world', 'saving', 'return_menu'];

   // ── delivery ────────────────────────────────────────────────────────
   // The game's page cannot reach past http://radiant/ with XMLHttpRequest, fetch, beacons or forms (refused inside the
   // game; tools/cells/xhrprobe.ps1, netprobe.ps1), but a WebSocket reaches the network. One socket carries every
   // waiting report; the receiver answers each with one JSON reply, in order. The socket closes when idle. Reports
   // still unanswered when it fails, closes or times out are kept for the next start.
   var outbox = [], waiting = [];
   var sock = null, sockTimer = null, idleTimer = null;
   // A 503 (the receiver's share of the free daily budget is used, see server/aoc-diag-cloudflare) or 429 (this
   // installation's daily maximum, or too many from one address) carries retryAfter in seconds; until then nothing is
   // sent and every report is kept for a later start (the All the Consoles relay's lesson).
   var pausedUntil = 0;

   function pause(r) {
      var s = Number(r && r.retryAfter) || 600;
      pausedUntil = Math.max(pausedUntil, Date.now() + Math.min(s, 86400) * 1000 + Math.floor(Math.random() * 300000));
      C.paused++;
   }
   function keep(item) {
      C.failed++;
      // a deletion request is not queued: after No the queue takes nothing, and the receiver drops the ids after 13
      // months anyway; neither is a report from before the answer changed (it stays in waiting only so the replies
      // still match in order)
      if (item.forget || item.gen !== live) { return; }
      call('aoc:diag_queue_put', [item.text], function (r) { if (r && r.ok_n === 1) { C.queued++; } });
   }
   function dropSocket() {
      var s = sock;
      sock = null;
      clearTimeout(sockTimer);
      clearTimeout(idleTimer);
      sockTimer = null;
      idleTimer = null;
      if (s) {
         s.onopen = null; s.onmessage = null; s.onerror = null; s.onclose = null;
         try { s.close(); } catch (e) { }
      }
      var lost = waiting.concat(outbox);
      waiting = [];
      outbox = [];
      lost.forEach(keep);
   }
   function arm() {
      clearTimeout(sockTimer);
      sockTimer = setTimeout(dropSocket, TIMEOUT_MS);
   }
   function pump() {
      if (!outbox.length) { return; }
      clearTimeout(idleTimer);
      idleTimer = null;
      if (!sock) {
         try { sock = new WebSocket(ENDPOINT); } catch (e) { C.faults++; sock = null; dropSocket(); return; }
         sock.onopen = pump;
         sock.onmessage = onReply;
         sock.onerror = dropSocket;
         sock.onclose = dropSocket;
         arm();
         return;
      }
      if (sock.readyState !== 1) { return; }
      while (outbox.length) {
         var item = outbox.shift();
         // the last check before the wire: only the deletion request and reports of the generation in force leave
         if (!item.forget && item.gen !== live) { continue; }
         try { sock.send(item.text); } catch (e2) { outbox.unshift(item); dropSocket(); return; }
         waiting.push(item);
      }
      arm();
   }
   function onReply(m) {
      var item = waiting.shift();
      if (!item) { return; }
      var r = null;
      try { r = JSON.parse(String(m.data)); } catch (e) { }
      var status = !r ? 0 : (r.ok === true ? 200 : (Number(r.status) || 0));
      if (status === 200) { C.sent++; if (item.fromQueue) { C.resent++; } }
      else if (status === 400 || status === 413) { C.rejected++; }
      else {
         if (status === 503 || status === 429) { pause(r); }
         keep(item);
      }
      if (waiting.length) { arm(); return; }
      clearTimeout(sockTimer);
      sockTimer = null;
      idleTimer = setTimeout(dropSocket, IDLE_MS);
   }
   // the developer's machine sends nowhere but a local test receiver, whatever is answered (checked again here, not
   // only where run() stops, so no other path to start() can send from it)
   function blocked() {
      return !st || (st.dev_n === 1 && !(st.test_n === 1 && LOCAL_RX.test(ENDPOINT)));
   }
   function send(text, fromQueue) {
      // an answer changed to No in this session stops sending at once
      if (!live || !st || st.choice !== 'yes' || blocked()) { return; }
      if (Date.now() < pausedUntil) { keep({ text: text, fromQueue: fromQueue, gen: live }); return; }
      outbox.push({ text: text, fromQueue: fromQueue, gen: live });
      pump();
   }

   // ── names ───────────────────────────────────────────────────────────
   // Names the player gave (the town, every citizen, whole and word by word; server half aoc:diag_names) are cut from
   // error texts before they are grouped and again before each error report, as the question promises. Only in a
   // loaded world: the title screen has no town.
   // An error text leaves only behind a list that is current for it: answered by the server with ok_n 1 and every
   // name it counts, asked for after the text was collected, under the same consent generation (a page is one world).
   // A lookup that fails, times out or is cut short authorises nothing (cb(false)): the text waits (flush). A newer
   // list no longer holds a citizen who died or the town's old name, so the names of this page's earlier lists stay
   // cut too (seenAt, the newest lookups first, at most NAMES_KEPT).
   // V-1268: the server half now answers with up to NAMES_MAX strings (300 before, which a town past about a hundred
   // citizens outgrew: each name counts whole and word by word), and all names are one pattern, the longest first, so
   // cutting a text costs one pass however many names there are.
   var NAMES_MAX = 1500;
   var NAMES_KEPT = 3000;
   var names = null, seenAt = {}, lookups = 0, misses = 0;
   function namesRx(list) {
      var alts = list.filter(function (s) { return s; }).sort(function (a, b) { return b.length - a.length; })
         .map(function (s) { return s.replace(/[.*+?\^$(){}|\[\]\\\/]/g, '\\$&'); });
      if (!alts.length) { return null; }
      return new RegExp('(^|[^A-Za-z0-9_\\u00C0-\\u024F])(?:' + alts.join('|') + ')(?=$|[^A-Za-z0-9_\\u00C0-\\u024F])', 'g');
   }
   function loadNames(cb) {
      if (phase !== 'world') { cb(true); return; }
      var g = live;
      call('aoc:diag_names', [], function (r) {
         if (g !== live) { cb(false); return; }
         var n = (r && r.ok_n === 1 && typeof r.count === 'number' && r.count >= 0) ? r.count : -1;
         var list = [];
         for (var i = 1; i <= n && i <= NAMES_MAX; i++) {
            var s = r['i' + i];
            if (typeof s !== 'string') { n = -1; break; }
            if (s.length >= 3) { list.push(s); }
         }
         if (n < 0) { cb(false); return; }
         lookups++;
         // the key's leading space keeps a name such as __proto__ an ordinary key
         list.forEach(function (x) { seenAt[' ' + x] = lookups; });
         var keys = Object.keys(seenAt).sort(function (a, b) { return seenAt[b] - seenAt[a]; });
         keys.splice(NAMES_KEPT, keys.length).forEach(function (k) { delete seenAt[k]; });
         names = namesRx(keys.map(function (k) { return k.slice(1); }));
         C.names = keys.length;
         cb(true);
      });
   }
   function unname(s) {
      if (!names) { return s; }
      names.lastIndex = 0;
      return s.replace(names, '$1<name>');
   }

   // ── errors ──────────────────────────────────────────────────────────
   function frames(bt) {
      var out = [];
      String(bt || '').split(/\r?\n/).forEach(function (line) {
         line = line.replace(/^\s+|\s+$/g, '');
         if (!line || /^stack traceback:?$/i.test(line) || out.length >= MAX_FRAMES) { return; }
         out.push(cleanErr(line, MAX_FRAME));
      });
      return out;
   }
   // The engine reports a Lua error raised in a function it called itself twice: the Lua error, and directly after it a
   // native "c++ exception: lua runtime error" with no stack (411 of 411 such blocks in 400 archived game logs follow a
   // Lua error block). That second entry is the first one's echo and says nothing by itself, so it is not grouped. An
   // echo with frames (the outer call site) is kept, and so is one that follows nothing or another such entry.
   function echoShaped(e) {
      if (!e) { return false; }
      var text = String(e.summary || e.message || e.msg || '').replace(/^\s+|\s+$/g, '');
      return text === 'c++ exception: lua runtime error' && !e.filename && frames(e.backtrace || e.stack || '').length === 0;
   }
   function sigOf(side, msg, stack) {
      return fnv(side + '|' + msg.replace(/\d+/g, '#') + '|' + stack.slice(0, 3).join('|').replace(/\d+/g, '#'));
   }
   function addEntry(side, e) {
      // nothing is taken in without a Yes in force: a collector's callback can arrive after the answer changed
      if (!live || !st || st.choice !== 'yes') { return; }
      try {
         C.entries++;
         var msg = unname(cleanErr(e.summary || e.message || e.msg || '', MAX_MSG));
         var stack = frames(e.backtrace || e.stack || '');
         if (e.filename) { stack.unshift(cleanErr(String(e.filename) + (e.line_number ? ':' + e.line_number : ''), MAX_FRAME)); }
         stack = stack.slice(0, MAX_FRAMES).map(unname);
         var sig = sigOf(side, msg, stack);
         var gr = groups[sig];
         if (!gr) {
            if (groupCount >= MAX_GROUPS * 4) { return; }
            gr = groups[sig] = { side: side, msg: msg, stack: stack, n: 0, sent: 0, t: 0, seq: ++groupSeq };
            groupCount++;
            C.groups = groupCount;
         }
         gr.n++;
         // error_inst links the last occurrence in this session, not the first one ever in the group.
         gr.t = secs();
         lastErr = { sig: sig, at: Date.now() };
         scheduleFlush();
      } catch (x) { C.faults++; }
   }
   // after a failed name lookup the next attempt comes later each time (after 2, 4, 8, then every 16 minutes)
   function scheduleFlush() {
      if (!live || flushTimer) { return; }
      var wait = Math.max(FLUSH_DELAY_MS * Math.pow(2, Math.min(misses, 4)), lastFlush + FLUSH_GAP_MS - Date.now());
      flushTimer = setTimeout(flush, wait);
   }
   var nowWorld = null;
   function errorReport(list) {
      var r = { v: PROTO, kind: 'errors', install: st.install, session: sessionId, t: secs(),
                aoc: versions.aoc, ace: versions.ace, errors: list };
      if (nowWorld) { r.world = nowWorld; }
      return JSON.stringify(r);
   }
   // one report of these groups; when its envelope came out longer than measured (the clock gained a digit), the
   // groups are split as before, by serialising the report for each group
   function sendPart(list) {
      var text = errorReport(list);
      if (text.length <= REPORT_MAX || list.length < 2) {
         send(text, false);
         C.parts++;
         return;
      }
      var part = [];
      list.forEach(function (e) {
         if (part.length && errorReport(part.concat([e])).length > REPORT_MAX) {
            send(errorReport(part), false);
            C.parts++;
            part = [];
         }
         part.push(e);
      });
      send(errorReport(part), false);
      C.parts++;
   }
   function unsent() {
      return Object.keys(groups).some(function (k) { return groups[k].n > groups[k].sent; });
   }
   // names are fetched again first (a citizen may have joined since the error was grouped), and the world's numbers,
   // so a report also shows how the town has grown. Without a list that loaded for this flush nothing leaves: the
   // groups stay here, unsent, for the next attempt. Sending them with the texts left out was the other choice; it
   // would still send a signature made from text no list had been through, and the receiver keeps a group's first
   // text for good.
   function flush() {
      flushTimer = null;
      if (!live || !st || st.choice !== 'yes' || !unsent()) { return; }
      var g = live, upTo = groupSeq;
      loadNames(function (ok) {
         if (g !== live) { return; }
         if (!ok) { C.held++; misses++; scheduleFlush(); return; }
         misses = 0;
         worldFacts(function (w) { if (g === live) { nowWorld = w; flushNow(upTo); } });
      });
   }
   function flushNow(upTo) {
      if (!live || !st || st.choice !== 'yes') { return; }
      var errs = [];
      Object.keys(groups).forEach(function (key) {
         var gr = groups[key];
         // a group that came in after the names were asked for waits for the next lookup
         if (gr.n > gr.sent && gr.seq <= upTo && errs.length < MAX_GROUPS) {
            gr.msg = unname(gr.msg);
            gr.stack = gr.stack.map(unname);
            // the signature is made from the text as it leaves, never from text a name was still in
            errs.push({ sig: sigOf(gr.side, gr.msg, gr.stack), side: gr.side, msg: gr.msg, stack: gr.stack, n: gr.n - gr.sent, t: gr.t });
            gr.sent = gr.n;
         }
      });
      if (!errs.length) { return; }
      lastFlush = Date.now();
      // as many groups per report as fit under REPORT_MAX characters (the receiver refuses 48 KB and more). V-1445: the
      // length of a report is its envelope's plus each group's own text plus the commas between them, so each group is
      // measured once (the whole report was serialised again for every group it tried: 40 groups, 859 group visits)
      var base = errorReport([]).length;
      var part = [], size = base;
      errs.forEach(function (e) {
         var len = JSON.stringify(e).length;
         if (part.length && size + 1 + len > REPORT_MAX) {
            sendPart(part);
            part = [];
            size = base;
         }
         size += len + (part.length ? 1 : 0);
         part.push(e);
      });
      sendPart(part);
      if (unsent()) { scheduleFlush(); }
   }
   // g: the generation the collector belongs to. After a time without a Yes (gap) the browser's first delivery is
   // only marked as seen: those errors may be from before the Yes.
   function traceBrowser(side, rpc, g) {
      call(rpc, [], function (obj) {
         if (g !== live || !obj || !obj.error_browser || typeof RadiantTrace === 'undefined') { return; }
         var seen = {}, skip = gap;
         try {
            var t = new RadiantTrace();
            t.traceUri(obj.error_browser, { 'entries': [] }).progress(function (data) {
               if (g !== live) { return; }
               var list = (data && data.entries) || [];
               var now = {};
               var prevEcho = true;   // the first entry of the list follows nothing
               radiant.each(list, function (k, entry) {
                  now[k] = true;
                  var isEcho = echoShaped(entry);
                  if (!seen[k] && !skip && entry) {
                     if (isEcho && !prevEcho) {
                        if (st && st.choice === 'yes') { C.echoes++; }
                     } else {
                        addEntry(side, entry);
                     }
                  }
                  prevEcho = isEcho;
               });
               seen = now;
               skip = false;
            });
            traces.push(t);
         } catch (e) { C.faults++; }
      });
   }
   // one tap per page; addEntry refuses while no Yes is in force
   var tap = null, tapPrev = null;
   function tapPageErrors() {
      if (tap) { return; }
      tapPrev = window.onerror;
      tap = window.onerror = function (msg, url, line, col, err) {
         addEntry('js', { summary: msg, backtrace: (err && err.stack) || '', filename: url ? String(url) : '', line_number: line });
         return typeof tapPrev === 'function' ? tapPrev.apply(this, arguments) : false;
      };
   }
   // a handler someone put over the tap since stays in place; the tap under it then only passes errors on
   function untapPageErrors() {
      if (tap && window.onerror === tap) {
         window.onerror = tapPrev;
         tap = null;
         tapPrev = null;
      }
   }

   // ── speed ───────────────────────────────────────────────────────────
   // Two windows per session in a loaded world (PERF_AT_MS after the page showed it): frame times over PERF_WINDOW_S
   // (client half aoc:diag_frames, the game's rendered frames) and the game time that passed meanwhile at the chosen
   // speed, as a share of full speed: the calendar runs 1000/9 game seconds per real second at speed 1
   // (stonehearth/data/calendar/calendar_constants.json ticks_per_second 9), so sim_pct 100 = the simulation kept up.
   // A window with the game paused or its speed changed reports no sim_pct.
   // V-1269: 7.5 and 62.5 minutes (5 and 60 before). The game's autosave is a timer of this same page that starts
   // with it and fires every 5 minutes by default (5 to 30 with ACE), pausing the game around the save: both old
   // windows sat on that grid, and no window of the players kept full pace. These two lie between any two saves of
   // every interval the setting offers.
   var PERF_AT_MS = [7.5 * 60000, 62.5 * 60000];
   var PERF_WINDOW_S = 30;
   var FULL_RATE = 1000 / 9;
   var perfDone = 0;
   // delivered (V-1267): the receipt keys written so far this session, read when the window ends
   function perfReport(perf, w1, delivered) {
      return JSON.stringify({ v: PROTO, kind: 'perf', install: st.install, session: sessionId, t: secs(), aoc: versions.aoc,
                             ace: versions.ace, perf: perf, world: worldOf(w1) || undefined, delivered: delivered || [] });
   }
   // the client's frames (aoc:diag_frames) and the server thread's core tick share (aoc:diag_tick, the engine's
   // radiant:gameloop:start/end) over the same window
   function perfSample(cb) {
      // measured for cb in any case (the harness reads it); sent only under the generation it began in
      var g = live;
      serverWorld(function (w0) {
         var f = null, k = null, left = 2;
         function both() {
            if (--left > 0) { return; }
            serverWorld(function (w1) {
               perfDone++;
               if (!f || f.ok_n !== 1 || !(f.frames > 0)) { C.perfFailed++; if (cb) { cb(null); } return; }
               var perf = { fps: Math.round(10000 / f.mean_ms) / 10, fps_low: Math.round(10000 / Math.max(f.p95_ms, 0.1)) / 10,
                            frame_max_ms: Math.round(f.max_ms), window_s: Math.round(f.seconds), speed: -1, sim_pct: -1,
                            tick_pct: -1, tick_ms: -1, tick_max_ms: -1,
                            lua_s_mb: w1 ? mb(w1.lua_s_kb) : -1, js_mb: heapMb() };
               if (w0 && w1) {
                  perf.speed = w1.speed;
                  var dr = w1.real_s - w0.real_s, dg = w1.game_s - w0.game_s;
                  if (w0.speed === w1.speed && w1.speed > 0 && dr >= 10) {
                     perf.sim_pct = Math.max(0, Math.min(200, Math.round(1000 * dg / dr / w1.speed / FULL_RATE) / 10));
                  }
               }
               if (k && k.ok_n === 1 && k.ticks > 0) {
                  perf.tick_pct = Math.round(k.busy_pct * 10) / 10;
                  perf.tick_ms = Math.round(k.period_ms * 10) / 10;
                  perf.tick_max_ms = Math.round(k.max_ms);
                  // V-1269: what the mean hides (late loops and their Lua share, long stops, a still clock, saves)
                  if (typeof k.late_n === 'number') {
                     perf.loops = num(k.ticks, 100000);
                     perf.late_n = num(k.late_n, 100000); perf.late_ms = num(k.late_ms, 10000000); perf.late_in_ms = num(k.late_in_ms, 10000000);
                     perf.block_n = num(k.block_n, 100000); perf.block_ms = num(k.block_ms, 10000000);
                     perf.loop_max_ms = num(k.period_max_ms, 10000000);
                     perf.still_n = k.still_n < 0 ? -1 : num(k.still_n, 100000);
                     perf.saves = num(k.saves, 1000);
                  }
                  // the session's saves so far and how long they stopped the server (the save watch)
                  if (typeof k.save_n === 'number') {
                     perf.save_n = num(k.save_n, 100000); perf.save_ms = num(k.save_ms, 100000000); perf.save_max_ms = num(k.save_max_ms, 100000000);
                  }
               }
               if (cb) { cb(perf); }
               if (g && g === live && st && st.choice === 'yes') {
                  fixStatus(function (p) {
                     if (g !== live || !st || st.choice !== 'yes') { return; }
                     send(perfReport(perf, w1, p.delivered), false);
                     C.perfSent++;
                  });
               }
            });
         }
         call('aoc:diag_frames', [PERF_WINDOW_S], function (x) { f = x; both(); }, (PERF_WINDOW_S + 15) * 1000);
         if (phase === 'world') { call('aoc:diag_tick', [PERF_WINDOW_S], function (x) { k = x; both(); }, (PERF_WINDOW_S + 15) * 1000); }
         else { both(); }
      });
   }
   // a window this page has already taken is not taken again by a later generation (two per session stays two)
   var perfTimers = [], perfNext = 0;
   function schedulePerf() {
      if (phase !== 'world') { return; }
      var g = live;
      PERF_AT_MS.forEach(function (ms, i) {
         if (i < perfNext) { return; }
         perfTimers.push(setTimeout(function () {
            if (g !== live || !st || st.choice !== 'yes' || blocked()) { return; }
            perfNext = i + 1;
            perfSample();
         }, ms));
      });
   }

   // No connection stays open between reports: the "playing now" count (/live) was dropped before 0.96.8 shipped
   // (Alviun 2026-11-12), so a socket exists only while reports are on their way.

   // ── start after Yes ─────────────────────────────────────────────────
   function start() {
      if (live || !st || st.choice !== 'yes' || !st.install || blocked()) { return; }
      var g = live = ++gens;
      call('aoc:diag_queue_take', [], function (q) {
         if (g !== live) { return; }
         var n = (q && q.count) || 0;
         for (var i = 1; i <= n; i++) { if (q['i' + i]) { send(String(q['i' + i]), true); } }
      });
      gather(function (x) { if (g === live) { send(JSON.stringify(startReport(x)), false); } });
      // the names first, so errors already in the browsers are grouped without them (a failed lookup does not hold
      // the collectors back: nothing leaves before a flush has its own list)
      loadNames(function () {
         if (g !== live) { return; }
         traceBrowser('client', 'radiant:client:get_error_browser', g);
         if (phase === 'world') { traceBrowser('server', 'radiant:server:get_error_browser', g); }
      });
      tapPageErrors();
      schedulePerf();
      startCtx();
      jslog(TAG + ' sending (diagnostics on)');
      askCrashWhenFree();
   }

   // ── the crash question (V-1179) ─────────────────────────────────────
   // Alviun 2026-11-23. A run that ended without Exit and was not recognised as a window the player closed
   // (lib/crashguard.lua: Alt+F4 and the close button are) is asked about once, on the title screen, only while
   // diagnostics are shared: did it crash or freeze, or did you close it? The client half says which run (ask_n,
   // ask_id, its minutes and phase, and the session that reported it). An answer goes out as a report of its own under
   // that session, after the start report in the same outbox: kind 'errors' with no errors and prev.how 'crash' or
   // 'closed', which the receiver writes into that run's row. "Don't ask again" and a dialog closed without a choice
   // send nothing. Kill switch mods.aoc.crash_question (the client half then answers ask_n 0).
   var CRASH_DELAY_MS = 3000, CRASH_WAIT_MS = 300000;
   var crashAsking = false;
   function crashReport(how) {
      var session = st.ask_sid || sessionId;
      var prev = { abnormal: 1, phase: st.ask_phase === 'world' ? 'world' : 'menu', minutes: num(st.ask_minutes, 1000000), how: how };
      // G-1495: the asked-about run's own session beside the reporting one, so the answer lands on the right row
      if (prevSid(st.ask_prev_sid, session)) { prev.sid = st.ask_prev_sid; }
      return JSON.stringify({ v: PROTO, kind: 'errors', install: st.install, session: session, t: secs(),
                              aoc: versions.aoc, ace: versions.ace, prev: prev });
   }
   // G-1495: three answers instead of two; the receiver keeps the old 'crash' (crashed or froze) as history
   var CRASH_HOW = { crashed: 'crash_only', froze: 'freeze', closed: 'closed' };
   // choice: crashed | froze | closed | never | dismissed
   function crashAnswer(choice) {
      if (!st || st.ask_n !== 1) { return; }
      var id = st.ask_id;
      C.crash_answered++;
      var report = CRASH_HOW.hasOwnProperty(choice) ? crashReport(CRASH_HOW[choice]) : null;
      st.ask_n = 0;
      call('aoc:crashguard_ack', ['crash_ask', choice, id], function () { });
      if (report) { send(report, false); }
      jslog('[aoc] V1179 DELIVERED #1 the crash question was answered: ' + choice);
   }
   function askCrash() {
      var picked = false;
      C.crash_asked++;
      confirm(tr('crash_title'), tr('crash_message', { minutes: Math.max(1, num(st.ask_minutes, 1000000)) }), [
         { id: 'aocCrashYes', label: tr('crash_btn_crashed'), click: function () { picked = true; crashAnswer('crashed'); } },
         { id: 'aocCrashFroze', label: tr('crash_btn_froze'), click: function () { picked = true; crashAnswer('froze'); } },
         { id: 'aocCrashNo', label: tr('crash_btn_no'), click: function () { picked = true; crashAnswer('closed'); } },
         { id: 'aocCrashNever', label: tr('crash_btn_never'), click: function () { picked = true; crashAnswer('never'); } }
      ], function () { if (!picked) { picked = true; crashAnswer('dismissed'); } });
   }
   function askCrashWhenFree() {
      if (crashAsking || phase !== 'title' || !st || st.ask_n !== 1) { return; }
      crashAsking = true;
      var g = live, waited = 0;
      var poll = setInterval(function () {
         waited += 1000;
         if (waited < CRASH_DELAY_MS) { return; }
         if (otherDialogOpen() && waited < CRASH_WAIT_MS) { return; }
         clearInterval(poll);
         // sharing was switched off meanwhile, another dialog never closed, or the page is no title screen any more
         if (g !== live || !st || st.choice !== 'yes' || st.ask_n !== 1 || otherDialogOpen() || !document.getElementById('titlescreen')) {
            crashAsking = false;
            return;
         }
         try { askCrash(); } catch (e) { C.faults++; }
      }, 1000);
   }

   // Any answer but Yes ends the generation here and now, before the client half has stored it: what was collected
   // and what waited to be sent is dropped, the collectors and timers go, and the answer stands locally at once
   // (every check reads st.choice). The socket stays for the deletion request (choose); reports still unanswered
   // on it stay in waiting so the replies match, and are never queued (keep).
   function stop(c) {
      live = 0;
      markGap();
      clearTimeout(flushTimer);
      flushTimer = null;
      perfTimers.forEach(function (t) { clearTimeout(t); });
      perfTimers = [];
      traces.forEach(function (t) { try { t.destroy(); } catch (e) { } });
      traces = [];
      untapPageErrors();
      stopCtx();
      groups = {};
      groupCount = 0;
      C.groups = 0;
      names = null;
      seenAt = {};
      C.names = 0;
      misses = 0;
      nowWorld = null;
      // a deletion request for an earlier installation that has not left yet still leaves
      outbox = outbox.filter(function (item) { return item.forget; });
      if (st) { st.choice = c; st.install = ''; }
   }

   // ── the question ────────────────────────────────────────────────────
   // as the game does: shell dialogs on the title screen, game dialogs in a loaded world (the shell view is hidden
   // there, so a dialog added to it is invisible; measured 2026-11-12, cells_fix_20261112_190758)
   function host() {
      return (!document.getElementById('titlescreen') && App.gameView) ? App.gameView : App.shellView;
   }
   function confirm(title, message, buttons, onDestroy) {
      return host().addView(App.StonehearthConfirmView, { title: title, message: message, buttons: buttons, onDestroy: onDestroy });
   }
   function otherDialogOpen() {
      try {
         var h = host();
         var kids = (h && h.get('childViews')) || [];
         for (var i = 0; i < kids.length; i++) {
            var v = kids[i];
            if (v && !v.isDestroyed && !v.isDestroying && App.StonehearthConfirmView && v instanceof App.StonehearthConfirmView) { return true; }
         }
      } catch (e) { }
      return false;
   }
   // Yes and No also set the on/off row in AOC's settings (mods.aoc.diag_share, data/modded_settings), and that row
   // sets the answer (listenShare); closing the question leaves the row as it is (off). Off drops the install id and
   // the reports not yet sent; on again makes a new id and sends a new start report.
   // Turning sending off after Yes also asks the receiver to delete everything stored under the old id (kind
   // forget), sent after any report still on its way, before the id is dropped here.
   function forgetReport(install) {
      return JSON.stringify({ v: PROTO, kind: 'forget', install: install, session: sessionId, t: secs(),
                              aoc: versions.aoc, ace: versions.ace });
   }
   // An answer other than Yes takes effect here, in the click (stop); storing it follows. Yes takes effect only when
   // the client half has stored it and its state came back. answers: only the newest answer's replies count, so a
   // Yes still on its way cannot switch sending back on after a No.
   var answers = 0;
   function choose(c, fromSetting) {
      C.chosen = c;
      var mine = ++answers;
      var id = c === 'yes' ? randomId() : '';
      if (!fromSetting && (c === 'yes' || c === 'no')) {
         try { radiant.call('radiant:set_config', 'mods.aoc.diag_share', c === 'yes'); } catch (e) { C.faults++; }
      }
      if (c !== 'yes') {
         var old = (st && st.choice === 'yes' && st.install && !blocked()) ? st.install : '';
         stop(c);
         if (old) {
            outbox.push({ text: forgetReport(old), fromQueue: false, forget: true });
            C.forgets++;
            pump();
         }
      }
      call('aoc:diag_choice', [c, id], function (r) {
         if (mine !== answers) { return; }
         // not stored: a No stays in force on this page all the same, a Yes does not begin
         if (!r || r.ok_n !== 1) { C.faults++; return; }
         call('aoc:diag_state', [sessionId], function (s) {
            if (mine !== answers) { return; }
            if (s && s.ok_n === 1) { st = s; }
            if (c !== 'yes') {
               if (st) { st.choice = c; st.install = ''; }
               return;
            }
            if (!live) { start(); return; }
            var g = live;
            gather(function (x) { if (g === live) { send(JSON.stringify(startReport(x)), false); } });
         });
      });
   }
   var listening = false;
   function listenShare() {
      if (listening) { return; }
      listening = true;
      try {
         var w = (typeof top !== 'undefined' && top) ? top : window;
         $(w).on('aoc_diag_share_changed', function (ev, e) {
            if (!e || e.setting !== 'diag_share' || !st) { return; }
            C.toggled++;
            if (e.value === true && st.choice !== 'yes') { choose('yes', true); }
            // off also withdraws a Yes that has not come back yet
            else if (e.value !== true && (st.choice === 'yes' || C.chosen === 'yes')) { choose('no', true); }
         });
      } catch (x) { C.faults++; }
   }
   function addPreview(view, text, n) {
      var el = null;
      try { el = (view && !view.isDestroyed && !view.isDestroying) ? view.get('element') : null; } catch (e) { el = null; }
      if (!el) {
         if (n < 40 && view && !view.isDestroyed && !view.isDestroying) { setTimeout(function () { addPreview(view, text, n + 1); }, 100); }
         return;
      }
      var $box = $(el).find('.window p').first();
      if (!$box.length) { return; }
      $box.append($('<textarea>').attr({ id: 'aocDiagPreview', readonly: 'readonly', spellcheck: 'false' }).val(text)
         .css({ width: '100%', height: '320px', 'box-sizing': 'border-box', 'font-family': 'monospace', 'font-size': '12px',
                'white-space': 'pre', '-webkit-user-select': 'text' }));
   }
   function showPreview() {
      gather(function (g) {
         var text = JSON.stringify(startReport(g), null, 2);
         var picked = false;
         var view = confirm(tr('preview_title'), tr('preview_message'), [
            { id: 'aocDiagYes', label: tr('btn_yes'), click: function () { picked = true; choose('yes'); } },
            { id: 'aocDiagNo', label: tr('btn_no'), click: function () { picked = true; choose('no'); } }
         ], function () { if (!picked) { choose('closed'); } });
         addPreview(view, text, 0);
      });
   }
   // where the answer is changed later: ACE's list of settings, or the settings file in a game without ACE
   function footKey(cb) {
      cb('ask_foot');
      getJson('/stonehearth_ace/version.json', function (v) { if (!v) { cb('ask_foot_no_ace'); } });
   }
   api.footKey = footKey;
   // The question stays short and personal; the full list is one click away under it (a long list of assurances up
   // front reads as a warning; the All the Consoles question, playStats.js, works this way). Then where to change it.
   function addDetails(view, n) {
      var el = null;
      try { el = (view && !view.isDestroyed && !view.isDestroying) ? view.get('element') : null; } catch (e) { el = null; }
      if (!el) {
         if (n < 40 && view && !view.isDestroyed && !view.isDestroying) { setTimeout(function () { addDetails(view, n + 1); }, 100); }
         return;
      }
      var box = $(el).find('.window p').first()[0];
      if (!box || document.getElementById('aocDiagMore')) { return; }
      var more = document.createElement('div');
      more.style.cssText = 'margin-top: 10px;';
      var link = document.createElement('span');
      link.id = 'aocDiagMore';
      link.textContent = tr('more_link');
      link.style.cssText = 'cursor: pointer; border-bottom: 1px solid;';
      var list = document.createElement('ul');
      list.id = 'aocDiagList';
      list.style.cssText = 'display: none; margin: 8px 0 0 18px; padding: 0; text-align: left; font-size: 90%;';
      for (var i = 1; i <= 6; i++) {
         var li = document.createElement('li');
         li.style.cssText = 'margin: 3px 0;';
         li.textContent = tr('sent_' + i);
         list.appendChild(li);
      }
      link.onclick = function () { list.style.display = list.style.display === 'none' ? 'block' : 'none'; };
      var foot = document.createElement('div');
      footKey(function (key) { foot.textContent = tr(key); });
      foot.style.cssText = 'margin-top: 10px; font-size: 90%; opacity: 0.75;';
      more.appendChild(link);
      more.appendChild(list);
      box.appendChild(more);
      box.appendChild(foot);
   }
   function ask(fromSettings) {
      if (asking && !fromSettings) { return; }
      asking = true;
      C.asked++;
      var picked = false;
      var view = confirm(tr('ask_title'), tr('ask_message'), [
         { id: 'aocDiagYes', label: tr('btn_yes'), click: function () { picked = true; choose('yes'); } },
         { id: 'aocDiagNo', label: tr('btn_no'), click: function () { picked = true; choose('no'); } },
         { id: 'aocDiagShow', label: tr('btn_show'), click: function () { picked = true; setTimeout(showPreview, 0); } }
      ], function () { if (!picked && !fromSettings) { choose('closed'); } });
      addDetails(view, 0);
   }
   function askWhenFree() {
      var waited = 0;
      var poll = setInterval(function () {
         waited += 1000;
         if (waited < ASK_DELAY_MS) { return; }
         if (otherDialogOpen() && waited < ASK_WAIT_MS) { return; }
         clearInterval(poll);
         if (!otherDialogOpen()) { ask(false); }
      }, 1000);
   }

   function run() {
      call('aoc:diag_state', [sessionId], function (s) {
         if (!s || s.ok_n !== 1) { return; }
         st = s;
         if (s.session) { sessionId = s.session; }
         if (s.choice !== 'yes') { markGap(); } else if (hadGap()) { gap = true; }
         if (s.enabled_n !== 1) { jslog(TAG + ' SKIPPED (gate mods.aoc.diag off)'); return; }
         if (s.harness_n === 1 && s.test_n !== 1) { jslog(TAG + ' SKIPPED (harness session)'); return; }
         if (s.dev_n === 1 && !(s.test_n === 1 && LOCAL_RX.test(s.endpoint || ''))) {
            jslog(TAG + ' SKIPPED (developer machine: never asks, never sends)');
            return;
         }
         if (s.test_n === 1 && /^wss?:\/\//.test(s.endpoint || '')) { ENDPOINT = s.endpoint; }
         jslog(TAG + ' INSTALLED (answer: ' + (s.choice || 'not asked') + ', setting: ' + (s.share_n === 1 ? 'on' : s.share_n === 0 ? 'off' : 'not set') + ')');
         listenShare();
         function decide() {
            // the settings row wins over a stored answer it disagrees with; an answer from before the row existed sets it
            if (s.share_n === 1 && s.choice !== 'yes') { choose('yes', true); return; }
            if (s.share_n === 0 && s.choice === 'yes') { choose('no', true); return; }
            if (s.share_n === -1 && s.choice === 'yes') { try { radiant.call('radiant:set_config', 'mods.aoc.diag_share', true); } catch (e) { C.faults++; } }
            if (s.choice === 'yes' && s.install) { start(); return; }
            // asked only while nothing was decided, neither by an answer nor by the settings row
            if (s.choice === '' && s.share_n === -1 && phase === 'title') { askWhenFree(); }
         }
         decide();
      });
   }

   var tries = 0;
   var ready = setInterval(function () {
      tries++;
      if (tries > 1200) { clearInterval(ready); return; }
      if (typeof App === 'undefined' || typeof radiant === 'undefined' || !App.shellView || !App.StonehearthConfirmView) { return; }
      if (document.getElementById('titlescreen')) { phase = 'title'; }
      else if (App.gameView) { phase = 'world'; }
      else { return; }
      clearInterval(ready);
      // local measuring only (nothing is sent by these): this page's load time, and the hook for the next load
      takeLoad();
      hookLoad();
      setActivity(phase === 'world' ? 'world' : 'menu');
      run();
   }, 500);

   api._internals = { clean: clean, fnv: fnv, frames: frames, modList: modList, startReport: startReport, arch: arch,
                      crashReport: crashReport, crashAnswer: crashAnswer, setActivity: setActivity, hookLoad: hookLoad,
                      addEntry: addEntry, groups: function () { return groups; }, flush: flush, unname: unname,
                      setNames: function (list) { names = namesRx(list); }, paused: function () { return pausedUntil; },
                      cutEntities: cutEntities,
                      perfSample: perfSample, loadS: function () { return loadS; }, graphicsOf: graphicsOf, aocSettingsOf: aocSettingsOf,
                      ctxNote: ctxNote, prevCtx: prevCtx, worldOf: worldOf, ctxTick: ctxTick,
                      setState: function (s) { st = s; }, setStarted: function (v) { live = v ? (live || ++gens) : 0; } };
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 63f1fbd1 */
