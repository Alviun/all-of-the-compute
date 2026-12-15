--[[
   V-1601 Water orders its waterfalls by distance without the game's per-call scratch tables (gate v1601_fix, default
   on; kill switch mods.aoc.v1601_fix=false; server, MPGate first).

   Every water pulse hands ChannelManager:fill_waterfalls_to_initial_capacity the waterfalls at a body's top layer
   (water_component.lua:203-208, get_wetting_layer_waterfalls channel_manager.lua:832-846), and
   _sort_channels_by_proximity (:255-273) orders them: a list of {channel, distance} pairs, a comparator, table.sort and
   a second list for the result. In a town whose water flows over waterfalls this runs about once per game millisecond,
   half the calls with no waterfall at all and half with every waterfall of the link (Vaan1310's West Reed: 0 and 15,
   cells_fix_20261215_070336; Codex G-1467).

   Fix, the same body without the pairs: an empty input returns a new empty list at once; otherwise the channels go into
   one list in the game's pairs() order, their squared distances into a table keyed by channel, and that list is
   sorted with the same comparison on the same numbers. Lua 5.1's table.sort takes the same steps for the same
   comparison results, so the order is the game's, ties included. The input is never touched. Installed only while the
   method is the game's own body (a mod that overrides it keeps the game's).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1601'))
local _installed = false
local _c = { empty = 0, sorted = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local SRC = 'stonehearth/services/server/hydrology/channel_manager.lua'
local FROM, TO = 255, 273

-- the game's _sort_channels_by_proximity (:255-273) with the channels sorted directly
local function sort_by_proximity(self, channels, location)
   if next(channels) == nil then
      _c.empty = _c.empty + 1
      return {}
   end
   local list, dist, n = {}, {}, 0
   for _, channel in pairs(channels) do
      n = n + 1
      list[n] = channel
      dist[channel] = channel.to_point:distance_to_squared(location)
   end
   table.sort(list, function(a, b)
         return dist[a] < dist[b]
      end)
   _c.sorted = _c.sorted + 1
   return list
end
V._sort = sort_by_proximity

function V._wrap(CM)
   if type(CM) ~= 'table' then error('ChannelManager missing', 0) end
   if rawget(CM, '_aoc_v1601') ~= nil then error('already patched', 0) end
   local old = rawget(CM, '_sort_channels_by_proximity')
   if type(old) ~= 'function' then error('_sort_channels_by_proximity missing', 0) end
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if not src:find(SRC, 1, true) or src:find('stonehearth_ace/', 1, true) or d.linedefined ~= FROM or d.lastlinedefined ~= TO then
      error('_sort_channels_by_proximity is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   CM._aoc_v1601 = true
   V._old = old
   CM._sort_channels_by_proximity = function(self, channels, location)
      if MPGate.latched() or type(channels) ~= 'table' then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, channels, location)
      end
      if not V._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V1601 DELIVERED #1 water ordered its waterfalls without the scratch pairs')
      end
      return sort_by_proximity(self, channels, location)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1601_fix', true) == false then
      log:always('PATCH v1601_fix SKIPPED (kill switch mods.aoc.v1601_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.services.server.hydrology.channel_manager'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1601', _c) end) end
   log:always('PATCH v1601_fix %s', ok and 'INSTALLED (water orders its waterfalls by distance without scratch pairs)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e63a409d
