(window._aocUiEntries = window._aocUiEntries || []).push('citizen_hint');
// V-1139 (kill switch mods.aoc.v1139_fix=false; Alviun 2026-11-14): in a loaded game, under the "max hearthlings"
// slider in Settings > Gameplay (ACE settings.html:177-181), one line says how many hearthlings suit this town on this
// PC. The slider is never changed and nothing is saved; everything is kept for this page (one world session) only.
//
// v1139_tiers (default on; Alviun 2026-11-25, research/citizen_hint_20261125/REPORT.md): the line names a size the
// town was MEASURED running well at, never a projection. A measurement is a TIER_WINDOW_S window of the game loop
// (aoc:diag_tick) between two world reads (aoc:diag_world). It counts only when the game ran unpaused at one speed with
// the same hearthlings (for a multiplayer host: the same known totals, towns and connected players) from start to end,
// with no save, no loop in which the game clock stood still, a measured loop period and both clocks read; a window that
// had a loop over one second without a save is kept as a stall. A counted window is good when the loop's mean period
// is at most PERIOD_MS and the game clock reached at least PACE_PCT of the chosen speed (the players' clean windows:
// 405 of 406 timely ones kept 90 %, 44 of 50 late ones did not), slow otherwise. Its size is the actual hearthlings
// rounded DOWN to a step of five (per town for a host: the total shared evenly). A step is supported when the last
// NEED windows at it, stalls included, hold GOOD_OF good ones. The line names the largest supported step and the next
// step as not tested ("20 for now. Next step to try: 25 (not tested)"; 80 at most, never "or more"). Two slow windows
// in a row (stalls aside): "running slow with N", with a smaller step only when it was supported here. Two stalls in a
// row: no number. Under 10 hearthlings: "not yet measured at 10". A different speed, world or roster in any world read
// (also the one made when the settings window opens) starts over; a pause, a save or a failed read only skips that
// window. The core work per loop (V-1183) is kept with each window as context and names no number.
//
// v1139_tiers=false, the projection as in 0.98: the work of one game loop (its period times the core tick's busy
// share) over the hearthlings is what one hearthling costs; the number is how many fit in BUDGET_MS (V-1183, kill
// switch mods.aoc.v1183_fix=false: TARGET_PCT of the thread over the busy share), the middle of the last KEEP
// measurements for the game speed measured most often. V-1184 (kill switch mods.aoc.v1184_fix=false, both rules): the
// host of a multiplayer world gets the line, counted over every connected player's hearthlings (aoc:diag_world
// citizens_all, towns) and given per town; a guest gets none (the measurement is not of their PC); false: no line in a
// multiplayer world.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH v1139_fix';
   var HINT_ID = 'aocCitizenHint';
   var ANCHOR_ID = 'maxCitizensDescription';
   var M = {};   // model and helpers, exposed for the offline test and the cells
   window.AOCCitizenHint = M;

   M.FIRST_MS = 60000;     // the first measurement after the page shows the world
   M.EVERY_MS = 300000;
   M.RETRY_MS = 30000;     // after a measurement that did not count
   M.MIN = 10;             // the slider's range (settings.js:7-8)
   M.MAX = 80;
   M.MIN_CITIZENS = 3;     // the projection's smallest town
   M.mp = -1;              // the last world read: 1 multiplayer, 0 single player, -1 unknown
   M.host = -1;            // the last world read: 1 the session's host, 0 a guest, -1 unknown
   M.mpLine = true;        // V-1184 on
   M.measured = 0;
   M.rejected = 0;
   M.last = null;          // the last measurement's raw answers { w0, tick, w1 }, for the cells

   // the measured steps (v1139_tiers)
   M.tiers = true;
   M.TIER_WINDOW_S = 30;   // the length of the players' windows the thresholds come from (ui/diag/aoc_diag.js)
   M.COLLECT_MS = 120000;  // the wait while the current step has fewer than NEED windows
   M.RETRY_MAX = 4;        // short retries in a row; then COLLECT_MS
   M.MIN_GAP_S = 90;       // server seconds between the starts of two counted windows (separate work periods)
   M.NEED = 3;
   M.GOOD_OF = 2;
   M.STEP = 5;
   M.PERIOD_MS = 55;
   M.PACE_PCT = 90;
   M.FULL_RATE = 1000 / 9; // game seconds per real second at speed 1 (calendar_constants.json ticks_per_second 9)
   M.HISTORY = 12;         // counted windows kept for the current context
   M.ctx = null;           // { key, list, game_s }: the counted windows of this world at this speed with this roster
   M.why = {};             // reason -> measurements that did not count
   M.rejectRun = 0;        // measurements in a row that did not count
   M.resets = 0;
   M.refreshes = 0;

   // the projection (v1139_tiers=false)
   M.BUDGET_MS = 16;       // V-1183: work per game loop the town may use
   M.LOOP_MS = 50;         // the game loop's period while the server keeps up
   M.TARGET_PCT = 80;      // the rule before V-1183 (v1183_fix=false): share of the server thread the town may use
   M.budget = true;        // V-1183 on
   M.WINDOW_S = 20;
   M.KEEP = 5;             // measurements kept per game speed (the middle one counts)
   M.samples = {};         // game speed -> the last KEEP costs of one hearthling
   M.counts = {};          // game speed -> measurements that counted in this session
   M.towns = 1;            // connected players' towns at the last measurement that counted
   var _delivered = false;
   var _deliveredMp = false;
   var _line = false;

   // the console and, through the game's own browser_log call, the game log (install rows are read there)
   function raw(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function log(msg) { raw(TAG + ' ' + msg); }
   function r1(x) { return Math.round(x * 10) / 10; }

   // whether this player gets the line in this world: single player, or (V-1184) the host of a multiplayer world
   M.shown = function (w) {
      if (w.mp === 0) { return true; }
      return M.mpLine && w.mp === 1 && w.host === 1;
   };

   // ── the measured steps ───────────────────────────────────────────────────────────────────────────────────────
   // the hearthlings the server thread carries, or null when not known: in a multiplayer world every connected
   // player's (citizens_all) in `towns` towns with `conn` players connected, else the player's own
   M.tload = function (w) {
      if (w.mp === 0) { return w.citizens >= 0 ? { n: w.citizens, towns: 1, conn: 1 } : null; }
      if (w.mp === 1 && w.citizens_all > 0 && w.towns >= 1 && w.conn >= 1) { return { n: w.citizens_all, towns: w.towns, conn: w.conn }; }
      return null;
   };

   // the context a world read belongs to (world, speed, host roster), or null when it cannot tell (paused, unknown)
   M.keyOf = function (w) {
      if (!w || w.ok_n !== 1 || !(w.speed >= 1) || !M.shown(w)) { return null; }
      var l = M.tload(w);
      if (!l) { return null; }
      return [w.w, w.d, w.boot, w.speed, w.mp, w.host, l.towns, l.conn].join('|');
   };

   // a world read: another world, speed or roster starts the context over; a paused or unreadable one changes nothing
   M.observe = function (w) {
      var k = M.keyOf(w);
      if (k === null) { return; }
      var c = M.ctx;
      if (!c || c.key !== k || w.game_s < c.game_s) {
         if (c) { M.resets++; }
         M.ctx = { key: k, list: [], game_s: w.game_s };
         return;
      }
      c.game_s = w.game_s;
   };

   // one window: { ok: true, ... } or { ok: false, why }
   M.window = function (w0, tick, w1) {
      function no(why) { return { ok: false, why: why }; }
      if (!w0 || !w1 || w0.ok_n !== 1 || w1.ok_n !== 1) { return no('world_read'); }
      if (!tick || tick.ok_n !== 1) { return no('tick_read'); }
      if (!M.shown(w0) || !M.shown(w1)) { return no('not_shown'); }
      if (!(w0.speed >= 1) || w0.speed !== w1.speed) { return no('speed'); }
      if (w0.mp !== w1.mp || w0.host !== w1.host) { return no('roster'); }
      var a = M.tload(w0), b = M.tload(w1);
      if (!a || !b) { return no('totals'); }
      if (a.n !== b.n || a.towns !== b.towns || a.conn !== b.conn) { return no('population'); }
      if (!(b.n >= 1)) { return no('empty'); }
      if (!(tick.ticks > 0) || !(tick.period_ms > 0) || !(tick.busy_pct >= 0) || typeof tick.still_n !== 'number'
         || typeof tick.saves !== 'number' || typeof tick.block_n !== 'number') { return no('timing'); }
      if (tick.saves !== 0) { return no('save'); }
      if (tick.still_n !== 0) { return no('still'); }
      var dr = w1.real_s - w0.real_s, dg = w1.game_s - w0.game_s;
      if (!(dr >= 10) || !(dg >= 0)) { return no('clock'); }
      var pace = 100 * dg / dr / w1.speed / M.FULL_RATE;
      var share = Math.floor(b.n / b.towns);
      var cls = tick.block_n > 0 ? 'stall' : (tick.period_ms <= M.PERIOD_MS && pace >= M.PACE_PCT ? 'good' : 'slow');
      return { ok: true, key: M.keyOf(w1), speed: w1.speed, all: b.n, towns: b.towns, share: share,
               tier: M.STEP * Math.floor(share / M.STEP), period: tick.period_ms, pace: pace,
               work: tick.period_ms * tick.busy_pct / 100, block_n: tick.block_n, cls: cls, at: w0.real_s };
   };

   // adds a counted window to its context; false when it came too soon after the last one there
   M.record = function (win) {
      var c = M.ctx;
      if (!c || c.key !== win.key) {
         if (c) { M.resets++; }
         c = M.ctx = { key: win.key, list: [], game_s: -1 };
      }
      var prev = c.list[c.list.length - 1];
      if (prev && win.at < prev.at) { M.resets++; c.list = []; prev = null; }
      if (prev && win.at - prev.at < M.MIN_GAP_S) { return false; }
      c.list.push(win);
      while (c.list.length > M.HISTORY) { c.list.shift(); }
      return true;
   };

   function atTier(list, t) {
      var out = [];
      for (var i = 0; i < list.length; i++) { if (list[i].tier === t) { out.push(list[i]); } }
      return out.slice(-M.NEED);
   }
   // the fewest hearthlings in all among the good windows of step t when it is supported here, else -1
   function support(list, t) {
      var w = atTier(list, t), good = 0, all = -1;
      for (var i = 0; i < w.length; i++) {
         if (w[i].cls === 'good') { good++; if (all < 0 || w[i].all < all) { all = w[i].all; } }
      }
      return (w.length === M.NEED && good >= M.GOOD_OF) ? all : -1;
   }
   // the largest supported step of at least MIN (below `under` when given)
   function best(list, under) {
      var b = -1, all = -1, seen = {};
      for (var i = 0; i < list.length; i++) {
         var t = list[i].tier;
         if (seen[t] || t < M.MIN || t <= b || (under !== undefined && t >= under)) { continue; }
         seen[t] = true;
         var a = support(list, t);
         if (a >= 0) { b = t; all = a; }
      }
      return { tier: b, all: all };
   }

   // what the line says: { kind: measuring | unclear | slow | tier | under10, ... }
   M.state = function () {
      var list = M.ctx ? M.ctx.list : [];
      if (!list.length) { return { kind: 'measuring', windows: 0 }; }
      var last = list[list.length - 1], prev = list[list.length - 2], towns = last.towns;
      if (prev && last.cls === 'stall' && prev.cls === 'stall') { return { kind: 'unclear', towns: towns }; }
      var ns = [];
      for (var i = 0; i < list.length; i++) { if (list[i].cls !== 'stall') { ns.push(list[i]); } }
      var s1 = ns[ns.length - 1], s2 = ns[ns.length - 2];
      if (s1 && s2 && s1.cls === 'slow' && s2.cls === 'slow') {
         var low = best(list, Math.min(s1.tier, s2.tier));
         return { kind: 'slow', n: s1.all, towns: towns, lower: low.tier >= M.MIN ? Math.min(low.tier, M.MAX) : null };
      }
      var top = best(list);
      if (top.tier >= M.MIN) {
         return { kind: 'tier', tier: Math.min(top.tier, M.MAX), next: top.tier + M.STEP <= M.MAX ? top.tier + M.STEP : null,
                  all: top.all, towns: towns };
      }
      if (s1 && s1.share < M.MIN) { return { kind: 'under10', all: s1.all, towns: towns }; }
      return { kind: 'measuring', windows: list.length, towns: towns };
   };

   M.tierText = function (s) {
      var each = s.towns > 1;
      var P = each ? 'Recommended for each town on this PC: ' : 'Recommended for this town on this PC: ';
      function count(n) { return n + (n === 1 ? ' hearthling' : ' hearthlings'); }
      function inAll(n) { return n + ' hearthlings in all, ' + s.towns + ' towns'; }
      if (s.kind === 'unclear') { return P + 'unclear (the game stopped for over a second in recent measurements)'; }
      if (s.kind === 'under10') { return P + 'not yet measured at 10' + (each ? ' (' + inAll(s.all) + ')' : ''); }
      if (s.kind === 'slow') {
         var now = 'running slow with ' + (each ? s.n + ' hearthlings in all (' + s.towns + ' towns)' : count(s.n)) + ' in the last slow measurement';
         return P + (s.lower ? s.lower + ' (ran well here); ' + now : now + '; no smaller size measured here');
      }
      if (s.kind === 'tier') {
         return P + s.tier + ' for now' + (each ? ' (ran well with ' + inAll(s.all) + ')' : '')
            + (s.next ? '. Next step to try: ' + s.next + ' (not tested)' : '');
      }
      return P + 'measuring...';
   };

   function reject(why) {
      M.rejected++;
      M.rejectRun++;
      M.why[why] = (M.why[why] || 0) + 1;
   }

   // ── the projection (v1139_tiers=false), unchanged from 0.98 ──────────────────────────────────────────────────
   // one measurement, or null when it does not count
   M.sample = function (w0, tick, w1) {
      if (!w0 || !w1 || !tick || w0.ok_n !== 1 || w1.ok_n !== 1 || tick.ok_n !== 1) { return null; }
      if (!M.shown(w0) || !M.shown(w1)) { return null; }
      if (!(w1.speed >= 1) || w0.speed !== w1.speed) { return null; }
      var a = M.load(w0), b = M.load(w1);
      if (!(b.n >= M.MIN_CITIZENS) || a.n !== b.n || a.towns !== b.towns) { return null; }
      if (!(tick.ticks > 0) || !(tick.busy_pct > 0)) { return null; }
      return { speed: w1.speed, per: (M.budget ? M.work(tick) : tick.busy_pct) / b.n, towns: b.towns };
   };

   M.load = function (w) {
      if (w.mp === 1 && w.citizens_all > 0 && w.towns >= 1) { return { n: w.citizens_all, towns: w.towns }; }
      return { n: w.citizens, towns: 1 };
   };

   // the work of one game loop in ms; a period that was not measured counts as LOOP_MS
   M.work = function (tick) {
      return (tick.period_ms > 0 ? tick.period_ms : M.LOOP_MS) * tick.busy_pct / 100;
   };

   M.limit = function () {
      return M.budget ? M.BUDGET_MS : M.TARGET_PCT;
   };

   M.add = function (s) {
      var key = String(s.speed);
      var list = M.samples[key] || (M.samples[key] = []);
      list.push(s.per);
      while (list.length > M.KEEP) { list.shift(); }
      M.counts[key] = (M.counts[key] || 0) + 1;
      M.towns = s.towns >= 1 ? s.towns : 1;
   };

   function middle(list) {
      var a = list.slice().sort(function (x, y) { return x - y; });
      var h = Math.floor(a.length / 2);
      return a.length % 2 ? a[h] : (a[h - 1] + a[h]) / 2;
   }

   M.recommend = function (speed) {
      var list = M.samples[String(speed)];
      if (!list || !list.length) { return null; }
      var all = Math.floor(M.limit() / middle(list));
      var n = Math.floor(all / M.towns);
      return { speed: Number(speed), n: Math.max(M.MIN, Math.min(M.MAX, n)), more: n >= M.MAX, fewer: n < M.MIN, all: all, towns: M.towns };
   };

   M.speeds = function () {
      var out = [], k;
      for (k in M.samples) { if (M.samples.hasOwnProperty(k) && M.samples[k].length) { out.push(Number(k)); } }
      return out.sort(function (x, y) { return x - y; });
   };

   M.main = function () {
      var speeds = M.speeds(), top = null;
      for (var i = 0; i < speeds.length; i++) {
         var n = M.counts[String(speeds[i])] || 0;
         if (top === null || n >= (M.counts[String(top)] || 0)) { top = speeds[i]; }
      }
      return top;
   };

   M.oldText = function () {
      var speed = M.main();
      if (speed === null) { return 'Recommended for this town on this PC: measuring...'; }
      var r = M.recommend(speed);
      var number = r.more ? r.n + ' or more' : (r.fewer ? 'fewer than ' + r.n : 'about ' + r.n);
      if (r.towns > 1) {
         return 'Recommended for each town on this PC: ' + number + ' (' + r.all + ' hearthlings in all, ' + r.towns + ' towns)';
      }
      return 'Recommended for this town on this PC: ' + number;
   };

   // ── the line ─────────────────────────────────────────────────────────────────────────────────────────────────
   M.text = function () {
      return M.tiers ? M.tierText(M.state()) : M.oldText();
   };

   // a multiplayer world whose line this player does not get (a guest, or V-1184 off)
   M.hidden = function () {
      return M.mp === 1 && !(M.mpLine && M.host === 1);
   };

   M.inWorld = function () {
      return typeof App !== 'undefined' && !!App.gameView && !document.getElementById('titlescreen');
   };

   // the game keeps one settings view and hides it on OK and Cancel; a hidden element has no box
   M.visible = function (el) {
      return !(el.offsetWidth === 0 && el.offsetHeight === 0);
   };

   var _open = false;
   // keeps the line under the slider while the settings window shows it in a world whose line this player gets; true
   // when it is there
   M.ensure = function () {
      var anchor = document.getElementById(ANCHOR_ID);
      var hint = document.getElementById(HINT_ID);
      if (!anchor || !anchor.parentNode || !M.inWorld() || M.hidden()) {
         if (hint && hint.parentNode) { hint.parentNode.removeChild(hint); }
         _open = false;
         return false;
      }
      if (!hint) {
         hint = document.createElement('div');
         hint.id = HINT_ID;
         hint.style.cssText = 'clear: both; padding-top: 4px; font-size: 13px; opacity: 0.85;';
         anchor.parentNode.appendChild(hint);
      }
      if (M.tiers) {
         // the window was opened: the speed, world and roster as they are now
         var vis = M.visible(anchor);
         if (vis && !_open) { M.refresh(); }
         _open = vis;
         if (!vis) { return true; }
         var s = M.state(), tt = M.tierText(s);
         if (hint.textContent !== tt) { hint.textContent = tt; }
         if (!_line && s.kind !== 'measuring') {
            _line = true;
            raw('[aoc] V1139 LINE #1 the line under the max-hearthlings slider shows: ' + tt);
         }
         if (!_deliveredMp && M.mp === 1 && s.kind !== 'measuring') {
            _deliveredMp = true;
            raw('[aoc] V1184 DELIVERED #1 the host of a multiplayer world gets the line for ' + s.towns + ' town(s): ' + tt);
         }
         return true;
      }
      var t = M.oldText();
      if (hint.textContent !== t) { hint.textContent = t; }
      if (!_delivered && M.speeds().length) {
         _delivered = true;
         raw('[aoc] V1139 DELIVERED #1 the line under the max-hearthlings slider shows: ' + t);
         if (M.budget) {
            raw('[aoc] V1183 DELIVERED #1 the recommended number counts ' + middle(M.samples[String(M.main())]).toFixed(3)
               + ' ms of work per game loop for one hearthling against a budget of ' + M.BUDGET_MS + ' ms');
         }
      }
      // its own once: the world may become a multiplayer one after the first receipt
      if (!_deliveredMp && M.mp === 1 && M.speeds().length) {
         _deliveredMp = true;
         raw('[aoc] V1184 DELIVERED #1 the host of a multiplayer world gets the line for ' + M.towns + ' town(s): ' + t);
      }
      return true;
   };

   function call(name, args, cb, waitMs) {
      var done = false;
      function finish(v) { if (!done) { done = true; cb(v); } }
      try {
         radiant.call.apply(radiant, [name].concat(args || [])).done(finish).fail(function () { finish(null); });
      } catch (e) { finish(null); }
      setTimeout(function () { finish(null); }, waitMs || 10000);
   }

   function seen(w) {
      M.mp = w.mp === 1 ? 1 : (w.mp === 0 ? 0 : -1);
      M.host = w.host === 1 ? 1 : (w.host === 0 ? 0 : -1);
   }

   var _refreshing = false;
   // one world read when the settings window opens
   M.refresh = function () {
      if (_refreshing || !M.inWorld()) { return; }
      _refreshing = true;
      M.refreshes++;
      call('aoc:diag_world', [], function (w) {
         _refreshing = false;
         if (!w || w.ok_n !== 1) { return; }
         seen(w);
         M.observe(w);
      });
   };

   var _busy = false;
   var _firstWindow = false;
   // one measurement: the world, the server thread over the window, the world again
   M.measure = function (done) {
      done = done || function () {};
      if (_busy || !M.inWorld()) { done(null); return; }
      _busy = true;
      call('aoc:diag_world', [], function (w0) {
         if (!w0 || w0.ok_n !== 1) {
            _busy = false;
            if (M.tiers) { reject('world_read'); }
            done(null);
            return;
         }
         seen(w0);
         if (!M.shown(w0)) { _busy = false; if (M.tiers) { reject('not_shown'); } else { M.rejected++; } done(null); return; }
         if (M.tiers) { M.observe(w0); }
         // paused: nothing to measure, and no window is opened on the game loop
         if (!(w0.speed >= 1)) { _busy = false; if (M.tiers) { reject('paused'); } else { M.rejected++; } done(null); return; }
         var secs = M.tiers ? M.TIER_WINDOW_S : M.WINDOW_S;
         call('aoc:diag_tick', [secs], function (tick) {
            call('aoc:diag_world', [], function (w1) {
               _busy = false;
               M.last = { w0: w0, tick: tick, w1: w1 };
               if (!M.tiers) {
                  var s = M.sample(w0, tick, w1);
                  if (s) { M.add(s); M.measured++; } else { M.rejected++; }
                  done(s);
                  return;
               }
               if (w1 && w1.ok_n === 1) { seen(w1); M.observe(w1); }
               var win = M.window(w0, tick, w1);
               if (!win.ok) { reject(win.why); done(null); return; }
               if (!M.record(win)) { reject('too_soon'); done(null); return; }
               M.measured++;
               M.rejectRun = 0;
               if (!_firstWindow) {
                  _firstWindow = true;
                  raw('[aoc] V1139 DELIVERED #1 a measurement counted at game speed ' + win.speed + ': ' + win.all + ' hearthlings'
                     + (win.towns > 1 ? ' in ' + win.towns + ' towns' : '') + ', loop ' + r1(win.period) + ' ms, game clock '
                     + r1(win.pace) + ' %, core work ' + r1(win.work) + ' ms per loop (' + win.cls
                     + '); the line names a size only after ' + M.NEED + ' windows at it');
               }
               done(win);
            });
         }, (secs + 15) * 1000);
      });
   };

   // how long until the next measurement
   M.wait = function (s) {
      if (!M.tiers) {
         return (s || M.hidden()) ? M.EVERY_MS : M.RETRY_MS;
      }
      if (M.hidden()) { return M.EVERY_MS; }
      if (!s) { return M.rejectRun <= M.RETRY_MAX ? M.RETRY_MS : M.COLLECT_MS; }
      return atTier(M.ctx ? M.ctx.list : [], s.tier).length < M.NEED ? M.COLLECT_MS : M.EVERY_MS;
   };

   function loop() {
      M.measure(function (s) { setTimeout(loop, M.wait(s)); });
   }
   M._loop = loop;

   function start() {
      var timer = setInterval(function () {
         try {
            M.ensure();
         } catch (e) {
            clearInterval(timer);
            log('FAULT settings line: ' + e);
         }
      }, 500);
      setTimeout(loop, M.FIRST_MS);
      if (M.tiers) {
         log('INSTALLED (Settings > Gameplay: under the max-hearthlings slider, the size in steps of five this town was measured running well at in this session)');
         raw('[aoc] PATCH v1139_tiers INSTALLED (the line names a step of five held in ' + M.GOOD_OF + ' of ' + M.NEED
            + ' clean windows at the current speed, loop at most ' + M.PERIOD_MS + ' ms and game clock at least ' + M.PACE_PCT + ' %, never a projection)');
         raw('[aoc] PATCH v1183_fix SKIPPED (superseded by v1139_tiers: the line names a measured size; the core work per loop is context only)');
      } else {
         log('INSTALLED (Settings > Gameplay: a recommended number of hearthlings for this town under the max-hearthlings slider, measured in this session; single player)');
         raw('[aoc] PATCH v1139_tiers SKIPPED (kill switch mods.aoc.v1139_tiers=false: the number is projected from the measurements, as in 0.98)');
         raw('[aoc] PATCH v1183_fix ' + (M.budget
            ? 'INSTALLED (the recommended number of hearthlings counts the work of one game loop against ' + M.BUDGET_MS + ' ms, where towns start to run behind their clock)'
            : 'SKIPPED (kill switch mods.aoc.v1183_fix=false: the number counts ' + M.TARGET_PCT + ' % of the server thread, as before)'));
      }
      raw('[aoc] PATCH v1184_fix ' + (M.mpLine
         ? 'INSTALLED (the recommended number also shows for the host of a multiplayer world: all connected players\' hearthlings, one number per town)'
         : 'SKIPPED (kill switch mods.aoc.v1184_fix=false: no line in a multiplayer world, as before)'));
   }
   M._start = start;

   $(document).ready(function () {
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc')
         .done(function (o) {
            var cfg = (o && typeof o === 'object' && o['mods.aoc'] && typeof o['mods.aoc'] === 'object') ? o['mods.aoc'] : {};
            if (cfg.patches_enabled === false) {
               log('SKIPPED (patches_enabled=false)');
               raw('[aoc] PATCH v1139_tiers SKIPPED (patches_enabled=false)');
               raw('[aoc] PATCH v1183_fix SKIPPED (patches_enabled=false)');
               raw('[aoc] PATCH v1184_fix SKIPPED (patches_enabled=false)');
               return;
            }
            if (cfg.v1139_fix === false) {
               log('SKIPPED (kill switch mods.aoc.v1139_fix=false)');
               raw('[aoc] PATCH v1139_tiers SKIPPED (kill switch mods.aoc.v1139_fix=false: no line)');
               raw('[aoc] PATCH v1183_fix SKIPPED (kill switch mods.aoc.v1139_fix=false: no line to count for)');
               raw('[aoc] PATCH v1184_fix SKIPPED (kill switch mods.aoc.v1139_fix=false: no line to show)');
               return;
            }
            M.tiers = cfg.v1139_tiers !== false;
            M.budget = cfg.v1183_fix !== false;
            M.mpLine = cfg.v1184_fix !== false;
            start();
         })
         .fail(function () {
            log('SKIPPED (configuration request failed)');
            raw('[aoc] PATCH v1139_tiers SKIPPED (configuration request failed)');
            raw('[aoc] PATCH v1183_fix SKIPPED (configuration request failed)');
            raw('[aoc] PATCH v1184_fix SKIPPED (configuration request failed)');
         });
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd3fe3d6 */
