--[[
   Optional client render census, disabled by default.

   It records redundant sky-shadow writes, pasture feed-node rebuilds, and
   hidden fish-trap trace activity without changing render state.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('rendercensus'))

local RenderCensus = {}

local _installed = false
local _c = {
   r115_light_updates = 0,
   r116_updates = 0,
   r116_same_uri = 0,
   r117_updates = 0,
   r117_hidden = 0,
}

local function _r115()
   local Sky = require 'stonehearth.services.client.sky_renderer.sky_renderer_service'
   assert(type(Sky) == 'table', 'SkyRenderer is missing')
   assert(type(Sky._update_light) == 'function', '_update_light is missing')
   assert(rawget(Sky, '_sperf_r115') == nil, 'already probed')
   Sky._sperf_r115 = true
   local old = Sky._update_light
   Sky._update_light = function(self, ...)
      _c.r115_light_updates = _c.r115_light_updates + 1
      return old(self, ...)
   end
end

local function _r116()
   local PIR = radiant.mods.require('stonehearth_ace.renderers.pasture_item.pasture_item_renderer')
   assert(type(PIR) == 'table', 'PastureItemRenderer is missing')
   assert(type(PIR._update_render) == 'function', '_update_render is missing')
   assert(rawget(PIR, '_sperf_r116') == nil, 'already probed')
   PIR._sperf_r116 = true
   local old = PIR._update_render
   PIR._update_render = function(self, ...)
      _c.r116_updates = _c.r116_updates + 1
      pcall(function()
         local feed = self._datastore and self._datastore:get_data().trough_feed_uri
         if feed ~= nil and feed == rawget(self, '_sperf_prev_feed') then
            _c.r116_same_uri = _c.r116_same_uri + 1
         end
         rawset(self, '_sperf_prev_feed', feed)
      end)
      return old(self, ...)
   end
end

local function _r117()
   local FTR = radiant.mods.require('stonehearth_ace.renderers.fish_trap.fish_trap_renderer')
   assert(type(FTR) == 'table', 'FishTrapRenderer is missing')
   assert(type(FTR._update) == 'function', '_update is missing')
   assert(type(FTR._in_hud_mode) == 'function', '_in_hud_mode is missing')
   assert(rawget(FTR, '_sperf_r117') == nil, 'already probed')
   FTR._sperf_r117 = true
   local old = FTR._update
   FTR._update = function(self, ...)
      _c.r117_updates = _c.r117_updates + 1
      local ok, hud = pcall(function() return self:_in_hud_mode() end)
      if ok and not hud then
         _c.r117_hidden = _c.r117_hidden + 1
      end
      return old(self, ...)
   end
end

function RenderCensus.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Never tail-call across get_config.
   local enabled = radiant.util.get_config('render_census', false)
   if enabled ~= true then
      return
   end

   local any = false
   for name, fn in pairs({ r115_sky = _r115, r116_trough = _r116, r117_fishtrap = _r117 }) do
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
   interval = radiant.set_realtime_interval('sperf rendercensus summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('RENDERCENSUS %s r115_light=%d r116_upd=%d r116_same=%d r117_upd=%d r117_hidden=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.r115_light_updates, _c.r116_updates, _c.r116_same_uri,
            _c.r117_updates, _c.r117_hidden)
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

return RenderCensus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9483c142
