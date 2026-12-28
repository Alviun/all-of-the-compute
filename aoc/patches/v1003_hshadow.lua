--[[
   V-1003 AOC shadows (client-local; switch mods.aoc.v1003_fix, off by default in 0.96.4 and on since 0.96.5, Alviun
   2026-11-08; kill switch mods.aoc.v1003_fix=false; the AOC shadows box under Shadow Detail in the Graphics settings
   turns it on or off at once without a restart through aoc:v1003_apply). The sun, lamps and fires are shadowed from
   height maps on the GPU instead of the engine's shadow maps: no sun cascades and no omni cube maps, so the engine
   renders no shadow map at all, a shadow keeps its size however the camera moves, and the cost does not grow with the
   screen or the number of lamps.

   The data (aoc/data/hshadow, manifest overrides) adds six stages to the stock forward_postprocess pipeline, all off
   in the file:
     * AocItemHeight: items, hearthlings, animals and trees into the fine item map (top and bottom layers), and the
       buildings' two maps (floating undersides, standing tops), in a window this module keeps around the camera's
       focus;
     * AocSun: the sun's shadow height maps on grids fixed in the world (near on the window's grid with items, far
       around it without);
     * AocLampFind: the lamps and fires on screen find themselves (a light loop writes each light's exact position), the
       64 nearest the focus get a slot;
     * AocLamps: each slot's horizon map (per direction and distance the steepest occluder);
     * AocLight / AocLightN: the light loop with those maps (noShadows="true"); AocLightN lights lamps without shadows.
   This module switches stock "Light" off and those on in one call, so no frame runs without a light stage; buildings
   are drawn into the fog-of-war height map by the fog-of-war pipeline itself (always on, unread when off).

   Which stages run (V1003.plan):
     * only with the deferred renderer (renderer.use_high_quality): the forward pipeline has its own "Light" stage and
       none of these, so nothing is touched there;
     * AOC shadows when the switch is on and the game's shadows are on (renderer.enable_shadows, shadow_quality > 0);
       lamp shadows unless mods.aoc.v1003_lamp_shadows=false;
     * otherwise the stock stage set, so turning the switch off restores stock rendering at once.
   The Graphics settings page writes the switch and calls aoc:v1003_apply, which runs the plan again with the new values.

   One look option: shadows_classic_edges (ACE mod settings, AOC section; off by default) gives lamps and fires hard
   shadow edges and keeps the block steps in a stepped roof's shadow, as the game's own shadows look
   (V1003.apply_style below).
]]

local V1003 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1003'))
local _installed = false
local _c = { applied = 0, aoc = 0, stock = 0, skipped_forward = 0, faults = 0, windows = 0, asserts = 0,
             cad_frames = 0, item_frames = 0, lamp_frames = 0, find_frames = 0 }   -- cadence frames; frames each map stage was on
V1003.counters = _c
V1003.STAGES = { 'Light', 'AocItemHeight', 'AocItemHeightNear', 'AocItemHeightTop', 'AocItemHeightNearTop', 'AocSun', 'AocLampFind', 'AocLamps',
                 'AocLight', 'AocLightN' }
-- V-1260 (setting mods.aoc.shadows_items, default 'off'; 1.1.0): which pipeline stage stands for the plan's AocItemHeight. 'near':
-- items, figures and trees cast shadows only to a quarter of the far distance; 'top': the item map's top layer only, solid
-- down to the ground (simplified item shadows); 'near_top' both (Alviun via Codex G-1499: two switches that also work
-- together). They change the picture, so they are the player's choice on the Graphics page.
V1003.ITEM_STAGES = { off = 'AocItemHeight', near = 'AocItemHeightNear', top = 'AocItemHeightTop', near_top = 'AocItemHeightNearTop' }
-- V-1720: every item stage draws each model once, both layers side by side in AocItemBoth, and the passes that read the map
-- read it there. Data only, like V-1728 (the old way needed two more ways of drawing on every model), so it has no switch.
local ITEM_IDS = { AocItemHeight = true, AocItemHeightNear = true, AocItemHeightTop = true, AocItemHeightNearTop = true }
local _item_id = 'AocItemHeight'
function V1003.item_stage(mode)
   return V1003.ITEM_STAGES[mode] or 'AocItemHeight'
end
function V1003.item_id() return _item_id end
V1003.DEFAULT_ON = true     -- default of mods.aoc.v1003_fix (off in 0.96.4, on since 0.96.5)
V1003.LAMP_SHADOWS = true   -- default of mods.aoc.v1003_lamp_shadows

-- The stage set for the given settings: nil when nothing may be touched (forward renderer), else stage -> enabled.
function V1003.plan(on, deferred, shadows, quality, lamps)
   if not deferred then
      return nil
   end
   quality = tonumber(quality) or 0
   if on and shadows and quality > 0 then
      local l = lamps ~= false
      return { Light = false, AocItemHeight = true, AocSun = true, AocLampFind = l, AocLamps = l, AocLight = l,
               AocLightN = not l }
   end
   return { Light = true, AocItemHeight = false, AocSun = false, AocLampFind = false, AocLamps = false, AocLight = false,
            AocLightN = false }
end

-- the engine's stage switch, one function for every frame (a closure made per call was new garbage each frame)
local function _engine_set_stage(id, on) _radiant.renderer.set_pipeline_stage_enabled(id, on) end

-- true while AOC has the game's Light stage switched off (an AOC spec applied); cleared when Light is given back
local _took_light = false

-- V-1726 (mods.aoc.v1726_fix): AocLight, the game's Collect SSAO and LightComposition as one stage that writes the light
-- straight into the picture. The sky light replaces what is there, so it runs only while exactly one of the sun and the moon
-- is lit (V1003.sky_lights, told in the same call that switches the lights: no frame is drawn in between). The engine
-- switches Collect SSAO by the player's option when it reads the settings; while the direct stage runs AOC keeps it off,
-- and gives it back by that option.
V1003.DIRECT = { ao = 'AocLightDirect', plain = 'AocLightDirectNoAo' }
local _direct = { sky = nil, took = false, id = nil }
-- Apply on the Graphics page changes the engine without saving, so the saved option can be the old one: the page tells
-- the choice (aoc:v1003_apply), and it holds until the saved option changes.
local function _ssao()
   local saved = radiant.util.get_global_config('renderer.enable_ssao', false) == true
   if _direct.ssao ~= nil and _direct.ssao_saved == saved then return _direct.ssao end
   _direct.ssao = nil
   return saved
