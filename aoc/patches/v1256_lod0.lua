--[[
   V-1256 (gate v1256_fix, default on; kill switch mods.aoc.v1256_fix=false; client; Alviun 2026-11-20, who looked at
   the picture himself: "Det är parfecto"). The engine draws the G-buffer in two slices of the view, LOD 0 over
   [0, 0.41] and LOD 1 over [0.39, 1] of the far distance, and cross-fades them in a third pass over [0.39, 0.41]
   (forceLodLevel="-3" and DEFERRED_ALBEDO_LOD in forward_postprocess.pipeline.xml; stonehearthd FUN_1812935d0). The
   slices are culled per coarse grid cell, not per object, so nearly every object in view is drawn in all four parts
   and the shaders throw the pixels away: 5 251 of a frame's 7 015 draw calls in a 105-hearthling town where 1 444
   would do (RenderDoc 2026-11-20), and the distance fog pass draws LOD 1 geometry on top of that.

   AOC's pipeline has two stages of its own, off at start: AocAttributesLod0 draws the same G-buffer ONCE at LOD 0
   (context AOC_ATTRIBUTES_LOD0, which AOC's three materials carry; its shader is ACE's attributes shader without the
   lodLevels gate, because the engine sets lodLevels for a LOD 0 draw too and the gate would leave everything beyond
   the band black), and AocFogLod0 is the fog pass at LOD 0, so that its geometry meets the depth buffer it is tested
   against. This module swaps Attributes for AocAttributesLod0 and Fog for AocFogLod0 in one call, and back.

   The ground is drawn last in that stage (context AOC_ATTRIBUTES_GROUND, in the terrain's own copy of the material):
   pixels of it behind a thing, a tree or a house are then never worked out, with no more draw calls.

   The picture changes at a distance only: objects beyond about 0.4 of the far plane show LOD 0's full voxel detail
   instead of LOD 1's simplified shapes, and there is no cross-fade band.

   The stock stages stay
     * without ACE (the LOD 0 shader is ACE's attributes shader written out; the game's own shading differs);
     * with the forward renderer (renderer.use_high_quality off: that pipeline has other stages);
     * in build mode while the building plan's materials are not AOC's own (V-1730). With them the single pass serves
       there too: AocBuildingsLod0 draws the plan pieces once at LOD 0 in place of the game's Buildings stage, whose
       LOD slices need the depth buffer of the game's Attributes stage; mods.aoc.v1256_build=false keeps the game's
       stages in build mode;
     * while one of the game materials that reach the LOD 0 context (voxel, structure, terrain, tree) is not AOC's
       own (G-1340: another mod's material would leave its geometry out of the picture; lib/pipeline_cert aoc_lod0).

   The stage set is written again every ASSERT_MS. This module installs while the game still loads, and a stage
   switched then is back at the pipeline file's value once the game view is up (V-1003 met the same, proof
   shadowstate_20261113_163044), as it is after the Graphics page reloads the pipeline. Without the repeat the game
   draws its own stages until the first UI mode change.

   The distance fog is one of the two swapped stages, and V-805's opt-in "no distance fog" switches the game's Fog
   stage off. While this module owns the fog stages V-805 asks it instead of writing the stage (V805._fog_owner), and
   the plan keeps both fog stages off when V-805 wants no fog.
   One bounded `V1256 DELIVERED #1` at the first repeat that finds the LOD 0 stages in force outside a cell.

   V-1257 (gate v1257_fix, default on; kill switch mods.aoc.v1257_fix=false) lives here because this module owns the
   fog stages. In the LOD 0 mode the fog is one screen pass, AocFogQuad: it reads the view depth the attributes pass
   wrote into the G-buffer and outputs the game's own fog colour and factor per pixel, instead of AocFogLod0's second
   draw of every distant object (0.5 ms of a 5.4 ms paused frame in a 105-hearthling town on the low preset; the
   picture is the same, lab cells_fix_20261120_163446). Outside the LOD 0 mode nothing changes: build mode, the
   forward renderer and a game without ACE keep the game's Fog stage. One bounded `V1257 DELIVERED #1` at the first
   repeat that finds the screen pass drawing.

   V-1744 (gate v1744_fix, default on; kill switch mods.aoc.v1744_fix=false) lives here because this module draws the
   world in build mode. The game darkens the world there with two passes over the whole screen (stage BuildingFilter:
   the colours copied to a buffer and written back times 0.7), 0.69 ms of a 5.1 ms frame at 3840 x 2000. While the
   world is drawn by AOC's own shader the factor is a number in it (uniform aocDim) and the stage is off; the plan
   pieces, drawn after the darkening, have the same shader without it. One bounded `V1744 DELIVERED #1`.
]]

local V = {}
V.SKY_STAGES = { 'FowAndClouds', 'ApplyHeightFog', 'ApplyScattering', 'Sky' }   -- the game's, always on; no one switches them
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1256'))
local _installed = false
local _on = false          -- the switch (config at install; set() at run time)
local _state = nil         -- 'lod0' | 'stock' | 'forward' | nil before the first run
local _fog = true          -- the fog stages' side of the last plan (false: V-805 wants no distance fog)
local _hold = false        -- a lab call switched stages by hand: no repeat until the next run()
local _zero = false        -- V-1722: zeros after the scene instead of a full clear before it (config at install; set_zero())
local _zero_on = false     -- V-1722: AocGBufDepthClear and AocGBufZero stand in for the game's PortraitClear
local _fuse = false        -- V-232: the four screen passes of sky and fog as one (config at install; set_fuse())
local _fuse_on = false     -- V-232: AocSkyFuse and AocSkyRest stand in for them
local _fuse_why = nil      -- the reason last logged for keeping the four passes
local _quad = false        -- V-1257: the LOD 0 mode's fog as one screen pass (config at install; set_quad() at run time)
local _timer = nil
local _refused = nil       -- the reason last logged for keeping the game's stages although the switch is on
local _build_on = false    -- V-1730: AocBuildingsLod0 stands in for the game's Buildings stage
local _build_why = nil     -- the reason last logged for keeping the game's stages in build mode
local _dim = false         -- V-1744: the world darkened in its own shader (config at install; set_dim())
local _dim_on = false      -- V-1744: aocDim stands in for the game's BuildingFilter stage
local _dim_why = nil       -- the reason last logged for keeping that stage
local _c = { runs = 0, lod0 = 0, stock = 0, forward = 0, build_mode = 0, faults = 0, delivered = 0, asserts = 0, no_fog = 0,
             delivered_quad = 0, delivered_fuse = 0, delivered_zero = 0, refused = 0, build_lod0 = 0, delivered_build = 0, delivered_dim = 0 }
V.counters = _c
V._cell_active = false
V.DEFAULT_ON = true
V.ASSERT_MS = 1000
V.QUAD_DEFAULT_ON = true
V.STAGES = { 'Attributes', 'AocAttributesLod0', 'Fog', 'AocFogLod0', 'AocFogQuad' }
V.build_lod0 = true        -- V-1730's control bit (mods.aoc.v1256_build at install)
V.DIM = 0.3                -- 1 - the 0.7 of darken_filter.shader

-- lib.pipeline_cert and patches.v805_perfrender, each looked up once (the stage assert runs every second, and require
-- resolves the mod through env.lua on every call); their answers are computed live on every call
local _mods = {}
local function _mod(name)
   local m = _mods[name]
   if m == nil then
      m = require(name)   -- not a tail call: env.lua resolves the mod from this frame
      _mods[name] = m
   end
   return m
end

V._deps = {
   set_stage = function(id, on) _radiant.renderer.set_pipeline_stage_enabled(id, on) end,
   -- G-1334: AOC's stages replace the game's only while AOC's HQ pipeline is the active one (lib/pipeline_cert.lua: HQ
   -- explicitly on, the pipeline file AOC's); a missing setting is forward, and anything unknown keeps the game's stages
   deferred = function()
      local okm, PC = pcall(_mod, 'lib.pipeline_cert')
      if not (okm and type(PC) == 'table') then return false end
      return (PC.aoc_pipeline()) == true
   end,
   -- G-1340: the LOD 0 stage draws through a context only AOC's materials carry: true, or false and the reason
   materials = function()
      local PC = _mod('lib.pipeline_cert')
      local ok, why = PC.aoc_lod0()
      return ok, why
   end,
   build_materials = function()
      local PC = _mod('lib.pipeline_cert')
      local ok, why = PC.aoc_lod0_build()
      return ok, why
   end,
   sky_files = function()
      local PC = _mod('lib.pipeline_cert')
      local ok, why = PC.aoc_sky()
      return ok, why
   end,
   ui_mode = function() return stonehearth.renderer:get_ui_mode() end,
   dim_files = function()
      local PC = _mod('lib.pipeline_cert')
      local ok, why = PC.aoc_dim()
      return ok, why
   end,
   -- ACE's own choice (Settings, Gameplay: Reduced Ambient Light in Build Mode), read by its building service too
   dim_wanted = function()
      return stonehearth_ace.gameplay_settings:get_gameplay_setting('stonehearth_ace', 'enable_building_filter')
   end,
   dim = function(x) _radiant.renderer.set_global_uniform('aocDim', x) end,
   soon = function(fn) return radiant.set_realtime_timer('aoc v1744 build mode', 1, fn) end,
   has_ace = function() return rawget(_G, 'stonehearth_ace') ~= nil end,
   -- false while V-805's opt-in "no distance fog" is on (true when V-805 is not applying)
   fog_wanted = function() local m = _mod('patches.v805_perfrender'); return m.fog_wanted() end,
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   fog_owner = function(fn) _mod('patches.v805_perfrender')._fog_owner = fn end,
}

-- The stage set: nil when nothing may be touched (forward renderer), else stage -> enabled. `fog` false keeps every
-- fog stage off (V-805's "no distance fog"); `quad` true draws the LOD 0 mode's fog as the screen pass (V-1257).
function V.plan(on, deferred, build_mode, fog, quad)
   if not deferred then
      return nil
   end
   local lod0 = on == true and not build_mode
   local f = fog ~= false
   local q = quad == true
   return { Attributes = not lod0, AocAttributesLod0 = lod0, Fog = f and not lod0,
            AocFogLod0 = f and lod0 and not q, AocFogQuad = f and lod0 and q }
end

-- Enables the planned stages first and disables the rest after, in this one call: no frame is drawn without a G-buffer
-- stage, and for one call's length both may be on at most.
function V.apply(spec)
   for _, id in ipairs(V.STAGES) do
      if spec[id] then V._deps.set_stage(id, true) end
   end
   for _, id in ipairs(V.STAGES) do
      if not spec[id] then V._deps.set_stage(id, false) end
   end
end

-- V-1730: the plan pieces' stage. The game switches its own on and off with build mode; it is only written here while
-- AOC's stands in for it, and given back when that ends inside build mode.
function V.apply_build(on, build)
   if on then
      V._deps.set_stage('AocBuildingsLod0', true)
      V._deps.set_stage('Buildings', false)
   elseif _build_on then
      if build then V._deps.set_stage('Buildings', true) end
      V._deps.set_stage('AocBuildingsLod0', false)
   end
   _build_on = on == true
end

-- V-1744: the game switches BuildingFilter on and off with build mode; it is only written here while the number in
-- the world's shader stands in for it, and given back when that ends inside build mode. Both writes are one call: no
-- frame is darkened twice or not at all. A player who chose no darkening in ACE's settings gets none from either.
local function _dim_wanted()
   local okw, w = pcall(V._deps.dim_wanted)
   if okw then return w and true or false end
   return nil                 -- unknown: the game's own stage is left to the game
end

function V.apply_dim(on, build)
   if on then
      _dim_on = true          -- first: a write that fails below is given back
      V._deps.dim(V.DIM)
      V._deps.set_stage('BuildingFilter', false)
   elseif _dim_on then
      V._deps.dim(0)
      if build then V._deps.set_stage('BuildingFilter', _dim_wanted() ~= false) end
      _dim_on = false
   end
end

-- true when the darkening is the one the number repeats
local function _dim_ok()
   if not _dim or _dim_wanted() ~= true then return false end
   local okm, yes, why = pcall(V._deps.dim_files)
   if okm and yes == true then return true end
   local reason = okm and tostring(why) or ('certificate fault: ' .. tostring(yes))
   if _dim_why ~= reason then
      _dim_why = reason
      pcall(function() log:always('V1744 the game darkens build mode itself: %s', reason) end)
   end
   return false
end

-- true when build mode may be drawn once: every file it draws through is AOC's
local function _build_ok()
   if not V.build_lod0 then return false end
   local okm, yes, why = pcall(V._deps.build_materials)
   if okm and yes == true then return true end
   local reason = okm and tostring(why) or ('certificate fault: ' .. tostring(yes))
   if _build_why ~= reason then
      _build_why = reason
      pcall(function() log:always('V1256 build mode keeps the game\'s stages: %s', reason) end)
   end
   return false
end

-- after a fault: the game's stages, in build mode too
local function _give_back()
   local build = false
   pcall(function() build = V._deps.ui_mode() == 'build' end)
   pcall(V.apply_clear, false)
   pcall(V.apply_fuse, false)
   pcall(V.apply, V.plan(false, true, false))
   pcall(V.apply_build, false, build)
   pcall(V.apply_dim, false, build)
end

-- V-1722: the full clear of the G-buffer's colours is only written here while AOC's two stages stand in for it, and it
-- comes back before they go: no frame is drawn with neither.
function V.apply_clear(on)
   if on then
      _zero_on = true         -- first: a stage that fails below is given back
      V._deps.set_stage('AocGBufDepthClear', true)
      V._deps.set_stage('AocGBufZero', true)
      V._deps.set_stage('PortraitClear', false)
   elseif _zero_on then
      V._deps.set_stage('PortraitClear', true)
      V._deps.set_stage('AocGBufDepthClear', false)
      V._deps.set_stage('AocGBufZero', false)
      _zero_on = false
   end
end

-- V-232: the game's four stages are only written here while AOC's two stand in for them. AocFogQuad belongs to the stage
-- plan: V.apply switches it on and this takes it off again, in the same call.
function V.apply_fuse(on)
   if on then
      _fuse_on = true         -- first: a stage that fails below is given back
      V._deps.set_stage('AocSkyFuse', true)
      V._deps.set_stage('AocSkyRest', true)
      for _, id in ipairs(V.SKY_STAGES) do V._deps.set_stage(id, false) end
      V._deps.set_stage('AocFogQuad', false)
   elseif _fuse_on then
      for _, id in ipairs(V.SKY_STAGES) do V._deps.set_stage(id, true) end
      V._deps.set_stage('AocSkyFuse', false)
      V._deps.set_stage('AocSkyRest', false)
      _fuse_on = false
   end
end

-- true when every file the one pass repeats is the one it was written from
local function _fuse_ok()
   if not _fuse then return false end
   local okm, yes, why = pcall(V._deps.sky_files)
   if okm and yes == true then return true end
   local reason = okm and tostring(why) or ('certificate fault: ' .. tostring(yes))
   if _fuse_why ~= reason then
      _fuse_why = reason
      pcall(function() log:always('V232 the four passes of sky and fog stay: %s', reason) end)
   end
   return false
end

-- Reads the conditions and writes the stage set they ask for; returns the state, the switch and build mode.
local function _evaluate()
   local on = _on and V._deps.has_ace()
   local build = false
   pcall(function() build = V._deps.ui_mode() == 'build' end)
   local fog = true
   pcall(function() fog = V._deps.fog_wanted() ~= false end)
   local deferred = V._deps.deferred()
   if on and deferred then
      local okm, yes, why = pcall(V._deps.materials)
      if okm and yes == true then
         _refused = nil
      else
         -- the game's stages are written (AOC's off) and stay until every material is AOC's
         on = false
         local reason = okm and tostring(why) or ('certificate fault: ' .. tostring(yes))
         if _refused ~= reason then
            _refused = reason
            _c.refused = _c.refused + 1
            pcall(function() log:always('V1256 the game\'s Attributes and Fog stages stay: %s', reason) end)
         end
      end
   end
   local single = on and deferred and build and _build_ok()
   local spec = V.plan(on, deferred, build and not single, fog, _quad)
   if not spec then
      _build_on = false      -- another pipeline: its stages are the file's own
      _state = 'forward'
      _fuse_on = false
      _zero_on = false
      if _dim_on then V._deps.dim(0); _dim_on = false end
      return _state, on, build
   end
   local zero = _zero and spec.AocAttributesLod0
   if not zero then V.apply_clear(false) end
   local fuse = spec.AocFogQuad and _fuse_ok()
   if not fuse then V.apply_fuse(false) end
   V.apply(spec)
   if fuse then V.apply_fuse(true) end
   if zero then V.apply_clear(true) end
   V.apply_build(single, build)
   V.apply_dim(single and _dim_ok(), build)
   _fog = fog
   _state = spec.AocAttributesLod0 and 'lod0' or 'stock'
   return _state, on, build
end

function V.run()
   _c.runs = _c.runs + 1
   _hold = false
   local state, on, build = _evaluate()
   if state == 'forward' then
      _c.forward = _c.forward + 1
   elseif state == 'lod0' then
      _c.lod0 = _c.lod0 + 1
      if build then _c.build_lod0 = _c.build_lod0 + 1 end
   else
      _c.stock = _c.stock + 1
      if on and build then _c.build_mode = _c.build_mode + 1 end
   end
   if state ~= 'forward' and not _fog then _c.no_fog = _c.no_fog + 1 end
   return state
end

-- The repeat (every ASSERT_MS): the same stage set written again; true when it was written.
function V._assert()
   if _hold then
      return false
   end
   local state = _evaluate()
   if state == 'forward' then
      return false
   end
   _c.asserts = _c.asserts + 1
   if state == 'lod0' and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1256 DELIVERED #1 the scene is drawn once at LOD 0 instead of in two LOD slices and a cross-fade pass')
   end
   if state == 'lod0' and _build_on and _c.delivered_build == 0 and not V._cell_active then
      _c.delivered_build = 1
      log:always('V1730 DELIVERED #1 build mode is drawn once at LOD 0 instead of in two LOD slices and a cross-fade pass')
   end
   if state == 'lod0' and _dim_on and _c.delivered_dim == 0 and not V._cell_active then
      _c.delivered_dim = 1
      log:always('V1744 DELIVERED #1 build mode darkens the world while it is drawn instead of in two passes over the screen')
   end
   if state == 'lod0' and _zero_on and _c.delivered_zero == 0 and not V._cell_active then
      _c.delivered_zero = 1
      log:always('V1722 DELIVERED #1 the G-buffer is zeroed only where nothing was drawn, instead of over the whole screen')
   end
   if state == 'lod0' and _fuse_on and _c.delivered_fuse == 0 and not V._cell_active then
      _c.delivered_fuse = 1
      log:always('V232 DELIVERED #1 clouds, height fog, scattering and distance fog are drawn in one screen pass instead of four')
   end
   if state == 'lod0' and _quad and _fog and _c.delivered_quad == 0 and not V._cell_active then
      _c.delivered_quad = 1
      log:always('V1257 DELIVERED #1 the distance fog is drawn as one screen pass instead of a second draw of every distant object')
   end
   return true
end

-- V-805 asks before it writes the game's Fog stage: true when this module wrote the fog stages (it reads V-805's
-- wish itself), false when V-805 must write (forward renderer).
function V._fog_owner()
   return V.run() ~= 'forward'
