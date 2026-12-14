(window._aocUiEntries = window._aocUiEntries || []).push('clock_speed_guard');
// Degraded-boot UI family, member 3 (after V-346 HUD chain and the ACE
// settings _settings race): on boots where the game-speed service
// trace never delivers, App.gameView.getGameSpeedData() returns
// undefined and EVERY consumer that dereferences it throws -- observed
// live 2026-08-21 as "Cannot read property 'curr_speed' of undefined"
// from the clock tooltip (ACE clock_widget.js:89), killing the
// time/day/weather tooltip and the sun/moon HUD ring.
// Guard: wrap getGameSpeedData at the source so a missing payload
// yields a safe running-state stub ({curr_speed: 1}); consumers then
// degrade gracefully instead of dying. First guard hit is logged.
// ES5 for the embedded browser.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH clock_speed_guard';
   var guards = 0;

   // v3 (field report 2026-08-22): one-shot re-issues are not enough.
   // The degraded window can eat the re-issued RPC continuations too,
   // and the calendar side (_dateTime, ACE game.js:154 -- the field
   // feeding the date/season/time widget) was never verified at all.
   // The heal is now a VERIFYING loop: every 5 s each side's data
   // field is checked and its stock trace re-run until the data has
   // demonstrably arrived. The previous trace handle is destroyed
   // before each re-run so retries never leak handles.
   //
   // v4 (live diagnosis 2026-08-22, second field report): in a
   // degraded session the game-speed service OBJECT can refuse to
   // remote entirely -- fresh radiant.trace/RadiantTrace subscriptions
   // on it never deliver and never fail, while every RPC works and the
   // calendar object traces fine (proven live over the devtools port).
   // Re-running the stock trace can therefore never converge. When the
   // trace attempts are exhausted, the guard switches to an RPC
   // fallback (aoc:v360_speed_state) that feeds _gameSpeedData with
   // the REAL server state every 5 s; the verify loop then confirms
   // the heal like any other. The stub remains only as the last-ditch
   // consumer guard while no data has arrived yet.
   // v4 also covers the WIDGET itself (second field report): the
   // calendar view's init/didInsertElement chains (calendar constants,
   // clock trace, seasons trace, weather forecast trace) are one-shot
   // calls without error handling, and the degraded session drops
   // continuations INTERMITTENTLY -- the same probe chain succeeded
   // and failed minutes apart, live. A dropped init leaves the whole
   // top-right widget as an empty face: no date, no month, no weather.
   // The only robust heal is retry-with-verification: destroy and
   // re-add the view (stock init/didInsertElement re-run verbatim --
   // nothing replicated) until its date field demonstrably arrives.
   // v5 (G-386): everything is bound to the CAPTURED gameView and a
   // guard generation. If App.gameView is swapped mid-session the
   // whole guard tears down its timers and re-arms fresh on the new
   // view; an F5 reload destroys the JS context and its timers with
   // it, so no interval can outlive its page. The RPC fallback allows
   // exactly one in-flight call (no out-of-order writes) and stops
   // itself when the real trace demonstrably delivers again.
   // G-391 ledger: every timer, widget mutation and RPC is booked so
   // the F5 leg can attest balance (fresh context => fresh ledger; an
   // in-context teardown must leave started == stopped). Read live via
   // window._aocV360Ledger.
   var ledger = { timers_started: 0, timers_stopped: 0,
                  widget_destroys: 0, widget_adds: 0,
                  rpc_sent: 0, rpc_late_dropped: 0,
                  traces_opened: 0, traces_closed: 0 };
   window._aocV360Ledger = ledger;

   var boundGv = null;
   var guardGen = 0;
   var speedTries = 0;
   var calTries = 0;
   var MAX_TRIES_PER_SIDE = 12;
   var rpcTries = 0;
   var MAX_RPC_TRIES = 24;
   var rpcIv = null;
   var rpcAnnounced = false;
   var rpcBusy = false;
   var rpcBusyTicks = 0;
   var rpcToken = 0;   // G-394: every speed request owns a token; only
                       // the ACTIVE token's reply may write or clear busy
   var lastRpcObj = null;
   // v7 (G-394/G-395): every visible widget field owns its own success
   // test and attempt budget, every heal attempt owns a token, and
   // every trace handle is stored and reaped -- a stale callback may
   // neither write nor destroy newer state, and a dropped hop can no
   // longer leak a handle. (The drop lottery needed 11 tries for the
   // gameView calendar in the field, hence max 24.)
   // G-478 token model: widgetToken is the VIEW GENERATION -- bumped
   // ONLY on teardown/view replacement and it invalidates everything.
   // Each field owns its own attempt counter; a retry of one field
   // invalidates only THAT field's pending attempt, so a handle that
   // already became the view's live owner keeps delivering forever.
   var wfields = {
      date: { tries: 0, max: 24, attempt: 0, ok: function (v) {
         try { var d = v.get('date'); return !!(d && d.day != null); } catch (e) { return false; }
      } },
      season: { tries: 0, max: 24, attempt: 0, ok: function (v) {
         try { return v.get('season') != null; } catch (e) { return false; }
      } },
      weathers: { tries: 0, max: 24, attempt: 0, ok: function (v) {
         // Field crash 2026-08-24: hovering a forecast day before the
         // weathers map healed dies in stock's tooltip callback
         // (clock_widget.js:147 reads _all_weathers[uri] unguarded).
         // The guard seeds an EMPTY map as crash protection while
         // degraded, so "healed" must mean NON-EMPTY here or the heal
         // loop would stop fetching the real data.
         try {
            var w = v._all_weathers;
            if (w == null) { return false; }
            for (var k in w) { return true; }
            return false;
         } catch (e) { return false; }
      } },
      forecast: { tries: 0, max: 24, attempt: 0, ok: function (v) {
         try { var f = v.get('weatherForecast'); return f != null && f.length >= 1; } catch (e) { return false; }
      } }
   };
   var widgetToken = 0;
   var constantsAttempt = 0;   // G-478: constants own their attempt too
   var wslots = { date: null, season: null, forecast_parent: null, forecast_children: [] };

   // v8 (2026-08-23 channel finding): deferred responses are dead in a
   // degraded session for everything registered after the boot race,
   // while SYNC-return handlers ride the always-alive direct channel.
   // aoc:v360_speed_state is now a sync return (so the speed fallback
   // actually delivers), and this calendar fallback keeps the date/
   // season widget ticking over the same channel when every deferred
   // heal attempt has been eaten.
   var calRpcIv = null;
   var calRpcTries = 0;
   var MAX_CAL_RPC = 48;
   var calRpcBusy = false;
   var calRpcBusyTicks = 0;
   var calRpcToken = 0;
   var calRpcAnnounced = false;
   // G-427 p2: recovery detection by VALUE provenance, not object
   // identity -- we record the exact JSON we last mirrored; a date
   // value we did not write means the stock trace delivered. Checked
   // only after at least one mirror write.
   var lastMirrorJson = null;
   var calMirrorWrites = 0;
   // G-427 p5: the mirror is BOUNDED -- a hard total-write cap with a
   // loud stop, booked in the ledger.
   var MAX_CAL_WRITES = 720;

   function startCalendarRpcFallback() {
      if (calRpcIv) { return; }
      jslog(TAG + ' widgetheal uttomd -> kalender-RPC-fallback armerad (aoc:v360_calendar_state, synckanal)');
      var myGen = guardGen;
      ledger.timers_started++;
      calRpcIv = setInterval(function () {
         try {
            if (!gvValid() || myGen !== guardGen) {
               teardownAndRearm('gameView bytt under kalender-RPC-fallback');
               return;
            }
            var vs = findCalViews();
            if (vs.length !== 1) { return; }
            var v = vs[0];
            // G-427 p2: stop ONLY on value provenance -- a date whose
            // JSON differs from our last mirror write means someone
            // else (the stock trace) wrote it. Never judged before
            // the first mirror write.
            var d = null;
            try { d = v.get('date'); } catch (e0) {}
            if (lastMirrorJson !== null && d && d.day != null) {
               var dj = '';
               try { dj = JSON.stringify(d); } catch (e0b) {}
               if (dj !== '' && dj !== lastMirrorJson) {
                  clearInterval(calRpcIv);
                  calRpcIv = null;
                  ledger.timers_stopped++;
                  jslog(TAG + ' calendar mirror stopped (foreign date value = the stock trace is delivering)');
                  return;
               }
            }
            // G-427 p5: bounded total mirror writes.
            if (calMirrorWrites >= MAX_CAL_WRITES) {
               clearInterval(calRpcIv);
               calRpcIv = null;
               ledger.timers_stopped++;
               jslog(TAG + ' kalenderspegel STOPPAD (skrivtak ' + MAX_CAL_WRITES + ' natt)');
               return;
            }
            if (calRpcBusy) {
               calRpcBusyTicks++;
               if (calRpcBusyTicks >= 3) {
                  calRpcBusy = false;
                  calRpcBusyTicks = 0;
                  calRpcToken++;
                  ledger.rpc_late_dropped++;
               }
               return;
            }
            calRpcBusyTicks = 0;
            calRpcTries++;
            if (calRpcTries > MAX_CAL_RPC) {
               clearInterval(calRpcIv);
               calRpcIv = null;
               ledger.timers_stopped++;
               jslog(TAG + ' kalender-RPC-fallback GAV UPP efter ' + MAX_CAL_RPC + ' forsok');
               return;
            }
            calRpcBusy = true;
            ledger.rpc_sent++;
            var myTok = ++calRpcToken;
            radiant.call('aoc:v360_calendar_state')
               .done(function (o) {
                  if (myTok !== calRpcToken) { ledger.rpc_late_dropped++; return; }
                  calRpcBusy = false;
                  calRpcBusyTicks = 0;
                  if (myGen !== guardGen || !gvValid()) { return; }
                  if (o && o.ok !== false && o.date && o.date.day != null) {
                     try {
                        v.set('date', o.date);
                        try { lastMirrorJson = JSON.stringify(v.get('date')); } catch (eJ) { lastMirrorJson = null; }
                        calMirrorWrites++;
                        ledger.cal_mirror_writes = calMirrorWrites;
                     } catch (e1) {}
                     // G-427 p1: the gameView calendar field must carry
                     // the STOCK-EXACT adjusted shape (game.js:147-154)
                     // -- day/month are 1-based there.
                     try {
                        boundGv._dateTime = {
                           day: o.date.day + 1,
                           month: o.date.month + 1,
                           year: o.date.year,
                           hour: o.date.hour,
                           minute: o.date.minute
                        };
                     } catch (e3) {}
                     if (o.season) {
                        try { v.set('season', o.season); } catch (e2) {}
                     }
                     calRpcTries = 0;   // mirroring continues while dead, up to MAX_CAL_WRITES
                     if (!calRpcAnnounced) {
                        calRpcAnnounced = true;
                        // G-427 p4: this is a PARTIAL mirror -- weathers
                        // and forecast are NOT restored by it.
                        jslog(TAG + ' PARTIELL SPEGEL kalender (datum/sasong via synckanalen, dag='
                           + o.date.day + '; weathers/forecast INTE aterstallda)');
                     }
                  }
               })
               .fail(function () {
                  if (myTok !== calRpcToken) { return; }
                  calRpcBusy = false;
                  calRpcBusyTicks = 0;
               });
         } catch (e) { calRpcBusy = false; }
      }, 5000);
   }

   // G-476 p4: AOC slots own ONLY pending/orphan handles. A full reap
   // (teardown) destroys everything still slotted; a selective reap
   // (new heal attempt) destroys only slots whose FIELD is still not
   // ok -- a handle already feeding a healthy field belongs to the
   // view and must never be destroyed by a retry.
   function reapWidgetTraces(v) {
      var pairs = [ ['date', 'date'], ['season', 'season'],
                    ['forecast_parent', 'forecast'] ];
      for (var i = 0; i < pairs.length; i++) {
         var slot = pairs[i][0];
         var field = pairs[i][1];
         var fieldOk = false;
         if (v) {
            try { fieldOk = wfields[field].ok(v); } catch (eF) {}
         }
         if (v && fieldOk) {
            continue;   // live handle: the view's, not ours to kill
         }
         try {
            if (wslots[slot] && wslots[slot].destroy) {
               wslots[slot].destroy();
               ledger.traces_closed++;
            }
         } catch (e) {}
         wslots[slot] = null;
      }
      var keepChildren = false;
      if (v) {
         try { keepChildren = wfields.forecast.ok(v); } catch (eK) {}
      }
      if (!keepChildren) {
         for (var j = 0; j < wslots.forecast_children.length; j++) {
            try { wslots.forecast_children[j].destroy(); ledger.traces_closed++; } catch (e) {}
         }
         wslots.forecast_children = [];
      }
   }

   function teardownAndRearm(reason) {
      if (verifyIv) { clearInterval(verifyIv); verifyIv = null; ledger.timers_stopped++; }
      if (rpcIv) { clearInterval(rpcIv); rpcIv = null; ledger.timers_stopped++; }
      if (calRpcIv) { clearInterval(calRpcIv); calRpcIv = null; ledger.timers_stopped++; }
      // G-476 p5: the owned arm-timeout dies with its generation.
      if (armTimeout) { clearTimeout(armTimeout); armTimeout = null; ledger.timers_stopped++; }
      calRpcToken++; calRpcTries = 0; calRpcBusy = false; calRpcBusyTicks = 0;
      calRpcAnnounced = false; lastMirrorJson = null; calMirrorWrites = 0;
      reapWidgetTraces();
      widgetToken++;   // invalidates every in-flight widget callback
      rpcToken++;      // invalidates every in-flight speed reply
      boundGv = null;
      guardGen++;
      speedTries = 0; calTries = 0; rpcTries = 0;
      for (var k in wfields) { wfields[k].tries = 0; wfields[k].attempt = 0; }
      constantsAttempt = 0;
      rpcAnnounced = false; rpcBusy = false; rpcBusyTicks = 0; lastRpcObj = null;
      jslog(TAG + ' TEARDOWN (' + reason + ') -- omarmar pa farsk gameView');
      startWatch();
   }

   function gvValid() {
      return boundGv != null && App.gameView === boundGv;
   }

   function findCalViews() {
      var found = [];
      try {
         boundGv.get('childViews').forEach(function (v) {
            if (App.StonehearthCalendarView
                  && v instanceof App.StonehearthCalendarView) {
               found.push(v);
            }
         });
      } catch (e) {}
      return found;
   }

   function widgetOk() {
      var vs = findCalViews();
      if (vs.length !== 1) { return false; }
      var v = vs[0];
      return wfields.date.ok(v) && wfields.season.ok(v)
         && wfields.weathers.ok(v) && wfields.forecast.ok(v);
   }

   function widgetExhausted() {
      var vs = findCalViews();
      var v = vs.length === 1 ? vs[0] : null;
      for (var k in wfields) {
         var f = wfields[k];
         var ok = v ? f.ok(v) : false;
         if (!ok && f.tries < f.max) { return false; }
      }
      return true;
   }

   // Forecast heal, stock-exact semantics (clock_widget.js:109-171):
   // FORECAST_DAYS = 2, one COMPLETE ordered snapshot published at
   // once (never a future day before the current), and the dynamic
   // tooltip step registered afterRender exactly like ACE. Raw
   // one-hop traces expand each object ref; every handle is owned in
   // wslots and reaped on the next attempt or teardown.
   function healForecast(v, vgen, fA) {
      radiant.call('stonehearth:get_service', 'weather').done(function (resp) {
         if (vgen !== widgetToken || fA !== wfields.forecast.attempt || !gvValid()) { return; }
         try { if (v._weatherTrace && v._weatherTrace.destroy) { v._weatherTrace.destroy(); } } catch (e0) {}
         v._weatherServiceUri = resp.result;
         var parent = radiant.trace(resp.result).progress(function (ws) {
            if (vgen !== widgetToken || fA !== wfields.forecast.attempt || !gvValid()) { return; }
            try {
               if (!ws.current_weather_state) {
                  v.set('weatherForecast', null);
                  return;
               }
               var FORECAST_DAYS = 2;   // stock-exact (clock_widget.js:131)
               var refs = [ws.current_weather_state];
               var n = ws.next_weather_types ? Math.min(FORECAST_DAYS, ws.next_weather_types.length) : 0;
               for (var i = 0; i < n; i++) { refs.push(ws.next_weather_types[i]); }
               var days = new Array(refs.length);
               var doneCount = 0;
               var publish = function () {
                  if (doneCount < refs.length) { return; }
                  if (vgen !== widgetToken || fA !== wfields.forecast.attempt || !gvValid()) { return; }
                  v.set('weatherForecast', days);
                  try {
                     Ember.run.scheduleOnce('afterRender', v, function () {
                        v.$('.weatherDay').each(function () {
                           var el = $(this);
                           App.tooltipHelper.createDynamicTooltip(el, function () {
                              var uri = el.attr('data-uri');
                              var weather = v._all_weathers && v._all_weathers[uri];
                              if (weather) {
                                 var description = i18n.t(weather.description);
                                 if (weather.dynamic_weather) {
                                    var icons = '';
                                    radiant.each(weather.dynamic_weather, function (dynamicUri, conditions) {
                                       var dynamicWeather = v._all_weathers[dynamicUri];
                                       if (dynamicWeather && dynamicWeather.icon && !conditions.invisible_to_player) {
                                          icons += "<img class='inlineImg' src='" + dynamicWeather.icon + "'/>";
                                       }
                                    });
                                    if (icons != '') {
                                       description += "<div>" + i18n.t('stonehearth_ace:data.weather.dynamic')
                                          + " <span class='weatherIcons'>" + icons + "</span></div>";
                                    }
                                 }
                                 return $(App.tooltipHelper.createTooltip(
                                    i18n.t(el.attr('data-prefix')) + i18n.t(weather.display_name),
                                    description));
                              }
                           }, { position: 'bottom' });
                        });
                     });
                  } catch (eT) {}
               };
               var expand = function (idx, ref, prefix) {
                  if (ref && typeof ref === 'object' && ref.icon) {
                     // Healthy path: already expanded inline.
                     days[idx] = { uri: ref.__self || ref.uri, icon: ref.icon, prefix: prefix };
                     doneCount++;
                     publish();
                     return;
                  }
                  days[idx] = { uri: (typeof ref === 'string') ? ref : null, icon: null, prefix: prefix };
                  // G-476 p3: a one-shot child leaves the slot list the
                  // moment it is destroyed -- the list holds only
                  // still-pending handles.
                  var dropChild = function (h) {
                     var ix = wslots.forecast_children.indexOf(h);
                     if (ix >= 0) { wslots.forecast_children.splice(ix, 1); }
                  };
                  var t = radiant.trace(ref).progress(function (w) {
                     if (vgen !== widgetToken || fA !== wfields.forecast.attempt) {
                        try { t.destroy(); ledger.traces_closed++; } catch (e2) {}
                        dropChild(t);
                        return;
                     }
                     if (days[idx].icon != null) { return; }
                     days[idx].uri = w.__self || days[idx].uri;
                     days[idx].icon = w.icon;
                     doneCount++;
                     try { t.destroy(); ledger.traces_closed++; } catch (e2) {}
                     dropChild(t);
                     publish();
                  });
                  wslots.forecast_children.push(t);
                  ledger.traces_opened++;
               };
               expand(0, ws.current_weather_state, 'stonehearth:ui.game.calendar.weather_prefix_0');
               for (var j = 0; j < n; j++) {
                  expand(j + 1, ws.next_weather_types[j],
                     'stonehearth:ui.game.calendar.weather_prefix_' + (j + 1));
               }
            } catch (eW) {}
         });
         // G-476 p3: EXACTLY ONE owner at any time. During healing the
         // parent lives ONLY in wslots (AOC owns pending); the view
         // alias is written once at verify-handover, never here.
         wslots.forecast_parent = parent;
         ledger.traces_opened++;
      });
   }

   function healWidget() {
      try {
         var vs = findCalViews();
         if (vs.length === 0) {
            wfields.date.tries++;
            // G-478: a NEW view is a new view generation -- everything
            // pending against the old one is invalid.
            widgetToken++;
            boundGv.addView(App.StonehearthCalendarView);
            ledger.widget_adds++;
            jslog(TAG + ' HEAL widget (kalendervyn aterskapad; ny viewgeneration)');
            return;
         }
         while (vs.length > 1) {
            try { vs[0].destroy(); ledger.widget_destroys++; } catch (eX) {}
            vs = findCalViews();
            widgetToken++;   // duplicates culled => view set changed
         }
         var v = vs[0];
         // G-478 token model: vgen (widgetToken) is READ here, never
         // bumped -- only teardown/view replacement bumps it. Each
         // field bumps its OWN attempt below; a retry of one field can
         // therefore never make another field's live handle inert.
         var vgen = widgetToken;
         reapWidgetTraces(v);   // selective: only still-pending slots die
         var attempted = [];

         if (!wfields.date.ok(v) && wfields.date.tries < wfields.date.max) {
            wfields.date.tries++;
            var dA = ++wfields.date.attempt;
            attempted.push('date:' + wfields.date.tries);
            radiant.call('stonehearth:get_clock_object').done(function (o) {
               if (vgen !== widgetToken || dA !== wfields.date.attempt || !gvValid()) { return; }
               try { if (v.trace && v.trace.destroy) { v.trace.destroy(); } } catch (e0) {}
               var t = radiant.trace(o.clock_object).progress(function (date) {
                  if (vgen !== widgetToken || dA !== wfields.date.attempt) { return; }
                  v.set('date', date);
               });
               wslots.date = t;
               ledger.traces_opened++;
               v.trace = t;   // stock destroy() reaps it too
            });
         }
         if (!wfields.season.ok(v) && wfields.season.tries < wfields.season.max) {
            wfields.season.tries++;
            var sA = ++wfields.season.attempt;
            attempted.push('season:' + wfields.season.tries);
            radiant.call('stonehearth:get_service', 'seasons').done(function (o) {
               if (vgen !== widgetToken || sA !== wfields.season.attempt || !gvValid()) { return; }
               try { if (v.seasons_trace && v.seasons_trace.destroy) { v.seasons_trace.destroy(); } } catch (e0) {}
               var t = radiant.trace(o.result).progress(function (o2) {
                  if (vgen !== widgetToken || sA !== wfields.season.attempt) { return; }
                  v.set('season', o2.current_season);
               });
               wslots.season = t;
               ledger.traces_opened++;
               v.seasons_trace = t;
            });
         }
         if (!wfields.weathers.ok(v) && wfields.weathers.tries < wfields.weathers.max) {
            wfields.weathers.tries++;
            attempted.push('weathers:' + wfields.weathers.tries);
            // Crash protection (field find 2026-08-24): stock's
            // forecast-day tooltip callback dereferences
            // _all_weathers[uri] unguarded; an EMPTY map makes a hover
            // during the heal window a harmless no-op instead of a
            // TypeError, and the real payload overwrites it below.
            if (v._all_weathers == null) { v._all_weathers = {}; }
            var wA = ++wfields.weathers.attempt;
            radiant.call('stonehearth_ace:get_all_weathers').done(function (r) {
               if (vgen !== widgetToken || wA !== wfields.weathers.attempt || !gvValid()) { return; }
               v._all_weathers = r.weathers;
            });
         }
         if (!wfields.forecast.ok(v) && wfields.forecast.tries < wfields.forecast.max) {
            wfields.forecast.tries++;
            var fA = ++wfields.forecast.attempt;
            attempted.push('forecast:' + wfields.forecast.tries);
            healForecast(v, vgen, fA);
         }
         // The constants only feed tooltip math; separate, non-blocking.
         // G-476 p2 + G-478 p1: the request owns its OWN attempt plus
         // view generation and guard generation -- a late reply may
         // not mutate a newer attempt or view, and a constants retry
         // never invalidates any field handle.
         (function () {
            var cGen = guardGen;
            var cA = ++constantsAttempt;
            $.get('/stonehearth/data/calendar/calendar_constants.json').done(function (json) {
               if (vgen !== widgetToken || cA !== constantsAttempt || cGen !== guardGen
                     || !gvValid() || v.isDestroyed || v.isDestroying) { return; }
               try {
                  v._constants = json;
                  v.TIME_DURATIONS.second = 1;
                  v.TIME_DURATIONS.minute = json.seconds_per_minute;
                  v.TIME_DURATIONS.hour = v.TIME_DURATIONS.minute * json.minutes_per_hour;
                  v.TIME_DURATIONS.day = v.TIME_DURATIONS.hour * json.hours_per_day;
                  v.TIME_DURATIONS.month = v.TIME_DURATIONS.day * json.days_per_month;
                  v.TIME_DURATIONS.year = v.TIME_DURATIONS.month * json.months_per_year;
               } catch (eC) {}
            });
         })();
         if (attempted.length > 0) {
            jslog(TAG + ' HEAL widget [' + attempted.join(' ') + '] (per-falt, tokeniserad)');
         }
      } catch (e) {
         jslog(TAG + ' HEAL-FEL widget: ' + e.message);
      }
   }
   function startSpeedRpcFallback() {
      if (rpcIv) { return; }
      jslog(TAG + ' TRACE UPPGIVEN -> RPC-fallback armerad (aoc:v360_speed_state)');
      var myGen = guardGen;
      ledger.timers_started++;
      rpcIv = setInterval(function () {
         try {
            if (!gvValid() || myGen !== guardGen) {
               teardownAndRearm('gameView bytt under RPC-fallback');
               return;
            }
            // Stop the fallback the moment the real trace delivers
            // again: data we did not write means the stock pipe lives.
            if (boundGv._gameSpeedData != null && boundGv._gameSpeedData !== lastRpcObj) {
               clearInterval(rpcIv);
               rpcIv = null;
               ledger.timers_stopped++;
               jslog(TAG + ' RPC-fallback stoppad (riktig trace levererar igen)');
               return;
            }
            if (rpcBusy) {
               // Field find (boot 12): the degraded bridge can eat the
               // RPC continuation itself -- done/fail never fires and
               // single-in-flight would deadlock after one send. Three
               // silent ticks release the slot; the TOKEN bump makes
               // the eaten call's late reply inert (G-394): it may
               // neither write data nor touch busy for the next
               // request.
               rpcBusyTicks++;
               if (rpcBusyTicks >= 3) {
                  rpcBusy = false;
                  rpcBusyTicks = 0;
                  rpcToken++;   // expire the eaten request
                  ledger.rpc_late_dropped++;
                  jslog(TAG + ' RPC reply swallowed (degraded bridge) -- releasing in-flight');
               }
               return;
            }
            rpcBusyTicks = 0;
            rpcTries++;
            if (rpcTries > MAX_RPC_TRIES) {
               clearInterval(rpcIv);
               rpcIv = null;
               ledger.timers_stopped++;
               jslog(TAG + ' GAVE UP (RPC-fallback utan svar efter ' + MAX_RPC_TRIES
                  + ' forsok -- total-dod brygga; sessionsomstart ar enda visade boten)');
               return;
            }
            rpcBusy = true;
            ledger.rpc_sent++;
            var callGen = guardGen;
            var myTok = ++rpcToken;
            radiant.call('aoc:v360_speed_state')
               .done(function (o) {
                  // G-394 token: an expired/older reply may neither
                  // write nor clear busy for the active request.
                  if (myTok !== rpcToken) {
                     ledger.rpc_late_dropped++;
                     return;
                  }
                  rpcBusy = false;
                  rpcBusyTicks = 0;
                  if (callGen !== guardGen || !gvValid()) {
                     ledger.rpc_late_dropped++;
                     return;
                  }
                  if (o && o.ok !== false && o.curr_speed != null) {
                     boundGv._gameSpeedData = o;
                     lastRpcObj = o;
                     // The dead trace never delivers CHANGES either,
                     // so the poll keeps running to mirror pause/speed
                     // switches; only persistent failure exhausts the
                     // cap.
                     rpcTries = 0;
                     if (!rpcAnnounced) {
                        rpcAnnounced = true;
                        jslog(TAG + ' HEALED-RPC speed (riktig serverstate via fallback, curr_speed='
                           + o.curr_speed + ')');
                     }
                  }
               })
               .fail(function () {
                  if (myTok !== rpcToken) { return; }
                  rpcBusy = false;
                  rpcBusyTicks = 0;
               });
         } catch (e) { rpcBusy = false; }
      }, 5000);
   }

   function healSpeed() {
      speedTries++;
      try {
         if (boundGv._gameSpeedTrace && boundGv._gameSpeedTrace.destroy) {
            try { boundGv._gameSpeedTrace.destroy(); } catch (e0) {}
            boundGv._gameSpeedTrace = null;
         }
         boundGv._traceGameSpeed();
         jslog(TAG + ' HEAL speed attempt ' + speedTries + '/' + MAX_TRIES_PER_SIDE);
      } catch (e) {
         jslog(TAG + ' HEAL-FEL speed: ' + e.message);
      }
   }

   function healCalendar() {
      calTries++;
      try {
         if (boundGv.trace && boundGv.trace.destroy) {
            try { boundGv.trace.destroy(); } catch (e0) {}
            boundGv.trace = null;
         }
         boundGv._traceCalendar();
         jslog(TAG + ' HEAL calendar attempt ' + calTries + '/' + MAX_TRIES_PER_SIDE);
      } catch (e) {
         jslog(TAG + ' HEAL-FEL kalender: ' + e.message);
      }
   }

   var verifyIv = null;
   // G-476 p5: owned arm-timeout and single watch instance.
   var armTimeout = null;
   var watchIv = null;

   // CONTAINMENT (G-539/G-540). Every healing arm in this file --
   // trace re-subscription (healSpeed/healCalendar), widget
   // destroy/re-add (healWidget) and the two RPC fallbacks -- is
   // reachable ONLY from the verify loop below, so one gate here stops
   // the whole fanout.
   //
   // Why it is off: a degraded session is degraded because a readiness
   // leg never resolved, and re-subscribing traces or mirroring state
   // over RPC does not fix that -- it repaints over it, spends the
   // bridge budget, and makes the actual failure harder to see. The
   // clock widget is one symptom of a chain that stops the calendar,
   // weather, Citizens and farm UI together, so a widget-local retry
   // was never the right layer.
   //
   // What stays: the getGameSpeedData stub and the '…' clock tooltip.
   // Those are honest local crash protection -- they claim nothing
   // about speed and stock overwrites them on its first real payload.
   //
   // The deterministic cells drive the loop explicitly through
   // armVerify(), so the retry machinery is still testable while it is
   // out of the normal path.
   var HEAL_ENABLED = false;
   var containmentLogged = false;

   function startVerifyLoop(force) {
      if (HEAL_ENABLED !== true && force !== true) {
         if (!containmentLogged) {
            containmentLogged = true;
            jslog(TAG + ' CONTAINED: the heal loop is off (G-540). Stub and ellipsis tooltip remain; no trace/RPC/widget retry.');
         }
         return;
      }
      if (verifyIv) { return; }
      var announced = false;
      ledger.timers_started++;
      verifyIv = setInterval(function () {
         try {
            if (!gvValid()) {
               teardownAndRearm('gameView bytt under verifyloop');
               return;
            }
            var speedOk = boundGv._gameSpeedData != null;
            var calOk = boundGv._dateTime != null;
            var wOk = widgetOk();
            if (speedOk && calOk && wOk) {
               if (announced) {
                  jslog(TAG + ' HEALED-CONFIRMED (speed=' + speedTries
                     + ' forsok, kalender=' + calTries
                     + ' forsok, widget d/s/w/f=' + wfields.date.tries + '/'
                     + wfields.season.tries + '/' + wfields.weathers.tries + '/'
                     + wfields.forecast.tries + ')');
               }
               // G-476 p4: verify-success leaves ZERO pending AOC
               // slots without destroying the live handles the view
               // still needs. The forecast parent is handed over to
               // its ONE view owner exactly once; date/season aliases
               // were written at heal time, so their slots just clear.
               try {
                  var vsH = findCalViews();
                  if (vsH.length === 1 && wslots.forecast_parent) {
                     vsH[0]._weatherTrace = wslots.forecast_parent;
                     jslog(TAG + ' handover: forecast-parent -> vyn (en agare)');
                  }
               } catch (eH) {}
               wslots.forecast_parent = null;
               wslots.date = null;
               wslots.season = null;
               wslots.forecast_children = [];   // one-shots destroyed on fire
               clearInterval(verifyIv);
               verifyIv = null;
               ledger.timers_stopped++;
               return;
            }
            announced = true;
            if (!speedOk) {
               if (speedTries < MAX_TRIES_PER_SIDE) {
                  healSpeed();
               } else {
                  // v4: the trace path is proven dead in this session;
                  // real state arrives over RPC instead. The verify
                  // loop keeps running and confirms the heal.
                  startSpeedRpcFallback();
               }
            }
            if (!calOk && calTries < MAX_TRIES_PER_SIDE) { healCalendar(); }
            if (!wOk && !widgetExhausted()) {
               healWidget();
            } else if (!wOk) {
               // v8: every deferred heal eaten -- mirror the widget
               // over the sync channel instead.
               startCalendarRpcFallback();
            }
            var speedExhausted = speedTries >= MAX_TRIES_PER_SIDE
               && rpcTries >= MAX_RPC_TRIES;
            if ((speedOk || speedExhausted)
                  && (calOk || calTries >= MAX_TRIES_PER_SIDE)
                  && (wOk || widgetExhausted())) {
               if (!speedOk || !calOk || !wOk) {
                  // G-395: bounded failure ends in a clear restart
                  // verdict -- no more retry layers on a total-dead
                  // bridge.
                  jslog(TAG + ' GAVE UP (speed=' + speedOk + ' kalender=' + calOk
                     + ' widget=' + wOk
                     + ') -- total-dod brygga; sessionsomstart ar enda visade boten');
               }
               clearInterval(verifyIv);
               verifyIv = null;
               ledger.timers_stopped++;
            }
         } catch (e) {}
      }, 5000);
   }

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }

   // G-476 p1: stable '...' in the EXISTING clock tooltip while state is
   // unknown -- written at most once per guard generation; stock's
   // _updateClockTooltip('content', ...) overwrites it the moment real
   // date data arrives, so no restore path is needed here.
   var unknownTipGen = -1;
   function showUnknownTooltip() {
      if (unknownTipGen === guardGen) { return; }
      try {
         var $clock = $('#clock');
         var inst = $clock.length ? $clock.data('tooltipster') : null;
         if (inst) {
            // Write the RAW instance field (old tooltipster reads
            // this.content at show time); the method setter is a
            // best-effort bonus -- it can throw in some page
            // generations and must never block the marker.
            // … escape: encoding-proof ellipsis no matter how any
            // tool round-trips this file's bytes (a literal ellipsis
            // was mojibaked to three garbage glyphs by an ANSI read
            // once -- field-reported by the player in the tooltip).
            inst.content = '…';
            try { $clock.tooltipster('content', '…'); } catch (eSet) {}
            unknownTipGen = guardGen;
            jslog(TAG + ' unknown state: clock tooltip set to ellipsis (restored by the first real stock payload)');
         }
      } catch (eTip) {}
   }

   function tryInstall() {
      if (typeof App === 'undefined' || !App.gameView
            || typeof App.gameView.getGameSpeedData !== 'function') {
         return false;
      }
      if (App.gameView._aocSpeedGuarded) {
         return true;
      }
      App.gameView._aocSpeedGuarded = true;
      // v5: bind the guard to THIS gameView; a swap tears down and
      // re-arms on the fresh instance.
      boundGv = App.gameView;
      guardGen++;
      var orig = App.gameView.getGameSpeedData;
      App.gameView.getGameSpeedData = function () {
         var d = orig.apply(this, arguments);
         if (d === undefined || d === null) {
            guards++;
            if (guards === 1) {
               jslog(TAG + ' GUARDED: _gameSpeedData missing (degraded boot) -- returning stub {curr_speed:1}');
            }
            // A consumer hitting the stub also kicks the verify loop.
            startVerifyLoop();
            // G-476 p1: while the state is UNKNOWN the clock tooltip
            // must show a stable loading marker instead of stale/empty
            // date text -- no speed claim, no speed-button change (the
            // only getGameSpeedData consumer is this tooltip). Stock's
            // own _updateClockTooltip overwrites the content on the
            // first real date delivery, restoring exact stock text.
            showUnknownTooltip();
            // G-427 p5: truthful stub -- last KNOWN real state when we
            // have one; otherwise an explicitly marked unknown/loading
            // running-state default (consumers only read the numbers).
            if (lastRpcObj && lastRpcObj.curr_speed != null) {
               return lastRpcObj;
            }
            return { curr_speed: 1, user_requested_speed: 1, speed_state_unknown: true };
         }
         return d;
      };
      jslog(TAG + ' INSTALLED v9.1 (G-476-hardening: unknown-tooltip, tokeniserad constants, enagd forecast-parent, verify-handover, agda timers)');
      // Proactive: on degraded boots nobody may ever hover. Start the
      // verifying loop shortly after install; it exits by itself the
      // moment both data fields are confirmed present.
      // G-476 p5: the timeout is OWNED -- booked in the ledger, bound
      // to the guard generation, cleared by teardownAndRearm, and its
      // callback is inert after a generation bump or gameView swap.
      if (armTimeout) { clearTimeout(armTimeout); ledger.timers_stopped++; armTimeout = null; }
      // Under containment the loop would return immediately, so the
      // timer is not armed at all rather than armed to do nothing.
      if (HEAL_ENABLED === true) {
         var armGen = guardGen;
         ledger.timers_started++;
         armTimeout = setTimeout(function () {
            armTimeout = null;
            ledger.timers_stopped++;
            if (armGen !== guardGen || !gvValid()) { return; }
            startVerifyLoop();
         }, 5000);
      }
      return true;
   }

   function startWatch() {
      // Unbounded cheap watch (the y5 lesson): the game view can appear
      // whenever, and degraded boots are exactly the target.
      // G-476 p5: exactly ONE watch instance, booked in the ledger and
      // stopped through the same handle it started with; an F5 kills
      // the context and its ledger together (fresh page, fresh books).
      if (watchIv) { return; }
      ledger.timers_started++;
      watchIv = setInterval(function () {
         if (tryInstall()) {
            clearInterval(watchIv);
            watchIv = null;
            ledger.timers_stopped++;
         }
      }, 5000);
   }

   // G-476 cell surface (gate mods.aoc.v360_cell, default off): READ
   // access to the closure state plus the minimal drive points the U15
   // battery needs -- no behavior change when the gate is off.
   function armCellSurface() {
      window._aocV360Cell = {
         slots: function () {
            return { date: !!wslots.date, season: !!wslots.season,
                     fp: !!wslots.forecast_parent,
                     children: wslots.forecast_children.length };
         },
         gen: function () { return guardGen; },
         tok: function () { return widgetToken; },
         bumpWidgetToken: function () { widgetToken++; return widgetToken; },
         healWidgetOnce: function () { healWidget(); },
         // Explicit force: the cells must still be able to exercise the
         // contained retry machinery (G-540 keeps it out of the normal
         // path, not out of the test surface).
         armVerify: function () { startVerifyLoop(true); },
         healEnabled: function () { return HEAL_ENABLED === true; },
         verifyActive: function () { return verifyIv != null; },
         watchActive: function () { return watchIv != null; },
         armActive: function () { return armTimeout != null; },
         guards: function () { return guards; },
         findCal: function () { var vs = findCalViews(); return vs.length; }
      };
      jslog(TAG + ' cellyta armerad (window._aocV360Cell)');
   }

   $(document).ready(function () {
      // G-374: master kill switch. The default stays ON by maintainer
      // decision (2026-08-21) -- this healer fixed a clock failure
      // observed in live play. The full V-360 contract (generation-
      // bound retry, handle balance) is the booked follow-up.
      function gate() {
         if (typeof radiant === 'undefined' || !radiant.call) {
            setTimeout(gate, 2000);
            return;
         }
         (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
            .done(function (o) {
               if (o['mods.aoc.patches_enabled'] === false) {
                  jslog(TAG + ' SKIPPED (patches disabled -- baseline mode)');
                  return;
               }
               (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.clock_speed_guard')
                  .done(function (o2) {
                     if (o2['mods.aoc.clock_speed_guard'] === false) {
                        jslog(TAG + ' SKIPPED (kill switch)');
                        return;
                     }
                     startWatch();
                     (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v360_cell')
                        .done(function (o3) {
                           if (o3['mods.aoc.v360_cell'] === true) { armCellSurface(); }
                        });
                  })
                  .fail(function () { startWatch(); });
            })
            .fail(function () { try { console.log(TAG + ' config request failed (fail-closed)'); } catch (e) {} });
      }
      setTimeout(gate, 3000);
   });
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ffde88bb */