end
local function _tell_ssao(on)
   _direct.ssao, _direct.ssao_saved = on, radiant.util.get_global_config('renderer.enable_ssao', false) == true
end

function V1003.direct_id(spec)
   if not (_direct.on and spec and spec.AocLight and _direct.sky == 1) then return nil end
   return _ssao() and V1003.DIRECT.ao or V1003.DIRECT.plain
end

-- the light stages of `spec` (the wanted ones first, then the rest off), all in one call
local function _set_lights(spec, set_stage)
   local id = V1003.direct_id(spec)
   if id then
      set_stage(id, true)
      for _, k in ipairs({ 'Light', 'AocLight', 'AocLightN', id == V1003.DIRECT.ao and V1003.DIRECT.plain or V1003.DIRECT.ao,
                           'Collect SSAO', 'LightComposition' }) do set_stage(k, false) end
      _direct.took = true
   else
      for _, k in ipairs({ 'Light', 'AocLight', 'AocLightN' }) do if spec[k] then set_stage(k, true) end end
      if _direct.took then
         set_stage('LightComposition', true)
         set_stage('Collect SSAO', _ssao())
         set_stage(V1003.DIRECT.ao, false)
         set_stage(V1003.DIRECT.plain, false)
         _direct.took = false
      end
      for _, k in ipairs({ 'Light', 'AocLight', 'AocLightN' }) do if not spec[k] then set_stage(k, false) end end
   end
   if id and not _c.v1726_delivered then
      _c.v1726_delivered = true
      pcall(function() log:always('V1726 DELIVERED #1 the light is written straight into the picture (%s)', id) end)
   end
   _direct.id = id
end
function V1003.direct_state() return { on = _direct.on == true, sky = _direct.sky, id = _direct.id, took = _direct.took } end

-- Enables the planned stages first and disables the rest after, all in this one call (one frame boundary).
function V1003.apply(spec, set_stage)
   set_stage = set_stage or _engine_set_stage
   -- the plan names AocItemHeight; the stage that draws it is the V-1260 mode's, the other item stages stay off
   local function want(id)
      if ITEM_IDS[id] then return spec.AocItemHeight == true and id == _item_id end
      return spec[id]
   end
   local LIGHTS = { Light = true, AocLight = true, AocLightN = true }
   for _, id in ipairs(V1003.STAGES) do
      if want(id) and not LIGHTS[id] then set_stage(id, true) end
   end
   _set_lights(spec, set_stage)
   for _, id in ipairs(V1003.STAGES) do
      if not want(id) and not LIGHTS[id] then set_stage(id, false) end
   end
   _took_light = spec.Light == false
end

