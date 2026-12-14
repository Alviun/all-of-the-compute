--[[
   Optional stockpile feed recorder.

   It captures a sequence-numbered copy of stock root events for offline replay.
   The recorder never dispatches to gameplay components and is disabled by default.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v430'))

local V430 = {}

local _installed = false
local _c = {
   z30_recorded = 0,     -- events recorded while the window is open
   z30_windows = 0,      -- sampling windows opened
   z30_dropped = 0,      -- events outside the window
}

local _enabled = false
local _window_open = false
local _seq = 0
local _buf = {}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _flush()
   if #_buf > 0 then
      log:always('Z30FEED %s', table.concat(_buf, ' '))
      _buf = {}
   end
end

local function _record(op, sp_id, item_id, acted)
   _seq = _seq + 1
   if not _window_open then
      _c.z30_dropped = _c.z30_dropped + 1
      return
   end
   _c.z30_recorded = _c.z30_recorded + 1
   _buf[#_buf + 1] = string.format('%d:%s:%d:%d:%s', _seq, op, sp_id, item_id, acted and '1' or '0')
   if #_buf >= 40 then
      _flush()
   end
end

local function _z30_feed_recorder()
   local Stockpile = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(Stockpile) == 'table', 'StockpileComponent class is missing')
   assert(type(Stockpile._add_item) == 'function', '_add_item is missing')
   assert(type(Stockpile._remove_item) == 'function', '_remove_item is missing')
   assert(type(Stockpile._on_item_destroyed) == 'function', '_on_item_destroyed is missing')
   assert(rawget(Stockpile, '_sperf_z30') == nil, 'already patched')
   Stockpile._sperf_z30 = true

   -- Chain above the existing wrappers, which already delegate to stock.
   local old_add = Stockpile._add_item
   local old_remove = Stockpile._remove_item
   local old_destroyed = Stockpile._on_item_destroyed

   Stockpile._add_item = function(self, entity)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok_id, item_id = pcall(function() return entity:get_id() end)
      if not ok_id then
         return old_add(self, entity)
      end
      local before = self._sv._item_locations[item_id]
      local ret = old_add(self, entity)
      local after = self._sv._item_locations[item_id]
      _record('a', self._entity:get_id(), item_id, before == nil and after ~= nil)
      return ret
   end
   Stockpile._remove_item = function(self, id)
      local before = self._sv._item_locations[id]
      local ret = old_remove(self, id)
      _record('r', self._entity:get_id(), id, before ~= nil)
      return ret
   end
   Stockpile._on_item_destroyed = function(self, e, ...)
      local item_id = (type(e) == 'table' and e.entity_id) or 0
      local ret = old_destroyed(self, e, ...)
      _record('d', self._entity:get_id(), item_id, false)
      return ret
   end

   -- Capture a 10-second sample once per minute.
   radiant.set_realtime_interval('sperf z30 window', 60000, function()
      _window_open = true
      _c.z30_windows = _c.z30_windows + 1
      radiant.set_realtime_timer('sperf z30 window close', 10000, function()
         _window_open = false
         _flush()
      end)
   end)
end

function V430.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.43.0 bundle installing (%s)', tostring(ctx))
   local cfg = radiant.util.get_config('z30_feed', false)
   _enabled = cfg and true or false
   if _enabled then
      _fix('z30_feed_recorder', _z30_feed_recorder)
   else
      log:always('z30 feed recorder OFF (enable only for dedicated diagnostics)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v430', _c)
   end)
end

return V430
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e09d4419