end

-- Lab (aoc:rp_stage and research cells, harness only): stages switched by hand stay until the next run().
function V.lab_stages()
   _hold = true
end

-- the run-time switch (the cells; the kill switch itself is read at install)
function V.set(on)
   _on = on == true
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _give_back()
      return 'fault'
   end
   return res
end

-- V-1722's run-time switch (the cells and the player's own)
function V.set_zero(on)
   _zero = on == true
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _zero = false
      pcall(V.apply_clear, false)
      pcall(V.apply, V.plan(false, true, false))
      return 'fault'
   end
   return res
end

-- V-1744's run-time switch (the cells and the player's own)
function V.set_dim(on)
   _dim = on == true
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _dim = false
      _give_back()
      return 'fault'
   end
   return res
end

-- V-232's run-time switch (the cells and the player's own)
function V.set_fuse(on)
   _fuse = on == true
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _fuse = false
      pcall(V.apply_fuse, false)
      pcall(V.apply, V.plan(false, true, false))
      return 'fault'
   end
   return res
end

-- V-1257's run-time switch (the cells; the kill switch itself is read at install)
function V.set_quad(on)
   _quad = on == true
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _give_back()
      return 'fault'
   end
   return res
end

function V.state()
   return { on = _on and 1 or 0, state = _state or 'none', fog = _fog and 1 or 0, quad = _quad and 1 or 0, runs = _c.runs,
            lod0 = _c.lod0, stock = _c.stock, forward = _c.forward, build_mode = _c.build_mode, faults = _c.faults,
            delivered = _c.delivered, asserts = _c.asserts, no_fog = _c.no_fog, delivered_quad = _c.delivered_quad, fuse = _fuse_on and 1 or 0,
            delivered_fuse = _c.delivered_fuse, zero = _zero_on and 1 or 0,
            delivered_zero = _c.delivered_zero,
            refused = _c.refused, build_lod0 = _c.build_lod0, dim = _dim_on and 1 or 0, delivered_dim = _c.delivered_dim }