-- Codex G-1481 (R01-R05): switched from AOC's HD pipeline to the game's own forward one (renderer.use_high_quality no
-- longer true), the forward pipeline's own Light stage stayed off and the world was black until Light was switched on
-- again; run() returned 'forward' and the asserts stopped without giving it back. When AOC had taken Light and the
-- engine now draws with the game's forward pipeline (HD off and no renderer.pipeline or resource_path of its own; any
-- other pipeline is unknown and left alone), Light is switched on once and the AOC light stages off.
-- `chosen`: the Graphics page says the fallback renderer was chosen in this Apply (aoc:v1003_apply's deferred false);
-- the saved setting may still read HD while the page previews (persistConfig false), so that word is enough
function V1003._give_back_light(set_stage, chosen)
   if not _took_light then return false end
   -- called on a renderer switch only (run() and the one assert that finds the forward pipeline), never per frame
   local okm, pc = pcall(function() local x = require('lib.pipeline_cert'); return x end)
   if not (okm and type(pc) == 'table') then return false end
   if not chosen and pc.hq() then return false end
   for _, key in ipairs({ 'renderer.resource_path', 'renderer.pipeline' }) do
      local okc, v = pcall(function() return radiant.util.get_global_config(key, nil) end)
      if not okc or v ~= nil then return false end
   end
   set_stage = set_stage or _engine_set_stage
   set_stage('Light', true)
   for _, id in ipairs(V1003.STAGES) do
      if id ~= 'Light' then set_stage(id, false) end
   end
   _took_light = false
   _c.light_given_back = (_c.light_given_back or 0) + 1
   return true
end

local function _global(key, default)
   local v = radiant.util.get_global_config(key, default)
   if v == nil then return default end
   return v
end

-- AOC shadows need ACE: the sun's light pass (aoc_sun_wlighting.shader) calls calcDirectionalAmbientShade, which only
-- ACE's copy of the game's shared lighting file has, so without ACE that pass does not compile and its stage must
-- never be switched on. install() runs behind ACE's required_loaded, but the Graphics page's live call (aoc:v1003_apply)
-- reaches run() in any game.
function V1003.has_ace()
   return rawget(_G, 'stonehearth_ace') ~= nil
end

-- G-1334: AOC's stages replace the game's only while AOC's HQ pipeline is the active one (lib/pipeline_cert.lua);
-- otherwise the game's Light stays on. One row the first time the takeover is refused for that reason.
local _refused_row = false
-- lib.pipeline_cert, looked up once (this runs on stage-assert frames; its answers are computed live on every call)
local _pc = nil
function V1003.pipeline_ok()
   if _pc == nil then
      local okm, m = pcall(function() local x = require('lib.pipeline_cert'); return x end)
      if not (okm and type(m) == 'table') then return false end
      _pc = m
   end
   local PC = _pc
   local ok, why = PC.aoc_pipeline()
   if not ok and not _refused_row and PC.hq() then
      _refused_row = true
      pcall(function() log:always('V1003 the game\'s light stays: %s', tostring(why)) end)
   end
   return ok == true
end

-- The current settings; any value passed in wins (the Graphics page passes what it is about to save). Without ACE the
-- switch reads as off whatever is saved or passed, so the plan is the stock stage set.
function V1003.settings(over)
   over = over or {}
   local function pick(k, v)
      if over[k] ~= nil then return over[k] end
      return v
   end
   local on = V1003.has_ace() and pick('on', radiant.util.get_config('v1003_fix', V1003.DEFAULT_ON) == true)
   local lamps = pick('lamps', radiant.util.get_config('v1003_lamp_shadows', V1003.LAMP_SHADOWS) ~= false)
   return on ~= false and on ~= 0,
      -- G-1334: only the certified AOC HQ pipeline counts (lib/pipeline_cert.lua); a missing setting is forward
      pick('deferred', V1003.pipeline_ok()) ~= false,
      pick('shadows', _global('renderer.enable_shadows', true)) ~= false,
      tonumber(pick('quality', _global('renderer.shadow_quality', 4))) or 0,
      lamps ~= false and lamps ~= 0
end

-- The fine item map (AocItemBoth: two layers of 2048 square): items, hearthlings and animals are drawn into it seen
-- straight down, inside a window around the camera's focus that this module keeps in two engine globals
-- (aocItemWin = x0, z0, 1/size, 0; aocItemRange = ymin, 1/range, 0, the lamp lookup's figure margin; the item shaders
-- read them, and the pipeline copies them into AocItemParams for the light-loop shaders, which receive no engine
-- globals).
V1003.MAP = 2048
-- The near sun map's grid (aoc_sun_wnear.shader, 1024 square over the window): the window's corner moves by whole texels
-- of it (two item texels), so every near texel keeps its world spot while the camera pans.
V1003.SNAP = 1024
-- Each size step changes the maps' detail, which shows as shadows changing with the zoom (Alviun 2026-11-08), so the
-- steps are few and V1003.window holds a size until the distance is well past its step (HOLD).
V1003.SIZES = { 64, 128, 256, 512 }
V1003.HOLD = 0.15
V1003.RANGE = 256

-- The window for a focus point, the camera's distance to it and its forward direction on the ground: the smallest size
-- at least 2.5 times the distance (more ground shows the further out the camera is), centred a little beyond the focus
-- (more of the view lies behind it than in front), the corner snapped to whole texels so they do not crawl while the
-- camera pans. With the previous size given, it is kept until the wanted span (2.5 x the distance) passes it by HOLD or
-- falls HOLD below the next smaller size, so a camera resting near a step does not switch back and forth. Returns x0,
-- z0, size, ymin. In a low view (V1003.focus) the camera's own place on the ground is passed too, and the window
-- starts there: its centre lies 0.4 sizes ahead of the camera, so the part outside the lookup's fade (the outer tenth)
-- reaches from the camera to 0.8 sizes ahead.
function V1003.window(fx, fy, fz, dist, dirx, dirz, prev, camx, camz)
   local span = dist * 2.5
   local size = V1003.SIZES[#V1003.SIZES]
   for _, s in ipairs(V1003.SIZES) do
      if s >= span then
         size = s
         break
      end
   end
   if prev then
      if size > prev and span <= prev * (1 + V1003.HOLD) then
         size = prev
      elseif size < prev and span >= prev / 2 * (1 - V1003.HOLD) then
         size = prev
      end
   end
   local texel = size / V1003.SNAP
   local cx, cz = fx, fz
   local len = math.sqrt(dirx * dirx + dirz * dirz)
   if camx then
      cx, cz = camx, camz
      if len > 1e-4 then
         cx, cz = camx + dirx / len * size * 0.4, camz + dirz / len * size * 0.4
      end
   elseif len > 1e-4 then
      cx, cz = fx + dirx / len * size * 0.15, fz + dirz / len * size * 0.15
   end
   return math.floor((cx - size / 2) / texel) * texel, math.floor((cz - size / 2) / texel) * texel, size, math.floor(fy) - 64
end

-- A low view: the camera looks along the ground, less than 30 degrees down (LOW_PITCH is that angle's sine), or its
-- view ray meets no ground at all. The window used to lie around the ray's hit point there too, which is far off
-- (or, with no hit, the ray's point on the plane y = 20: behind a camera that looks up from above it), so everything
-- near the camera lay outside it and was drawn from the far map alone: 2-block texels and no item shadows in the
-- foreground of every low view (a player's close-up of terrain steps, 2026-12-04). In a low view the window starts at
-- the camera instead (V1003.window), sized for the hit's distance but for no more than the largest window shows.
-- Takes the camera's position and forward vector and the hit point (nil when the ray met nothing); returns the focus
-- x, y, z, the distance the size is chosen for, and whether the view is low.
V1003.LOW_PITCH = 0.5
local _low_views = true
function V1003.focus(px, py, pz, fx, fy, fz, hx, hy, hz)
   local far = V1003.SIZES[#V1003.SIZES] / 2.5
   if hx then
      local dist = math.sqrt((hx - px) ^ 2 + (hy - py) ^ 2 + (hz - pz) ^ 2)
      if not _low_views or (py - hy) >= V1003.LOW_PITCH * dist then
         return hx, hy, hz, dist, false
      end
      return hx, math.min(hy, py), hz, math.min(dist, far), true
   end
   if not _low_views then
      -- the form before: the ray's point on the plane y = 20
      if math.abs(fy) <= 1e-4 then
         return nil
      end
      local d = (20 - py) / fy
      local x, z = px + fx * d, pz + fz * d
      return x, 20, z, math.sqrt((x - px) ^ 2 + (20 - py) ^ 2 + (z - pz) ^ 2), false
   end
   return px, py, pz, far, true
end

-- The game's own look as an option (ACE mod settings, AOC section: shadows_classic_edges, off by default; Alviun
-- 2026-11-10, after a player asked for hard shadows "to maintain the SH feel", mostly those of lamps and fires).
-- AOC gives a lamp's shadow a soft edge (its flame has a size) and draws a stepped roof's shadow as a straight edge
-- (the near sun walk's step ramps). With the option on, the lamp lookup takes the flame as a point and sharpens its
-- result (aoc_lamp_lighting.shader: hard edges), and the sun walk leaves the ramps out (aoc_sun_wnear.shader: block
-- steps). The shaders read the choice as a control bit of the engine global aocDiagSun (aoc_item_params.shader hands
-- it to them). Lab cells write that global themselves, so this module writes it only when the choice changes and,
-- while the option is on, with every window re-send (applying graphics settings clears engine globals).
V1003.CLASSIC_BITS = 16384
-- V-1436: the item map's two 8 x 8 reductions (aoc_item_max*.shader) read their texels as 2 x 2 gathers; with
-- mods.aoc.v1436_fix=false this control bit is set and they read texel by texel as before (the same values)
V1003.ITEM_FETCH_BITS = 32768
-- V-1466: the near sun walk takes its block reads for the central 128 x 128 blocks from AocFowMax's G/B/A
-- (aoc_fow_max.shader writes them); with mods.aoc.v1466_fix=false this control bit is set and the walk reads the
-- fog-of-war map itself as before (the same values)
V1003.SUN_CACHE_BITS = 65536
-- A fire inside its own fixture (B4NTO 2026-11-30): a light under a hood of its own leaves that fixture's columns out
-- of its horizon map (aoc_lamp_seg.shader). With mods.aoc.v1504_fix=false (live) this control bit turns the rule off
-- and every item column shades the light as before
V1003.LAMP_OWN_BITS = 131072
-- V-1505: the sun shadow takes all of the light away, as the game's does; with mods.aoc.v1505_fix=false (live) this
-- control bit gives back the strength that followed the light's brightness (aoc_sun_wlighting.shader)
V1003.SUN_FADE_BITS = 262144
-- V-1513: under cover the near sun map joins only bands that touch into one span (aoc_sun_wnear.shader); joined
-- across a gap they drew dark lines down a wall under an eave at a low sun. With mods.aoc.v1513_fix=false (live) this
-- control bit joins them all as before
V1003.SPAN_BITS = 67108864
local _style = { bits = 0 }
-- V-1595 (Codex G-1451): the lamp passes skip an item step the coarse item map shows empty and draw only the slot rows
-- that hold a light (aoc_lamp_seg.shader, aoc_lamp_scan_*.shader; the same horizon maps). The control word above has
-- no bit left, so the switch is its own engine global: aocLampOpt.x = 1 with mods.aoc.v1595_fix=false (live), 0 (the
-- engine's value after graphics settings clear the globals) with the fix on.
local _lampopt = { off = false }

function V1003._lamp_slow(over)
   if over ~= nil then return over == true end
   if not require('lib.live_switch').on('v1595_fix') then return true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1595_fix', true)
   return v == false
end

local function _send_lampopt()
   pcall(function() _radiant.renderer.set_global_uniform_vec4('aocLampOpt', _lampopt.off and 1 or 0, 0, 0, 0) end)
end

function V1003._classic(over)
   if over ~= nil then return over == true or over == 1 end
   return _global('mods.aoc.shadows_classic_edges', false) == true
end

local function _send_style()
   pcall(function() _radiant.renderer.set_global_uniform_vec4('aocDiagSun', _style.bits, 0, 0, 0) end)
end

-- Takes the saved choice (or the passed one) and writes the global when it changed; returns the bits in force.
function V1003._item_fetch(over)
   if over ~= nil then return over == true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1436_fix', true)
   return v == false
end

function V1003._sun_direct(over)
   if over ~= nil then return over == true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1466_fix', true)
   return v == false
end

-- true = the control bit is set: the fixture rule is off
function V1003._lamp_own(over)
   if over ~= nil then return over == true end
   if not require('lib.live_switch').on('v1504_fix') then return true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1504_fix', true)
   return v == false
end

function V1003._sun_fade(over)
   if over ~= nil then return over == true end
   if not require('lib.live_switch').on('v1505_fix') then return true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1505_fix', true)
   return v == false
end

function V1003._span_old(over)
   if over ~= nil then return over == true end
   if not require('lib.live_switch').on('v1513_fix') then return true end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1513_fix', true)
   return v == false
end

-- AOC shadows install in this boot (V-1503 moves the game's shadow nodes only then)
function V1003.wanted()
   local sw = radiant.util.get_config('v1003_fix', nil)
   return not (sw == false or (sw == nil and not V1003.DEFAULT_ON))
end

function V1003.apply_style(over, fetch_over, sun_over, own_over, fade_over)
   local bits = (V1003._classic(over) and V1003.CLASSIC_BITS or 0) + (V1003._item_fetch(fetch_over) and V1003.ITEM_FETCH_BITS or 0)
      + (V1003._sun_direct(sun_over) and V1003.SUN_CACHE_BITS or 0) + (V1003._lamp_own(own_over) and V1003.LAMP_OWN_BITS or 0)
      + (V1003._sun_fade(fade_over) and V1003.SUN_FADE_BITS or 0) + (V1003._span_old() and V1003.SPAN_BITS or 0)
   if bits ~= _style.bits then
      _style.bits = bits
      _send_style()
   end
   local slow = V1003._lamp_slow()
   if slow ~= _lampopt.off then
      _lampopt.off = slow
      _send_lampopt()
   end
   return bits
end

local _win = { trace = nil, last = nil, set = nil, vals = nil, n = 0 }
-- Frames between re-sends of an unchanged window: applying graphics settings clears the engine globals, and a camera
-- that stands still would otherwise leave the item map without a window, so items cast no shadow (c209, 2026-11-07).
V1003.RESEND = 10

-- The lamp lookup's figure margin (aoc_lamp_lighting.shader): a hearthling or an animal is not shaded by what a rigged
-- model held within this many blocks before it when the lamp maps were built. Those maps are a few frames old where
-- they are read (V1003._map_age) and a figure walks WALK blocks a second times the game speed
-- (simulation.base_walk_speed), so one walking away from a light stood in the shadow of where it had been (player
-- report 2026-11-11). The margin is the distance walked in the maps' age, with SLACK for faster walkers and uneven
-- frames, on top of the lookup's own LAMP_OWN; it follows the frame time (smoothed) and the game speed (asked for
-- every ASK seconds). It is never below BODY, a figure's own width: the item map holds a figure as one column from its
-- highest point down, so what that column shades on the figure itself (a helmet's brim "shading" the chest from a fire
-- at its feet) is no real shadow, and it would come and go with the frame rate. While the game is paused the margin
-- stays as it was, so pausing changes nothing in the picture.
V1003.FIG = { own = 0.12, body = 0.9, walk = 7.5, slack = 1.6, max = 3.0, step = 0.05, keep = 0.04, ask = 0.25,
              dt_max = 0.1, speed_max = 8 }
local _fig = { m = nil, dt = 1 / 60, speed = 1, last = nil, asked = nil, held = nil }

-- The margin for maps `seconds` old at the given game speed, in steps of FIG.step.
function V1003.figure_margin(seconds, speed)
   local f = V1003.FIG
   local m = f.own + f.walk * math.max(0, tonumber(speed) or 0) * math.max(0, tonumber(seconds) or 0) * f.slack
   m = math.floor(m / f.step + 0.5) * f.step
   return math.max(f.body, math.min(f.max, m))
end
_fig.m = V1003.figure_margin(4 / 60, 1)

-- V-1511: the share of the sun shadow taken away while the sun and the moon swap (patches/v1511_skyfade.lua), sent as
-- aocItemWin.w; 0 changes nothing (aoc_sun_wlighting.shader)
local _sky = { cut = 0, sent = 0 }

-- the item map's window as the shader has it { x0, z0, size }, or nil when AOC does not draw the shadows (V-1737)
function V1003.item_window()
   local v = _win.trace and _win.vals
   return v and { v[1], v[2], v[3] } or nil
end
function V1003._send()
   local v = _win.vals
   _sky.sent = _sky.cut
   _radiant.renderer.set_global_uniform_vec4('aocItemWin', v[1], v[2], 1 / v[3], _sky.cut)
   _radiant.renderer.set_global_uniform_vec4('aocItemRange', v[4], 1 / V1003.RANGE, 0, _fig.m)
   if _style.bits ~= 0 then
      _send_style()
   end
   if _lampopt.off then
      _send_lampopt()
   end
end

local function _resend()
   if _win.vals and _win.n % V1003.RESEND == 0 then
      V1003._send()
   end
end

-- Kept for the next send; written at once when it moved by more than 0.01 or reached 0 (the window itself is written
-- only when it changes and every RESEND frames).
function V1003.set_sky_cut(c)
   c = tonumber(c) or 0
   if not (c > 0) then c = 0 elseif c > 1 then c = 1 end
   _sky.cut = c
   if _win.vals and (math.abs(c - _sky.sent) > 0.01 or (c == 0 and _sky.sent ~= 0)) then
      V1003._send()
   end
end

function V1003.sky_cut()
   return _sky.cut, _sky.sent
end

-- Once a frame while AOC shadows run: when the camera moved, its focus (the scene ray along the view, as the stock
-- camera's orbit target; in a low view the camera's own place, V1003.focus) gives the window, and the globals are
-- written when the window changed and every RESEND frames otherwise.
-- The pose counts as done only once its window is worked out (G-1471): a cast_ray or focus that throws leaves it to the
-- next frame instead of keeping the window it had before (aocItemWin.x stayed at -128 until the camera moved). Six
-- numbers exactly as last frame skip the rounded key; any change still goes through the key, so the rounding that
-- decides a move is the same.
function V1003._update_window()
   _win.n = _win.n + 1
   local cam = stonehearth.camera
   local p, f = cam:get_position(), cam:get_forward()
   local px, py, pz, dx, dy, dz = p.x, p.y, p.z, f.x, f.y, f.z
   -- The saved camera can arrive before the ground. A successful ray with
   -- zero hits gives a useful fallback, but must not pin it to a still pose.
   local retry = _win.retry and _win.n >= _win.retry
   if retry then _win.done = nil end
   if _win.done and px == _win.px and py == _win.py and pz == _win.pz and dx == _win.dx and dy == _win.dy and dz == _win.dz then
      _resend()
      return
   end
   local key = string.format('%.3f %.3f %.3f %.4f %.4f %.4f', px, py, pz, dx, dy, dz)
   if key == _win.last and not retry then
      _win.px, _win.py, _win.pz, _win.dx, _win.dy, _win.dz, _win.done = px, py, pz, dx, dy, dz, true
      _resend()
      return
   end
   local hx, hy, hz
   local r = _radiant.renderer.scene.cast_ray(p, f:scaled(10000.0))
   if r and r:get_result_count() > 0 then
      local hit = r:get_result(0).intersection
      hx, hy, hz = hit.x, hit.y, hit.z
   end
   local fx, fy, fz, dist, low = V1003.focus(px, py, pz, dx, dy, dz, hx, hy, hz)
   local x0, z0, size, ymin
   if fx then
      x0, z0, size, ymin = V1003.window(fx, fy, fz, dist, dx, dz, _win.vals and _win.vals[3], low and px or nil, low and pz or nil)
   end
   if not hx and _low_views then
      -- A genuine horizon is cheap: back off to one cast per 240 frames.
      _win.wait = retry and key == _win.last and math.min(240, _win.wait * 2) or V1003.RESEND
      _win.retry = _win.n + _win.wait
   else
      _win.retry = nil
   end
   _win.last = key
   _win.px, _win.py, _win.pz, _win.dx, _win.dy, _win.dz, _win.done = px, py, pz, dx, dy, dz, true
   if not fx then
      _resend()
      return
   end
   if low then
      _c.low_windows = (_c.low_windows or 0) + 1
   end
   local set = string.format('%g %g %g %g', x0, z0, size, ymin)
   if set == _win.set then
      _resend()
      return
   end
   _win.set = set
   _win.vals = { x0, z0, size, ymin }
   V1003._send()
   _c.windows = _c.windows + 1
end

-- Frames between redraws of the item map and the sun's maps (AocItemHeight, AocSun) and of the lamps' maps (AocLamps):
-- their draw calls are most of AOC shadows' main-thread cost, and all of them change slowly (the item map holds what
-- moves at walking pace, the sun crawls, lamps stand still). Between redraws everything stays consistent: the item
-- window is copied in the same stage that draws the items, the sun lookup reads the sun's direction and the far map's
-- frame stored with its maps, and the lamp lookup the slots and positions stored with its own. The first frame after
-- switching on draws everything; later the item and sun maps go on even frames and the lamp maps on odd ones, so the
-- work never adds up in one frame. mods.aoc.v1003_item_every / v1003_lamp_every, 1 = every frame.
-- The lamps' finder (AocLampFind: which lights stand where, and their slots) runs on every FIND_EVERY-th lamp-map
-- frame: its light loop does the engine's per-light work for every light on screen (measured about 1 ms with the
-- night's lamps lit, against near nothing for a full-screen pass), while lamps stand still. Every lamp-map frame still
-- rebuilds every slot's shadows; a light that moved since (a candle on a hearthling's head) keeps its map within 0.5
-- blocks (aoc_lamp_lighting.shader), and a lamp lit at dusk gets its shadow a few frames later.
V1003.ITEM_EVERY = 2
V1003.LAMP_EVERY = 4
V1003.FIND_EVERY = 4
local _cad = { spec = nil, n = -1, items = nil, lamps = nil, find = nil, item_every = 2, lamp_every = 4 }

local function _every(v, default)
   v = math.floor(tonumber(v) or default)
   return math.max(1, math.min(8, v))
end

-- Frames between re-assertions of the light stages. The plan is applied when this module installs, and that is while
-- the game still loads: a booted game then drew the stock "Light" stage (the engine's own shadow maps) with the AOC
-- light stages off and the AOC maps built for nothing, until the Graphics page's Apply ran the plan again
-- (benchmarks/proof/shadowstate_20261113_163044: pictures and frame times as booted, after the apply call and with
-- stock shadows). While the AOC plan is in force the three light stages are therefore set again every ASSERT_EVERY
-- frames (enable first, then disable), and the map stages' remembered state is dropped so that the cadence sets them
-- again too. Never in the forward renderer (its own "Light" stage must not go off), and not after a lab call switched
-- stages by hand (aoc:rp_stage) until the next run().
V1003.ASSERT_EVERY = 10
local _assert = { n = 0, lab = false }

function V1003._set_cadence(spec, item_every, lamp_every)
   _assert.n, _assert.lab = 0, false
   _cad.spec = spec
   _cad.n = -1
   _cad.items, _cad.lamps, _cad.find = nil, nil, nil
   _cad.item_every = _every(item_every, V1003.ITEM_EVERY)
   _cad.lamp_every = _every(lamp_every, V1003.LAMP_EVERY)
end

-- Lab switch for harness cells (aoc:rp_stagecost items_hold, G-1343): while on, the item map and the sun's maps are not
-- redrawn and keep what they last drew, so a cell can measure what their redraws cost; the normal cadence resumes after.
function V1003.hold_items(on)
   _cad.hold_items = on and true or nil
   return _cad.hold_items == true
end

-- Lab switch for harness cells (aoc:rp_lamp_hold): while on, no lamp map is redrawn, and with age_ms the figure margin
-- is the one for maps that old at game speed 1.
function V1003.hold_lamps(on, age_ms)
   _cad.hold = on and true or nil
   _fig.held = on and tonumber(age_ms) and V1003.figure_margin(tonumber(age_ms) / 1000, 1) or nil
   return _cad.hold == true
end

-- The most frames the lamp maps are old where they are read: the item map they are built from is up to item_every - 1
-- frames old then, and they are read until the frame before the next rebuild.
-- the cadence as it runs (the lab cells read it around their legs)
function V1003.cadence_state()
   return { item_every = _cad.item_every, lamp_every = _cad.lamp_every, hold_items = _cad.hold_items == true,
            hold_lamps = _cad.hold == true, cad_frames = _c.cad_frames, item_frames = _c.item_frames, lamp_frames = _c.lamp_frames,
            find_frames = _c.find_frames }
end

function V1003._map_age()
   return _cad.item_every + _cad.lamp_every - 2
end

-- Once a frame: the frame time from the host's clock and the game speed give the figure margin; a changed margin is
-- sent with the window; a paused game keeps the margin it had. `now_us` and `ask` are the clock and the speed query
-- (tests pass their own). Without a clock the margin keeps its start value (60 frames a second at game speed 1).
function V1003._figure_tick(now_us, ask)
   local f = V1003.FIG
   if now_us == nil then
      local h = rawget(_G, '_host')
      now_us = h and h:get_realtime_us() or nil
   end
   if type(now_us) ~= 'number' then
      return
   end
   if _fig.last and now_us > _fig.last then
      -- smoothed, and one frame counts for at most 1.5 times the average: a single long frame (a hitch) must not widen
      -- the margin, a lasting slowdown still gets there within a second
      local dt = math.min(f.dt_max, 1.5 * _fig.dt, (now_us - _fig.last) / 1e6)
      _fig.dt = _fig.dt + (dt - _fig.dt) * 0.1
   end
   _fig.last = now_us
   if not _fig.asked or now_us - _fig.asked >= f.ask * 1e6 or now_us < _fig.asked then
      _fig.asked = now_us
      ask = ask or function(done) _radiant.call('radiant:game:get_game_speed'):done(done) end
      pcall(ask, function(r)
         local s = type(r) == 'table' and tonumber(r.game_speed) or nil
         if s then
            _fig.speed = math.max(0, math.min(f.speed_max, s))
         end
      end)
   end
   local want = _fig.held or (_fig.speed > 0 and V1003.figure_margin(_fig.dt * V1003._map_age(), _fig.speed)) or _fig.m
   if math.abs(want - _fig.m) > f.keep then
      _fig.m = want
      if _win.vals then
         V1003._send()
      end
   end
end

function V1003._figure_state()
   return { margin = _fig.m, dt = _fig.dt, speed = _fig.speed, held = _fig.held }
end

function V1003._cadence(set_stage)
   local spec = _cad.spec
   if not spec or not spec.AocItemHeight then
      return
   end
   set_stage = set_stage or _engine_set_stage
   _c.cad_frames = _c.cad_frames + 1
   _cad.n = _cad.n + 1
   local n = _cad.n
   local items = not _cad.hold_items and n % _cad.item_every == 0
   if items then _c.item_frames = _c.item_frames + 1 end
   if items ~= _cad.items then
      set_stage(_item_id, items)
      set_stage('AocSun', items)
      _cad.items = items
   end
   if spec.AocLamps then
      local le = _cad.lamp_every
      -- lab (V1003.hold_lamps, harness only): the lamp maps stay as they are, so a cell can read the lookup on maps
      -- that are old on purpose
      local go = not _cad.hold
      local lamps = go and (n == 0 or n % le == (le > 1 and 1 or 0))
      -- the finder only on lamp-map frames (the same remainder), so the slots never change under built maps; with
      -- lamp maps every frame (le 1, the all-frames measurement) it runs every frame too
      local fe = le > 1 and le * V1003.FIND_EVERY or 1
      local find = go and (n == 0 or n % fe == (fe > 1 and 1 or 0))
      if find then _c.find_frames = _c.find_frames + 1 end
      if lamps then _c.lamp_frames = _c.lamp_frames + 1 end
      if find ~= _cad.find then
         set_stage('AocLampFind', find)
         _cad.find = find
      end
      if lamps ~= _cad.lamps then
         set_stage('AocLamps', lamps)
         _cad.lamps = lamps
      end
   end
end

-- Once a frame while the AOC plan is in force; true when the stages were set. `deferred` is the renderer mode (read
-- from the engine's config when nil).
function V1003._assert_stages(set_stage, deferred)
   local spec = _cad.spec
   if not spec or not spec.AocItemHeight or _assert.lab then
      return false
   end
   _assert.n = _assert.n + 1
   if (_assert.n - 1) % V1003.ASSERT_EVERY ~= 0 then
      return false
   end
   if deferred == nil then
      deferred = V1003.pipeline_ok()
   end
   if not deferred then
      -- the renderer was switched away from AOC's HD pipeline outside the Graphics page: give the game's forward
      -- pipeline its Light back once and stop asserting the HD set (Codex G-1481)
      if V1003._give_back_light(set_stage) then _cad.spec = nil end
      return false
   end
   set_stage = set_stage or _engine_set_stage
   _set_lights(spec, set_stage)
   _took_light = spec.Light == false
   _cad.items, _cad.lamps, _cad.find = nil, nil, nil
   _c.asserts = _c.asserts + 1
   return true
end

-- V-1726: how many of the sun and the moon are lit, told by the sky's own calls after they switched them; a changed count
-- sets the light stages at once
function V1003.sky_lights(n)
   if n == _direct.sky then return end
   _direct.sky = n
   if _direct.on and _cad.spec and not _assert.lab and V1003.pipeline_ok() then _set_lights(_cad.spec, _engine_set_stage) end
end

function V1003._count_sky(sky)
   local n = 0
   for _, o in pairs(sky._celestials) do
      if (o.importance or 0) >= 0 then n = n + 1 end
   end
   return n
end

-- The two calls that switch the sky's lights (sky_renderer_service.lua: _update, and apply_sky, which adds and removes them)
-- on the one live service. The class's current method is looked up at each call, so V-570's replacement of it stays in use.
-- A call that fails, or a count that cannot be made, puts the game's own chain back.
function V1003._watch_sky(sky, cls)
   assert(type(sky) == 'table' and type(sky._celestials) == 'table', 'no sky lights')
   for _, name in ipairs({ '_update', 'apply_sky' }) do
      assert(type(cls[name]) == 'function' and rawget(sky, name) == nil, 'the sky service has another ' .. name)
   end
   for _, name in ipairs({ '_update', 'apply_sky' }) do
      rawset(sky, name, function(self, ...)
         local ok, a, b = pcall(cls[name], self, ...)
         local okn, n = pcall(V1003._count_sky, self)
         V1003.sky_lights(ok and okn and n or -1)
         if not ok then error(a, 0) end
         return a, b
      end)
   end
   V1003.sky_lights(V1003._count_sky(sky))
end

-- Lab (aoc:rp_stage, harness only): stages switched by hand stay as the cell set them until the next run().
function V1003.lab_stages()
   _assert.lab = true
end

-- Lab (aoc:rp_low_views, harness only): low views as before (the window around the far hit point), so a cell can
-- photograph the far map near the camera; the next frame takes the window again.
function V1003.lab_low_views(on)
   _low_views = on ~= false
   _win.last = nil
   return _low_views
end

-- Starts or stops the per-frame window update (and the redraw cadence) with the item stage.
function V1003._follow_camera(on)
   if on and not _win.trace then
      _win.last, _win.set, _win.vals, _win.done = nil, nil, nil, nil
      _win.retry = nil
      _win.trace = _radiant.client.trace_render_frame():on_frame_start('aoc v1003 item window', function()
         local ok, err = pcall(V1003._update_window)
         local aok, aerr = pcall(V1003._assert_stages)
         local cok, cerr = pcall(V1003._cadence)
         local fok, ferr = pcall(V1003._figure_tick)
         if not (ok and aok and cok and fok) then
            _c.faults = _c.faults + 1
            if _c.faults == 1 then
               log:always('V1003 frame update failed (shadow maps wait for the next frame): %s',
                  tostring((not ok and err) or (not aok and aerr) or (not cok and cerr) or ferr))
            end
         end
      end)
   elseif not on and _win.trace then
      _win.trace:destroy()
      _win.trace = nil
   end
end

-- Runs the plan for the current (or passed) settings; returns 'aoc', 'stock' or 'forward'.
function V1003.run(over)
   over = over or {}
   if type(over.ssao) == 'boolean' then _tell_ssao(over.ssao) end
   local on, deferred, shadows, quality, lamps = V1003.settings(over)
   local spec = V1003.plan(on, deferred, shadows, quality, lamps)
   -- no redraw cadence while the stage set changes
   V1003._set_cadence(nil)
   -- V-1260: the item stage of the chosen mode (not a tail call: get_config names the mod from this frame)
   local mode = over.v1260_mode
   if mode == nil then mode = radiant.util.get_config('shadows_items', 'off') end
   _item_id = V1003.item_stage(mode)
   if spec and spec.AocItemHeight and not _c.v1720_delivered then
      _c.v1720_delivered = true
      pcall(function() log:always('V1720 DELIVERED #1 item map\'s two layers drawn in one pass (%s)', _item_id) end)
   end
   if spec and spec.AocItemHeight and _c.v1260_logged ~= _item_id and (_item_id ~= 'AocItemHeight' or _c.v1260_logged ~= nil) then
      _c.v1260_logged = _item_id
      pcall(function() log:always('V1260 item shadows drawn by %s (mods.aoc.shadows_items=%s)', _item_id, tostring(mode)) end)
   end
   if not spec then
      _c.skipped_forward = _c.skipped_forward + 1
      pcall(V1003._follow_camera, false)
      -- the Graphics page's fallback renderer (or any switch to forward): the game's Light back (Codex G-1481)
      pcall(V1003._give_back_light, nil, over.deferred == false)
      return 'forward'
   end
   V1003.apply(spec)
   local function every(k, key, default)
      if over[k] ~= nil then return over[k] end
      -- not a tail call: get_config names the mod from this frame, and a tail call erases it
      local v = radiant.util.get_config(key, default)
      return v
   end
   V1003._set_cadence(spec.AocItemHeight and spec or nil, every('item_every', 'v1003_item_every', V1003.ITEM_EVERY),
      every('lamp_every', 'v1003_lamp_every', V1003.LAMP_EVERY))
   local style = V1003.apply_style(over.classic, over.item_fetch, over.sun_direct)
   if spec.AocItemHeight and _c.v1436_logged ~= style then
      -- which path the item map's reductions take, once per change: the receipt in play, the switch's row when it is off
      _c.v1436_logged = style
      local fetch = style % (2 * V1003.ITEM_FETCH_BITS) >= V1003.ITEM_FETCH_BITS
      pcall(function()
         if fetch then log:always('V1436 item max passes read texel by texel (mods.aoc.v1436_fix=false)')
         elseif not _c.v1436_delivered then
            _c.v1436_delivered = true
            log:always('V1436 DELIVERED #1 item max passes read 2 x 2 gathers')
         end
         local fade = style % (2 * V1003.SUN_FADE_BITS) >= V1003.SUN_FADE_BITS
         if fade then log:always('V1505 the sun shadow\'s strength follows the light\'s brightness (mods.aoc.v1505_fix=false)')
         elseif not _c.v1505_delivered then
            _c.v1505_delivered = true
            log:always('V1505 DELIVERED #1 the sun shadow takes all of the light away, as the game\'s does')
         end
         local span = style % (2 * V1003.SPAN_BITS) >= V1003.SPAN_BITS
         if span then log:always('V1513 bands under cover join across gaps as before (mods.aoc.v1513_fix=false)')
         elseif not _c.v1513_delivered then
            _c.v1513_delivered = true
            log:always('V1513 DELIVERED #1 under cover only touching shadow bands join (no lines down walls under eaves)')
         end
         local shut = style % (2 * V1003.LAMP_OWN_BITS) >= V1003.LAMP_OWN_BITS
         if shut then log:always('V1504 a fire under its own fixture is shut in by it as before (mods.aoc.v1504_fix=false)')
         elseif not _c.v1504_delivered then
            _c.v1504_delivered = true
            log:always('V1504 DELIVERED #1 a fire under its own fixture is not shut in by it')
         end
         local direct = style % (2 * V1003.SUN_CACHE_BITS) >= V1003.SUN_CACHE_BITS
         if direct then log:always('V1466 near sun walk reads the fog-of-war map itself (mods.aoc.v1466_fix=false)')
         elseif not _c.v1466_delivered then
            _c.v1466_delivered = true
            log:always('V1466 DELIVERED #1 near sun walk takes its block reads from AocFowMax')
         end
      end)
   end
   if spec.AocLamps and _c.v1595_logged ~= _lampopt.off then
      _c.v1595_logged = _lampopt.off
      pcall(function()
         if _lampopt.off then log:always('V1595 the lamp passes walk every item step and draw every slot row (mods.aoc.v1595_fix=false)')
         elseif not _c.v1595_delivered then
            _c.v1595_delivered = true
            log:always('V1595 DELIVERED #1 the lamp passes skip empty item steps and draw only the slot rows that hold a light')
         end
      end)
   end
   pcall(V1003._follow_camera, spec.AocItemHeight == true)
   _c.applied = _c.applied + 1
   if spec.AocLight or spec.AocLightN then
      _c.aoc = _c.aoc + 1
      return 'aoc'
   end
   _c.stock = _c.stock + 1
   return 'stock'
end

function V1003.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local sw = radiant.util.get_config('v1003_fix', nil)
   if sw == false or (sw == nil and not V1003.DEFAULT_ON) then
      -- "default off" is the wording Advanced Settings sorts as off by default (advanced_settings.js reasonKind)
      log:always('PATCH v1003_fix SKIPPED (%s; the engine shadow maps stay, the Graphics settings box turns AOC shadows on)',
         sw == false and 'kill switch mods.aoc.v1003_fix=false' or 'default off in this version; mods.aoc.v1003_fix=true installs it')
      return
   end
   local ok, res = pcall(V1003.run)
   if not ok then
      _c.faults = _c.faults + 1
      -- a failure part-way could leave no light stage: put the stock one back
      pcall(V1003.apply, V1003.plan(false, true, false, 0))
   end
   log:always('PATCH v1003_fix %s', ok and ('INSTALLED (AOC shadow maps for sun and lamps: ' .. tostring(res) .. ')')
      or ('SKIPPED err=' .. tostring(res)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v1003', _c) end)
      -- these switches act at once (the flip bench and the player's switch): the setter re-sends the control bits
      if radiant.util.get_config('v1505_fix', true) ~= false then
         pcall(function() require('lib.live_switch').register('v1505_fix', true, function() pcall(V1003.apply_style) end) end)
      end
      if radiant.util.get_config('v1504_fix', true) ~= false then
         pcall(function() require('lib.live_switch').register('v1504_fix', true, function() pcall(V1003.apply_style) end) end)
      end
      if radiant.util.get_config('v1513_fix', true) ~= false then
         pcall(function() require('lib.live_switch').register('v1513_fix', true, function() pcall(V1003.apply_style) end) end)
      end
      if radiant.util.get_config('v1595_fix', true) ~= false then
         pcall(function() require('lib.live_switch').register('v1595_fix', true, function() pcall(V1003.apply_style) end) end)
         log:always('PATCH v1595_fix INSTALLED (the lamp passes skip empty item steps and draw only the slot rows that hold a light; default on, kill switch mods.aoc.v1595_fix=false)')
      else
         log:always('PATCH v1595_fix SKIPPED (kill switch mods.aoc.v1595_fix=false)')
      end
      if radiant.util.get_config('v1726_fix', true) ~= false then
         local okd, why = pcall(function()
            local PC = require('lib.pipeline_cert')
            local okl, whyl = PC.aoc_light()
            assert(okl or not PC.hq(), whyl)
            _direct.on = okl == true
            assert(okl, 'not the HQ renderer at the start')
            V1003._watch_sky(stonehearth.sky_renderer, radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service'))
         end)
         if not okd then _direct.on = false end
         log:always('PATCH v1726_fix %s', okd and 'INSTALLED (one sky light: the light is written straight into the picture; default on, kill switch mods.aoc.v1726_fix=false)'
            or ('SKIPPED (' .. tostring(why) .. '; the game sums the light first)'))
      else
         log:always('PATCH v1726_fix SKIPPED (kill switch mods.aoc.v1726_fix=false)')
      end
      -- the classic-edges option applies at once when the settings page saves it
      pcall(function()
         radiant.events.listen(radiant, 'stonehearth_ace:client_config_changed', function() pcall(V1003.apply_style) end)
      end)
   end
end

return V1003
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f14985fe
