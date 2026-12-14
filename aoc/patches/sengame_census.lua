--[[
   Optional server census for costs absent from short benchmark worlds.

   It measures synchronized farm weather checks and verifies whether the
   darkness observer has live carriers. The census is disabled by default.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('sengamecensus'))

local SengameCensus = {}

local _installed = false
local _c = {
   s3_field_updates = 0,
   s3_weather_flips = 0,
   s3_raycasts = 0,
   dark_obs_created = 0,
}

local function _s3_field()
   local FF = require 'stonehearth.components.farmer_field.farmer_field_component'
   assert(type(FF) == 'table', 'FarmerField is missing')
   assert(type(FF._update_weather) == 'function', '_update_weather is missing from the expected ACE implementation')
   assert(rawget(FF, '_sperf_s3f') == nil, 'already probed')
   FF._sperf_s3f = true
   local old = FF._update_weather
   FF._update_weather = function(self, ...)
      _c.s3_field_updates = _c.s3_field_updates + 1
      return old(self, ...)
   end
   -- Count weather flips through the same global event used by fields.
   radiant.events.listen(radiant, 'stonehearth_ace:weather_state_started', function()
      _c.s3_weather_flips = _c.s3_weather_flips + 1
   end)
end

local function _s3_raycast()
   local RL = require 'stonehearth.ai.lib.raycast_lib'
   assert(type(RL) == 'table', 'raycast_lib is missing')
   assert(type(RL.is_sight_blocked) == 'function', 'is_sight_blocked is missing')
   assert(rawget(RL, '_sperf_s3r') == nil, 'already probed')
   RL._sperf_s3r = true
   local old = RL.is_sight_blocked
   RL.is_sight_blocked = function(...)
      _c.s3_raycasts = _c.s3_raycasts + 1
      return old(...)
   end
end

local function _dark_obs()
   local DO = require 'stonehearth.ai.observers.darkness_observer'
   assert(type(DO) == 'table', 'DarknessObserver is missing')
   assert(rawget(DO, '_sperf_dark') == nil, 'already probed')
   DO._sperf_dark = true
   -- Observers follow the standard lifecycle and always expose initialize.
   local hook = type(DO.initialize) == 'function' and 'initialize'
      or (type(DO.activate) == 'function' and 'activate')
   assert(hook, 'initialize and activate are both missing')
   local old = DO[hook]
   DO[hook] = function(self, ...)
      _c.dark_obs_created = _c.dark_obs_created + 1
      return old(self, ...)
   end
end

function SengameCensus.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Never tail-call across get_config.
   local enabled = radiant.util.get_config('sengame_census', false)
   if enabled ~= true then
      return
   end

   local any = false
   for name, fn in pairs({ s3_field_census = _s3_field, s3_raycast_census = _s3_raycast, dark_observer_census = _dark_obs }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   if not any then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf sengamecensus summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('SENGAMECENSUS %s s3_flips=%d s3_field_updates=%d s3_raycasts=%d dark_obs=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.s3_weather_flips, _c.s3_field_updates, _c.s3_raycasts, _c.dark_obs_created)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return SengameCensus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3b0f544
