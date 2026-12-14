--[[
   V-1274 The water's sky light in one pass instead of one geometry pass per light (kill switch v1274_fix=false;
   client-local; HD renderer with AOC's pipeline and AOC's water material; follows V-1001).

   The game's Water stage (forward_postprocess.pipeline.xml) lights the water with a forward light loop: for every
   light in view the engine runs its whole geometry pass (stonehearthd x64 0x181286930 -> 0x1812935d0, "drawing
   geometry") with the context <the light's context>_WATER. The water material answers to two such contexts:
     DIRECTIONAL_LIGHTING_WATER      the sky's light, BlendMode Replace: the water's colour;
     OMNI_LIGHTING_NO_SHADOW_WATER   every lamp and fire, BlendMode Add, the same shader (water_lighting.shader):
                                     colour * length(lightAmbientColor) * (...), alpha 1.
   A lamp's ambient colour is zero: a light node starts with ambient (0, 0, 0) (the light template's constructor
   0x18122e0b0) and the only code that ever writes it is the script setter set_ambient_color (0x1808947e0; light
   parameter 0x1f9), which the game and ACE call for the sky's lights and for the "fake sun" of their portrait and
   building-preview scenes only; the 66 animated light files of the game and ACE carry no ambient. So every lamp pass
   adds (0, 0, 0) to the water's colour, and the alpha it adds is replaced by the stage's own WATER_WRITE_ALPHA_ONLY
   pass on the same fragments (same geometry, same depth test and offset; the sky pass wrote the depth). The lamp
   passes change no pixel, and cost a geometry pass each: 63 % of the processor time a light costs (sweep 9b,
   research/GRAPHICS_SETTINGS_CODE_2026-11-22.md).

   Fix: the stage AocWater of AOC's pipeline is the Water stage with the loop replaced by ONE geometry pass (context
   AOC_WATER_SKY of AOC's water material: the same state and the same shader as DIRECTIONAL_LIGHTING_WATER). That
   shader writes the sum of the sun's and the moon's light from V-1001's own uniforms whenever aocWaterMix is set, in
   which case every pass of the loop writes that same sum too; so the one pass gives the loop's picture exactly then,
   and only then. This module therefore follows V-1001: each sky update tells it whether the mix is in force
   (sky(mixed)), and it draws the water through AocWater while it is and through the game's Water stage otherwise (a
   modded sky, V-1001 off); a change of the mix is acted on in the same call.
   The engine's stage switch is a silent no-op for a name the active pipeline does not have, so the game's stage goes
   off only while lib/pipeline_cert certifies that AOC's HQ pipeline is the active one and the water material is AOC's
   (no other mod overrides either); anything else keeps the game's stage. The two calls are made together, AOC's stage
   on first. The certificate is read and the pair written again at every 60th sky update (sky updates come most
   frames): a reloaded pipeline starts from the file (Water on, AocWater off, the game's own picture) and a renderer
   switched to the fallback has neither stage, so the picture is right in between as well.
   Lab (harness cells, aoc:rp_water_pass): 'pass' and 'loop' hold one of the two until 'auto', 'none' holds both off
   (no water: the positive control of a picture comparison); aoc:rp_stage leaves the stages as the cell set them
   until 'auto'.
   Bounded receipt: one `V1274 DELIVERED #1` the first time the pass is switched on.
   G-1340 (2026-11-23): when a switch fails and the write of the game's own pair fails too, the pair is unknown (the
   game's Water stage may be off). The module then owes the game's pair: every sky update writes it again until both
   calls succeed, and nothing else is decided before that. A session that never took the stage still writes nothing.
]]

local W = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1274'))
local _installed, _fix = false, false
local _state = nil          -- true: AocWater draws the water; false: the game's Water stage; nil: never set by this module
local _mixed = false        -- V-1001's last word
local _lab = nil            -- 'pass' | 'loop' | 'none' | 'hand' while a harness cell holds the stages
local _refused = nil        -- the reason last logged for keeping the game's stage
local _looked, _tick = false, 0   -- the certificate has been read once; sky updates since the last look
local _owed = false         -- a switch failed and the game's own pair could not be written: it is owed until it is
local _c = { sky = 0, pass_on = 0, pass_off = 0, asserted = 0, refused = 0, faults = 0, delivered = 0, recovered = 0 }
W.counters = _c
W.PASS, W.LOOP = 'AocWater', 'Water'
W.CHECK_EVERY = 60          -- sky updates between two looks at the certificate and two writes of the stage pair

-- engine and certificate seams (replaced in the offline test)
W._env = {
   set_stage = function(id, on) _radiant.renderer.set_pipeline_stage_enabled(id, on) end,
   certified = function()
      local PC = require('lib.pipeline_cert')
      return PC.aoc_water()
   end,
}

local function _receipt()
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1274 DELIVERED #1 the water is lit in one pass instead of one geometry pass per light') end)
end

