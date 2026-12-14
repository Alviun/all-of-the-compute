(window._aocUiEntries = window._aocUiEntries || []).push('perf_probe');
// UI telemetry for the native task-manager and engine-counter streams. Engine
// AI counters are windowed, so accumulate every publish before the server
// takes benchmark deltas. The watchdog uses requestAnimationFrame only as a
// compositor sensor and setInterval as its independent clock. Failures must
// not affect the game UI. ES5 only for the embedded browser.

(function () {
   'use strict';

   var REPORT_INTERVAL_MS = 10000;
   var MAX_CONSECUTIVE_FAILS = 3;
   // Keep reporting after bridge errors because the response also carries the
   // benchmark completion signal used to exit the process.
   var BACKOFF_INTERVAL_MS = 30000;

   var probe = {
      // Keep setup, subscription, and completed startup as separate states so
      // retries never duplicate native stream subscriptions.
      starting: false,
      subscribed: false,
      started: false,
      fails: 0,

      // Task-manager bucket aggregation.
      bucketSum: {},
      bucketMax: {},
      bucketSamples: 0,

      // Latest engine-counter snapshots.
      countersServer: null,
      countersClient: null,

      // Cumulative AI sums; raw values are windowed per engine publish.
      aiSums: { thinks: 0, runs: 0, aborts: 0, publishes: 0 },

      // `frames` resets per report; `framesTotal` is the watchdog's monotonic input.
      frames: 0,
      framesTotal: 0,
      windowStart: 0,
      // Largest rAF-to-rAF gap in the current window (ms); resets per report.
      lastRafTs: 0,
      maxRafGapMs: 0,

      // Live totals from the engine error browsers; -1 = trace never attached.
      errServer: -1,
      errClient: -1,

      // V-083 transport ledger: every report carries a monotonic seq and
      // the run id; failed sends are retried with the SAME immutable
      // payload (marked late=1) and the final verdict proves coverage.
      seq: 0,
      // V-083 final form: the ledger id is BOUND to run nonce + a
      // server-assigned reporter generation ('<nonce>.g<N>'). Until the
      // open handshake resolves, payloads queue unsent; the legacy
      // 'sess' id remains only as a timeout fallback, which the verdict
      // parser treats as INCONCLUSIVE (unbound ledger).
      ledgerId: 'sess' + Date.now(),
      ledgerReady: false,
      ledgerNonce: 'none',
      ledgerGen: 0,
      // Transport retry state lives OUTSIDE the payloads: a payload is
      // IMMUTABLE after creation and every retry resends the exact same
      // object bytes. retryMeta[seq] = { late: 1, attempts: n }.
      retryMeta: {},
      pending: [],          // FIFO of unacked payloads, oldest first
      ackedSeqs: {},        // seq -> true (client-side view of acks)
      ackedCount: 0,
      dupAcks: 0,
      ledgerClosed: false
   };

   function countFrame() {
      // maxRafGapMs (G-320 item 3): largest gap between two rAF callbacks in
      // the current report window -- a direct CEF-side stall measure. Pure
      // Date.now() diff; no bridge calls at page eval (M13).
      var now = Date.now();
      if (probe.lastRafTs) {
         var gap = now - probe.lastRafTs;
         if (gap > probe.maxRafGapMs) {
            probe.maxRafGapMs = gap;
         }
      }
      probe.lastRafTs = now;
      probe.frames++;
      probe.framesTotal++;
      window.requestAnimationFrame(countFrame);
   }

   function onTaskManagerData(data) {
      if (!data || !data.counters) {
         return;
      }
      probe.bucketSamples++;
      for (var i = 0; i < data.counters.length; i++) {
         var c = data.counters[i];
         if (typeof c.time !== 'number') {
            continue;
         }
         probe.bucketSum[c.name] = (probe.bucketSum[c.name] || 0) + c.time;
         if (!(c.name in probe.bucketMax) || c.time > probe.bucketMax[c.name]) {
            probe.bucketMax[c.name] = c.time;
         }
      }
   }

   // G-730: a dropped key is unobserved, never zero. Above the entry limit
   // the zero-valued engine keys are no longer omitted: they ride in ONE
   // string field (sperf_zero_engine_keys) of the same row, so the payload
   // stays bounded (<= limit numeric entries + 2) and every key stays
   // observed. The log row about compaction is deduplicated: once per
   // change of shape, at most once per minute.
   var COMPACT = { lastSig: '', lastAt: 0, MIN_GAP_MS: 60000, MAX_CHARS: 16384 };
   function snapshotCounters(data) {
      // Data is an array of {name, value, type}. Preserve zeroes because zero
      // and missing have different meanings. set_performance_counter prefixes
      // names with the module, so our counters contain `aoc`.
      var KEEP_ALL_LIMIT = 512;
      var out = {};
      var zeroNames = [];
      var keepAll = (data.length <= KEEP_ALL_LIMIT);
      for (var i = 0; i < data.length; i++) {
         var d = data[i];
         if (typeof d.value !== 'number') {
            continue;
         }
         var ours = (typeof d.name === 'string' && d.name.indexOf('aoc') !== -1);
         if (keepAll || ours || d.value !== 0) {
            out[d.name] = d.value;
         } else {
            zeroNames.push(d.name);
         }
      }
      if (zeroNames.length > 0) {
         var joined = zeroNames.join(',');
         var truncated = 0;
         if (joined.length > COMPACT.MAX_CHARS) {
            // G-731: names beyond the cap are unobserved, not zero -- say so
            // in a numeric field so no row can be read as a complete zero list.
            var cut = joined.lastIndexOf(',', COMPACT.MAX_CHARS);
            joined = joined.substring(0, cut > 0 ? cut : COMPACT.MAX_CHARS);
            truncated = zeroNames.length - joined.split(',').length;
         }
         out['sperf_dropped_zero_counters'] = zeroNames.length;   // compacted count, NOT a loss flag (name kept for old parsers)
         out['sperf_zero_engine_keys'] = joined;
         out['sperf_zero_keys_unobserved'] = truncated;            // > 0 means names were cut from the string
         // Time-throttled only: the zero-key count fluctuates every publish
         // (R307: 81 shape-change rows in two minutes), so shape is reported
         // in the row text but never re-arms the log by itself.
         var sig = data.length + ':' + zeroNames.length;
         var now = Date.now();
         if ((now - COMPACT.lastAt) >= COMPACT.MIN_GAP_MS) {
            COMPACT.lastSig = sig;
            COMPACT.lastAt = now;
            try {
               radiant.call('radiant:browser_log',
                  '[aoc] PERFCOUNTERS COMPACT (' + data.length + ' > ' + KEEP_ALL_LIMIT + '): ' + zeroNames.length + ' zero-valued engine keys carried in sperf_zero_engine_keys (observed as 0, not dropped)');
            } catch (e) {}
         }
      }
      return out;
   }

   function accumulateAiCounters(data) {
      // One callback per engine publish makes these sums exact.
      for (var i = 0; i < data.length; i++) {
         var d = data[i];
         if (typeof d.value !== 'number') {
            continue;
         }
         if (d.name === 'ai:ExecutionUnit:num_thinks') {
            probe.aiSums.thinks += d.value;
         } else if (d.name === 'ai:ExecutionUnit:num_runs') {
            probe.aiSums.runs += d.value;
         } else if (d.name === 'ai:ExecutionUnit:num_aborts') {
            probe.aiSums.aborts += d.value;
         }
      }
      probe.aiSums.publishes++;
   }

   // Detect compositor, readiness, and routing stalls. During benchmarks only,
   // first nudge the route and then escalate to the native browser reload path.
   // Persist the reload count because a reload replaces this page instance.
   var WD = {
      TICK_MS: 10000,
      READINESS_STALL_MS: 30000,
      MIN_FRAMES_PER_TICK: 5,       // healthy = ~300/10s (ui_fps==30)
      BAD_TICKS_BEFORE_NUDGE: 2,    // ~20s confirmed stall before soft heal
      NUDGE_GRACE_TICKS: 3,         // ~30s after nudge before escalating
      RELOAD_MIN_SPACING_MS: 30000,
      // V-085: SPEC.md:29-36 allows at most TWO browser reloads per
      // run; the old value 3 broke the cap.
      MAX_RELOADS: 2,
      COUNTER_STALE_MS: 600000,     // forget counters from a previous run
      CONFIG_KEY: 'mods.aoc.ui_heal',
      BENCH_KEY: 'mods.aoc.benchmark',
      HEAL_KEY: 'mods.aoc.ui_heal_enabled',
      // Observation-only unless BOTH the benchmark flag and the explicit
      // heal opt-in are set. The 2026-08-24 libcef crash class (8 dumps,
      // one shared native path) clustered in boots where heal actions
      // could fire; until that class is cleared, healing must be a
      // per-run decision, never a benchmark default.
      healingAllowed: false,
      loadedAt: Date.now(),
      interval: null,
      lastFramesTotal: 0,
      badTicks: 0,
      ticksSinceNudge: -1,          // -1 = no nudge issued yet
      callFails: 0,
      rawReloaded: false,
      baseHeals: 0,                 // persisted reload count read at arm
      healsIssued: 0,               // nudges+reloads issued this page life
      lastVerdict: 'ok'
   };

   function wdLog(msg) {
      var line = '[aoc ui_watchdog] ' + msg;
      try { console.log(line); } catch (e) {}
      // Use the same browser-log route as the stock window.onerror handler.
      try { radiant.call('radiant:browser_log', line); } catch (e2) {}
   }

   function armWatchdog() {
      if (WD.interval) {
         return;
      }
      WD.lastFramesTotal = probe.framesTotal;
      // Restore reload attempts made by earlier page instances in this run.
      // The response uses the full dotted key, which is absent on first use.
      try {
         radiant.call('radiant:get_config', WD.CONFIG_KEY)
            .done(function (o) {
               var rec = o && o[WD.CONFIG_KEY];
               // V-085: the reload ledger is BOUND to the run nonce. A
               // record from another run (different/missing nonce) or a
               // stale one never leaks into this run's cap.
               if (rec && typeof rec.n === 'number' && typeof rec.t === 'number'
                     && (Date.now() - rec.t) <= WD.COUNTER_STALE_MS
                     && typeof rec.nonce === 'string'
                     && rec.nonce === probe.ledgerNonce) {
                  WD.baseHeals = rec.n;
                  wdLog('reload ledger restored n=' + rec.n + ' (nonce match)');
               } else if (rec && typeof rec.n === 'number') {
                  wdLog('reload ledger ignored (foreign/stale nonce; V-085)');
               }
            });
      } catch (e) {}
      // Fail closed: healing needs the benchmark flag AND the explicit
      // ui_heal_enabled opt-in; either missing leaves observation-only.
      try {
         radiant.call('radiant:get_config', WD.BENCH_KEY)
            .done(function (o) {
               var isBench = (o && o[WD.BENCH_KEY]) === true;
               if (!isBench) {
                  wdLog('recovery disabled; observing only');
                  return;
               }
               radiant.call('radiant:get_config', WD.HEAL_KEY)
                  .done(function (o2) {
                     WD.healingAllowed = (o2 && o2[WD.HEAL_KEY]) === true;
                     wdLog('recovery ' + (WD.healingAllowed
                        ? 'enabled (benchmark + ui_heal_enabled opt-in)'
                        : 'disabled; observing only (ui_heal_enabled not set)'));
                  });
            });
      } catch (e2) {}
      WD.interval = setInterval(checkOnce, WD.TICK_MS);   // Keep an independent clock; do not use rAF.
      wdLog('armed');
   }

   function checkOnce() {
      try {
         // Use a direct RPC so the check still works when Ember traces stall.
         radiant.call('aoc:get_ui_watch_state')
            .done(function (state) {
               WD.callFails = 0;
               evaluate(state || {});
            })
            .fail(function () {
               WD.callFails++;
               // If the bridge is dead, use one raw reload after three failures,
               // but only under the same benchmark healing gate. rawReloaded is
               // per page instance and the ledger cannot be booked without the
               // bridge, so the cross-instance cap lives in localStorage: at
               // most MAX_RELOADS raw reloads per COUNTER_STALE_MS window, or
               // the loop reload->fail->reload runs unbounded (observed
               // 2026-08-24, boots with repeated arms).
               if (WD.healingAllowed && WD.callFails === 3 && !WD.rawReloaded) {
                  WD.rawReloaded = true;
                  var rawOk = false;
                  try {
                     var raw = JSON.parse(localStorage.getItem('aoc_wd_raw') || '{}');
                     var rn = (typeof raw.n === 'number') ? raw.n : 0;
                     var rt = (typeof raw.t === 'number') ? raw.t : 0;
                     if (rt > 0 && (Date.now() - rt) > WD.COUNTER_STALE_MS) {
                        rn = 0;
                     }
                     if (rn < WD.MAX_RELOADS) {
                        localStorage.setItem('aoc_wd_raw',
                           JSON.stringify({ n: rn + 1, t: Date.now() }));
                        rawOk = true;
                     } else {
                        wdLog('raw reload refused; cross-instance cap reached (' + rn + ')');
                     }
                  } catch (eL) {
                     // No storage: fail closed, never reload uncounted.
                     wdLog('raw reload refused; no cap storage available');
                  }
                  if (rawOk) {
                     wdLog('RPC failed three times; using location.reload() fallback');
                     try { location.reload(); } catch (e) {}
                  }
               }
            });
      } catch (e) {
         // Without the Radiant bridge, JavaScript cannot recover the page.
      }
   }

   function evaluate(state) {
      var now = Date.now();

      // Measure compositor progress from the monotonic rAF counter.
      var total = probe.framesTotal;
      var frameDelta = total - WD.lastFramesTotal;
      WD.lastFramesTotal = total;

      // requestAnimationFrame legitimately pauses while the page is hidden.
      if (typeof document !== 'undefined' && document.hidden) {
         WD.badTicks = 0;
         WD.ticksSinceNudge = -1;
         WD.lastVerdict = 'hidden';
         return;
      }

      var appDefined = (typeof App !== 'undefined') && App;
      var appReady = appDefined && App._readinessDeferrals === 0;
      var readinessStalled = !appReady && (now - WD.loadedAt > WD.READINESS_STALL_MS);

      // Before camp placement, a joined game may remain on select_game_story.
      // Only game routes require a visible game screen.
      var shouldShowGame = !!state.game_joined &&
                           typeof state.route === 'string' &&
                           state.route.indexOf('game') === 0;

      var routingStalled = false;
      if (shouldShowGame && appReady && App.gameView && App.gameView.elementId) {
         routingStalled = !$('#' + App.gameView.elementId).is(':visible');
      }

      var compositorStalled = shouldShowGame && frameDelta < WD.MIN_FRAMES_PER_TICK;

      var verdict = readinessStalled ? 'readiness_stall'
                  : routingStalled ? 'routing_stall'
                  : compositorStalled ? 'compositor_stall'
                  : 'ok';
      WD.lastVerdict = verdict;

      if (verdict === 'ok') {
         WD.badTicks = 0;
         WD.ticksSinceNudge = -1;
         return;
      }

      wdLog('verdict=' + verdict + ' frames=' + frameDelta +
            ' deferrals=' + (appDefined ? App._readinessDeferrals : 'no-App') +
            ' route=' + state.route + ' joined=' + !!state.game_joined);

      // Do not attempt recovery before the game is joined.
      if (!state.game_joined) {
         return;
      }

      // Normal play logs the verdict without mutating route or browser state.
      if (!WD.healingAllowed) {
         return;
      }

      WD.badTicks++;
      if (WD.ticksSinceNudge >= 0) {
         WD.ticksSinceNudge++;
      }

      if (verdict === 'readiness_stall') {
         // A route nudge cannot work without a RootView.
         healReload(verdict);
         return;
      }

      if (WD.badTicks >= WD.BAD_TICKS_BEFORE_NUDGE && WD.ticksSinceNudge < 0) {
         healRouteNudge();
         WD.ticksSinceNudge = 0;
      } else if (WD.ticksSinceNudge >= WD.NUDGE_GRACE_TICKS) {
         healReload(verdict);
      }
   }

   // V-085 cell seams: the injected-stall cell replaces these with
   // recorders so the full nudge->reload->cap chain can be driven
   // without touching the real browser.
   WD.nudgeAction = function () {
      radiant.call_obj('radiant.ui', 'navigate_command', 'game', {});
   };
   WD.reloadAction = function () {
      radiant.call('radiant:reload_browser');   // native F5
   };

   function healRouteNudge() {
      wdLog('heal: route nudge (navigate_command game)');
      WD.healsIssued++;
      try {
         WD.nudgeAction();
      } catch (e) {
         wdLog('route nudge failed: ' + e);
      }
   }

   function healReload(reason) {
      radiant.call('radiant:get_config', WD.CONFIG_KEY)
         .done(function (o) {
            var rec = o[WD.CONFIG_KEY] || {};
            var n = (typeof rec.n === 'number') ? rec.n : 0;
            var t = (typeof rec.t === 'number') ? rec.t : 0;
            var now = Date.now();
            if (t > 0 && (now - t) > WD.COUNTER_STALE_MS) {
               n = 0;   // stale counter from a previous run
            }
            // V-085: a record from another run's nonce never consumes
            // (or extends) THIS run's cap -- but only when THIS page has
            // an adopted nonce to compare against. While the ledger
            // handshake is unresolved (ledgerNonce 'none', typical on a
            // degraded bridge, which is exactly when heals fire) the
            // record must fail CLOSED and keep counting, or every fresh
            // page instance resets the cap and reloads run unbounded.
            if (probe.ledgerNonce !== 'none'
                  && (typeof rec.nonce !== 'string' || rec.nonce !== probe.ledgerNonce)) {
               n = 0;
            }
            if (n >= WD.MAX_RELOADS) {
               wdLog('recovery: reload skipped; attempt limit reached (' + n + ')');
               return;
            }
            if (t > 0 && (now - t) < WD.RELOAD_MIN_SPACING_MS) {
               return;   // too soon since last try
            }
            wdLog('heal: reload_browser attempt ' + (n + 1) + '/' + WD.MAX_RELOADS +
                  ' reason=' + reason);
            WD.healsIssued++;
            var fired = false;
            var go = function () {
               if (fired) {
                  return;
               }
               fired = true;
               WD.reloadAction();
            };
            // Persist the attempt before reloading, but continue if the
            // write fails. V-085: nonce-bound record.
            radiant.call('radiant:set_config', WD.CONFIG_KEY, { n: n + 1, t: now, nonce: probe.ledgerNonce })
               .done(go)
               .fail(go);
         });
   }

   // V-085 injected-stall cell (gate mods.aoc.v085_cell): drives the
   // REAL evaluate/heal chain with seamed actions -- ordered history
   // nudge -> reload -> reload, nonce-bound ledger readback, and the
   // SPEC cap (2) refusing the third reload. Never touches the real
   // browser (actions are recorders); the run's own watchdog interval
   // is paused during the cell and restored after.
   function runV085Cell() {
      var events = [];
      var savedNudge = WD.nudgeAction;
      var savedReload = WD.reloadAction;
      var savedSpacing = WD.RELOAD_MIN_SPACING_MS;
      var savedHeal = WD.healingAllowed;
      var hadInterval = !!WD.interval;
      if (WD.interval) { clearInterval(WD.interval); WD.interval = null; }
      WD.healingAllowed = true;
      WD.RELOAD_MIN_SPACING_MS = 0;
      WD.nudgeAction = function () { events.push('nudge'); };
      WD.reloadAction = function () { events.push('reload'); };
      WD.badTicks = 0;
      WD.ticksSinceNudge = -1;
      var stalledState = { game_joined: true, route: 'game' };
      var stall = function () {
         // Force frameDelta negative -> compositor_stall while joined
         // on a game route.
         WD.lastFramesTotal = probe.framesTotal + 1000;
         evaluate(stalledState);
      };
      var finish = function () {
         radiant.call('radiant:get_config', WD.CONFIG_KEY)
            .done(function (o) {
               var rec = (o && o[WD.CONFIG_KEY]) || {};
               var history = events.join(',');
               var pass = (history === 'nudge,reload,reload')
                  && rec.n === 2 && rec.nonce === probe.ledgerNonce;
               wdLog('V085CELL ' + (pass ? 'PASS' : 'FAIL')
                  + ' history=[' + history + '] ledger_n=' + rec.n
                  + ' nonce_match=' + (rec.nonce === probe.ledgerNonce)
                  + ' cap=' + WD.MAX_RELOADS
                  + ' (tredje reloaden vagrad av SPEC-capen)');
               WD.nudgeAction = savedNudge;
               WD.reloadAction = savedReload;
               WD.RELOAD_MIN_SPACING_MS = savedSpacing;
               WD.healingAllowed = savedHeal;
               WD.badTicks = 0;
               WD.ticksSinceNudge = -1;
               if (hadInterval && !WD.interval) {
                  WD.interval = setInterval(checkOnce, WD.TICK_MS);
               }
            });
      };
      // Tick sequence: 2 stalls -> nudge; 3 grace ticks -> reload 1;
      // next tick -> reload 2; next tick -> capped. The reload path is
      // async (config round trips), so steps are spaced out.
      var steps = [stall, stall, stall, stall, stall, stall, stall, stall];
      var i = 0;
      var next = function () {
         if (i < steps.length) {
            steps[i](); i++;
            setTimeout(next, 400);
            return;
         }
         finish();
      };
      next();
   }
   function runV085CellIfWanted() {
      try {
         radiant.call('radiant:get_config', 'mods.aoc.v085_cell')
            .done(function (o) {
               if (!o || o['mods.aoc.v085_cell'] !== true) { return; }
               // After arm + nonce-ledger restore have settled.
               setTimeout(runV085Cell, 20000);
            });
      } catch (e) {}
   }

   function wrapSaveCall() {
      if (typeof radiant === 'undefined' || typeof radiant.call !== 'function' || radiant._sperfSaveWrap) {
         setTimeout(wrapSaveCall, 2000);
         return;
      }
      radiant._sperfSaveWrap = true;
      var oldCall = radiant.call;
      radiant.call = function () {
         var fn = arguments[0];
         var ret = oldCall.apply(this, arguments);
         if (fn === 'radiant:client:save_game' && ret && typeof ret.done === 'function') {
            var t0 = Date.now();
            try { oldCall('radiant:browser_log', '[aoc] SAVEFREEZE start'); } catch (e) {}
            ret.done(function () {
               var ms = Date.now() - t0;
               probe.lastSaveFreezeMs = ms;
               try { oldCall('radiant:browser_log', '[aoc] SAVEFREEZE done ms=' + ms); } catch (e2) {}
            });
         }
         return ret;
      };
   }

   function countTracerUris() {
      try {
         if (radiant._tracerMap) { return Object.keys(radiant._tracerMap).length; }
      } catch (e) {}
      return -1;
   }

   function countTraceHandles() {
      // Count trace handles, not just distinct URIs.
      try {
         if (!radiant._tracerMap) { return -1; }
         var n = 0;
         for (var k in radiant._tracerMap) {
            if (!radiant._tracerMap.hasOwnProperty(k)) { continue; }
            var tr = radiant._tracerMap[k];
            if (tr && tr._traces && typeof tr._traces.length === 'number') {
               n += tr._traces.length;
            }
         }
         return n;
      } catch (e2) {}
      return -1;
   }

   function report() {
      var now = Date.now();
      var windowS = (now - probe.windowStart) / 1000;
      if (windowS <= 0) {
         return;
      }

      var payload = {
         window_s: Math.round(windowS * 10) / 10,
         samples: probe.bucketSamples,
         ui_fps: Math.round(probe.frames / windowS),
         // Largest rAF gap this window; direct CEF stall measure (G-320).
         max_raf_gap_ms: probe.maxRafGapMs,
         ui_watch: WD.lastVerdict,
         ui_ok: (WD.lastVerdict === 'ok') ? 1 : 0,
         heals: WD.baseHeals + WD.healsIssued,
         ai_sums: {
            thinks: probe.aiSums.thinks,
            runs: probe.aiSums.runs,
            aborts: probe.aiSums.aborts,
            publishes: probe.aiSums.publishes
         },
         // A Tracer is shared per URI and owns multiple handles in `_traces`.
         // Report both values; URI count alone cannot expose same-URI leaks.
         // Read the map directly because get_tracer_map_stats resets counters.
         tracer_uris_live: countTracerUris(),
         trace_handles_live: countTraceHandles(),
         // Report each measured save duration once.
         save_freeze_ms: (probe.lastSaveFreezeMs || 0),
         // Engine error-browser totals (-1 until the traces attach).
         err_server: probe.errServer,
         err_client: probe.errClient
      };
      probe.lastSaveFreezeMs = 0;

      if (probe.bucketSamples > 0) {
         var avg = {};
         for (var name in probe.bucketSum) {
            avg[name] = Math.round((probe.bucketSum[name] / probe.bucketSamples) * 100) / 100;
         }
         payload.buckets = avg;
         payload.buckets_max = probe.bucketMax;
      }

      if (probe.countersServer) {
         payload.counters_server = probe.countersServer;
      }
      if (probe.countersClient) {
         payload.counters_client = probe.countersClient;
      }

      // Reset the report window.
      probe.bucketSum = {};
      probe.bucketMax = {};
      probe.bucketSamples = 0;
      probe.frames = 0;
      probe.maxRafGapMs = 0;
      probe.windowStart = now;

      // V-083: enqueue the immutable payload with its ledger envelope and
      // let the transport drain oldest-first. A failed send keeps the
      // exact payload pending (marked late on retries) instead of
      // silently dropping the window.
      probe.seq++;
      // Immutable from here on: retries resend this exact object.
      payload.ledger = { id: probe.ledgerId, seq: probe.seq, late: 0 };
      probe.pending.push(payload);
      sendPending();
   }

   // V-083 final form: bind the ledger to run nonce + server-assigned
   // reporter generation before anything is sent. Queued payloads are
   // restamped (safe: nothing has been transmitted while !ledgerReady).
   function openLedger() {
      var adopt = function (nonce, gen) {
         probe.ledgerNonce = nonce;
         probe.ledgerGen = gen;
         if (gen > 0) {
            probe.ledgerId = nonce + '.g' + gen;
            for (var i = 0; i < probe.pending.length; i++) {
               probe.pending[i].ledger.id = probe.ledgerId;
            }
         }
         probe.ledgerReady = true;
         sendPending();
      };
      try {
         radiant.call('radiant:get_config', 'mods.aoc.benchmark_run_nonce')
            .done(function (o) {
               var nonce = (o && o['mods.aoc.benchmark_run_nonce']) || 'none';
               radiant.call('aoc:v083_open_ledger', nonce)
                  .done(function (r) {
                     adopt(nonce, (r && r.gen) || 0);
                  })
                  .fail(function () { adopt(nonce, 0); });
            })
            .fail(function () { adopt('none', 0); });
      } catch (e) {
         adopt('none', 0);
      }
      // Fail-open transport, fail-closed verdict: after 10 s an unbound
      // legacy id starts sending; the parser marks such a run
      // INCONCLUSIVE instead of losing telemetry entirely.
      setTimeout(function () {
         if (!probe.ledgerReady) {
            probe.ledgerReady = true;
            sendPending();
         }
      }, 10000);
   }

   // F5 leg driver (gate mods.aoc.f5_leg): fires exactly one native
   // browser reload at T+120 s in generation 1. The reloaded context
   // opens ledger generation 2, so this never loops -- and the run then
   // carries live evidence for the V-083 generation binding, the V-085
   // nonce-bound reload ledger and the F5 arms of V-289/V-295/V-305.
   function armF5Leg() {
      try {
         radiant.call('radiant:get_config', 'mods.aoc.f5_leg')
            .done(function (o) {
               if (!o || o['mods.aoc.f5_leg'] !== true) { return; }
               var check = function () {
                  if (!probe.ledgerReady) { setTimeout(check, 2000); return; }
                  if (probe.ledgerGen >= 2) {
                     try { radiant.call('radiant:browser_log', '[aoc] F5LEG gen=' + probe.ledgerGen + ' -- ingen ny reload'); } catch (e) {}
                     return;
                  }
                  setTimeout(function () {
                     try { radiant.call('radiant:browser_log', '[aoc] F5LEG firing reload_browser (gen=' + probe.ledgerGen + ')'); } catch (e) {}
                     try { radiant.call('radiant:reload_browser'); } catch (e2) {}
                  }, 120000);
               };
               check();
            });
      } catch (eF5) {}
   }

   // V-083 final coverage verdict, on a server-visible log path.
   // onFlushed (G-355 race fix): the caller may not proceed to
   // radiant:exit until the FINAL line has REACHED the server log --
   // on heavy saves the exit otherwise wins the race against the
   // browser_log RPC and the ledger is silently truncated. The callback
   // fires on RPC done/fail, or after a 5 s fallback.
   function emitLedgerVerdict(onFlushed) {
      var flushed = false;
      var proceed = function () {
         if (flushed) { return; }
         flushed = true;
         if (typeof onFlushed === 'function') { onFlushed(); }
      };
      if (probe.ledgerClosed) { proceed(); return; }
      probe.ledgerClosed = true;
      var gaps = [];
      for (var s = 1; s <= probe.seq; s++) {
         if (!probe.ackedSeqs[s]) { gaps.push(s); }
      }
      var late = 0;
      for (var k in probe.retryMeta) {
         if (probe.retryMeta[k] && probe.retryMeta[k].late) { late++; }
      }
      var verdict = (gaps.length === 0 && probe.pending.length === 0)
         ? 'OK' : 'INCONCLUSIVE';
      var line = 'V083LEDGER FINAL id=' + probe.ledgerId
         + ' nonce=' + probe.ledgerNonce
         + ' gen=' + probe.ledgerGen
         + ' expected=' + probe.seq
         + ' acked=' + probe.ackedCount
         + ' dup=' + probe.dupAcks
         + ' late=' + late
         + ' pending=' + probe.pending.length
         + ' gaps=' + (gaps.length ? gaps.slice(0, 8).join(',') : 'none')
         + ' verdict=' + verdict;
      try {
         radiant.call('radiant:browser_log', '[aoc] ' + line)
            .done(proceed)
            .fail(proceed);
      } catch (e) { proceed(); }
      try { console.log('[aoc] ' + line); } catch (e2) {}
      setTimeout(proceed, 5000);
   }

   // V-083 fixture (gate mods.aoc.v083_fixture): a scheduled fault per
   // seq, injected into the REAL queue against the REAL server dedupe.
   var FIX = { armed: false, faults: {}, done: false, t0: 0 };

   function fixtureVerdict() {
      if (FIX.done) { return; }
      // Poll until the queue drains: a held/delayed payload legitimately
      // sits pending for a while; the verdict is about COVERAGE, not
      // instantaneous emptiness. Hard cap 180 s from arming.
      if (probe.pending.length > 0 && (Date.now() - FIX.t0) < 180000) {
         setTimeout(fixtureVerdict, 5000);
         return;
      }
      FIX.done = true;
      var gaps = 0;
      for (var s = 1; s <= probe.seq; s++) {
         if (!probe.ackedSeqs[s]) { gaps++; }
      }
      var ok = (gaps === 0 && probe.pending.length === 0 && probe.dupAcks >= 1);
      var line = 'V083FIXTURE ' + (ok ? 'PASS' : 'FAIL')
         + ' expected=' + probe.seq + ' acked=' + probe.ackedCount
         + ' dup=' + probe.dupAcks + ' gaps=' + gaps
         + ' pending=' + probe.pending.length;
      try { radiant.call('radiant:browser_log', '[aoc] ' + line); } catch (e) {}
      try { console.log('[aoc] ' + line); } catch (e2) {}
   }

   function sendPending() {
      if (!probe.ledgerReady) { return; }
      if (probe.sending || probe.pending.length === 0) { return; }

      // Out-of-order leg: when the head payload is held, send the NEXT
      // one first; the ledger must still reach full coverage.
      if (FIX.armed && probe.pending.length > 1
            && FIX.faults[probe.pending[0].ledger.seq] === 'hold') {
         delete FIX.faults[probe.pending[0].ledger.seq];
         var held = probe.pending.shift();
         probe.pending.splice(1, 0, held);
      }

      var payload = probe.pending[0];
      probe.sending = true;

      if (FIX.armed) {
         var fault = FIX.faults[payload.ledger.seq];
         if (fault === 'reject') {
            // One simulated transport failure; the retry goes through.
            // The payload is NOT touched -- retry state is external.
            delete FIX.faults[payload.ledger.seq];
            probe.sending = false;
            markRetry(payload.ledger.seq);
            setTimeout(sendPending, 1000);
            return;
         }
         if (fault === 'delay') {
            delete FIX.faults[payload.ledger.seq];
            probe.sending = false;
            setTimeout(sendPending, 4000);
            return;
         }
         if (fault === 'dup') {
            delete FIX.faults[payload.ledger.seq];
            // Fire an extra concurrent copy; the server must dedupe it.
            try { radiant.call('aoc:report_counters', payload); } catch (e) {}
         }
      }
      radiant.call('aoc:report_counters', payload)
         .done(function (response) {
            probe.sending = false;
            var seq = payload.ledger.seq;
            if (!probe.ackedSeqs[seq]) {
               probe.ackedSeqs[seq] = true;
               probe.ackedCount++;
            }
            if (response && response.dup) { probe.dupAcks++; }
            // Ack removes exactly this payload from the queue head.
            if (probe.pending[0] === payload) { probe.pending.shift(); }
            // Drain a backlog with spacing above the server throttle gap.
            if (probe.pending.length > 0) { setTimeout(sendPending, 3200); }
            onReportDone(response);
         })
         .fail(function () {
            probe.sending = false;
            markRetry(payload.ledger.seq);
            onReportFail();
         });
   }

   // V-083: retry bookkeeping external to the immutable payloads.
   function markRetry(seq) {
      var m = probe.retryMeta[seq];
      if (!m) { m = { late: 0, attempts: 1 }; probe.retryMeta[seq] = m; }
      m.late = 1;
      m.attempts++;
   }

   // V-360 harness containment (G-709 GO): which arm authorizes the benchmark
   // exit. 'boolean' = the stock bench_done===true; 'numeric' = bench_done_n
   // === 1 AND bench_nonce equals the probe's adopted ledger nonce (a degraded
   // channel drops booleans; numbers and strings survive). Anything else,
   // including 0, a missing/foreign nonce or an unadopted ledger, is null.
   // Pure; exposed for the offline node tests. Never synthesizes app booleans.
   function aocExitArm(response, ledgerNonce) {
      if (!response || typeof response !== 'object') { return null; }
      if (response.bench_done === true) { return 'boolean'; }
      if (response.bench_done_n === 1 && typeof ledgerNonce === 'string' && ledgerNonce !== '' && ledgerNonce !== 'none'
            && typeof response.bench_nonce === 'string' && response.bench_nonce === ledgerNonce) {
         return 'numeric';
      }
      return null;
   }
   window._aocExitArm = aocExitArm;

   function onReportDone(response) {
      {
            probe.fails = 0;
            // Restore normal cadence after the bridge recovers.
            if (probe.backedOff) {
               probe.backedOff = false;
               clearInterval(probe.interval);
               probe.interval = setInterval(report, REPORT_INTERVAL_MS);
               console.log('[aoc] bridge recovered; restoring the normal report interval');
            }
            // Exit after a benchmark so automated series cannot leave a process running.
            var exitArm = aocExitArm(response, probe.ledgerNonce);
            if (exitArm && !probe.exiting) {
               probe.exiting = true;
               // Breadcrumbs (UI-race hunt 2026-08-20): in the broken
               // CEF state the bridge collapses right here -- FINAL,
               // exit RPCs and all further reports vanish together
               // while client Lua lives. These three lines localize
               // where the chain stops next time it happens.
               try { radiant.call('radiant:browser_log', '[aoc] EXITPATH bench_done mottagen arm=' + exitArm + ' nonce=' + String(probe.ledgerNonce)); } catch (eB1) {}
               // V-083 (G-355 race fix): the exit path may not begin
               // until the FINAL line has reached the server log.
               emitLedgerVerdict(function () {
               try { radiant.call('radiant:browser_log', '[aoc] EXITPATH FINAL flushad; fortsatter mot exit'); } catch (eB2) {}
               // V-111 quit fixture: instead of killing the process,
               // return to the main menu in the LIVE VM so world
               // teardown (controllers, entities, renderers, views)
               // actually runs, then let the harness read the error
               // delta. Outside every measured window by construction
               // (fires after RESULT).
               radiant.call('radiant:get_config', 'mods.aoc.v111_quit_after_bench')
                  .done(function (oq) {
                     if (oq && oq['mods.aoc.v111_quit_after_bench'] === true) {
                        try { radiant.call('radiant:browser_log', '[aoc] V111QUIT initierar return_to_main_menu (levande VM-teardown)'); } catch (eQ1) {}
                        radiant.call('radiant:client:return_to_main_menu');
                        // Title-ready probe: the shell view appears when
                        // the world is gone. Poll the DOM cheaply.
                        var qTries = 0;
                        var qCheck = setInterval(function () {
                           qTries++;
                           var atTitle = false;
                           try {
                              atTitle = $('#shellView').length > 0
                                 || (App && App.shellView && !App.gameView);
                           } catch (eQ2) {}
                           if (atTitle) {
                              clearInterval(qCheck);
                              try { radiant.call('radiant:browser_log', '[aoc] V111QUIT TITLE-READY efter ' + qTries + ' poll'); } catch (eQ3) {}
                              setTimeout(function () { radiant.call('radiant:exit'); }, 8000);
                           } else if (qTries >= 60) {
                              clearInterval(qCheck);
                              try { radiant.call('radiant:browser_log', '[aoc] V111QUIT TIMEOUT (ingen titel inom 120 s)'); } catch (eQ4) {}
                              radiant.call('radiant:exit');
                           }
                        }, 2000);
                        return;
                     }
                     proceedExitPath();
                  })
                  .fail(function () { proceedExitPath(); });
               function proceedExitPath() {
               // An optional final save runs after RESULT so it cannot affect
               // the measured window. SAVEFREEZE records its duration.
               radiant.call('radiant:get_config', 'mods.aoc.benchmark_save_at_end')
                  .done(function (o) {
                     if (o && o['mods.aoc.benchmark_save_at_end'] === true) {
                        var exited = false;
                        var exitNow = function () {
                           if (!exited) {
                              exited = true;
                              console.log('[aoc] benchmark complete; exiting after save');
                              radiant.call('radiant:exit');
                           }
                        };
                        console.log('[aoc] benchmark complete; saving before exit');
                        var d = new Date();
                        try {
                           radiant.call('radiant:client:save_game', 'sperf_bench', {
                              name: 'sperf_bench',
                              timestamp: d.getTime(),
                              time: d.toLocaleString()
                           }).done(exitNow).fail(exitNow);
                        } catch (e) {
                           exitNow();
                        }
                        // Watchdog: a hung save must never leave the process behind.
                        setTimeout(exitNow, 120000);
                     } else {
                        console.log('[aoc] benchmark complete; exiting game');
                        radiant.call('radiant:exit');
                     }
                  })
                  .fail(function () {
                     console.log('[aoc] benchmark complete; exiting game');
                     radiant.call('radiant:exit');
                  });
               }
               });
            }
      }
   }

   function onReportFail() {
      probe.fails++;
      // Keep this interval alive because it also polls `bench_done`.
      // Back off after failures but keep polling until the bridge returns.
      if (probe.fails === MAX_CONSECUTIVE_FAILS && !probe.backedOff) {
         probe.backedOff = true;
         clearInterval(probe.interval);
         probe.interval = setInterval(report, BACKOFF_INTERVAL_MS);
         console.log('[aoc] report failures; retrying every '
            + (BACKOFF_INTERVAL_MS / 1000) + 's while exit polling remains active');
      }
   }

   function start() {
      if (probe.started) {
         return;
      }
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(start, 2000);
         return;
      }
      // Block reentry while setup is running. Duplicating native profiler
      // subscriptions is unsafe, while a failed setup still needs to retry.
      if (probe.starting) {
         return;
      }
      probe.starting = true;
      probe.windowStart = Date.now();

      // V-083: bind the transport ledger to nonce + generation before
      // the first payload leaves the queue.
      openLedger();
      armF5Leg();

      // V-083 fixture arming: schedule one fault per early seq and a
      // verdict once the queue must have drained.
      try {
         radiant.call('radiant:get_config', 'mods.aoc.v083_fixture')
            .done(function (o) {
               if (o && o['mods.aoc.v083_fixture'] === true && !FIX.armed) {
                  FIX.armed = true;
                  FIX.t0 = Date.now();
                  FIX.faults = { 2: 'reject', 3: 'delay', 4: 'dup', 5: 'hold' };
                  try { console.log('[aoc] V083FIXTURE armed (reject/delay/dup/hold on seq 2-5)'); } catch (e) {}
                  setTimeout(fixtureVerdict, 90000);
               }
            });
      } catch (eF) {}

      // Subscribe to each optional stream independently. Mark startup complete
      // only after the mandatory reporting interval exists.
      var subscribe = function (name, fn) {
         try {
            fn();
         } catch (e) {
            console.log('[aoc] telemetry stream "' + name + '" unavailable: ' + e);
         }
      };

      // Once native streams are subscribed, retries may recreate only the
      // reporting interval. Re-subscribing would duplicate callbacks and rAF.
      if (!probe.subscribed) {
         subscribe('task_manager', function () {
            radiant.call('radiant:get_task_manager')
               .progress(onTaskManagerData);
         });
         // V-1300: the engine builds and sends its counter stream every loop for as long as somebody is subscribed
         // (3.3 % of the server thread's work in a test boot, and a fifth of the work after the search jobs in a full
         // loop). A boot that measures loop time passes mods.aoc.harness_counter_stream=false and goes without it:
         // the PERFCOUNTERS rows then carry no server counters.
         subscribe('server_counters', function () {
            var startStream = function () {
               radiant.call('radiant:get_perf_counters')
                  .progress(function (data) {
                     probe.countersServer = snapshotCounters(data);
                     accumulateAiCounters(data);
                  });
            };
            radiant.call('radiant:get_config', 'mods.aoc.harness_counter_stream')
               .done(function (o) {
                  if (o && o['mods.aoc.harness_counter_stream'] === false) {
                     try { radiant.call('radiant:browser_log', '[aoc] HARNESS counter stream off (mods.aoc.harness_counter_stream=false): no server counters in this boot'); } catch (eL) {}
                     return;
                  }
                  startStream();
               })
               .fail(startStream);
         });
         subscribe('client_counters', function () {
            radiant.call('radiant:client:get_perf_counters')
               .progress(function (data) {
                  probe.countersClient = snapshotCounters(data);
               });
         });
         subscribe('frame_counter', function () {
            window.requestAnimationFrame(countFrame);
         });
         subscribe('v066_probe', function () {
            // Trace the transient datastore only when the matching server
            // probe is enabled. A missing store leaves normal UI untouched.
            radiant.call('radiant:get_config', 'mods.aoc.v066_probe')
               .done(function (o) {
                  if (o['mods.aoc.v066_probe'] !== true) { return; }
                  radiant.call('aoc:sperf_get_v066_probe')
                     .done(function (resp) {
                        if (!resp || !resp.store) {
                           try { radiant.call('radiant:browser_log', '[aoc] V066PROBE F2: store unavailable (probe may be disabled)'); } catch (e) {}
                           return;
                        }
                        try {
                           // The probe owns a one-shot trace and must not leave
                           // it alive after the first valid payload.
                           var trace = new RadiantTrace();
                           var answered = false;
                           trace.traceUri(resp.store, {})
                              .progress(function (data) {
                                 if (answered) { return; }
                                 answered = true;
                                 var marker = data && data.sperf_v066_marker;
                                 try {
                                    radiant.call('radiant:browser_log',
                                       '[aoc] V066PROBE F2 SVAR: payload received, marker=' + marker);
                                 } catch (e2) {}
                                 try { trace.destroy(); } catch (e5) {}
                              });
                           // Teardown even if no payload ever arrives.
                           setTimeout(function () {
                              if (!answered) {
                                 answered = true;
                                 try { radiant.call('radiant:browser_log', '[aoc] V066PROBE F2 SVAR: no payload within 60 s'); } catch (e6) {}
                                 try { trace.destroy(); } catch (e7) {}
                              }
                           }, 60000);
                        } catch (e3) {
                           try { radiant.call('radiant:browser_log', '[aoc] V066PROBE F2 SVAR: trace error ' + e3); } catch (e4) {}
                        }
                     });
               });
         });
         subscribe('error_browsers', function () {
            // Mirror the stock error-browser subscription (one get + trace
            // per side at session start), counts only. Cross-validates the
            // host-side log-regex error counting from inside the engine.
            var installErrTrace = function (call, key) {
               radiant.call(call)
                  .done(function (o) {
                     try {
                        var trace = new RadiantTrace();
                        trace.traceUri(o.error_browser, { 'entries': [] })
                           .progress(function (data) {
                              var n = 0;
                              try {
                                 n = (data && data.entries && data.entries.length) || 0;
                              } catch (e) {}
                              probe[key] = n;
                           });
                     } catch (e2) {
                        console.log('[aoc] error-browser trace unavailable ('
                           + call + '): ' + e2);
                     }
                  });
            };
            installErrTrace('radiant:server:get_error_browser', 'errServer');
            installErrTrace('radiant:client:get_error_browser', 'errClient');
         });
         probe.subscribed = true;
      }

      // Create the mandatory bench_done polling path last.
      try {
         probe.interval = setInterval(report, REPORT_INTERVAL_MS);
         probe.started = true;
         console.log('[aoc] telemetry probe started');
      } catch (e) {
         // Release the setup lock before retrying; keep existing subscriptions.
         probe.starting = false;
         console.log('[aoc] probe report interval failed, retrying: ' + e);
         setTimeout(start, 2000);
      }
   }

   // V-360 raw latency series, config-armed (mods.aoc.v360_series,
   // default off). Lives in the page's OWN context so no DevTools
   // session or injected eval context is ever involved -- the 2026-08-24
   // libcef crash class clustered around DevTools-driven boots, and the
   // series must be able to run without that transport. Line formats are
   // byte-compatible with tools/v360_series.ps1 -Harvest: one series
   // nonce per page instance (a reload starts a new series), the nonce
   // string is the endpoint call-ID and is echoed back as ret_seq,
   // single-flight with an immediate SENT line and exactly one terminal
   // DONE/FAIL/TIMEOUT per call plus any late LATE.
   var SERIES = { MAX: 40, INTERVAL_MS: 30000, TIMEOUT_MS: 90000, SETTLE_MS: 60000 };
   function seriesLog(msg) {
      try { radiant.call('radiant:browser_log', msg); } catch (e) {}
   }
   // startV360Series is page-owned: every closure and interval the
   // series creates belongs to the page context, so a driver may invoke
   // the arm through a one-shot eval (window._aocV360Arm) without
   // leaving any DevTools-context object alive in the page.
   function startV360Series() {
      if (probe._v360SeriesRunning) { return 'already-running'; }
      probe._v360SeriesRunning = true;
      var S = { seq: 0, inflight: 0,
         snonce: 's' + Math.floor(performance.now()) + 'r' + Math.floor(Math.random() * 1e6) };
               var iv = setInterval(function () {
                  if (S.seq >= SERIES.MAX) {
                     clearInterval(iv);
                     seriesLog('[v360series] SERIES-COMPLETE series=' + S.snonce + ' n=' + S.seq);
                     return;
                  }
                  if (S.inflight > 0) {
                     seriesLog('[v360series] PARALLEL-BLOCKED series=' + S.snonce + ' inflight=' + S.inflight);
                     return;
                  }
                  var seq = ++S.seq;
                  var nonce = S.snonce + '-' + seq;
                  var t0 = performance.now();
                  S.inflight = 1;
                  seriesLog('[v360series] SENT series=' + S.snonce + ' seq=' + seq + ' nonce=' + nonce
                     + ' age_s=' + Math.round(t0 / 1000) + ' inflight=' + S.inflight);
                  var done = false;
                  var to = setTimeout(function () {
                     if (done) { return; }
                     done = true; S.inflight = 0;
                     seriesLog('[v360series] TIMEOUT seq=' + seq + ' nonce=' + nonce
                        + ' after_ms=' + SERIES.TIMEOUT_MS);
                  }, SERIES.TIMEOUT_MS);
                  radiant.call('aoc:v360_probe_sync', nonce)
                     .done(function (r) {
                        var lat = Math.round(performance.now() - t0);
                        var rs = (r && r.seq != null) ? r.seq : '-';
                        var rg = (r && r.gt != null) ? r.gt : '-';
                        if (done) {
                           seriesLog('[v360series] LATE seq=' + seq + ' nonce=' + nonce
                              + ' lat_ms=' + lat + ' ret_seq=' + rs + ' ret_gt=' + rg);
                           return;
                        }
                        done = true; clearTimeout(to); S.inflight = 0;
                        seriesLog('[v360series] DONE seq=' + seq + ' nonce=' + nonce
                           + ' lat_ms=' + lat + ' ret_seq=' + rs + ' ret_gt=' + rg);
                     })
                     .fail(function () {
                        if (done) { return; }
                        done = true; clearTimeout(to); S.inflight = 0;
                        seriesLog('[v360series] FAIL seq=' + seq + ' nonce=' + nonce);
                     });
      }, SERIES.INTERVAL_MS);
      seriesLog('[v360series] ARMED series=' + S.snonce + ' n=' + SERIES.MAX
         + ' interval_ms=' + SERIES.INTERVAL_MS + ' timeout_ms=' + SERIES.TIMEOUT_MS
         + ' transport=in-page');
      return 'armed';
   }
   // Harness loads (mods.aoc.force_speed > 0): a save loaded paused would otherwise wait for the first report_counters
   // call (start + 10 s plus its queue) before force_speed can set the speed. Poll the server once per second until
   // the target speed holds, then twice more in case ACE's load-complete command pauses again; the report path keeps
   // enforcing after that. The report cadence is unchanged.
   function startForceSpeedPoll() {
      radiant.call('radiant:get_config', 'mods.aoc.force_speed')
         .done(function (o) {
            var target = o ? o['mods.aoc.force_speed'] : 0;
            if (typeof target !== 'number' || target <= 0) { return; }
            var tries = 0, readySeen = 0, t0 = Date.now();
            var poll = function () {
               tries++;
               radiant.call('aoc:force_speed_enforce')
                  .done(function (r) {
                     if (r && r.ready === true) { readySeen++; }
                     if (readySeen === 1 && r && r.ready === true) {
                        try { radiant.call('radiant:browser_log', '[aoc] FORCESPEED page poll ready after ' + (Date.now() - t0) + ' ms (' + tries + ' polls)'); } catch (e) {}
                     }
                     if (readySeen < 3 && tries < 90) { setTimeout(poll, readySeen ? 2000 : 1000); }
                  })
                  .fail(function () { if (tries < 90) { setTimeout(poll, 1000); } });
            };
            poll();
         });
   }

   function runV360SeriesIfWanted() {
      radiant.call('radiant:get_config', 'mods.aoc.v360_series')
         .done(function (o) {
            if (!o || o['mods.aoc.v360_series'] !== true) { return; }
            setTimeout(startV360Series, SERIES.SETTLE_MS);
         });
   }

   // Start diagnostics only for telemetry or benchmark sessions.
   $(document).ready(function () {
      function telemetryGate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(telemetryGate, 2000);
            return;
         }
         radiant.call('radiant:get_config', 'mods.aoc.telemetry_enabled')
            .done(function (o) {
               var telemetry = o['mods.aoc.telemetry_enabled'] === true;
               radiant.call('radiant:get_config', 'mods.aoc.benchmark')
                  .done(function (o2) {
                     if (!telemetry && o2['mods.aoc.benchmark'] !== true) {
                        console.log('[aoc] telemetry disabled; probe and watchdog inactive (release mode)');
                        return;
                     }
                     window._sperfTelemetryOn = true;
                     wrapSaveCall();
                     // Let the Radiant JavaScript API finish initializing.
                     setTimeout(start, 500);
                     // Prefer the join signal, with a timeout fallback for stalls
                     // that prevent the signal from firing.
                     $(document).on('stonehearthGameStarted', armWatchdog);
                     setTimeout(armWatchdog, WD.READINESS_STALL_MS);
                     runV085CellIfWanted();
                     runV360SeriesIfWanted();
                     // Driver entry point: a one-shot eval may arm the
                     // page-owned series without any config write.
                     window._aocV360Arm = startV360Series;
                  });
            });
      }
      setTimeout(telemetryGate, 2500);
      // Harness loads only (force_speed > 0); runs at DOM-ready, ahead of the telemetry gate's 2.5 s and its RPCs.
      (function forceSpeedGate() {
         if (typeof radiant === 'undefined' || !radiant.call) { setTimeout(forceSpeedGate, 250); return; }
         startForceSpeedPoll();
      })();
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 444f858c */
