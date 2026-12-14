-- Counts timer creation and callback firings by timer name. This diagnostic
-- measures wakeup frequency, not callback duration, and is disabled by default.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('tickcensus'))

local TickCensus = {}

local _fires = {}      -- callback name -> fire count
local _created = {}    -- Name to number of created timers or intervals.
local _t0 = 0

local function _bump(tbl, name)
   local n = tbl[name]
   if n then
      tbl[name] = n + 1
   else
      tbl[name] = 1
   end
end

-- Exclude instrumentation timers so the census does not count itself.
local function _is_our_name(name)
   if type(name) ~= 'string' then
      return false
   end
   return name:find('sperf', 1, true) ~= nil
      or name:find('aoc', 1, true) ~= nil
end

-- Count timer creation and each callback invocation.
local function _wrap_creator(owner, fn_name, label)
   local original = owner[fn_name]
   if type(original) ~= 'function' then
      return false
   end
   owner[fn_name] = function(a, b, c, d, ...)
      -- Support both module calls and method calls by inspecting argument types.
      local is_method = type(a) == 'table' or type(a) == 'userdata'
      local name, duration, cb
      if is_method then
         name, duration, cb = b, c, d
      else
         name, duration, cb = a, b, c
      end
      if type(cb) ~= 'function' or _is_our_name(name) then
         -- Leave unknown calls and our own instrumentation untouched.
         return original(a, b, c, d, ...)
      end
      local key = label .. ':' .. tostring(name)
      _bump(_created, key)
      local counted_cb = function(...)
         _bump(_fires, key)
         return cb(...)
      end
      if is_method then
         return original(a, b, c, counted_cb, ...)
      end
      return original(a, b, counted_cb, d, ...)
   end
   return true
end

-- on_game_loop_once uses (reason, callback), unlike timer APIs.
local function _wrap_two_arg(owner, fn_name, label)
   local original = owner[fn_name]
   if type(original) ~= 'function' then
      return false
   end
   owner[fn_name] = function(a, b, c, ...)
      -- Accept both function and method call shapes.
      local is_method = type(a) == 'table' or type(a) == 'userdata'
      local name, cb
      if is_method then
         name, cb = b, c
      else
         name, cb = a, b
      end
      if type(cb) ~= 'function' or _is_our_name(name) then
         return original(a, b, c, ...)
      end
      local key = label .. ':' .. tostring(name)
      _bump(_created, key)
      local counted_cb = function(...)
         _bump(_fires, key)
         return cb(...)
      end
      if is_method then
         return original(a, b, counted_cb, ...)
      end
      return original(a, counted_cb, c, ...)
   end
   return true
end

function TickCensus.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Do not tail-call get_config; it relies on a fixed stack level.
   local enabled = radiant.util.get_config('tick_census', false)
   if enabled ~= true then
      return
   end

   local wrapped = 0
   local ok, err = pcall(function()
      if _wrap_creator(radiant, 'set_realtime_timer', 'rt_timer') then wrapped = wrapped + 1 end
      if _wrap_creator(radiant, 'set_realtime_interval', 'rt_interval') then wrapped = wrapped + 1 end
      if stonehearth and stonehearth.calendar then
         if _wrap_creator(stonehearth.calendar, 'set_timer', 'cal_timer') then wrapped = wrapped + 1 end
         if _wrap_creator(stonehearth.calendar, 'set_interval', 'cal_interval') then wrapped = wrapped + 1 end
         if _wrap_creator(stonehearth.calendar, 'set_persistent_timer', 'cal_persist') then wrapped = wrapped + 1 end
         -- Persistent intervals are a distinct calendar API.
         if _wrap_creator(stonehearth.calendar, 'set_persistent_interval', 'cal_persist_int') then wrapped = wrapped + 1 end
      end
      -- Use the dedicated two-argument wrapper.
      if radiant.on_game_loop_once then
         if _wrap_two_arg(radiant, 'on_game_loop_once', 'gameloop_once') then
            wrapped = wrapped + 1
         end
      end
   end)
   if not ok then
      log:always('TICKCENSUS SKIPPED err=%s', tostring(err))
      return
   end

   _t0 = radiant.get_realtime()

   local function _report(tag)
      local elapsed = math.max(1, radiant.get_realtime() - _t0)
      local rows = {}
      local total = 0
      for name, n in pairs(_fires) do
         rows[#rows + 1] = { name = name, n = n }
         total = total + n
      end
      table.sort(rows, function(x, y) return x.n > y.n end)
      log:always('TICKCENSUS %s elapsed_s=%d total_fires=%d fires_per_s=%.1f distinct=%d',
         tag, elapsed, total, total / elapsed, #rows)
      for i = 1, math.min(25, #rows) do
         local r = rows[i]
         log:always('TICKCENSUS   %2d. %-52s fires=%-7d per_s=%.2f created=%d',
            i, r.name, r.n, r.n / elapsed, _created[r.name] or 0)
      end
   end

   -- Snapshot at benchmark start for an exact window delta.
   local _fires0 = nil
   local _win_t0 = nil
   local function _report_window()
      local elapsed = math.max(1, radiant.get_realtime() - _win_t0)
      local rows = {}
      local total = 0
      for name, n in pairs(_fires) do
         local d = n - (_fires0[name] or 0)
         if d > 0 then
            rows[#rows + 1] = { name = name, n = d }
            total = total + d
         end
      end
      table.sort(rows, function(x, y) return x.n > y.n end)
      log:always('TICKCENSUS FINAL_WINDOW elapsed_s=%d total_fires=%d fires_per_s=%.1f distinct=%d',
         elapsed, total, total / elapsed, #rows)
      for i = 1, math.min(25, #rows) do
         local r = rows[i]
         log:always('TICKCENSUS   %2d. %-52s fires=%-7d per_s=%.2f',
            i, r.name, r.n, r.n / elapsed)
      end
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf tickcensus report', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      if not _fires0 and sp and sp.benchmark_window_t0 then
         _fires0 = {}
         for name, n in pairs(_fires) do _fires0[name] = n end
         _win_t0 = radiant.get_realtime()
      end
      local finished = sp and sp.benchmark_done == true
      if finished then
         done = true
         _report('FINAL')
         if _fires0 then
            _report_window()
         end
         if interval then
            interval:destroy()
            interval = nil
         end
      elseif ticks % 24 == 0 then
         _report('SUMMARY')
      end
   end)

   log:always('TICKCENSUS INSTALLED (%d creators wrapped)', wrapped)
end

return TickCensus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 205d3bd1
