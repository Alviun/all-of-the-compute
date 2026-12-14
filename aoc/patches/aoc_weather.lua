--[[
   AOC weather (client-local; switch gpu_weather, default OFF: on Sumter at speed 1 the stock snow particles cost about 0.3 ms or
   less and the GPU snow looked sparser, c202-c204; mods.aoc.gpu_weather=true turns it on):
   rain, snow, blizzards, thunderstorms and hail are drawn by one GPU screen pass (aoc/data/hshadow/aoc_weather.shader,
   pipeline stage AocWeather) instead of the stock camera-attached cubemitter effects. Stock snow keeps about 2 000
   particles alive (snow.cubemitter 300/s x 5.2 s plus snow_flake 150/s x 3.2 s), a blizzard about 2 300, a
   thunderstorm 900, each simulated on the client's main thread every frame; players report snow as laggy.

   The weather render service's _on_weather_changed (stock weather_render_service.lua:75-139, ACE
   ace_weather_render_service.lua:3-69) starts the effect lazily from a frame trace that also moves its anchor 50 blocks
   ahead of the camera every frame. After the original runs, a mapped effect has that trace destroyed before its first
   frame (no particles, no anchor moves) and the stage gets the weather's profile; an unmapped weather, the forward
   renderer, ACE's "disable weather effect rendering" setting or the switch off leave stock untouched. A weather change
   later runs the original's own cleanup, which finds no trace and no effect.
]]

local AocWeather = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('aoc_weather'))
local _installed = false
local _c = { changes = 0, taken = 0, stock = 0, faults = 0 }
AocWeather.counters = _c
AocWeather.runtime_off = false   -- in-boot A/B only (aoc:rp_gpu_weather): the next weather change keeps the stock effect

-- kind 1 rain / 2 snow; density = chance that a 4-block cell holds a particle (stock particles per 80^3 box x 64 / 512000);
-- fall speed in blocks per second; wind in blocks per second; half extents of the particle box.
AocWeather.CELL = 4
AocWeather.PROFILES = {
   ['stonehearth:effects:snow_effect']                = { kind = 2, density = 0.26, speed = 1.6, wind = { -0.3, -0.3 }, w = 0.07, h = 0.02 },
   ['stonehearth_ace:effects:snow_effect_minor']      = { kind = 2, density = 0.05, speed = 1.6, wind = { -0.3, -0.3 }, w = 0.07, h = 0.02 },
   ['stonehearth:effects:blizzard_effect']            = { kind = 2, density = 0.30, speed = 3.0, wind = { -6.0, -2.0 }, w = 0.07, h = 0.02 },
   ['stonehearth_ace:effects:whiteout_effect']        = { kind = 2, density = 0.35, speed = 3.0, wind = { -6.0, -2.0 }, w = 0.07, h = 0.02 },
   ['stonehearth:effects:rain_effect']                = { kind = 1, density = 0.05, speed = 20.0, wind = { -0.5, -0.5 }, w = 0.03, h = 0.45 },
   ['stonehearth_ace:effects:under_siege_rain_effect'] = { kind = 1, density = 0.05, speed = 20.0, wind = { -0.5, -0.5 }, w = 0.03, h = 0.45 },
   ['stonehearth:effects:tstorm_effect']              = { kind = 1, density = 0.12, speed = 22.0, wind = { -2.0, -1.0 }, w = 0.03, h = 0.5 },
   ['stonehearth_ace:effects:freezing_rain_effect']   = { kind = 1, density = 0.04, speed = 16.0, wind = { -0.5, -0.5 }, w = 0.03, h = 0.35 },
   ['stonehearth_ace:effects:hailstorm_effect']       = { kind = 2, density = 0.18, speed = 14.0, wind = { -1.0, -0.5 }, w = 0.06, h = 0.06 },
}

-- the profile a weather state gets, or nil to keep the stock effect
function AocWeather.profile_for(effect, deferred, ace_disabled)
   if AocWeather.runtime_off or not effect or not deferred or ace_disabled then
      return nil
   end
   return AocWeather.PROFILES[effect]
end

function AocWeather.set(p)
   if p then
      _radiant.renderer.set_global_uniform_vec4('aocWeather', p.kind, p.density, p.wind[1], p.wind[2])
      _radiant.renderer.set_global_uniform_vec4('aocWeather2', p.speed, AocWeather.CELL, p.w, p.h)
      _radiant.renderer.set_pipeline_stage_enabled('AocWeather', true)
   else
      _radiant.renderer.set_pipeline_stage_enabled('AocWeather', false)
      _radiant.renderer.set_global_uniform_vec4('aocWeather', 0, 0, 0, 0)
   end
end

-- After a real weather change: a mapped effect loses its stock frame trace before the trace's first frame (the
-- effect is started lazily from it) and the stage takes over; anything else leaves stock running.
function AocWeather._take(svc)
   _c.changes = _c.changes + 1
   local data = svc._weather_service and svc._weather_service:get_data()
   local state = data and data.current_weather_state
   local effect = state and state:get_data().camera_attached_effect
   local deferred = radiant.util.get_global_config('renderer.use_high_quality', true) ~= false
   local ace = rawget(_G, 'stonehearth_ace')
   local ace_disabled = ace and ace.gameplay_settings and
      ace.gameplay_settings:get_gameplay_setting('stonehearth_ace', 'disable_weather_effect_rendering') == true
   local p = AocWeather.profile_for(effect, deferred, ace_disabled)
   if not p then
      AocWeather.set(nil)
      _c.stock = _c.stock + 1
      return 'stock'
   end
   if svc._camera_effect_frame_trace then
      svc._camera_effect_frame_trace:destroy()
      svc._camera_effect_frame_trace = nil
   end
   if svc._camera_effect then
      local re = svc._camera_anchor and _radiant.client.get_render_entity(svc._camera_anchor)
      if re then re:stop_client_only_effect(svc._camera_effect) end
      svc._camera_effect = nil
   end
   AocWeather.set(p)
   _c.taken = _c.taken + 1
   return 'gpu'
end

function AocWeather._wrap(WRS)
   assert(type(WRS) == 'table' and type(WRS._on_weather_changed) == 'function', 'weather render service missing')
   assert(rawget(WRS, '_aoc_weather') == nil, 'already patched')
   local orig = WRS._on_weather_changed
   WRS._aoc_weather = true
   WRS._on_weather_changed = function(self, ...)
      local before = self._current_weather_stamp
      local r = { orig(self, ...) }
      if self._current_weather_stamp ~= before then
         local ok, err = pcall(AocWeather._take, self)
         if not ok then
            _c.faults = _c.faults + 1
            pcall(AocWeather.set, nil)
            log:always('AOC weather fault (the stock effect stays): %s', tostring(err))
         end
      end
      return unpack(r)
   end
end

function AocWeather.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('gpu_weather', false) ~= true then
      log:always('PATCH gpu_weather SKIPPED (off by default: no measured gain at speed 1, c202-c204; mods.aoc.gpu_weather=true turns it on)')
      return
   end
   local ok, err = pcall(function()
      AocWeather._wrap(radiant.mods.require('stonehearth.services.client.weather_render.weather_render_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('aoc_weather', _c) end) end
   log:always('PATCH gpu_weather %s', ok and 'INSTALLED (rain, snow, blizzards, thunderstorms and hail drawn by one GPU pass instead of particles)'
      or ('SKIPPED err=' .. tostring(err)))
end

return AocWeather
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c87f2fce
