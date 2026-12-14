--[[
   V-717 UI clock updater gate (default ON since 0.88.0, kill switch mods.aoc.v717_clock_fix=false; Alviun JA + Codex BUILD/TEST
   pre-GO G-1086; server, SP only: MPGate.latched() -> stock). With the fix off, v717_census=true (default off) wraps the same
   callback count-only (every fire runs) so a control leg measures the stock rate.

   NonPersistentTimer stores whole seconds (server census 1290: 1/200/500 ms -> duration 0, fires every game loop), so
   stock's `ui clock updater` interval (calendar_call_handler.lua:10-12, 200 ms) runs `clock_object:set_data(
   calendar:get_time_and_date())` on every server loop (~19.7/s) instead of its requested 5/s.

   Seam: only the pinned CalendarCallHandler:get_clock_object (:8-17). For the duration of that one synchronous call,
   radiant.set_realtime_interval is swapped for a filter that gates exactly the first ("ui clock updater", 200, fn)
   creation; every other interval goes to the original unchanged, and the global is restored when the call returns
   (CAS: only while it still holds our filter). The native handle the original returns is returned unchanged, so its
   owner and cancel stay stock. The datastore, its URI, the getter and the first synchronous set_data are untouched.
   A call after the clock exists (the getter's own branch) creates nothing and is not touched.

   Gate (per wrapped callback): the first fire runs; afterwards a fire runs only when radiant.get_realtime() (seconds,
   timer.lua:22-25) has advanced >= 0.2 s since the last run, phase-locked (last += 0.2); a gap >= 0.4 s re-anchors
   (last = now: one run, no catch-up storm). A clock that is not a finite number or runs backwards, or a fault in the
   gate itself, latches this callback to stock for the rest of the session. A throwing original propagates as stock.
   No claim of CPU or frame gains: the change is fewer set_data payload writes; the clock may age up to ~250 ms.
]]

local V717 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v717'))
local MPGate = require 'lib.mp_gate'

local PERIOD = 0.2
local REASON, DELAY_MS = 'ui clock updater', 200
V717.PIN = { 'call_handlers/calendar_call_handler.lua', 8, 17, 'aa27dd2b:728' }

local _installed = false
local _c = { calls = 0, wrapped = 0, fires = 0, runs = 0, skips = 0, reanchors = 0, latched = 0, mp = 0, swap_kept = 0, other_intervals = 0 }
V717.counters = _c

function V717.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V717.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V717._matches = _matches

local function _finite(x)
   return type(x) == 'number' and x == x and x ~= math.huge and x ~= -math.huge
end

-- Count-only pass-through for the census: every fire runs, as in stock.
function V717.count(fn)
   return function(...)
      _c.fires = _c.fires + 1
      _c.runs = _c.runs + 1
      return fn(...)
   end
end

-- The gated callback: returns the original's result when it runs, nothing when it skips.
function V717.gate(fn, clock)
   clock = clock or function() return radiant.get_realtime() end
   local last, stock = nil, false
   return function(...)
      _c.fires = _c.fires + 1
      if stock then return fn(...) end
      if MPGate.latched() then _c.mp = _c.mp + 1; return fn(...) end
      local ok, run = pcall(function()
         local now = clock()
         if not _finite(now) then return 'latch' end
         if last == nil then last = now; return 'run' end
         local d = now - last
         if d < 0 then return 'latch' end
         if d < PERIOD then return 'skip' end
         if d >= 2 * PERIOD then last = now; _c.reanchors = _c.reanchors + 1 else last = last + PERIOD end
         return 'run'
      end)
      if not ok or run == 'latch' then
         stock = true
         _c.latched = _c.latched + 1
         return fn(...)
      end
      if run == 'skip' then _c.skips = _c.skips + 1; return end
      _c.runs = _c.runs + 1
      return fn(...)
   end
end

function V717.make_wrapper(orig, wrapfn)
   wrapfn = wrapfn or V717.gate
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end   -- MP first: stock, no swap
      _c.calls = _c.calls + 1
      local real = radiant.set_realtime_interval
      local captured = false
      local filter
      filter = function(reason, delay_ms, fn, ...)
         if not captured and reason == REASON and delay_ms == DELAY_MS and type(fn) == 'function' then
            captured = true
            _c.wrapped = _c.wrapped + 1
            return real(reason, delay_ms, wrapfn(fn), ...)
         end
         _c.other_intervals = _c.other_intervals + 1
         return real(reason, delay_ms, fn, ...)
      end
      radiant.set_realtime_interval = filter
      local res = { pcall(orig, self, ...) }
      if rawequal(radiant.set_realtime_interval, filter) then
         radiant.set_realtime_interval = real
      else
         _c.swap_kept = _c.swap_kept + 1   -- someone replaced it meanwhile: theirs stays
      end
      if not res[1] then error(res[2], 0) end
      return unpack(res, 2, table.maxn(res))
   end
end

function V717.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v717_clock_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local census = false
   if radiant.util.get_config('v717_clock_fix', true) == false then
      census = radiant.util.get_config('v717_census', false) == true
      log:always('PATCH v717_clock_fix SKIPPED (kill switch mods.aoc.v717_clock_fix=false)%s', census and '; census counts the stock interval' or '')
      if not census then return end
   end
   local ok, err = pcall(function()
      local H = radiant.mods.require('stonehearth.call_handlers.calendar_call_handler')
      assert(type(H) == 'table', 'CalendarCallHandler missing')
      assert(rawget(H, '_aoc_v717') == nil, 'already patched')
      local orig = rawget(H, 'get_clock_object')
      local okp, why = _matches(orig, V717.PIN)
      assert(okp, 'get_clock_object is not the pinned stock body: ' .. tostring(why))
      V717.orig = orig
      V717.wrapper = V717.make_wrapper(orig, census and V717.count or nil)
      H.get_clock_object = V717.wrapper
      H._aoc_v717 = true
   end)
   if census then
      log:always('V717 census %s', ok and 'armed (count-only wrapper, stock rate)' or ('failed err=' .. tostring(err)))
   else
      log:always('PATCH v717_clock_fix %s', ok and 'INSTALLED (ui clock updater 200 ms gated to its requested period; owner-local, sp-only; kill switch mods.aoc.v717_clock_fix=false)'
         or ('SKIPPED err=' .. tostring(err)))
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v717', _c) end)
      V717._row = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('v717 clock row', 10000, function()
         log:always('V717CLOCK calls=%d wrapped=%d fires=%d runs=%d skips=%d reanchors=%d latched=%d mp=%d other_intervals=%d swap_kept=%d',
            _c.calls, _c.wrapped, _c.fires, _c.runs, _c.skips, _c.reanchors, _c.latched, _c.mp, _c.other_intervals, _c.swap_kept)
      end) or nil
   end
end

return V717
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5b689454
