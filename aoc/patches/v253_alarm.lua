
local V253 = {}

local _installed = false
local _c = { resets = 0, marks = 0, unchanged_skips = 0, direct = 0 }
V253.counters = _c

-- V-1030 (gate v1030_fix, default on; kill switch mods.aoc.v1030_fix=false; inside this replica): a fixed "HH:MM"
-- alarm time was parsed again at every reset (once per game day for a surviving alarm). The parsed hour and minute of
-- a plain string are kept on the alarm; at the next reset with the same string, while the calendar's parse_time and
-- get_seconds_since_midnight are the pinned stock bodies and the numbers are inside the live range, the seconds are
-- computed directly. Anything else (a fuzzy "+" time, a malformed or out-of-range string, a replaced method) calls
-- parse_time as before, so every error and every random draw is the original's.
V253.PIN_PARSE = { 'stonehearth/services/server/calendar/calendar_service.lua', 332, 355, 'db424617:1222' }
V253.PIN_SECONDS = { 'stonehearth/services/server/calendar/calendar_service.lua', 357, 369, 'c8d02c86:313' }
local _parse, _seconds = nil, nil   -- the pinned calendar functions; nil: every reset parses
local _direct_delivered = false
V253._cell_active = false
function V253._pin_time(parse, seconds)
   _parse, _seconds = parse, seconds
end
function V253._time(alarm, str)
   local cal = stonehearth.calendar
   if not _parse then
      return cal:parse_time(str)
   end
   local c = rawget(alarm, '_aoc_v1030')
   if c and c[1] == str and rawequal(cal.parse_time, _parse) and rawequal(cal.get_seconds_since_midnight, _seconds) then
      local K = cal:get_constants()
      if c[2] < K.hours_per_day and c[3] < K.minutes_per_hour then
         _c.direct = _c.direct + 1
         if not _direct_delivered and not V253._cell_active then
            _direct_delivered = true
            pcall(function()
               require('lib.quiet_log').wrap(radiant.log.create_logger('v253')):always('V1030 DELIVERED #1 an alarm reset used its parsed time instead of parsing the same string again')
            end)
         end
         return cal:get_seconds_since_midnight(c[2], c[3])
      end
   end
   local v = cal:parse_time(str)
   local h, m = str:match('^(%d%d?):(%d%d)$')
   if h then
      rawset(alarm, '_aoc_v1030', { str, tonumber(h), tonumber(m) })
   end
   return v
end

local function _get_class()
   local CA = radiant.mods.require('stonehearth.services.server.calendar.calendar_alarm')
   assert(type(CA) == 'table', 'CalendarAlarm saknas')
   return CA
end

local function _install(CA)
   local d = debug.getinfo(CA.reset, 'S')
   assert(d.short_src:find('calendar_alarm', 1, true)
      and d.linedefined == 44 and d.lastlinedefined == 56,
      'reset moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   V253._stock_reset = CA.reset

   CA.reset = function(self)
      if self._sv.is_dead then
         return
      end
      _c.resets = _c.resets + 1
      local expire_time = self._sv.time
      if type(expire_time) == 'string' then
         expire_time = V253._time(self, expire_time)
      end
      if not (expire_time >= 0) then
         assert(false, string.format('invalid time "%s"', tostring(self._sv.time)))
      end

      local changed = self._sv.expire_time ~= expire_time
      self._sv.expire_time = expire_time
      if changed then
         _c.marks = _c.marks + 1
         self.__saved_variables:mark_changed()
      else
         _c.unchanged_skips = _c.unchanged_skips + 1
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v253 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V253COUNTERS %s resets=%d marks=%d unchanged_skips=%d',
         finished and 'FINAL' or 'SUMMARY', _c.resets, _c.marks, _c.unchanged_skips)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_alarm(CA, time, marks)
   return setmetatable({
      _sv = { time = time, expire_time = nil, is_dead = false },
      __saved_variables = { mark_changed = function() marks.n = marks.n + 1 end },
   }, { __index = CA })
end

