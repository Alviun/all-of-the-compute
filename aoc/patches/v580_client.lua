--[[
   Client-side harvest counter: FarmerFieldRenderer callback rate. Each
   _update runs two full grid sweeps and rebuilds the water outline
   (ace_farmer_field_renderer.lua:51-75,139-167); the counter gives the
   callback rate so magnitude = rate x field size.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v580client'))

local V580Client = {}

local _installed = false
local _c = {
   v138_updates = 0,
}

function V580Client.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('v580_census', false)
   if enabled ~= true then
      log:always('PATCH v580_client SKIPPED (disabled via config v580_census; read=%s)', tostring(enabled))
      return
   end

   local ok, err = pcall(function()
      local FFR = radiant.mods.require('stonehearth.renderers.farmer_field.farmer_field_renderer')
      assert(type(FFR) == 'table', 'FarmerFieldRenderer class is missing')
      assert(type(FFR._update) == 'function', '_update is missing')
      assert(rawget(FFR, '_sperf_v138') == nil, 'already probed')
      FFR._sperf_v138 = true
      local old = FFR._update
      FFR._update = function(self, ...)
         _c.v138_updates = _c.v138_updates + 1
         return old(self, ...)
      end
   end)
   log:always('PATCH v138_fieldrenderer_census %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v580client summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V580CLIENT %s v138_updates=%d',
            finished and 'FINAL' or 'SUMMARY', _c.v138_updates)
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

return V580Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b5a33936
