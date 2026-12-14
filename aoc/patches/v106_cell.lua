--[[
   V-106 census and paired-load stimulus on demand (route aoc:drive_v106 via
   call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness only).
   The timer-driven EARLY/LATE census in patches/v106_cap.lua fires at fixed real-time
   offsets that can land inside a long save's load; the paired load leg
   (tools/cells/v106load.ps1, v106pair.ps1) asks for the same canonical digest census once
   the world is live and gets the summary back directly.
     census   run the census now (rows V106CENSUS DRIVE per citizen), return citizens,
              journal buckets total/max, newest-N digest length total, cap counters and
              the current Lua heap (collectgarbage count, KB, no collection forced)
     time     the calendar's current day/hour/minute/second
     daybump  G-864 causal pair: move the clock to 23:58 with the stock test API
              (calendar_service.lua:637 set_time_unit_test_only) so the natural 0:00
              alarm -- the personality component's _init_day -- runs within seconds in
              BOTH legs of the pair; only the cap gate differs between them
     gc       force a full Lua collection and return the heap afterwards (KB)
]]

local CELL = {}

local function _date()
   local d = stonehearth.calendar:get_time_and_date() or {}
   return { day = d.day, month = d.month, year = d.year, hour = d.hour, minute = d.minute, second = d.second }
end

function CELL.census()
   local V106 = require 'patches.v106_cap'
   assert(type(V106.run_census) == 'function', 'v106_cap.run_census missing')
   local s = V106.run_census('DRIVE') or {}
   local c = V106.counters or {}
   local d = _date()
   return {
      ok = true, ok_n = 1,
      citizens = s.citizens or 0, buckets_total = s.buckets_total or 0, buckets_max = s.buckets_max or 0,
      newest_len_total = s.len_total or 0, failed = s.failed or 0,
      init_days = c.init_days or 0, pruned_buckets = c.pruned_buckets or 0, max_seen = c.max_seen or 0, cap_err = c.err or 0,
      lua_kb = math.floor(collectgarbage('count')),
      day = d.day, hour = d.hour, minute = d.minute,
   }
end

function CELL.time()
   local d = _date()
   d.ok = true
   d.ok_n = 1
   return d
end

function CELL.daybump()
   local before = _date()
   assert(type(stonehearth.calendar.set_time_unit_test_only) == 'function', 'set_time_unit_test_only missing')
   stonehearth.calendar:set_time_unit_test_only({ hour = 23, minute = 58, second = 0 })
   local after = _date()
   return {
      ok = true, ok_n = 1,
      before_day = before.day, before_hour = before.hour, before_minute = before.minute,
      after_day = after.day, after_hour = after.hour, after_minute = after.minute,
   }
end

function CELL.gc()
   local before = math.floor(collectgarbage('count'))
   collectgarbage('collect')
   local after = math.floor(collectgarbage('count'))
   return { ok = true, ok_n = 1, lua_kb_before = before, lua_kb = after }
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 07777c47