-- AOC's stage on first, then the game's off (or the reverse order of names for the game's own picture): both calls
-- happen between two frames
local function _apply(pass)
   if pass then
      W._env.set_stage(W.PASS, true)
      W._env.set_stage(W.LOOP, false)
   else
      W._env.set_stage(W.LOOP, true)
      W._env.set_stage(W.PASS, false)
   end
end

local function _want()
   if not (_fix and _mixed) then return false end
   local ok, yes, why = pcall(W._env.certified)
   if ok and yes == true then
      _refused = nil
      return true
   end
   local reason = ok and tostring(why) or ('certificate fault: ' .. tostring(yes))
   if _refused ~= reason then
      _refused = reason
      _c.refused = _c.refused + 1
      pcall(function() log:always('V1274 the game\'s Water stage stays: %s', reason) end)
   end
   return false
end

-- Called by V-1001 after every sky update (most frames): mixed = its uniforms hold the sum of the sun and the moon.
-- The certificate is read and the stage pair written when the mix changes and at every CHECK_EVERY-th update; the
-- updates between cost a comparison. Whatever happens in between (the options applied, the renderer changed), the
-- picture is the game's own or the same one until the next look.
function W.sky(mixed)
   _c.sky = _c.sky + 1
   mixed = mixed and true or false
   local changed = mixed ~= _mixed
   _mixed = mixed
   if _lab then return _state == true end
   if _owed then
      if not pcall(_apply, false) then return false end
      _owed, _state, _looked = false, false, false   -- the game's pair is whole: the next lines look at once
      _c.recovered = _c.recovered + 1
   end
   if not (_fix and mixed) and _state ~= true then
      return false   -- a session that runs the game's stage: nothing read, nothing written
   end
   _tick = _tick + 1
   if _looked and not changed and _tick < W.CHECK_EVERY then return _state == true end
   _looked, _tick = true, 0
   local want = _want()
   if not want and _state ~= true then
      return false   -- the game's stage was never taken: no engine call in a session that runs stock
   end
   local ok = pcall(_apply, want)
   if not ok then
      _c.faults = _c.faults + 1
      _owed = not pcall(_apply, false)
      _state = false
      return false
   end
   if want ~= _state then
      if want then
         _c.pass_on = _c.pass_on + 1
         _receipt()
      else
         _c.pass_off = _c.pass_off + 1
      end
   else
      _c.asserted = _c.asserted + 1
   end
   _state = want
   return want
end

-- Lab: 'pass' / 'loop' hold that stage, 'none' holds both off, 'auto' gives the choice back (from the game's own
-- stage, whatever the cell left). 'pass' is refused while the pass would not be the loop's picture (V-1001 not
-- mixing, the certificate missing, the switch off).
function W.lab(mode)
   mode = tostring(mode)
   local out = { ok_n = 1, mode = mode }
   if mode == 'pass' then
      if _want() then
         _lab = 'pass'
         _apply(true)
         _state = true
      else
         out.ok_n = 0
         out.err = 'not available: ' .. tostring(_refused or (_mixed and 'switch off' or 'V-1001 is not mixing'))
      end
   elseif mode == 'loop' then
      _lab = 'loop'
      _apply(false)
      _state = false
   elseif mode == 'none' then
      _lab = 'none'
      W._env.set_stage(W.LOOP, false)
      W._env.set_stage(W.PASS, false)
      _state = false
   elseif mode == 'auto' then
      _lab = nil
      _apply(false)
      _state = false
      _looked = false   -- look now, not at the next CHECK_EVERY-th update
      W.sky(_mixed)
   elseif mode ~= 'state' then
      out.ok_n = 0
      out.err = 'unknown mode'
   end
   out.pass_n = _state == true and 1 or 0
   out.owed_n = _owed and 1 or 0
   out.recovered = _c.recovered
   out.mixed_n = _mixed and 1 or 0
   out.fix_n = _fix and 1 or 0
   out.lab = _lab or ''
   out.pass_on, out.pass_off, out.asserted, out.refused, out.faults = _c.pass_on, _c.pass_off, _c.asserted, _c.refused, _c.faults
   out.delivered = _c.delivered
   -- V-1001's own counts: sky updates published as the sum, and of those with the sun and the moon both lit
   pcall(function()
      local c = require('patches.v1001_watermix').counters
      out.sky_mixed, out.sky_both, out.sky_stock = c.mixed, c.both, c.stock
   end)
   return out
end

-- aoc:rp_stage switched stages by hand: they stay as the cell set them until lab('auto')
function W.lab_stages()
   _lab = _lab or 'hand'
end

-- tests only
function W._reset()
   _installed, _fix = false, false
   _state, _mixed, _lab, _refused = nil, false, nil, nil
   _looked, _tick, _owed = false, 0, false
   for k in pairs(_c) do _c[k] = 0 end
end

function W.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1274_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1274_fix', true) == false then
      log:always('PATCH v1274_fix SKIPPED (kill switch mods.aoc.v1274_fix=false)')
      return
   end
   _fix = true
   log:always('PATCH v1274_fix INSTALLED (the water\'s sky light in one pass instead of one geometry pass per light, while V-1001 mixes '
      .. 'the sun and the moon and AOC\'s HQ pipeline and water material are the active ones; client-local)')
   pcall(function() require('lib.perf_counters').register('v1274', _c) end)
end

return W
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1051bca
