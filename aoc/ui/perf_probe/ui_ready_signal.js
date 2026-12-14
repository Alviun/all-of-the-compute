(window._aocUiEntries = window._aocUiEntries || []).push('ui_ready_signal');
// Signal when the game UI becomes visible after the loading overlay reloads the
// browser. Wrap the shared load command to begin the menu fade before the old
// page stops running. Defer bridge work until document.ready.
$(document).ready(function () {
   // Install after both the bridge and the two settings are ready. A failed
   // configuration request leaves the stock loading flow untouched.
   window._sperfMusicAllowed = undefined;
   // V-1371 (gate v1371_fix, default on): the load waits for the menu music's fade only when it can be heard. The audio
   // config is read once at install and followed through every radiant:set_audio_config this wrapper passes on (the
   // settings window and AOC's own volume recovery set it that way); silent is known only from a reply, as
   // loading.html reads it: music volume x master volume of 0, or mute. Unknown keeps the wait.
   window._aocV1371 = undefined;
   window._aocAudio = undefined;
   window._aocAudioSilent = undefined;
   var audioSilent = function (o) {
      if (!o || typeof o !== 'object') { return undefined; }
      if (o.mute === true || o.master_mute === true) { return true; }
      var vol = typeof o.bgm_volume === 'number' ? Math.max(0, Math.min(1, o.bgm_volume)) : 1;
      if (typeof o.master_volume === 'number') { vol = vol * Math.max(0, Math.min(1, o.master_volume)); }
      return vol <= 0;
   };
   var noteAudio = function (o, merge) {
      if (!o || typeof o !== 'object') { return; }
      var cur = merge && window._aocAudio ? window._aocAudio : {};
      for (var k in o) { if (Object.prototype.hasOwnProperty.call(o, k)) { cur[k] = o[k]; } }
      window._aocAudio = cur;
      window._aocAudioSilent = audioSilent(cur);
   };
   var installLoadWrap = function () {
      if (window._sperfMusicAllowed !== true) { return; }
      if (typeof radiant === 'undefined' || !radiant.call || radiant._sperfLoadHooked) { return; }
      radiant._sperfLoadHooked = true;
      var origCall = radiant.call;
      radiant.call = function () {
         if (arguments[0] === 'radiant:set_audio_config' && window._aocAudio !== undefined) {
            try { noteAudio(arguments[1], true); } catch (eA) { }
         }
         // Embark has caller-owned completion and page-lifetime semantics, so
         // only save loads may use this delayed fire-and-forget wrapper.
         if (arguments[0] === 'radiant:client:load_game' && !window._sperfLoadDelayed) {
            window._sperfLoadDelayed = true;
            // V-1371: no music to fade out, so the load goes out at once as in stock. The receipt goes first: the load
            // tears this page down, and a log call made after it never reaches the log.
            if (window._aocV1371 === true && window._aocAudioSilent === true) {
               try {
                  origCall.call(radiant, 'radiant:browser_log', '[aoc] V1371 DELIVERED #1 save load dispatched at once: the music is silent, so there is no fade to wait for');
               } catch (e1371) {
               }
               return origCall.apply(radiant, arguments);
            }
            var loadArgs = Array.prototype.slice.call(arguments);
            // V-143 (gate v143_fix, read when the load call arrives): the 1300 ms menu fade starts at once and the
            // load follows it at +1450 ms instead of +1200 / +2650.
            var v143 = window._sperfV143 === true;
            // Source-page timers continue until the load commit.
            var tReq = Date.now(), tFade = -1;
            setTimeout(function () {
               try {
                  tFade = Date.now();
                  origCall.call(radiant, 'aoc:menu_fade_out');
               } catch (e) {
               }
            }, v143 ? 0 : 1200);
            setTimeout(function () {
               var tLoad = Date.now(), sent = false;
               try {
                  origCall.apply(radiant, loadArgs);
                  sent = true;
               } catch (e) {
               }
               // V-143's one bounded receipt per page (G-971): only after the load went out without a throw, in the
               // same tick; the times are measured from the load request, the plan stands beside them
               if (v143 && sent) {
                  try {
                     origCall.call(radiant, 'radiant:browser_log', '[aoc] V143 DELIVERED #1 save load dispatched at +' + (tLoad - tReq) +
                        ' ms, menu fade started at +' + (tFade < 0 ? 'none' : String(tFade - tReq)) +
                        ' ms (measured from the load request; planned fade +0 / load +1450, v9 +1200 / +2650)');
                  } catch (e2) {
                  }
               }
            }, v143 ? 1450 : 2650);
            var stub = {
               done: function () { return stub; },
               fail: function () { return stub; },
               progress: function () { return stub; },
               always: function () { return stub; }
            };
            return stub;
         }
         // Quit to menu: the dying client VM's FMOD channel is orphaned on
         // teardown, so no later VM can stop the game music. The fade must
         // run in THIS VM before the quit commits. All live callsites are
         // fire-and-forget dialogs with no follow-up navigation (census:
         // ace title.js:306/:467, settings.js:955, mods.js:353,
         // stonehearth_client.js:1192), so the delayed commit is safe here
         // in a way it was not for embark.
         if (arguments[0] === 'radiant:client:return_to_main_menu' && !window._sperfQuitDelayed) {
            window._sperfQuitDelayed = true;
            var quitArgs = Array.prototype.slice.call(arguments);
            try {
               origCall.call(radiant, 'aoc:menu_fade_out');
            } catch (eq) {
            }
            // 900 ms: the 1300 ms fade is nearly done and VM teardown cuts
            // the faint remainder, which reads as the end of the fade.
            setTimeout(function () {
               try {
                  origCall.apply(radiant, quitArgs);
               } catch (eq2) {
               }
            }, 900);
            var qstub = {
               done: function () { return qstub; },
               fail: function () { return qstub; },
               progress: function () { return qstub; },
               always: function () { return qstub; }
            };
            return qstub;
         }
         return origCall.apply(radiant, arguments);
      };
   };
   // V-143 audio-off residual: the three theme preloads are created only
   // after BOTH flags allow music. patches_enabled=false or
   // ui_loading_music=false now means zero Audio objects on this page.
   var installPreload = function () {
      if (window._sperfMusicAllowed !== true || window._sperfPreload) { return; }
      try {
         var pre = new Audio('/aoc/data/sound/loading_theme.ogg');
         pre.preload = 'auto';
         pre.volume = 0;
         pre.load();
         window._sperfPreload = pre;
         var pre2 = new Audio('/aoc/data/sound/loading_theme_2.ogg');
         pre2.preload = 'auto';
         pre2.volume = 0;
         pre2.load();
         window._sperfPreload2 = pre2;
         var pre3 = new Audio('/aoc/data/sound/loading_theme_3.ogg');
         pre3.preload = 'auto';
         pre3.volume = 0;
         pre3.load();
         window._sperfPreload3 = pre3;
      } catch (ePre) {
      }
   };
   (function resolveMusicGate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         setTimeout(resolveMusicGate, 500);
         return;
      }
      (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.patches_enabled')
         .done(function (o) {
            if (o['mods.aoc.patches_enabled'] === false) {
               window._sperfMusicAllowed = false;
               return;
            }
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v143_fix')
               .done(function (o3) { window._sperfV143 = !(o3 && o3['mods.aoc.v143_fix'] === false); });
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.v1371_fix')
               .done(function (o4) {
                  window._aocV1371 = !(o4 && o4['mods.aoc.v1371_fix'] === false);
                  try {
                     radiant.call('radiant:browser_log', window._aocV1371
                        ? '[aoc] PATCH v1371_fix INSTALLED (a save load waits for the menu music fade only when the music can be heard)'
                        : '[aoc] PATCH v1371_fix SKIPPED (kill switch mods.aoc.v1371_fix=false)');
                  } catch (eL) {
                  }
                  if (window._aocV1371) {
                     radiant.call('radiant:get_audio_config').done(function (oa) { noteAudio(oa, false); });
                  }
               });
            (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.ui_loading_music')
               .done(function (o2) {
                  window._sperfMusicAllowed = (o2['mods.aoc.ui_loading_music'] !== false);
                  installPreload();
                  installLoadWrap();
               });
         });
   })();
   var tries = 0;
   var arm = function () {
      tries++;
      try {
         if (typeof radiant !== 'undefined' && radiant.call) {
            // Theme preload is owned by the music gate (installPreload) so
            // the audio-off modes create no Audio at all.
            installPreload();
            // Install the save-load wrapper once the bridge is available.
            installLoadWrap();
            // Recover the saved BGM volume if the overlay died mid-ramp.
            try {
               var savedBgm = parseFloat(localStorage.getItem('sperf_bgm_saved'));
               if (!isNaN(savedBgm)) {
                  localStorage.removeItem('sperf_bgm_saved');
                  radiant.call('radiant:get_audio_config').done(function (o) {
                     radiant.call('radiant:set_audio_config', {
                        bgm_volume: savedBgm,
                        amb_volume: o.amb_volume,
                        efx_volume: o.efx_volume
                     });
                  });
               }
            } catch (eBgm) {
            }
            radiant.call('aoc:notify_ui_ready');
            // Confirm post-load responsiveness through gated timeline and
            // page-error samples. Quiet mode leaves global handlers unchanged.
            try {
               if (!window._sperfPostloadDone) {
                  window._sperfPostloadDone = true;
                  (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.telemetry_enabled')
                     .done(function (oTel) {
                        var telOn = oTel && oTel['mods.aoc.telemetry_enabled'] === true;
                        (window._aocConfig || radiant).call('radiant:get_config', 'mods.aoc.benchmark')
                           .done(function (oB) {
                              if (!telOn && !(oB && oB['mods.aoc.benchmark'] === true)) { return; }
                              installPostloadDiag();
                           });
                     });
               }
            } catch (ePost) {
            }
            return;
         }
      } catch (e) {
      }
      if (tries < 60) {
         setTimeout(arm, 1000);
      }
   };
   function installPostloadDiag() {
      try {
         (function () {
                  var plErrors = 0;
                  var plPrevOnError = window.onerror;
                  window.onerror = function () {
                     plErrors++;
                     if (plPrevOnError) { return plPrevOnError.apply(this, arguments); }
                  };
                  var plT0 = Date.now();
                  var plFirst = null;
                  // Measure the first visible frame on the new page and tie it
                  // to the generation handed over by the loading page.
                  var plGen = null, plMode = null, plRelWall = null;
                  try {
                     plGen = sessionStorage.getItem('sperf_v158_gen');
                     plMode = sessionStorage.getItem('sperf_v158_mode');
                     plRelWall = parseInt(sessionStorage.getItem('sperf_v158_release_wall'), 10);
                     sessionStorage.removeItem('sperf_v158_gen');
                     sessionStorage.removeItem('sperf_v158_mode');
                     sessionStorage.removeItem('sperf_v158_release_wall');
                  } catch (eG) {}
                  try {
                     window.requestAnimationFrame(function () {
                        var raf1 = Date.now();
                        window.requestAnimationFrame(function () {
                           try {
                              // Record whether the loading page ran before this
                              // game page. A value of -1 means that it did not.
                              var plPageWall = NaN;
                              try {
                                 plPageWall = parseInt(sessionStorage.getItem('sperf_load_page_wall'), 10);
                              } catch (eDg) {}
                              radiant.call('radiant:browser_log',
                                 '[aoc] V158FIRSTFRAME gen=' + plGen + ' mode=' + plMode
                                 + ' raf1_after_release_ms=' + (isNaN(plRelWall) ? -1 : (raf1 - plRelWall))
                                 + ' raf2_after_release_ms=' + (isNaN(plRelWall) ? -1 : (Date.now() - plRelWall))
                                 + ' load_page_seen_ms_ago=' + (isNaN(plPageWall) ? -1 : (Date.now() - plPageWall)));
                           } catch (eRf) {}
                        });
                     });
                  } catch (eRaf) {}
                  var plSample = function (label, cb) {
                     radiant.call('aoc:sperf_k46_timeline')
                        .done(function (tl) { cb((tl && tl.probes) || {}); })
                        .fail(function () { cb(null); });
                  };
                  setTimeout(function () {
                     plSample('a', function (p1) {
                        plFirst = p1;
                        setTimeout(function () {
                           plSample('b', function (p2) {
                              var adv = (p1 && p2 && typeof p1.game_now_ms === 'number'
                                    && typeof p2.game_now_ms === 'number')
                                 ? (p2.game_now_ms - p1.game_now_ms) : -1;
                              try {
                                 radiant.call('radiant:browser_log',
                                    '[aoc] V158POSTLOAD gen=' + plGen + ' sim_advanced_ms=' + adv
                                    + ' speed=' + (p2 ? p2.game_speed : '?')
                                    + ' town=' + (p2 ? p2.town_for_session : '?')
                                    + ' services=' + (p2 ? p2.services : '?')
                                    + ' js_errors_20s=' + plErrors
                                    + ' t_page_ms=' + (Date.now() - plT0));
                              } catch (ePl) {}
                           });
                        }, 5000);
                     });
                  }, 1000);
                  setTimeout(function () {
                     try {
                        radiant.call('radiant:browser_log',
                           '[aoc] V158POSTLOAD FINAL js_errors_20s=' + plErrors);
                     } catch (ePf) {}
                  }, 20000);
         })();
      } catch (ePostDiag) {
      }
   }
   arm();
});
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 842f6ceb */
