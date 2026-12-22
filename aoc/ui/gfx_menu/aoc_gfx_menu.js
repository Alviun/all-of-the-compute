(window._aocUiEntries = window._aocUiEntries || []).push('aoc_gfx_menu');
// V-1273 The Graphics settings page, rebuilt (Alviun 2026-11-22; gate mods.aoc.gfx_menu, default on, kill switch
// mods.aoc.gfx_menu=false gives the game's own tab back untouched; client page only).
// The game's Graphics tab stays in the page, hidden, and keeps every job it has: its checkboxes and sliders hold the
// values, its OK writes them (radiant:set_config_options), its Cancel asks about unsaved changes, and AOC's shadow
// switch (v1003_shadow_setting.js) and ACE's rows for AOC's options are applied by their own code. This script only
// draws a new layout over them and writes each choice into the control that owns it, at once, as a click on that
// control would. Nothing is written to the config before OK. Opening the page changes one control at most: a
// draw distance saved between the steps of 100 is set to the nearest step (see snapDraw).
// Layout (order and wording decided on the plan page of 2026-11-22, measurements in
// research/GRAPHICS_SETTINGS_CODE_2026-11-22.md): Display (the resolution dropdown of resolution_setting.js, which
// lives in this tab, fullscreen, vertical sync); Shadows (AOC shadows / the game's own / off) and Lamps and
// fires (10 / 50 / 100 / 250) as the two rows that change the frame most; Ambient occlusion, Anti-aliasing and Draw
// distance; Skip off-screen figures; the field of view; a collapsed Troubleshooting part with the fallback renderer
// (the light limit is set to 1 while it is on) and the speech bubble icons. Presets: Best look, Performance, Custom,
// with AOC's own recommendation per graphics card (the game's card list ends at the GTX 900 series).
// The field of view is new: the engine keeps 45 degrees and puts it back at every Apply and window resize, so the
// value is saved as mods.aoc.gfx_fov and set again through aoc:gfx_fov (call_handlers/gfx_call_handler.lua) after
// OK, after a resize and when the game page loads. The slider moves in steps of 5 degrees; sliding shows the new view
// at once; Cancel puts the saved one back.
// A control the page lacks (no AOC shadow switch, no ACE row for an AOC option, the game without ACE) leaves its row
// out. ES5 for the embedded browser.
// Since 0.99.5 (Alviun 2026-12-08: it did not look like a real graphics menu, too much text) the page shows only the
// group titles, the names, the controls and their values. What a setting does and what it costs (the hint and impact
// line under each row, still written by render) is hidden and shown in the game's own tooltip on the row's name.
(function () {
   'use strict';

   var TAG = '[aoc] PATCH gfx_menu';
   var KEY = 'mods.aoc.gfx_menu';
   var FOV_KEY = 'mods.aoc.gfx_fov';
   var FOV_DEFAULT = 45, FOV_MIN = 30, FOV_MAX = 90, FOV_STEP = 5;   // steps of 5 (Alviun 2026-11-22); 45 is one of them
   var LIGHT_STEPS = [10, 50, 100, 250];
   var ITEM_KEYS = { off: true, near: true, top: true, near_top: true };   // V-1260 mods.aoc.shadows_items
   var DRAW_STEP = 100;
   var AOC_DETAIL = { 1: 'Low', 2: 'Medium', 3: 'High' };
   var counters = { install_state: 'none', installed: 0, builds: 0, changes: 0, presets: 0, draw_snaps: 0, light_snaps: 0, moved: 0, list_released: 0, fov_calls: 0, fov_saved: 0, faults: 0, renders: 0, hidden_skips: 0 };
   var api = window._aocGfxMenu = { counters: counters };

   var T = {
      card: 'Your graphics card: ',
      rec: 'Recommended for this card: ',
      presetsTitle: 'Presets',
      preset: { best: 'Best look', perf: 'Performance', custom: 'Custom' },
      presetHint: {
         best: 'AOC shadows, 100 lamps and fires, ambient occlusion and anti-aliasing on, draw distance 1000, the extra performance switches off.',
         perf: 'For weak graphics cards: shadows and ambient occlusion off, draw distance 500, 50 lamps and fires, the extra performance switches on.',
         custom: 'Your own choices below.'
      },
      groups: { display: 'Display', big: 'Biggest effect', picture: 'Picture quality', extra: 'Extra performance', camera: 'Camera', trouble: 'Troubleshooting' },
      res: 'Resolution',
      full: 'Fullscreen',
      vsync: 'Vertical sync',
      vsyncHint: 'Holds the frame rate at your monitor\'s refresh rate.',
      shadows: 'Shadows',
      shadowMode: { aoc: 'AOC shadows', game: 'Game\'s own', off: 'Off' },
      shadowHint: {
         aoc: 'The sun, lamps and fires cast shadows. The fastest shadows.',
         game: 'The original shadows of the game. Slower than AOC shadows.',
         off: 'Nothing casts a shadow. Fastest.'
      },
      aocDetail: 'Shadow detail',
      aocDetailHint: 'Sharper sun shadows at higher levels. A new level applies after a restart.',
      classic: 'Classic shadow edges',
      classicHint: 'Hard-edged lamp shadows and block steps in roof shadows, as in the game. Only the look changes.',
      itemsNear: 'Nearby item shadows only',
      itemsNearHint: 'Distant items, hearthlings, animals and trees can lose their shadows as you zoom out or turn the camera.',
      itemsTop: 'Simplified item shadows',
      itemsTopHint: 'Items cast solid shadows in sunlight and moonlight. Gaps under tables and carts may look darker.',
      gameDetail: 'Shadow detail',
      gameDetailHint: 'Sharper shadow edges at higher levels. Every level cost the same in our test.',
      lampShadows: 'Lamp shadows',
      lights: 'Lamps and fires',
      lightsSmall: 'How many can shine at once',
      lightStep: { 10: '10', 50: '50', 100: '100', 250: '250' },   // "250", not "All" (Alviun 2026-11-22)
      lightHint: {
         10: 'Only the 10 that light most of your view shine. Saves about 3 % in a town with hundreds of lit lamps, and most of them stay dark.',
         50: 'The 50 that light most of your view shine.',
         100: 'The 100 that light most of your view shine. About 4 % slower than 50 in a town with hundreds of lit lamps.',
         250: 'Every lamp and fire in view shines, up to 250. About 18 % slower than 50 in a town with hundreds of lit lamps.'
      },
      lightOwn: 'Now: {n} (your own value). Pick a step to change it.',
      lightLocked: 'Fixed at 1 while the fallback renderer is on: lamps and fires give no light with it.',
      lightLockedOther: 'The fallback renderer is on: lamps and fires give no light with it (the limit stands at {n}).',
      ao: 'Ambient occlusion',
      aoHint: 'Soft shading in corners and under roofs.',
      aa: 'Anti-aliasing',
      aaHint: 'Smooths jagged edges. The game\'s method is SMAA.',
      hdOnly: 'Not available with the fallback renderer.',
      draw: 'Draw distance',
      drawHint: 'How far you see before the haze. Only the lowest values make the game faster; going above 1000 costs nothing.',
      skip: 'Skip off-screen figures',
      skipHint: 'Leaves out figures well outside the view. A figure can pop in late on a fast camera turn.',
      farLamps: 'Dark far lamps',
      farLampsHint: 'Only the 50 lamps and fires nearest the camera show their flame and light; the others stay dark. The game lights only 50 of them at a time anyway. Saves frame time at night in a town with hundreds of lamps. Single player only.',
      lampParts: 'Faster lamps',
      lampPartsHint: "Lamps, candles and lit windows draw their glow, sparkles and light with AOC's own particles and lights, all lamps of a kind in one go instead of one by one. Saves frame time at night in towns with many lamps. It looks alike, not identical. In multiplayer the host's choice applies to everyone.",
      perfShadows: 'Performance shadows',
      perfShadowsHint: 'Sun and moon shadows in 2 layers instead of 3: their edges get a little softer. Mostly helps large towns.',
      noFog: 'No distance fog',
      noFogHint: 'Skips the haze over far-away land. Towards the horizon far land is sharper and the edge of the world shows.',
      fov: 'Field of view (FOV)',
      fovMark: '45° default',
      fovDefault: 'Default · 45°',
      fovChanged: 'Changed · {n}°',
      fovReset: 'Reset to 45°',
      fovHint: 'How wide the camera sees. The game has always used 45°. Most players never need to change this. Maybe for cool screenshots? :0',
      fallback: 'Use fallback renderer',
      fallbackHint: 'Only if the world is drawn wrong. Lamps and fires give no light with it (the limit is fixed at 1 light), and the picture loses AOC shadows and most effects. It is slower than the normal renderer.',
      fallbackForced: 'This graphics card can only run the fallback renderer.',
      icons: 'Speech bubble icons',
      iconsHint: 'Turn off only if speech bubbles cause hitches on an old graphics chip.',
      impact: { 1: 'Low impact', 2: 'Medium impact', 3: 'High impact' }
   };
   api.text = T;

   function jslog(msg) {
      try { console.log(msg); } catch (e) {}
      try { radiant.call('radiant:browser_log', msg); } catch (e2) {}
   }
   function errText(e) { try { return String((e && e.message) || e); } catch (e2) { return '?'; } }
   function fault(where, e) {
      if (++counters.faults <= 3) { jslog(TAG + ' FAULT (' + where + ': ' + errText(e) + ')'); }
   }
   function fill(text, n) { return String(text).replace('{n}', String(n)); }

   // ---- the graphics card and AOC's recommendation -----------------------------------------------------------------
   // 'weak' = below about a GTX 1660, where the screen-size passes (ambient occlusion, anti-aliasing) are a real part
   // of the frame; everything else, unknown cards included, is 'ok'. No weak card has been measured: an estimate.
   function cardClass(renderer) {
      var s = String(renderer || '').toLowerCase(), m, n;
      if (!s) { return 'ok'; }
      if (/llvmpipe|swiftshader|softpipe|microsoft basic|gdi generic|virgl|svga3d/.test(s)) { return 'weak'; }
      if (/intel/.test(s)) { return /\barc\b/.test(s) ? 'ok' : 'weak'; }
      if (/geforce|nvidia|quadro|\bgtx\b|\brtx\b/.test(s)) {
         m = /\brtx\s*(\d{4})/.exec(s);
         if (m) { n = parseInt(m[1], 10); return (n % 100 === 50 && n < 5000) ? 'weak' : 'ok'; }
         m = /\bgtx\s*(\d{3,4})/.exec(s);
         if (m) { n = parseInt(m[1], 10); return (n === 1660 || n === 1070 || n === 1080) ? 'ok' : 'weak'; }
         if (/titan/.test(s)) { return 'ok'; }
         if (/\bgts?\s*\d|\bmx\s*\d|\bnvs\b|quadro|geforce\s*\d{3}/.test(s)) { return 'weak'; }
         return 'ok';
      }
      if (/radeon|\bamd\b|\bati\b/.test(s)) {
         m = /\brx\s*(\d{3,4})/.exec(s);
         // RX 5600 to 7900: the x600 cards and up; the 9000 series starts at the 9060
         if (m) { n = parseInt(m[1], 10); return (n >= 9000 || (n >= 1000 && n % 1000 >= 600)) ? 'ok' : 'weak'; }
         if (/vega\s*(56|64)|radeon vii|\bfury\b/.test(s)) { return 'ok'; }
         return 'weak';   // integrated Radeon graphics, the HD and R5/R7/R9 series
      }
      return 'ok';
   }
   function recommended(renderer) { return cardClass(renderer) === 'weak' ? 'perf' : 'best'; }
   api.cardClass = cardClass;
   api.recommended = recommended;

   // ---- the game's own controls ------------------------------------------------------------------------------------
   function one(view, sel) { var e = view.$(sel); return (e && e.length) ? e : null; }
   function slider(view, sel) { var s = one(view, sel); return (s && s.hasClass('ui-slider')) ? s : null; }
   function sval(view, sel, dflt) { var s = slider(view, sel); return s ? s.slider('value') : dflt; }
   function sopt(view, sel, name, dflt) { var s = slider(view, sel); return s ? s.slider('option', name) : dflt; }
   function checked(view, sel) { var b = one(view, sel); return b ? b.is(':checked') : null; }
   function setBox(view, sel, on) {
      var b = one(view, sel);
      if (!b || b.is(':checked') === !!on) { return false; }
      b.prop('checked', !!on).trigger('change');
      return true;
   }
   function setSlider(view, sel, v, descSel, descText) {
      var s = slider(view, sel);
      if (!s) { return false; }
      if (s.slider('value') !== v) { s.slider('value', v); }
      if (descSel) { var d = one(view, descSel); if (d) { d.html(descText === undefined ? v : descText); } }
      return true;
   }
   function gameCustom(view) {
      try { view._changeGraphicsPreset(view.graphics_presets.CUSTOM); } catch (e) { fault('custom preset', e); }
   }

   // Everything the page shows, read from the controls that own it.
   function read(view) {
      var S = view._aocGfx || {};
      var st = {};
      st.full = checked(view, '#opt_enableFullscreen');
      st.vsync = checked(view, '#opt_enableVsync');
      st.hasRes = !!one(view, '#aocResolutionSelect');
      // V-1425: a disabled box (AOC shadows cannot run in this window) is not an AOC shadow mode
      var ab = one(view, '#aocShadowsCheckbox');
      st.hasAoc = !!(ab && !ab.prop('disabled'));
      st.aoc = st.hasAoc ? checked(view, '#aocShadowsCheckbox') : false;
      st.detail = sval(view, '#shadowResSlider', 0);
      st.shadowMode = st.detail <= 0 ? 'off' : (st.aoc ? 'aoc' : 'game');
      st.lampShadows = sval(view, '#maxShadowsSlider', 0);
      st.lights = sval(view, '#maxLightsSlider', 50);
      st.ao = checked(view, '#opt_enableSsao');
      st.aa = checked(view, '#opt_enableAntiAliasing');
      st.draw = sval(view, '#drawDistSlider', 1000);
      st.drawMin = sopt(view, '#drawDistSlider', 'min', 500);
      st.drawMax = sopt(view, '#drawDistSlider', 'max', 1000);
      st.icons = checked(view, '#opt_enableDynamicIcons');
      st.fallback = checked(view, '#opt_disableDeferredRenderer') === true;
      var fb = one(view, '#opt_disableDeferredRenderer');
      st.fallbackForced = !!(fb && fb.prop('disabled'));
      st.hasClassic = !!one(view, '#opt__aoc__shadows_classic_edges');
      st.classic = checked(view, '#opt__aoc__shadows_classic_edges') === true;
      // V-1260: ACE's list row for the item-shadow mode holds it in data-key; before the row exists the saved value stands in
      var it = one(view, '#opt__aoc__shadows_items');
      st.hasItems = !!it;
      st.items = String((it && it.attr('data-key')) || S.items || 'off');
      if (!ITEM_KEYS[st.items]) { st.items = 'off'; }
      st.hasSkip = !!one(view, '#opt__aoc__perf_offscreen_figures');
      st.skip = checked(view, '#opt__aoc__perf_offscreen_figures') === true;
      st.hasPerfShadows = !!one(view, '#opt__aoc__perf_shadows');
      st.perfShadows = checked(view, '#opt__aoc__perf_shadows') === true;
      st.hasNoFog = !!one(view, '#opt__aoc__perf_no_distance_fog');
      st.hasFarLamps = !!one(view, '#opt__aoc__perf_far_lamps');
      st.farLamps = checked(view, '#opt__aoc__perf_far_lamps') === true;
      st.hasLampParts = !!one(view, '#opt__aoc__perf_lamp_particles');
      st.lampParts = checked(view, '#opt__aoc__perf_lamp_particles') === true;
      st.noFog = checked(view, '#opt__aoc__perf_no_distance_fog') === true;
      // ACE's list row holds its value in data-key; before the row exists the saved value stands in
      var pp = one(view, '#opt__aoc__perf_preset');
      st.hasPerfPreset = !!pp;
      st.perfPreset = String((pp && pp.attr('data-key')) || S.perfPreset || 'custom');
      if (!PERF_KEYS[st.perfPreset]) { st.perfPreset = 'custom'; }
      // AOC's older list over these switches: Max optimization holds the first two on, Game look holds all three off
      var held = st.perfPreset === 'max', stock = st.perfPreset === 'stock';
      st.effPerfShadows = held || (st.perfShadows && !stock);
      st.effNoFog = held || (st.noFog && !stock);
      st.effSkip = st.skip && !stock;
      st.fov = S.fov === undefined ? FOV_DEFAULT : S.fov;
      st.preset = S.forceCustom ? 'custom' : presetOf(st);
      return st;
   }
   api.read = read;

   // The preset whose values the page shows; 'custom' when neither matches.
   // shadows: true = the page's shadows (AOC shadows, the game's own without them), false = off.
   // Performance (Alviun 2026-11-22) is what the sweeps showed makes frames shorter: shadows off, a short draw
   // distance and ambient occlusion off (5.7 % in a 3840x2000 window on a strong card, nothing at 1920x1080; a
   // full-screen pass the graphics card pays, and no weak card is measured). Anti-aliasing stays on by his choice.
   // One preset changes everything (Alviun 2026-11-22): `extra` is AOC's three frame-rate switches (Performance
   // shadows, No distance fog, Skip off-screen figures), all on or all off.
   var PRESETS = {
      best: { shadows: true, lights: 100, ao: true, aa: true, draw: 1000, extra: false },
      perf: { shadows: false, lights: 50, ao: false, aa: true, draw: 500, extra: true }
   };
   var PERF_KEYS = { custom: 1, max: 1, stock: 1 };
   api.presets = PRESETS;
   function presetOf(st) {
      var mode = st.hasAoc ? 'aoc' : 'game';
      if (st.fallback) { return 'custom'; }
      for (var name in PRESETS) {
         var p = PRESETS[name];
         var draw = Math.max(st.drawMin, Math.min(st.drawMax, p.draw));
         // a switch the page does not have (no ACE row for it) is not part of the comparison
         var extra = (!st.hasPerfShadows || st.effPerfShadows === p.extra) && (!st.hasNoFog || st.effNoFog === p.extra) && (!st.hasSkip || st.effSkip === p.extra);
         if (extra && st.shadowMode === (p.shadows ? mode : 'off') && st.lights === p.lights && st.ao === p.ao && st.aa === p.aa && st.draw === draw) { return name; }
      }
      return 'custom';
   }
   api.presetOf = presetOf;

   // ---- writes: each goes into the control that owns the value -------------------------------------------------------
   function setShadowMode(view, mode) {
      var S = view._aocGfx, st = read(view);
      if (st.shadowMode === 'aoc') { S.lastAoc = st.detail; } else if (st.shadowMode === 'game') { S.lastGame = st.detail; }
      if (mode === 'off') {
         setSlider(view, '#shadowResSlider', 0, '#shadowResDescription', '');
      } else if (mode === 'aoc' && st.hasAoc) {
         setBox(view, '#aocShadowsCheckbox', true);   // AOC's own handler narrows the slider to its three levels
         setSlider(view, '#shadowResSlider', Math.max(1, Math.min(3, S.lastAoc || st.detail || 3)));
      } else {
         if (st.hasAoc) { setBox(view, '#aocShadowsCheckbox', false); }
         setSlider(view, '#shadowResSlider', Math.max(1, Math.min(5, S.lastGame || st.detail || 3)));
      }
      relabelDetail(view);
   }
   // the hidden slider's own description, as its slide handler would have written it
   function relabelDetail(view) {
      var v = sval(view, '#shadowResSlider', 0), d = one(view, '#shadowResDescription');
      if (!d) { return; }
      if (typeof view._aocV1003On === 'function' && view._aocV1003On() && typeof view._aocV1003Label === 'function') { view._aocV1003Label(); return; }
      try { d.html(i18n.t('stonehearth:ui.shell.settings.shadow_' + v)); } catch (e) {}
   }
   function setDetail(view, v) { setSlider(view, '#shadowResSlider', v); relabelDetail(view); }
   function setLampShadows(view, on) {
      var S = view._aocGfx, cur = sval(view, '#maxShadowsSlider', 0);
      if (cur > 0) { S.lastLampShadows = cur; }
      var v = on ? (S.lastLampShadows || 4) : 0;
      setSlider(view, '#maxShadowsSlider', v, '#maxShadowsDescription');
   }
   function setLights(view, v) { setSlider(view, '#maxLightsSlider', v, '#maxLightsDescription'); }
   function setDraw(view, v) { setSlider(view, '#drawDistSlider', v, '#drawDistDescription'); }
   // Draw distance moves in steps of 100 here, so a saved value between steps (the game's Low and Medium presets save
   // 750, which its own slider shows as 760) stands at the nearest step from the moment the page is built and is
   // saved with the next OK. The game's unsaved-changes check is given the same value, so Cancel does not ask about
   // a change the player did not make. Nothing is written to the config here.
   function snapDraw(view) {
      var s = slider(view, '#drawDistSlider');
      if (!s) { return; }
      var v = s.slider('value'), lo = s.slider('option', 'min'), hi = s.slider('option', 'max');
      var n = Math.max(lo, Math.min(hi, Math.round(v / DRAW_STEP) * DRAW_STEP));
      if (n === v) { return; }
      setDraw(view, n);
      if (view.oldConfig && view.oldConfig.draw_distance === v) { view.oldConfig.draw_distance = n; }
      counters.draw_snaps++;
   }
   // The light limit has four steps here, so a saved value that is none of them (the game's Medium preset saves 30)
   // stands at the nearest step from the moment the page is built (Alviun 2026-11-22: "ljusvalen folk har blir
   // närmaste dem har som vi tillåter"; halfway between two steps goes to the higher one, so 30 is 50) and is saved
   // with the next OK. Only when the page is told the normal renderer is on: with the fallback renderer the limit
   // stays as saved (1 there by decision). The game's unsaved-changes check is given the same value, so Cancel does
   // not ask about a change the player did not make. Nothing is written to the config here.
   function nearestLight(v) {
      var best = LIGHT_STEPS[0];
      for (var i = 1; i < LIGHT_STEPS.length; i++) {
         if (Math.abs(LIGHT_STEPS[i] - v) <= Math.abs(best - v)) { best = LIGHT_STEPS[i]; }
      }
      return best;
   }
   api.nearestLight = nearestLight;
   function snapLights(view, o) {
      var s = slider(view, '#maxLightsSlider');
      if (!s || !o || !o.use_high_quality || o.use_high_quality.value !== true) { return; }
      var v = s.slider('value');
      if (LIGHT_STEPS.indexOf(v) >= 0) { return; }
      var n = nearestLight(v);
      setLights(view, n);
      if (view.oldConfig && view.oldConfig.max_lights === v) { view.oldConfig.max_lights = n; }
      counters.light_snaps++;
   }
   function setFallback(view, on) {
      var S = view._aocGfx, st = read(view);
      if (st.fallbackForced || st.fallback === !!on) { return; }
      setBox(view, '#opt_disableDeferredRenderer', on);
      if (on) {
         // decided 2026-11-22: the light limit is 1 while the fallback renderer is on
         if (st.lights !== 1) { S.lightsBeforeFallback = st.lights; setLights(view, 1); }
      } else {
         // back to the limit from before, 50 without one, and always one of the steps
         var back = st.lights === 1 ? (S.lightsBeforeFallback || 50) : st.lights;
         if (LIGHT_STEPS.indexOf(back) < 0) { back = nearestLight(back); }
         if (back !== st.lights) { setLights(view, back); }
      }
   }
   // AOC's "Graphics performance" is a list row of ACE's (a custom selector whose value is its data-key, read by
   // ACE's own Apply); the choice is written into it the way ACE itself sets a list row
   function setPerfPreset(view, key) {
      var sel = one(view, '#opt__aoc__perf_preset');
      var G = window.App && App.guiHelper;
      if (!sel || !G || typeof G.setListSelectorValue !== 'function' || !PERF_KEYS[key]) { return false; }
      if (String(sel.attr('data-key')) === key) { return false; }
      G.setListSelectorValue(sel.closest('.custom-select'), { key: key, display_name: 'i18n(aoc:settings.perf_preset.' + key + ')',
         description: 'i18n(aoc:settings.perf_preset.' + key + '_description)' });
      return true;
   }
   // V-1260: the item-shadow mode, written into ACE's list row the way setPerfPreset writes its own
   function setItems(view, key) {
      var sel = one(view, '#opt__aoc__shadows_items');
      var G = window.App && App.guiHelper;
      if (!sel || !G || typeof G.setListSelectorValue !== 'function' || !ITEM_KEYS[key]) { return false; }
      if (String(sel.attr('data-key')) === key) { return false; }
      G.setListSelectorValue(sel.closest('.custom-select'), { key: key, display_name: 'i18n(aoc:settings.shadows_items.' + key + ')',
         description: 'i18n(aoc:settings.shadows_items.' + key + '_description)' });
      return true;
   }
   // AOC's graphics options are drawn on this page, so ACE's rows for them under Gameplay are hidden. They stay in
   // the window and keep their values: ACE's own Apply reads them.
   var MOVED = ['perf_preset', 'perf_shadows', 'perf_no_distance_fog', 'perf_offscreen_figures', 'shadows_classic_edges', 'perf_far_lamps', 'perf_lamp_particles', 'shadows_items'];
   function hideMoved(view) {
      for (var i = 0; i < MOVED.length; i++) {
         var e = one(view, '#opt__aoc__' + MOVED[i]);
         var r = e ? e.closest('.setting') : null;
         if (r && r.length && !r.hasClass('aocGfxMoved')) { r.addClass('aocGfxMoved'); counters.moved++; }
      }
   }
   // AOC's older "Graphics performance" list is not a choice on this page. A saved Max optimization or Game look
   // keeps working as it did; the first time the player changes one of the three switches or picks a preset, the
   // switches are written as that list held them and the list is set to Custom, so each switch then means what it
   // shows. Nothing is written by opening the page.
   function ownSwitches(view) {
      var st = read(view);
      if (!st.hasPerfPreset || st.perfPreset === 'custom') { return; }
      setBox(view, '#opt__aoc__perf_shadows', st.effPerfShadows);
      setBox(view, '#opt__aoc__perf_no_distance_fog', st.effNoFog);
      setBox(view, '#opt__aoc__perf_offscreen_figures', st.effSkip);
      setPerfPreset(view, 'custom');
      counters.list_released++;
   }
   function setExtra(view, sel, on) {
      ownSwitches(view);
      setBox(view, sel, on);
   }
   function applyPreset(view, name) {
      var p = PRESETS[name], st = read(view);
      if (!p) { return; }
      ownSwitches(view);
      setBox(view, '#opt__aoc__perf_shadows', p.extra);
      setBox(view, '#opt__aoc__perf_no_distance_fog', p.extra);
      setBox(view, '#opt__aoc__perf_offscreen_figures', p.extra);
      if (st.fallback && !st.fallbackForced) { setFallback(view, false); }
      setShadowMode(view, p.shadows ? (st.hasAoc ? 'aoc' : 'game') : 'off');
      // a card that can only run the fallback renderer keeps its light limit, ambient occlusion and anti-aliasing (the
      // page locks them; a preset wrote 100/on/1 behind the lock)
      if (!st.fallbackForced) {
         setLights(view, p.lights);
         setBox(view, '#opt_enableSsao', p.ao);
         setBox(view, '#opt_enableAntiAliasing', p.aa);
      }
      setDraw(view, Math.max(st.drawMin, Math.min(st.drawMax, p.draw)));
      counters.presets++;
   }
   api.applyPreset = applyPreset;

   // ---- the field of view -------------------------------------------------------------------------------------------
   function clampFov(v) {
      v = Number(v);
      if (!isFinite(v)) { return FOV_DEFAULT; }
      v = Math.round(v / FOV_STEP) * FOV_STEP;
      return Math.max(FOV_MIN, Math.min(FOV_MAX, v));
   }
   // api.wantFov is the newest value asked for by any source (the slider's preview, Reset, OK, a closed window, the
   // saved value at page load). The engine puts 45 back at every Apply and window resize, and what is sent again then
   // is this newest wish, never a value an older timer remembered (G-1340: an old repeat took the preview over).
   function callFov(v, why) {
      counters.fov_calls++;
      api.wantFov = clampFov(v);
      try {
         radiant.call('aoc:gfx_fov', clampFov(v)).fail(function (e) {
            if (!api._fovFailed) { api._fovFailed = true; jslog(TAG + ' field of view not set (' + why + '): ' + JSON.stringify(e)); }
         });
      } catch (e2) { fault('field of view call', e2); }
   }
   // the saved value set again: the engine puts 45 back at every Apply and window resize
   function reapplySavedFov(why) {
      radiant.call('radiant:get_config', FOV_KEY).done(function (o) {
         var v = o ? o[FOV_KEY] : undefined;
         if (v === undefined || v === null) { return; }
         v = clampFov(v);
         api.savedFov = v;
         if (v !== FOV_DEFAULT || why !== 'page load') { callFov(v, why); }
      });
   }
   api.reapplySavedFov = reapplySavedFov;

   // ---- drawing -------------------------------------------------------------------------------------------------------
   var CSS = [
      '#graphicsTab.aocGfxOn > *:not(#aocGfx):not(h2) { display: none !important; }',
      // the tab ends above the window's OK and Cancel, which otherwise lie over a long tab's last rows
      '#settings .settingsDiv .window #graphicsTab.aocGfxOn { bottom: 166px; }',
      '#aocGfx { padding: 0 6px 16px 0; }',
      '.aocGfxPointer { margin: 4px 0 12px 0; padding: 8px 10px; border: 1px solid #000; background: rgba(0,0,0,0.13); }',
      '.aocGfxPointer button { margin: 6px 0 0 0; display: block; }',
      // The look is the game's own: text inherits the window's font, group titles are its h3 (header font and colour),
      // names are its labels, small grey text is its graphics card line (#gfxCardSetting), and every group stands in
      // a bordered box as the game's own tab does (.settingsBorder: a black line, 10 px inside), one row per setting
      // with a line between rows.
      '#aocGfx h3.aocGfxGroup { margin: 22px 0 0 2px; font-size: 20px; }',
      '#aocGfx .aocGfxBox { border: 1px solid #000; background: rgba(0,0,0,0.13); padding: 2px 14px; margin: 6px 0 0 0; }',
      '#aocGfx .aocGfxRow { position: relative; padding: 12px 0 13px 0; }',
      '#aocGfx .aocGfxRow + .aocGfxRow { border-top: 1px solid rgba(0,0,0,0.38); }',
      '#aocGfx .aocGfxSub { margin: 10px 0 0 12px; padding: 2px 0 2px 16px; border-left: 3px solid rgba(0,0,0,0.38); }',
      '#aocGfx .aocGfxSub .aocGfxPart + .aocGfxPart { margin-top: 10px; }',
      '#aocGfx .aocGfxLine { position: relative; min-height: 32px; }',
      '#aocGfx .aocGfxCard { color: #a8a8a8; font-size: 12px; line-height: 18px; margin: 0 0 8px 0; }',
      '#aocGfx .aocGfxCard b { color: #fff; font-weight: normal; }',
      '#aocGfx label.aocGfxName { display: inline-block; vertical-align: top; width: 200px; padding: 0; }',
      '#aocGfx label.aocGfxName small { display: block; margin-top: -8px; color: #a8a8a8; font-size: 12px; line-height: 14px; white-space: nowrap; }',
      '#aocGfx label.aocGfxName.wide { width: auto; min-width: 200px; padding-right: 14px; white-space: nowrap; }',
      '#aocGfx .aocGfxSeg { display: inline-block; vertical-align: top; position: relative; }',
      '#aocGfx .aocGfxSeg span.opt { display: inline-block; position: relative; margin-right: 10px; }',
      '#aocGfx .aocGfxCheck { position: relative; }',
      // under a control: what it does on the left, what it costs on the right
      '#aocGfx .aocGfxFoot { margin-top: 5px; overflow: hidden; }',
      '#aocGfx .aocGfxHint { color: #ccbe9a; font-size: 13px; line-height: 18px; }',
      '#aocGfx .aocGfxImp { float: right; margin: 2px 0 0 14px; font-size: 12px; line-height: 16px; color: #a8a8a8; white-space: nowrap; }',
      '#aocGfx .aocGfxImp i { display: inline-block; width: 12px; height: 6px; margin-right: 2px; background: rgba(0,0,0,0.4); }',
      '#aocGfx .aocGfxImp.lv1 i:nth-child(-n+1), #aocGfx .aocGfxImp.lv2 i:nth-child(-n+2), #aocGfx .aocGfxImp.lv3 i:nth-child(-n+3) { background: #ffc000; }',
      '#aocGfx .aocGfxImp b { font-weight: normal; margin-left: 5px; color: #fff; }',
      '#aocGfx .aocGfxImp em { font-style: normal; margin-left: 4px; }',
      '#aocGfx .aocGfxSlide { display: inline-block; vertical-align: top; position: relative; width: 300px; padding-top: 2px; }',
      '#aocGfx .aocGfxSlide .ui-slider { margin: 10px 8px 0 6px; }',
      '#aocGfx .aocGfxOut { display: inline-block; vertical-align: top; width: 64px; text-align: right; font-size: 14px; line-height: 32px; }',
      '#aocGfx .aocGfxMark { position: absolute; top: 26px; width: 80px; margin-left: -34px; text-align: center; font-size: 11px; line-height: 12px; color: #a8a8a8; white-space: nowrap; }',
      '#aocGfx .aocGfxMark:before { content: ""; position: absolute; left: 40px; top: -16px; width: 1px; height: 14px; background: #ffc000; }',
      // a fixed width: the text changes between "Default · 45°" and "Changed · 60°" while the slider moves, and the
      // reset button beside it must stay where it is (Alviun 2026-11-22)
      '#aocGfx .aocGfxState { display: inline-block; min-width: 150px; margin: 16px 12px 0 0; font-size: 13px; }',
      '#aocGfx button.aocGfxBtn { min-width: 0; font-size: 14px; padding: 2px 12px; }',
      // the resolution list: ACE's own selector (the game's "well" frame) where the page has it, a plain one otherwise
      '#aocGfx .aocGfxResHolder { display: inline-block; vertical-align: top; }',
      '#aocGfx .aocGfxResHolder .custom-select { width: 300px; }',
      '#aocGfx select.aocGfxSelect { background: #222; color: #eee; border: 1px solid #555; padding: 2px 6px; font-size: 14px; margin-top: 5px; }',
      '#aocGfx #aocGfxPreset .opt[data-rec="1"] label:after { content: " \\2605"; color: #ffc000; }',
      '#aocGfx .aocGfxFold { cursor: pointer; }',
      '#aocGfx .aocGfxFold:before { content: "\\25B8  "; }',
      '#aocGfx .aocGfxFold.open:before { content: "\\25BE  "; }',
      // 0.99.5: a graphics menu shows names and controls; what a row does and costs is its tooltip (see tips())
      '#aocGfx .aocGfxFoot, #aocGfx label.aocGfxName small, #aocGfx .aocGfxMark, #aocGfx .aocGfxState, #aocGfx .aocGfxRecLine { display: none !important; }',
      '#aocGfx .aocGfxRow { padding: 7px 0 8px 0; }',
      '#aocGfx .aocGfxCard { margin: 0 0 4px 0; }',
      '#aocGfx .aocGfxSub { margin-top: 6px; }',
      '#aocGfx h3.aocGfxGroup { margin-top: 16px; }',
      '#aocGfx .aocGfxTipped { cursor: default; }',
      '#aocGfx .aocGfxGone { display: none !important; }',
      '#settings .setting.aocGfxMoved { display: none !important; }'
   ].join('\n');

   function ensureStyle() {
      if (document.getElementById('aocGfxStyle')) { return; }
      var s = document.createElement('style');
      s.id = 'aocGfxStyle';
      s.type = 'text/css';
      s.appendChild(document.createTextNode(CSS));
      (document.head || document.getElementsByTagName('head')[0]).appendChild(s);
   }

   function div(cls, html) { var e = $('<div>'); if (cls) { e.addClass(cls); } if (html !== undefined) { e.html(html); } return e; }
   function impact(level, part) {
      return $('<span>').addClass('aocGfxImp lv' + level).attr('data-impact', level)
         .append('<i></i><i></i><i></i>').append($('<b>').text(T.impact[level])).append($('<em>').text('· ' + part));
   }
   // one checkbox in the game's own markup (a hidden input and the label that draws the box)
   function check(id, label) {
      var box = $('<input>').attr({ type: 'checkbox', id: id });
      return { wrap: div('aocGfxLine aocGfxCheck').append(box).append($('<label>').attr('for', id).text(label)), box: box };
   }
   // one choice of several, as radio buttons in the game's own markup
   function seg(id, options) {
      var wrap = $('<span>').addClass('aocGfxSeg').attr('id', id);
      for (var i = 0; i < options.length; i++) {
         var oid = id + '_' + options[i].v;
         wrap.append($('<span>').addClass('opt').attr('data-v', options[i].v)
            .append($('<input>').attr({ type: 'radio', name: id, id: oid, value: options[i].v }))
            .append($('<label>').attr('for', oid).text(options[i].label)));
      }
      return wrap;
   }
   function segSet(root, id, v) {
      root.find('#' + id + ' input[type=radio]').each(function () { $(this).prop('checked', String($(this).val()) === String(v)); });
   }
   function row(n) { return div('aocGfxRow').attr('data-row', n); }
   function group(text) { return $('<h3>').addClass('aocGfxGroup').text(text); }
   function box() { return div('aocGfxBox'); }
   // the line under a control: what it costs at the right (when it has an impact label), what it does at the left
   function foot(level, part, hint) { var f = div('aocGfxFoot'); if (level) { f.append(impact(level, part)); } return f.append(hint); }
   function named(text, small) {
      var e = $('<label>').addClass('aocGfxName').text(text);
      if (small) { e.append($('<small>').text(small)); }
      return e;
   }

   // The tooltip of a row: its name as the title, what it does (the hidden hint, read when the mouse arrives, so it
   // follows the current choice) and what it costs. The game's own helper and markup (tooltip_helper.js).
   function tipFor(foot, title, extra) {
      var hint = $.trim(foot.find('.aocGfxHint').text()), imp = foot.find('.aocGfxImp');
      var cost = imp.length ? $.trim(imp.find('b').text() + ' ' + imp.find('em').text()) : '';
      if (extra) { hint = hint ? hint + ' ' + extra : extra; }
      if (!hint && !cost) { return null; }
      var tip = $('<div>').addClass('detailedTooltip');
      if (title) {
         var top = $('<div>').addClass('tooltipTop').append($('<div>').addClass('tooltipTitle').append($('<h2>').text(title)));
         if (cost) { top.append($('<div>').addClass('tooltipAdditionalInfo').text(cost)); }
         tip.append(top);
      }
      if (hint) { tip.append($('<span>').text(hint)); }
      return tip;
   }
   function tips(view, root) {
      var H = window.App && App.tooltipHelper;
      if (!H || typeof H.createDynamicTooltip !== 'function') { return; }
      root.find('.aocGfxFoot').each(function () {
         var foot = $(this), owner = foot.parent(), line = owner.children('.aocGfxLine').first();
         if (!line.length) { return; }
         var label = line.children('label').first(), target = label.length ? label : line;
         var preset = owner.find('#aocGfxPreset').length > 0;
         var title = preset ? T.presetsTitle : (label.length ? $.trim(label.clone().children('small').remove().end().text()) : '');
         target.addClass('aocGfxTipped');
         try {
            H.createDynamicTooltip(target, function () {
               var S = view._aocGfx || {};
               return tipFor(foot, title, preset ? T.rec + T.preset[S.rec || 'best'] + ' ★' : '');
            });
         } catch (e) { fault('tooltip', e); }
      });
   }

   function build(view, o) {
      var tab = one(view, '#graphicsTab');
      if (!tab) { return false; }
      ensureStyle();
      tab.find('#aocGfx').remove();
      var S = view._aocGfx = view._aocGfx || {};
      S.card = (o && o.gfx_card_renderer) || S.card || '';
      S.rec = recommended(S.card);
      snapDraw(view);
      snapLights(view, o);
      var root = div().attr('id', 'aocGfx');
      var changed = function (fn) {
         return function () {
            try { fn.apply(this, arguments); counters.changes++; gameCustom(view); } catch (e) { fault('change', e); }
            render(view);
         };
      };

      // the card, AOC's recommendation and the presets
      var top = box().attr('id', 'aocGfxTopBox').append(row(0)
         .append(div('aocGfxCard').attr('id', 'aocGfxCard')
            .append(document.createTextNode(T.card)).append($('<b>').attr('id', 'aocGfxCardName').text(S.card || '?'))
            .append($('<span>').addClass('aocGfxRecLine').append('<br>').append(document.createTextNode(T.rec)).append($('<b>').attr('id', 'aocGfxRec').text(T.preset[S.rec]))))
         .append(div('aocGfxLine').append(seg('aocGfxPreset', [{ v: 'best', label: T.preset.best }, { v: 'perf', label: T.preset.perf }, { v: 'custom', label: T.preset.custom }])))
         .append(foot(null, null, div('aocGfxHint').attr('id', 'aocGfxPresetHint'))));
      root.append(top);
      top.on('change', '#aocGfxPreset input', function () {
         var v = $(this).val();
         try {
            S.forceCustom = (v === 'custom');
            if (v !== 'custom') { applyPreset(view, v); gameCustom(view); }
         } catch (e) { fault('preset', e); }
         render(view);
      });

      // Display: the resolution, fullscreen, vertical sync
      var bDisplay = box(), full = check('aocGfxFull', T.full), vs = check('aocGfxVsync', T.vsync);
      var res = $('<select>').attr('id', 'aocGfxRes').addClass('aocGfxSelect');
      bDisplay.append(row(1).attr('id', 'aocGfxResRow')
         .append(div('aocGfxLine').append(named(T.res)).append($('<span>').addClass('aocGfxResHolder').attr('id', 'aocGfxResHolder').append(res)))
         .append(foot(2, 'GPU', div('aocGfxHint').attr('id', 'aocGfxResHint'))));
      bDisplay.append(div('aocGfxRow').append(full.wrap));
      bDisplay.append(div('aocGfxRow').append(vs.wrap).append(foot(null, null, div('aocGfxHint', T.vsyncHint))));
      root.append(group(T.groups.display)).append(bDisplay);
      // AOC's resolution dropdown owns the choice and saves it on OK (the engine reads it at the next start)
      res.on('change', function () {
         try { var o = one(view, '#aocResolutionSelect'); if (o) { o.val($(this).val()).trigger('change'); counters.changes++; } } catch (e) { fault('resolution', e); }
         render(view);
      });
      full.box.on('change', changed(function () { setBox(view, '#opt_enableFullscreen', $(this).is(':checked')); }));
      vs.box.on('change', changed(function () { setBox(view, '#opt_enableVsync', $(this).is(':checked')); }));

      // Biggest effect: shadows, lamps and fires
      var bBig = box(), r2 = row(2);
      r2.append(div('aocGfxLine').append(named(T.shadows))
         .append(seg('aocGfxShadows', [{ v: 'aoc', label: T.shadowMode.aoc }, { v: 'game', label: T.shadowMode.game }, { v: 'off', label: T.shadowMode.off }])));
      r2.append(foot(2, 'CPU', div('aocGfxHint').attr('id', 'aocGfxShadowsHint')));
      r2.on('change', '#aocGfxShadows input', changed(function () { setShadowMode(view, $(this).val()); }));

      var subAoc = div('aocGfxSub').attr('id', 'aocGfxSubAoc'), classic = check('aocGfxClassic', T.classic);
      subAoc.append(div('aocGfxPart')
         .append(div('aocGfxLine').append(named(T.aocDetail))
            .append(seg('aocGfxAocDetail', [{ v: 1, label: AOC_DETAIL[1] }, { v: 2, label: AOC_DETAIL[2] }, { v: 3, label: AOC_DETAIL[3] }])))
         .append(foot(null, null, div('aocGfxHint', T.aocDetailHint))));
      subAoc.append(div('aocGfxPart').attr('id', 'aocGfxClassicRow').append(classic.wrap).append(foot(null, null, div('aocGfxHint', T.classicHint))));
      // V-1260: two switches that also work together (Alviun via Codex G-1499); both off is All
      var itNear = check('aocGfxItemsNear', T.itemsNear), itTop = check('aocGfxItemsTop', T.itemsTop);
      subAoc.append(div('aocGfxPart').attr('id', 'aocGfxItemsNearRow').append(itNear.wrap).append(foot(2, 'CPU', div('aocGfxHint', T.itemsNearHint))));
      subAoc.append(div('aocGfxPart').attr('id', 'aocGfxItemsTopRow').append(itTop.wrap).append(foot(2, 'CPU', div('aocGfxHint', T.itemsTopHint))));
      r2.append(subAoc);
      var itemsKey = function () {
         var n = itNear.box.is(':checked'), t = itTop.box.is(':checked');
         return n ? (t ? 'near_top' : 'near') : (t ? 'top' : 'off');
      };
      itNear.box.on('change', changed(function () { setItems(view, itemsKey()); }));
      itTop.box.on('change', changed(function () { setItems(view, itemsKey()); }));
      subAoc.on('change', '#aocGfxAocDetail input', changed(function () { setDetail(view, parseInt($(this).val(), 10)); }));
      classic.box.on('change', changed(function () { setBox(view, '#opt__aoc__shadows_classic_edges', $(this).is(':checked')); }));

      var subGame = div('aocGfxSub').attr('id', 'aocGfxSubGame'), gd = $('<div>').attr('id', 'aocGfxGameDetail'), lampSh = check('aocGfxLampShadows', T.lampShadows);
      subGame.append(div('aocGfxPart')
         .append(div('aocGfxLine').append(named(T.gameDetail)).append($('<span>').addClass('aocGfxSlide').append(gd))
            .append($('<span>').addClass('aocGfxOut').attr('id', 'aocGfxGameDetailOut')))
         .append(foot(null, null, div('aocGfxHint', T.gameDetailHint))));
      subGame.append(div('aocGfxPart').append(lampSh.wrap));
      r2.append(subGame);
      gd.slider({ min: 1, max: 5, step: 1, value: 3, slide: function (ev, ui) {
         try { setDetail(view, ui.value); counters.changes++; gameCustom(view); root.find('#aocGfxGameDetailOut').text(ui.value); } catch (e) { fault('shadow detail', e); }
      }, stop: function () { render(view); } });
      lampSh.box.on('change', changed(function () { setLampShadows(view, $(this).is(':checked')); }));

      var r3 = row(3);
      r3.append(div('aocGfxLine').append(named(T.lights, T.lightsSmall))
         .append(seg('aocGfxLights', [{ v: 10, label: T.lightStep[10] }, { v: 50, label: T.lightStep[50] }, { v: 100, label: T.lightStep[100] }, { v: 250, label: T.lightStep[250] }])));
      r3.append(foot(3, 'CPU', div('aocGfxHint').attr('id', 'aocGfxLightsHint')));
      r3.on('change', '#aocGfxLights input', changed(function () { setLights(view, parseInt($(this).val(), 10)); }));
      root.append(group(T.groups.big)).append(bBig.append(r2).append(r3));

      // Picture quality
      var bPicture = box(), r4 = row(4), ao = check('aocGfxAo', T.ao), r5 = row(5), aa = check('aocGfxAa', T.aa), r6 = row(6), dd = $('<div>').attr('id', 'aocGfxDraw');
      r4.append(ao.wrap).append(foot(1, 'GPU', div('aocGfxHint').attr('id', 'aocGfxAoHint')));
      ao.box.on('change', changed(function () { setBox(view, '#opt_enableSsao', $(this).is(':checked')); }));
      r5.append(aa.wrap).append(foot(1, 'GPU', div('aocGfxHint').attr('id', 'aocGfxAaHint')));
      aa.box.on('change', changed(function () { setBox(view, '#opt_enableAntiAliasing', $(this).is(':checked')); }));
      r6.append(div('aocGfxLine').append(named(T.draw)).append($('<span>').addClass('aocGfxSlide').append(dd))
         .append($('<span>').addClass('aocGfxOut').attr('id', 'aocGfxDrawOut')));
      r6.append(foot(2, 'CPU', div('aocGfxHint', T.drawHint)));
      root.append(group(T.groups.picture)).append(bPicture.append(r4).append(r5).append(r6));
      dd.slider({ min: sopt(view, '#drawDistSlider', 'min', 500), max: sopt(view, '#drawDistSlider', 'max', 1000), step: DRAW_STEP, value: 1000, slide: function (ev, ui) {
         try { setDraw(view, ui.value); counters.changes++; gameCustom(view); root.find('#aocGfxDrawOut').text(ui.value); } catch (e) { fault('draw distance', e); }
      }, stop: function () { render(view); } });

      // Extra performance
      // AOC's own frame-rate switches (ACE's rows for them, hidden under Gameplay); the preset row at the top sets them
      var ps = check('aocGfxPerfShadows', T.perfShadows), nf = check('aocGfxNoFog', T.noFog);
      var rs = div('aocGfxRow').attr('id', 'aocGfxPerfShadowsRow').append(ps.wrap).append(foot(1, 'CPU', div('aocGfxHint').attr('id', 'aocGfxPerfShadowsHint')));
      var rf = div('aocGfxRow').attr('id', 'aocGfxNoFogRow').append(nf.wrap).append(foot(1, 'CPU', div('aocGfxHint').attr('id', 'aocGfxNoFogHint')));
      var r7 = row(7).attr('id', 'aocGfxSkipRow'), skip = check('aocGfxSkip', T.skip);
      r7.append(skip.wrap).append(foot(1, 'CPU', div('aocGfxHint').attr('id', 'aocGfxSkipHint')));
      // V-1303: on its own switch, not part of the presets
      var fl = check('aocGfxFarLamps', T.farLamps);
      var rl = div('aocGfxRow').attr('id', 'aocGfxFarLampsRow').append(fl.wrap).append(foot(2, 'CPU', div('aocGfxHint').attr('id', 'aocGfxFarLampsHint')));
      // V-1309: on its own switch, not part of the presets
      var lp = check('aocGfxLampParts', T.lampParts);
      var rp = div('aocGfxRow').attr('id', 'aocGfxLampPartsRow').append(lp.wrap).append(foot(2, 'GPU', div('aocGfxHint').attr('id', 'aocGfxLampPartsHint')));
      root.append(group(T.groups.extra).attr('id', 'aocGfxExtraGroup')).append(box().attr('id', 'aocGfxExtraBox').append(rs).append(rf).append(r7).append(rl).append(rp));
      fl.box.on('change', changed(function () { setBox(view, '#opt__aoc__perf_far_lamps', $(this).is(':checked')); }));
      lp.box.on('change', changed(function () { setBox(view, '#opt__aoc__perf_lamp_particles', $(this).is(':checked')); }));
      ps.box.on('change', changed(function () { setExtra(view, '#opt__aoc__perf_shadows', $(this).is(':checked')); }));
      nf.box.on('change', changed(function () { setExtra(view, '#opt__aoc__perf_no_distance_fog', $(this).is(':checked')); }));
      skip.box.on('change', changed(function () { setExtra(view, '#opt__aoc__perf_offscreen_figures', $(this).is(':checked')); }));

      // Camera: the field of view, alone and last
      var r8 = row(8), fv = $('<div>').attr('id', 'aocGfxFov');
      var mark = $('<span>').addClass('aocGfxMark').text(T.fovMark)
         .css('left', (100 * (FOV_DEFAULT - FOV_MIN) / (FOV_MAX - FOV_MIN)) + '%');
      r8.append(div('aocGfxLine').append($('<label>').addClass('aocGfxName wide').text(T.fov))
         .append($('<span>').addClass('aocGfxSlide').append(fv).append(mark))
         .append($('<span>').addClass('aocGfxOut').attr('id', 'aocGfxFovOut')));
      r8.append(div('aocGfxLine').append($('<span>').addClass('aocGfxState').attr('id', 'aocGfxFovState'))
         .append($('<button>').attr({ type: 'button', id: 'aocGfxFovReset' }).addClass('aocGfxBtn').text(T.fovReset)));
      r8.append(foot(null, null, div('aocGfxHint', T.fovHint)));
      root.append(group(T.groups.camera)).append(box().append(r8));
      var showFov = function (v) {
         S.fov = clampFov(v);
         root.find('#aocGfxFovOut').text(S.fov + '°');
         root.find('#aocGfxFovState').text(S.fov === FOV_DEFAULT ? T.fovDefault : fill(T.fovChanged, S.fov));
      };
      fv.slider({ min: FOV_MIN, max: FOV_MAX, step: FOV_STEP, value: FOV_DEFAULT, slide: function (ev, ui) {
         try { showFov(ui.value); callFov(S.fov, 'slider'); counters.changes++; } catch (e) { fault('field of view', e); }
      } });
      r8.on('click', '#aocGfxFovReset', function () {
         try { showFov(FOV_DEFAULT); fv.slider('value', FOV_DEFAULT); callFov(FOV_DEFAULT, 'reset'); counters.changes++; } catch (e) { fault('field of view reset', e); }
         return false;
      });

      // Troubleshooting, collapsed
      var fold = group(T.groups.trouble).addClass('aocGfxFold').attr('id', 'aocGfxFold');
      var trouble = box().attr('id', 'aocGfxTrouble').addClass('aocGfxGone');
      var fb = check('aocGfxFallback', T.fallback), ic = check('aocGfxIcons', T.icons);
      trouble.append(div('aocGfxRow').append(fb.wrap).append(foot(null, null, div('aocGfxHint').attr('id', 'aocGfxFallbackHint'))));
      trouble.append(div('aocGfxRow').append(ic.wrap).append(foot(null, null, div('aocGfxHint', T.iconsHint))));
      root.append(fold).append(trouble);
      fold.on('click', function () { var open = trouble.hasClass('aocGfxGone'); trouble.toggleClass('aocGfxGone', !open); fold.toggleClass('open', open); });
      fb.box.on('change', changed(function () { setFallback(view, $(this).is(':checked')); }));
      ic.box.on('change', changed(function () { setBox(view, '#opt_enableDynamicIcons', $(this).is(':checked')); }));

      tab.append(root).addClass('aocGfxOn');
      tips(view, root);
      counters.builds++;

      // the saved field of view and AOC's old performance preset, read once per build
      radiant.call('radiant:get_config', FOV_KEY).done(function (c) {
         if (view.isDestroyed || view.isDestroying) { return; }
         var v = c ? c[FOV_KEY] : undefined;
         S.savedFov = (v === undefined || v === null) ? FOV_DEFAULT : clampFov(v);
         if (S.fov === undefined) { S.fov = S.savedFov; }
         render(view);
      });
      radiant.call('radiant:get_config', 'mods.aoc.perf_preset').done(function (c) {
         if (view.isDestroyed || view.isDestroying) { return; }
         S.perfPreset = c ? c['mods.aoc.perf_preset'] : undefined;
         render(view);
      });
      radiant.call('radiant:get_config', 'mods.aoc.shadows_items').done(function (c) {
         if (view.isDestroyed || view.isDestroying) { return; }
         S.items = c ? c['mods.aoc.shadows_items'] : undefined;
         render(view);
      });
      // AOC's shadow switch and ACE's rows for AOC's options arrive after their own config calls
      var tries = 0;
      if (S.timer) { clearInterval(S.timer); }
      S.timer = setInterval(function () {
         if (view.isDestroyed || view.isDestroying || ++tries > 40) { clearInterval(S.timer); S.timer = null; return; }
         render(view);
      }, 250);
      render(view);
      // Ember writes the tab's bound checkboxes after the game's own update returns: show them as soon as they stand
      setTimeout(function () { if (!view.isDestroyed && !view.isDestroying) { render(view); } }, 0);
      setTimeout(function () { if (!view.isDestroyed && !view.isDestroying) { render(view); } }, 80);
      return true;
   }

   // The resolution list as ACE's settings page draws its own lists (App.guiHelper.createCustomSelector: the game's
   // "well" frame); the plain select stays behind it and carries the value. Without that helper (the game without
   // ACE) the plain select is shown.
   function skinResolution(root, mine, sig) {
      var G = window.App && App.guiHelper;
      if (!G || typeof G.createCustomSelector !== 'function' || typeof G.setListSelectorValue !== 'function') { return; }
      try {
         var holder = root.find('#aocGfxResHolder'), skin = holder.find('.custom-select');
         if (!skin.length || holder.attr('data-sig') !== sig) {
            skin.remove();
            var vals = [];
            mine.find('option').each(function () { vals.push({ key: this.value, display_name: $(this).text() }); });
            skin = G.createCustomSelector('aocGfxResList', vals, function (id, value) { mine.val(value.key).trigger('change'); }).container;
            holder.append(skin).attr('data-sig', sig);
            mine.addClass('aocGfxGone');
         }
         var cur = mine.val();
         if (skin.find('.select-selected').attr('data-key') !== cur) {
            var text = '';
            mine.find('option').each(function () { if (this.value === cur) { text = $(this).text(); } });
            G.setListSelectorValue(skin, { key: cur, display_name: text });
         }
      } catch (e) {
         root.find('#aocGfxResHolder .custom-select').remove();
         mine.removeClass('aocGfxGone');
         fault('resolution list', e);
      }
   }

   // Shows what the game's controls hold. Writes nothing.
   function render(view) {
      var root;
      // V-1435: a hidden window is not painted. The game creates Settings hidden and closes it by hiding it; the
      // 250 ms refresh below then ran its whole body up to 40 times behind a window nobody saw (and 600 text writes
      // on a window created hidden). show() paints it again before the player sees it. Only an explicit hidden state
      // counts: a window that has not been shown or hidden yet is painted as before.
      try { if (view && typeof view.get === 'function' && view.get('isVisible') === false) { counters.hidden_skips++; return null; } } catch (eH) {}
      counters.renders++;
      try {
         root = one(view, '#aocGfx');
         if (!root) { return null; }
         var S = view._aocGfx || {}, st = read(view);
         var gone = function (sel, hide) { root.find(sel).toggleClass('aocGfxGone', !!hide); };
         // a disabled input draws greyed through the game's own style (input:disabled + label)
         var off = function (sel, disabled) { root.find(sel).prop('disabled', !!disabled); };
         var box = function (id, on) { root.find('#' + id).prop('checked', !!on); };

         segSet(root, 'aocGfxPreset', st.preset);
         root.find('#aocGfxPreset .opt').each(function () {
            var isRec = $(this).attr('data-v') === S.rec;
            $(this).attr('data-rec', isRec ? '1' : '0');
         });
         root.find('#aocGfxPresetHint').text(T.presetHint[st.preset]);

         gone('#aocGfxResRow', !st.hasRes);
         if (st.hasRes) {
            var orig = one(view, '#aocResolutionSelect'), mine = root.find('#aocGfxRes'), sig = '';
            orig.find('option').each(function () { sig += this.value + '=' + $(this).text() + '|'; });
            if (mine.attr('data-sig') !== sig) {
               mine.empty();
               orig.find('option').each(function () { mine.append($('<option>').attr('value', this.value).text($(this).text())); });
               mine.attr('data-sig', sig);
            }
            if (mine.val() !== orig.val()) { mine.val(orig.val()); }
            skinResolution(root, mine, sig);
            var oh = one(view, '#aocResolutionHint');
            root.find('#aocGfxResHint').text(oh ? oh.text() : '');
         }
         box('aocGfxFull', st.full);
         box('aocGfxVsync', st.vsync);

         gone('#aocGfxShadows .opt[data-v=aoc]', !st.hasAoc);
         segSet(root, 'aocGfxShadows', st.shadowMode);
         root.find('#aocGfxShadowsHint').text(T.shadowHint[st.shadowMode]);
         gone('#aocGfxSubAoc', st.shadowMode !== 'aoc');
         gone('#aocGfxSubGame', st.shadowMode !== 'game');
         segSet(root, 'aocGfxAocDetail', Math.max(1, Math.min(3, st.detail)));
         gone('#aocGfxClassicRow', !st.hasClassic);
         box('aocGfxClassic', st.classic);
         gone('#aocGfxItemsNearRow', !st.hasItems);
         gone('#aocGfxItemsTopRow', !st.hasItems);
         box('aocGfxItemsNear', st.items === 'near' || st.items === 'near_top');
         box('aocGfxItemsTop', st.items === 'top' || st.items === 'near_top');
         var gd = root.find('#aocGfxGameDetail');
         if (gd.hasClass('ui-slider') && st.shadowMode === 'game' && gd.slider('value') !== st.detail) { gd.slider('value', st.detail); }
         root.find('#aocGfxGameDetailOut').text(st.shadowMode === 'game' ? st.detail : '');
         box('aocGfxLampShadows', st.lampShadows > 0);

         var isStep = LIGHT_STEPS.indexOf(st.lights) >= 0;
         segSet(root, 'aocGfxLights', isStep ? st.lights : '');
         off('#aocGfxLights input', st.fallback);
         root.find('#aocGfxLightsHint').text(st.fallback ? (st.lights === 1 ? T.lightLocked : fill(T.lightLockedOther, st.lights))
            : (isStep ? T.lightHint[st.lights] : fill(T.lightOwn, st.lights)));

         box('aocGfxAo', st.ao && !st.fallback);
         box('aocGfxAa', st.aa && !st.fallback);
         off('#aocGfxAo', st.fallback);
         off('#aocGfxAa', st.fallback);
         root.find('#aocGfxAoHint').text(st.fallback ? T.hdOnly : T.aoHint);
         root.find('#aocGfxAaHint').text(st.fallback ? T.hdOnly : T.aaHint);

         var dd = root.find('#aocGfxDraw');
         if (dd.hasClass('ui-slider')) {
            if (dd.slider('option', 'max') !== st.drawMax) { dd.slider('option', 'max', st.drawMax); }
            if (dd.slider('value') !== st.draw) { dd.slider('value', st.draw); }
         }
         root.find('#aocGfxDrawOut').text(st.draw);

         var anyExtra = st.hasSkip || st.hasPerfShadows || st.hasNoFog || st.hasFarLamps || st.hasLampParts;
         gone('#aocGfxExtraGroup', !anyExtra);
         gone('#aocGfxExtraBox', !anyExtra);
         gone('#aocGfxPerfShadowsRow', !st.hasPerfShadows);
         box('aocGfxPerfShadows', st.effPerfShadows);
         root.find('#aocGfxPerfShadowsHint').text(T.perfShadowsHint);
         gone('#aocGfxNoFogRow', !st.hasNoFog);
         box('aocGfxNoFog', st.effNoFog);
         root.find('#aocGfxNoFogHint').text(T.noFogHint);
         hideMoved(view);
         gone('#aocGfxSkipRow', !st.hasSkip);
         box('aocGfxSkip', st.effSkip);
         root.find('#aocGfxSkipHint').text(T.skipHint);
         gone('#aocGfxFarLampsRow', !st.hasFarLamps);
         box('aocGfxFarLamps', st.farLamps);
         root.find('#aocGfxFarLampsHint').text(T.farLampsHint);
         gone('#aocGfxLampPartsRow', !st.hasLampParts);
         box('aocGfxLampParts', st.lampParts);
         root.find('#aocGfxLampPartsHint').text(T.lampPartsHint);

         var fv = root.find('#aocGfxFov');
         if (fv.hasClass('ui-slider') && fv.slider('value') !== st.fov) { fv.slider('value', st.fov); }
         root.find('#aocGfxFovOut').text(st.fov + '°');
         root.find('#aocGfxFovState').text(st.fov === FOV_DEFAULT ? T.fovDefault : fill(T.fovChanged, st.fov));

         box('aocGfxFallback', st.fallback);
         off('#aocGfxFallback', st.fallbackForced);
         root.find('#aocGfxFallbackHint').text(st.fallbackForced ? T.fallbackForced : T.fallbackHint);
         box('aocGfxIcons', st.icons);
         return st;
      } catch (e) {
         fault('render', e);
         return null;
      }
   }
   api.render = render;
   api.build = build;

   // the field of view when the window closes: saved on OK, the saved one put back otherwise
   function fovOnApply(view, persist) {
      var S = view._aocGfx;
      if (!S || S.fov === undefined) { return; }
      var v = clampFov(S.fov);
      if (persist && v !== S.savedFov) {
         radiant.call('radiant:set_config', FOV_KEY, v);
         S.savedFov = v;
         api.savedFov = v;
         counters.fov_saved++;
      }
      // the engine's Apply puts 45 back: once right behind it and once when it has certainly run
      if (v !== FOV_DEFAULT || S.fovTouched) {
         callFov(v, 'apply');
         setTimeout(function () { callFov(api.wantFov, 'after apply'); }, 600);
      }
   }
   function fovOnClose(view) {
      var S = view._aocGfx;
      if (!S || S.fov === undefined || S.savedFov === undefined) { return; }
      if (S.fov !== S.savedFov) {
         S.fov = S.savedFov;
         callFov(S.savedFov, 'closed without OK');
      }
   }

   // The Gameplay tab (ACE's modded settings) lists AOC's few gameplay options; the rest of AOC's settings that players
   // look for (shadows, lamps and fires, off-screen figures, the field of view) are on the Graphics tab, which this page
   // draws. A line at the top of AOC's section says so, with a button that opens that tab (the tab's own click).
   function tr(key, en) {
      try { var t = i18n.t(key); if (typeof t === 'string' && t !== '' && t !== key && t.indexOf('gfx_pointer') < 0) { return t; } } catch (e) {}
      return en;
   }
   function gameplayPointer(view, r) {
      if (!r || !r.section || !r.section.prepend) { return; }
      var note = $('<div class="aocGfxPointer">');
      note.append($('<span>').text(tr('aoc:settings.gfx_pointer.text',
         'More AOC settings are on the Graphics tab: shadows, lamps and fires, figures out of view and the field of view.')));
      note.append($('<button class="aocGfxPointerBtn">').text(tr('aoc:settings.gfx_pointer.button', 'Open the Graphics tab')).on('click', function (e) {
         if (e && e.preventDefault) { e.preventDefault(); }
         view.$('.tab[tabPage="graphicsTab"]').click();
         var g = view.$('#aocGfx');
         if (g.length && g[0].scrollIntoView) { g[0].scrollIntoView(); }
      }));
      r.section.prepend(note);
      // ACE gives a section with a dropdown a fixed height (settings.js:1229); the line needs room in it
      var h = r.section[0] && r.section[0].style && r.section[0].style.height;
      if (h) { r.section.height(parseInt(h, 10) + 52); }
      counters.pointer = (counters.pointer || 0) + 1;
   }
   api.gameplayPointer = gameplayPointer;

   function install() {
      var W = App.SettingsView, proto = W.proto(), need = ['_updateGfxTabPage', 'applyConfig', '_changeGraphicsPreset', 'getGraphicsConfig', 'show', 'hide', 'willDestroyElement'], missing = [];
      for (var i = 0; i < need.length; i++) { if (typeof proto[need[i]] !== 'function') { missing.push(need[i]); } }
      if (!proto.graphics_presets || proto.graphics_presets.CUSTOM === undefined) { missing.push('graphics_presets'); }
      if (missing.length) {
         counters.install_state = 'drift';
         jslog(TAG + ' SKIPPED (SettingsView lacks ' + missing.join(', ') + ' -- unexpected shape)');
         return false;
      }
      W.reopen({
         // the game builds its sliders here once its own config call has answered
         _updateGfxTabPage: function (o) {
            var r = this._super.apply(this, arguments);
            try { build(this, o); } catch (e) { fault('build', e); }
            return r;
         },
         // a window precreated hidden is only shown again
         show: function () {
            var r = this._super.apply(this, arguments);
            try {
               var view = this, again = function () { if (!view.isDestroyed && !view.isDestroying) { render(view); } };
               render(view);
               // the resolution dropdown is filled, and reset, behind show() by its own config call
               setTimeout(again, 200); setTimeout(again, 700); setTimeout(again, 1500);
            } catch (e) { fault('show', e); }
            return r;
         },
         applyConfig: function (persistConfig) {
            var S = this._aocGfx;
            if (S) { S.fovTouched = (S.fov !== S.savedFov); }
            var r = this._super.apply(this, arguments);
            try { fovOnApply(this, persistConfig === true); } catch (e) { fault('apply', e); }
            return r;
         },
         hide: function () {
            try { fovOnClose(this); } catch (e) { fault('hide', e); }
            return this._super.apply(this, arguments);
         },
         willDestroyElement: function () {
            try {
               fovOnClose(this);
               if (this._aocGfx && this._aocGfx.timer) { clearInterval(this._aocGfx.timer); this._aocGfx.timer = null; }
            } catch (e) { fault('destroy', e); }
            return this._super.apply(this, arguments);
         }
      });
      if (typeof proto._createGameplayDivForMod === 'function') {
         W.reopen({
            _createGameplayDivForMod: function (mod, settings) {
               var r = this._super.apply(this, arguments);
               if (mod === 'aoc') { try { gameplayPointer(this, r); } catch (e) { fault('gameplay pointer', e); } }
               return r;
            }
         });
      }
      W.proto();   // flush the lazy reopen
      counters.installed = 1;
      counters.install_state = 'installed';
      jslog(TAG + ' INSTALLED (the Graphics settings tab is drawn by AOC over the game\'s own controls; the field of view is kept through aoc:gfx_fov; '
         + 'default on, kill switch ' + KEY + '=false)');
      // a Settings window already on screen was built before the hook: draw it now from its own controls
      try {
         var views = (window.Ember && Ember.View && Ember.View.views) || {};
         for (var id in views) {
            var v = views[id];
            if (v instanceof W && v.state === 'inDOM' && slider(v, '#drawDistSlider')) { build(v, v.get('config_options')); }
         }
      } catch (e) { fault('open window', e); }
      // the saved field of view: when the game page loads and after every window resize (the engine resets it)
      reapplySavedFov('page load');
      var pending = null;
      $(window).on('resize.aocGfx', function () {
         if (pending) { clearTimeout(pending); }
         pending = setTimeout(function () { pending = null; if (api.wantFov !== undefined && api.wantFov !== FOV_DEFAULT) { callFov(api.wantFov, 'resize'); } }, 400);
      });
      return true;
   }
   api.install = install;

   function skip(why) {
      counters.install_state = 'skipped';
      jslog(TAG + ' SKIPPED (' + why + ')');
   }
   function query(key, cb) {
      var settled = false;
      radiant.call('radiant:get_config', key)
         .done(function (o) { if (!settled) { settled = true; cb(true, o ? o[key] : undefined); } })
         .fail(function () { if (!settled) { settled = true; cb(false); } });
      setTimeout(function () { if (!settled) { settled = true; cb(false); } }, 8000);
   }
   function waitReady(tries) {
      if (window.App && App.SettingsView && typeof App.SettingsView.reopen === 'function' && typeof App.SettingsView.proto === 'function' && window.Ember) {
         try { install(); } catch (e) { skip('install fault: ' + errText(e)); }
         return;
      }
      if (tries >= 240) { skip('the settings window class never became available'); return; }
      setTimeout(function () { waitReady(tries + 1); }, 500);
   }
   var bridgeWaits = 0;
   function gate() {
      if (typeof radiant === 'undefined' || !radiant.call) {
         if (++bridgeWaits > 60) { skip('radiant bridge never became ready'); return; }
         setTimeout(gate, 500);
         return;
      }
      query('mods.aoc.patches_enabled', function (ok1, master) {
         if (!ok1) { skip('master gate unanswered -- fail-closed'); return; }
         if (master === false) { skip('patches_enabled=false -- disabled via config'); return; }
         query(KEY, function (ok2, val) {
            if (!ok2) { skip('config reply missing -- fail-closed'); return; }
            if (val === false) { skip('kill switch ' + KEY + '=false'); return; }
            waitReady(0);
         });
      });
   }
   if (window.document && typeof $ === 'function') { $(document).ready(gate); } else { gate(); }
})();
/* All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48a58922 */
