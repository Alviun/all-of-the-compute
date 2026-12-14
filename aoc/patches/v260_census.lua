--[[
   V-260 census (gate mods.aoc.v260_census, default OFF; harness only,
   read-only). ACE's PersistenceService arms an unjittered '07:30am' alarm
   that synchronously collects tier-3 town data and writes it
   (persistence_service.lua:12-20,133-147). The finding wants the wall time of
   that collection+write and the calendar time it fires at; this wrapper
   measures exactly that around the unchanged stock body and logs one row per
   call. Nothing else changes.
]]

local V260 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v260census'))
local _installed = false
local _c = { calls = 0, wall_us_total = 0, wall_us_max = 0, err = 0 }
V260.counters = _c

local function _now_us()
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then return host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

local function _clock()
   local h, m, d = -1, -1, -1
   pcall(function()
      local t = stonehearth.calendar:get_time_and_date()
      h, m, d = t.hour, t.minute, t.day
   end)
   return h, m, d
end

function V260.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v260_census', false) ~= true then
      log:always('PATCH v260_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(function()
      local PS = radiant.mods.require('stonehearth_ace.services.server.persistence.persistence_service')
      assert(type(PS) == 'table' and type(PS.save_town_data) == 'function', 'PersistenceService.save_town_data missing')
      assert(rawget(PS, '_aoc_v260') == nil, 'already wrapped')
      local d = debug.getinfo(PS.save_town_data, 'S')
      assert(d.short_src:find('persistence_service', 1, true) and d.linedefined == 133 and d.lastlinedefined == 147,
         'save_town_data drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      local old = PS.save_town_data
      PS._aoc_v260 = true
      PS.save_town_data = function(self, ...)
         local h, m, day = _clock()
         local a = _now_us()
         local rets = { old(self, ...) }
         local us = _now_us() - a
         _c.calls = _c.calls + 1
         _c.wall_us_total = _c.wall_us_total + us
         if us > _c.wall_us_max then _c.wall_us_max = us end
         log:always('V260CENSUS save_town_data n=%d wall_us=%d game_time=%02d:%02d day=%d', _c.calls, us, h, m, day)
         return unpack(rets)
      end
   end)
   log:always('PATCH v260_census %s', ok and 'INSTALLED (wall time around the unchanged 07:30 persistence write)' or ('SKIPPED err=' .. tostring(err)))
end

return V260
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6d4b33f4