local function _run_cell(k)
   local CA = _get_class()
   local stock = V253._stock_reset
   if not stock then
      return
   end

   local m1 = { n = 0 }
   local a1 = _mk_alarm(CA, '6:00', m1)
   a1:reset()
   local first_expire = a1._sv.expire_time
   local first_marks = m1.n
   a1:reset()
   local m2 = { n = 0 }
   local a2 = _mk_alarm(CA, '6:00', m2)
   a2.reset = stock
   a2:reset()
   a2:reset()
   k.unchanged_skip = (first_marks == 1 and m1.n == 1
      and a1._sv.expire_time == first_expire
      and m2.n == 2 and a2._sv.expire_time == first_expire) and 1 or 0

   local m3 = { n = 0 }
   local a3 = _mk_alarm(CA, '6:00', m3)
   a3:reset()
   a3._sv.time = '7:30'
   a3:reset()
   local m4 = { n = 0 }
   local a4 = _mk_alarm(CA, '6:00', m4)
   a4.reset = stock
   a4:reset()
   a4._sv.time = '7:30'
   a4:reset()
   k.changed_marks = (m3.n == 2 and m4.n == 2
      and a3._sv.expire_time == a4._sv.expire_time) and 1 or 0

   local m5 = { n = 0 }
   local a5 = _mk_alarm(CA, 4711, m5)
   a5:reset()
   local numeric_ok = a5._sv.expire_time == 4711 and m5.n == 1
   local m6 = { n = 0 }
   local a6 = _mk_alarm(CA, '6:00', m6)
   a6._sv.is_dead = true
   a6:reset()
   k.raw_and_dead = (numeric_ok and m6.n == 0 and a6._sv.expire_time == nil) and 1 or 0

   local base = stonehearth.calendar:parse_time('6:00')
   local span = stonehearth.calendar:parse_time('8:00') - base
   local m7 = { n = 0 }
   local a7 = _mk_alarm(CA, '6:00+2h', m7)
   a7:reset()
   local v1 = a7._sv.expire_time
   a7:reset()
   local v2 = a7._sv.expire_time
   local in_range = v1 >= base and v1 <= base + span and v2 >= base and v2 <= base + span
   local marks_ok = (v1 == v2 and m7.n == 1) or (v1 ~= v2 and m7.n == 2)
   k.jitter = (in_range and marks_ok) and 1 or 0

   local md = { n = 0 }
   local ad = _mk_alarm(CA, '6:00', md)
   ad.reset = function(self)
      if self._sv.is_dead then
         return
      end
      local expire_time = self._sv.time
      if type(expire_time) == 'string' then
         expire_time = stonehearth.calendar:parse_time(expire_time)
      end
      self._sv.expire_time = expire_time
   end
   ad:reset()
   ad._sv.time = '7:30'
   ad:reset()
   k.control_seen = (md.n ~= 2) and 1 or 0
end

function V253.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v253'))

   if radiant.util.get_config('v253_fix', true) == true then
      local CA_ok, CA = pcall(_get_class)
      local ok, err
      if CA_ok then
         ok, err = pcall(_install, CA)
      else
         ok, err = false, CA
      end
      log:always('PATCH v253_fix %s%s',
         ok and 'INSTALLED (alarm reset marks only on change)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      -- V-1030 lives in the replica above: without it there is nothing to change
      if not ok then
         log:always('PATCH v1030_fix SKIPPED (v253_fix is not installed: the original parses as it is)')
      elseif radiant.util.get_config('v1030_fix', true) == false then
         log:always('PATCH v1030_fix SKIPPED (kill switch mods.aoc.v1030_fix=false)')
      else
         local okp, why = pcall(function()
            local TIG = require('patches.thought_icon_guard')
            local CS = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
            local a, wa = TIG._matches(CS.parse_time, V253.PIN_PARSE)
            assert(a, 'CalendarService.parse_time is not the pinned body: ' .. tostring(wa))
            local b, wb = TIG._matches(CS.get_seconds_since_midnight, V253.PIN_SECONDS)
            assert(b, 'CalendarService.get_seconds_since_midnight is not the pinned body: ' .. tostring(wb))
            assert(type(CS.get_constants) == 'function', 'CalendarService.get_constants missing')
            V253._pin_time(CS.parse_time, CS.get_seconds_since_midnight)
         end)
         if okp then
            log:always('PATCH v1030_fix INSTALLED (a fixed alarm time is parsed once per alarm; a fuzzy, malformed or out-of-range time and a replaced parser parse as before)')
         else
            log:always('PATCH v1030_fix SKIPPED err=%s', tostring(why))
         end
      end
   else
      log:always('PATCH v253_fix SKIPPED (kill switch)')
      log:always('PATCH v1030_fix SKIPPED (v253_fix is not installed: the original parses as it is)')
   end

   if radiant.util.get_config('v253_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v253_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v253_nonce', 'none'))
      radiant.set_realtime_timer('v253 cell start', 25000, function()
         local k = { unchanged_skip = -1, changed_marks = -1, raw_and_dead = -1,
                     jitter = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V253CELL korfel: %s', tostring(errc))
         end
         log:always('V253CELL RESULT nonce=%s schema=2 unchanged_skip=%d changed_marks=%d raw_and_dead=%d jitter=%d control_seen=%d err=%d',
            nonce, k.unchanged_skip, k.changed_marks, k.raw_and_dead, k.jitter, k.control_seen, k.err)
      end)
   end
end

return V253
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 282e06c2