end

function V._reset()
   _installed, _on, _state, _fog, _hold = false, false, nil, true, false
   _quad = false
   _zero, _zero_on = false, false
   _fuse, _fuse_on, _fuse_why = false, false, nil
   _refused = nil
   _build_on, _build_why, V.build_lod0 = false, nil, true
   _dim, _dim_on, _dim_why = false, false, nil
   if _timer then pcall(function() _timer:destroy() end) end
   _timer = nil
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1256_fix', V.DEFAULT_ON) == false then
      log:always('PATCH v1256_fix SKIPPED (kill switch mods.aoc.v1256_fix=false)')
      log:always('PATCH v1722_fix SKIPPED (kill switch mods.aoc.v1256_fix=false: the zeros need V-1256\'s LOD 0 mode)')
      log:always('PATCH v232_fix SKIPPED (kill switch mods.aoc.v1256_fix=false: the one pass holds V-1257\'s fog)')
      log:always('PATCH v1744_fix SKIPPED (kill switch mods.aoc.v1256_fix=false: the number is in the LOD 0 mode\'s shader)')
      log:always('PATCH v1257_fix SKIPPED (kill switch mods.aoc.v1256_fix=false: the screen pass is the fog of V-1256\'s LOD 0 mode)')
      return
   end
   if not V._deps.has_ace() then
      log:always('PATCH v1256_fix SKIPPED (needs ACE: the LOD 0 stage\'s shader uses ACE\'s shader libraries)')
      log:always('PATCH v1722_fix SKIPPED (needs ACE, as V-1256\'s LOD 0 mode does)')
      log:always('PATCH v232_fix SKIPPED (needs ACE, as V-1256\'s LOD 0 mode does)')
      log:always('PATCH v1744_fix SKIPPED (needs ACE, as V-1256\'s LOD 0 mode does)')
      log:always('PATCH v1257_fix SKIPPED (needs ACE, as V-1256\'s LOD 0 mode does)')
      return
   end
   _on = true
   local quad_cfg = radiant.util.get_config('v1257_fix', V.QUAD_DEFAULT_ON)
   _quad = quad_cfg ~= false
   local fuse_cfg = radiant.util.get_config('v232_fix', true)
   _fuse = fuse_cfg ~= false
   local zero_cfg = radiant.util.get_config('v1722_fix', true)
   _zero = zero_cfg ~= false
   V.build_lod0 = radiant.util.get_config('v1256_build', true) ~= false
   local dim_cfg = radiant.util.get_config('v1744_fix', true)
   _dim = dim_cfg ~= false
   local ok, res = pcall(V.run)
   if not ok then
      _c.faults = _c.faults + 1
      _on = false
      _quad = false
      -- a failure part-way could leave no G-buffer stage: put the stock ones back
      _zero = false
      pcall(V.apply_clear, false)
      _fuse = false
      pcall(V.apply_fuse, false)
      _dim = false
      pcall(V.apply_dim, false, false)
      pcall(V.apply, V.plan(false, true, false))
      log:always('PATCH v1256_fix SKIPPED err=%s', tostring(res))
      log:always('PATCH v1722_fix SKIPPED err=V-1256 did not install')
      log:always('PATCH v232_fix SKIPPED err=V-1256 did not install')
      log:always('PATCH v1744_fix SKIPPED err=V-1256 did not install')
      log:always('PATCH v1257_fix SKIPPED err=V-1256 did not install')
      return
   end
   -- Codex G-1483: the player's Advanced Settings switch ("Everything drawn once") acts at once, not only at the next
   -- load: switched off it gives the game's Attributes and Fog stages back within a few seconds (lib.live_switch reads
   -- mods.aoc.v1256_fix again every 5 s), so a world missing from the picture comes back without a restart and can be
   -- saved. Build mode and the 1 s assert read the same flag, so the choice holds.
   pcall(function() require('lib.live_switch').register('v1256_fix', true, function(on) V.set(on) end) end)
   pcall(function() require('lib.live_switch').register('v1722_fix', true, function(on) V.set_zero(on) end) end)
   pcall(function() require('lib.live_switch').register('v232_fix', true, function(on) V.set_fuse(on) end) end)
   pcall(function() require('lib.live_switch').register('v1744_fix', true, function(on) V.set_dim(on) end) end)
   -- build mode is entered and left: the plan pieces' stage follows at once; a change of the renderer settings (HD on or off) is followed at the same events
   pcall(function()
      radiant.events.listen(radiant, 'stonehearth:ui_mode_changed', function()
         local okr = pcall(V.run)
         if not okr then _c.faults = _c.faults + 1 end
         -- the game's own listener may come after this one and switch its darkening on over AOC's: once more at once
         if _dim_on then pcall(V._deps.soon, function() if _dim_on and not _hold then pcall(V.run) end end) end
      end)
   end)
   pcall(function()
      radiant.events.listen(radiant, 'stonehearth_ace:client_config_changed', function()
         local okr = pcall(V.run)
         if not okr then _c.faults = _c.faults + 1 end
      end)
   end)
   -- the stage set again every ASSERT_MS (see the header); a failing repeat is counted and the next one tries again
   pcall(function()
      _timer = V._deps.interval('aoc v1256 stages', V.ASSERT_MS, function()
         local oka = pcall(V._assert)
         if not oka then _c.faults = _c.faults + 1 end
      end)
   end)
   pcall(function() V._deps.fog_owner(V._fog_owner) end)
   pcall(function() require('lib.perf_counters').register('v1256', _c) end)
   log:always('PATCH v1256_fix INSTALLED (the scene is drawn once at LOD 0 instead of in two LOD slices and a cross-fade pass: %s; build mode %s; the forward renderer keeps the game\'s stages)', tostring(res),
      V.build_lod0 and 'too' or 'as the game draws it')
   if _zero then
      log:always('PATCH v1722_fix INSTALLED (in the LOD 0 mode the G-buffer is zeroed after the scene, only where nothing was drawn)')
   else
      log:always('PATCH v1722_fix SKIPPED (kill switch mods.aoc.v1722_fix=false)')
   end
   if _dim then
      log:always('PATCH v1744_fix INSTALLED (build mode darkens the world in its own shader instead of in two passes over the screen%s)',
         V.build_lod0 and '' or ': off while mods.aoc.v1256_build=false')
   else
      log:always('PATCH v1744_fix SKIPPED (kill switch mods.aoc.v1744_fix=false)')
   end
   if _fuse then
      log:always('PATCH v232_fix INSTALLED (in the LOD 0 mode clouds, height fog, scattering and distance fog are one screen pass: %s)',
         _fuse_on and 'on' or _fuse_why or 'off while the distance fog is')
   else
      log:always('PATCH v232_fix SKIPPED (kill switch mods.aoc.v232_fix=false)')
   end
   if _quad then
      log:always('PATCH v1257_fix INSTALLED (the distance fog of the LOD 0 mode is one screen pass from the G-buffer\'s view depth instead of a second draw of every distant object)')
   else
      log:always('PATCH v1257_fix SKIPPED (kill switch mods.aoc.v1257_fix=false)')
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 85faad5f
