--[[
   V-174, V-230 and V-482 Clears that nothing needs are left out of AOC's HQ pipeline (kill switches v174_fix, v230_fix
   and v482_fix, default on; client).
     V-230: Attributes and AocAttributesLod0 cleared the G-buffer's depth and stencil right after PortraitClear had
            cleared the same target, with nothing drawn between (the engine never switches PortraitClear: its name is
            not in Stonehearth.exe, and no Lua does).
     V-174: Water and AocWater cleared RGBA8_Water_Temp's colour and depth, and the full-screen DEPTH_COPY right after
            writes both over the whole target (fullscreen_quad_depth.shader: gl_FragDepth and fragColor 0; k049's six
            captures had the same water colour and final picture without the clear).
     V-482: Init cleared the primary output's colour and stencil every frame; no draw on it tests the stencil (31
            captures, CR-637: Composite, DrawBloom and the UI layer only), so Init keeps only the colour clear (at 4K the
            primary target has a row the composite does not cover).
   The clears now stand in stages of their own in data/hshadow/forward_postprocess.pipeline.xml, AocGBufClear,
   AocWaterClear and AocInitStencil, off in the file, next to the stages that cleared. The fixes are therefore the file itself; this
   module puts a clear back when its kill switch is false (or AOC's patches are off, the baseline mode): it switches that
   stage on at install and again every ASSERT_FRAMES frames, since applying graphics settings reloads the pipeline with
   the file's states. The forward renderer has neither stage (the call fails quietly).
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v230'))
local _installed = false
local _c = { asserts = 0, faults = 0 }
V.counters = _c
V.STAGES = { { key = 'v174_fix', stage = 'AocWaterClear', what = 'the water target is not cleared before its full-screen depth copy, which writes all of it' },
             { key = 'v230_fix', stage = 'AocGBufClear', what = 'the G-buffer\'s depth and stencil are not cleared a second time before the first draw' },
             { key = 'v482_fix', stage = 'AocInitStencil', what = 'the primary output\'s stencil, which no draw on it tests, is not cleared every frame' } }
V.ASSERT_FRAMES = 120
local _back = {}   -- stages switched on again (kill switch or baseline mode)
local _trace = nil

V._deps = {
   set_stage = function(id, on) _radiant.renderer.set_pipeline_stage_enabled(id, on) end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc v230 clears', fn) end,
}

function V._assert()
   for stage in pairs(_back) do
      local ok = pcall(V._deps.set_stage, stage, true)
      if not ok then _c.faults = _c.faults + 1 end
   end
   _c.asserts = _c.asserts + 1
end

function V._reset()
   _installed, _back = false, {}
   if _trace then pcall(function() _trace:destroy() end) end
   _trace = nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local baseline = radiant.util.get_config('patches_enabled', true) == false
   for _, s in ipairs(V.STAGES) do
      -- not a tail call: get_config names the mod from this frame
      local v = radiant.util.get_config(s.key, true)
      if baseline or v == false then
         _back[s.stage] = true
         log:always('PATCH %s SKIPPED (%s: the old clear is drawn again, stage %s)', s.key,
            baseline and 'patches disabled -- baseline mode' or ('kill switch mods.aoc.' .. s.key .. '=false'), s.stage)
      else
         log:always('PATCH %s INSTALLED (%s)', s.key, s.what)
      end
   end
   if next(_back) then
      V._assert()
      local n = 0
      local ok, t = pcall(V._deps.trace, function()
         n = n + 1
         if n % V.ASSERT_FRAMES == 0 then V._assert() end
      end)
      if ok then _trace = t else _c.faults = _c.faults + 1 end
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4224940c
