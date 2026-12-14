--[[
   V-1531 ACE's ore and appeal heatmaps treat a town reference they cannot read as no town (gate v1531_fix, default on;
   kill switch mods.aoc.v1531_fix=false; client, with ACE).

   The heatmaps keep the town from the server's get_town_entity_command (ore_heatmap.lua:68-73, appeal_heatmap.lua:56-62)
   and read its bonuses for every value they show: OreHeatmap:fn_get_location_heat_value (:89-112, the call at :91) and
   AppealHeatmap:fn_get_entity_heat_value (:77-103, at :90) call self._town:get_data(). The answer is sometimes a
   reference the client has not resolved, which has no get_data, and each value then fails
   (diagnostics 10d51627 and 680a287e: 4 + 2 errors at 2 + 2 installs to 0.99.1).

   Fix: a wrapper on both functions: while a call runs, a town that has no get_data is read as no town, which the
   bodies already handle (no ore detection or vitality bonus for that value); the field is put back after the call,
   also on an error. A readable town runs ACE's bodies unchanged. Client-local, so no MP gate.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1531'))
local _installed = false
local _c = { calls = 0, unreadable = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PINS = {
   ore = { 'OreHeatmap', 'fn_get_location_heat_value', { 'stonehearth_ace/services/client/heatmap/data/ore_heatmap.lua' }, 89, 112, '2f7560d8:1124' },
   appeal = { 'AppealHeatmap', 'fn_get_entity_heat_value', { 'stonehearth_ace/services/client/heatmap/data/appeal_heatmap.lua' }, 77, 103, 'dbf6d4b9:1319' },
}

local function readable(town)
   local ok, fn = pcall(function() return town.get_data end)
   return ok and type(fn) == 'function'
end
V._readable = readable

function V._make(old)
   return function(self, ...)
      _c.calls = _c.calls + 1
      local town = rawget(self, '_town')
      if town == nil or readable(town) then
         return old(self, ...)
      end
      _c.unreadable = _c.unreadable + 1
      if not V._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V1531 DELIVERED #1 a heatmap read a town reference it could not read as no town')
      end
      rawset(self, '_town', nil)
      local r = { pcall(old, self, ...) }
      if rawget(self, '_town') == nil then rawset(self, '_town', town) end
      if not r[1] then
         _c.faults = _c.faults + 1
         error(r[2], 0)
      end
      return unpack(r, 2, table.maxn(r))
   end
end

function V._install(classes, matches)
   for key, pin in pairs(V.PINS) do
      local C = classes[key]
      if type(C) ~= 'table' then error(pin[1] .. ' missing', 0) end
      if rawget(C, '_aoc_v1531') ~= nil then error('already patched', 0) end
      local ok, got = matches(rawget(C, pin[2]), pin)
      if not ok then error(pin[1] .. '.' .. pin[2] .. ' is not ACE\'s pinned body: ' .. tostring(got), 0) end
   end
   for key, pin in pairs(V.PINS) do
      local C = classes[key]
      rawset(C, '_aoc_v1531', true)
      rawset(C, pin[2], V._make(rawget(C, pin[2])))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1531_fix', true) == false then
      log:always('PATCH v1531_fix SKIPPED (kill switch mods.aoc.v1531_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install({
         ore = radiant.mods.require('stonehearth_ace.services.client.heatmap.data.ore_heatmap'),
         appeal = radiant.mods.require('stonehearth_ace.services.client.heatmap.data.appeal_heatmap'),
      }, require('patches.v098_lazy_matmap').matches)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1531', _c) end) end
   log:always('PATCH v1531_fix %s', ok and 'INSTALLED (the ore and appeal heatmaps read an unreadable town reference as no town)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e38f910
