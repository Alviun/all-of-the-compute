--[[
   V-229 The anti-aliasing's edges in bytes instead of floats (kill switch v229_fix, default on; client).
   The game's FSAA stage (SMAA, on while the player's anti-aliasing is on) draws the edges it finds as 0 or 1
   (edge_detection.shader: step() * step()) into RGBA8_DepthAlias_Temp, which in spite of its name is RGBA32F, 16 bytes a
   pixel, and the next pass reads them many times a pixel with bilinear filtering. In AOC's HQ pipeline the stage uses
   AocEdges instead: the colour of RGBA8_Temp, 4 bytes a pixel, with the same G-buffer stencil. A byte holds 0 and 1
   exactly, so the edges, the weights and the picture are the same (research/v229_chain_20261223.py: 0 of 7 680 000 pixels
   in four frames with the game's own tables, stencil states and pictures). Nothing is allocated, and whatever draws into
   RGBA8_Temp in the next frame writes all of it (BuildingFilter, Collect SSAO, Selected: no discard, no blending).
   The fix is the file itself: the engine alone switches FSAA and Composite after the player's setting, and nothing here
   runs. This module only draws the game's own form again when the kill switch is false (or AOC's patches are off, the
   baseline mode): the file holds it as AocFsaaFloat, off. It is switched on before FSAA goes off, and both calls fall
   between two frames, so a picture is always drawn; it stands before Composite, so with anti-aliasing just turned off
   Composite's picture is the last one. Checked every ASSERT_FRAMES frames, since applying graphics settings puts the
   file's and the engine's states back. Another pipeline (the fallback renderer, another mod's file) is left alone.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v229'))
local _installed, _back, _float = false, false, false
local _c = { asserts = 0, float_on = 0, float_off = 0, faults = 0 }
V.counters = _c
V.STAGE, V.FLOAT, V.COPY = 'FSAA', 'AocFsaaFloat', 'Composite'
V.ASSERT_FRAMES = 120
local _trace = nil

V._deps = {
   set_stage = function(id, on) _radiant.renderer.set_pipeline_stage_enabled(id, on) end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc v229 smaa edges', fn) end,
   certified = function() return (require('lib.pipeline_cert').aoc_pipeline()) end,
   aa = function() return (tonumber(radiant.util.get_global_config('renderer.msaa_samples', 0)) or 0) > 0 end,
}

-- the game's own stage while AOC's pipeline draws with anti-aliasing on; otherwise the engine's own choice
function V._assert()
   _c.asserts = _c.asserts + 1
   local ok, err = pcall(function()
      if V._deps.certified() and V._deps.aa() then
         V._deps.set_stage(V.FLOAT, true)
         V._deps.set_stage(V.STAGE, false)
         if not _float then _float = true; _c.float_on = _c.float_on + 1 end
      elseif _float then
         -- anti-aliasing is off in the settings: Composite first (the engine has it on already), so one of them draws
         V._deps.set_stage(V.COPY, true)
         V._deps.set_stage(V.FLOAT, false)
         _float = false
         _c.float_off = _c.float_off + 1
      end
   end)
   if not ok then
      _c.faults = _c.faults + 1
      if _c.faults == 1 then log:always('V229 the game\'s own anti-aliasing stage could not be put back: %s', tostring(err)) end
   end
end

function V.state()
   return { back_n = _back and 1 or 0, float_n = _float and 1 or 0, asserts = _c.asserts, float_on = _c.float_on, float_off = _c.float_off, faults = _c.faults }
end

function V._reset()
   _installed, _back, _float = false, false, false
   if _trace then pcall(function() _trace:destroy() end) end
   _trace = nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local baseline = radiant.util.get_config('patches_enabled', true) == false
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v229_fix', true)
   if not baseline and v ~= false then
      log:always('PATCH v229_fix INSTALLED (the anti-aliasing keeps its edges in bytes instead of floats)')
      return
   end
   _back = true
   log:always('PATCH v229_fix SKIPPED (%s: the game\'s own anti-aliasing stage is drawn, stage %s)',
      baseline and 'patches disabled -- baseline mode' or 'kill switch mods.aoc.v229_fix=false', V.FLOAT)
   local n = 0
   local ok, t = pcall(V._deps.trace, function()
      n = n + 1
      if n % V.ASSERT_FRAMES == 0 then V._assert() end
   end)
   if ok then _trace = t else _c.faults = _c.faults + 1 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2158ff03
