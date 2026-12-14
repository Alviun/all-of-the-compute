--[[
   V-847 read-only census (gate v847_census, default OFF; server only; no product change). Timer callbacks cost 5.7 % of
   Ottoman's server thread (calendar 3.1, realtime 1.4, game state 1.3) and the stock timer stats cannot say which:
   every native NonPersistentTimer reports "C++ NonPersistentTimer don't store reasons for perf."
   (time_tracker_controller.lua:85-86 through get_reason).

   Seam: TimeTracker.set_timer on the live class (read off the game state tracker, as V-702 does). A non-persistent timer
   with a function callback gets that callback wrapped once at creation: the wrapper calls the original with the same
   arguments and returns its results, and adds the host-clock wall (lib.host_clock) and one fire to its reason's row.
   Persistent timers and table callbacks are counted as created but never wrapped (their callback form is saved).
   Timers created before the install (none at AOC's required-loaded boundary for the trackers' own load) are not seen.
   A callback that raises loses only that fire's wall; the raise reaches the tracker's xpcall unchanged.

   Every 60 real seconds one V847SUM row and up to 25 V847TOP rows: per reason fires, total and mean wall in us, and the
   share of the interval's real time, largest first. MP: no wrapping.
]]

local Clock = require 'lib.host_clock'
local MPGate = require 'lib.mp_gate'

local V847 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v847'))
local _installed = false
local _rows = {}          -- reason -> { fires, us, created }
local _c = { created = 0, wrapped = 0, persistent = 0, table_fn = 0, fires = 0, us = 0, untimed = 0 }
V847.counters = _c
V847.TOP = 25
V847.INTERVAL_MS = 60000

local function _row(reason)
   local r = _rows[reason]
   if not r then
      r = { fires = 0, us = 0, created = 0 }
      _rows[reason] = r
   end
   return r
end

-- The callback wrapper: original first, bookkeeping after; results and raises pass through.
local function _wrap(fn, row)
   return function(...)
      local t0 = Clock.now_us()
      local res = { fn(...) }
      local t1 = Clock.now_us()
      row.fires = row.fires + 1
      _c.fires = _c.fires + 1
      if t0 and t1 then
         row.us = row.us + (t1 - t0)
         _c.us = _c.us + (t1 - t0)
      else
         _c.untimed = _c.untimed + 1
      end
      return unpack(res)
   end
end
V847._wrap = _wrap

function V847._set_timer_wrapper(orig)
   return function(self, reason, duration, fn, repeating, persistent)
      if MPGate.latched() then return orig(self, reason, duration, fn, repeating, persistent) end
      local key = tostring(reason)
      local row = _row(key)
      row.created = row.created + 1
      _c.created = _c.created + 1
      if persistent then
         _c.persistent = _c.persistent + 1
      elseif type(fn) ~= 'function' then
         _c.table_fn = _c.table_fn + 1
      else
         _c.wrapped = _c.wrapped + 1
         fn = _wrap(fn, row)
      end
      return orig(self, reason, duration, fn, repeating, persistent)
   end
end

local _last = { us = nil, fires = {}, wall = {} }
function V847._dump()
   local now = Clock.now_us()
   local span = (now and _last.us) and (now - _last.us) or nil
   local list = {}
   for reason, r in pairs(_rows) do
      local df = r.fires - (_last.fires[reason] or 0)
      local du = r.us - (_last.wall[reason] or 0)
      if df > 0 then list[#list + 1] = { reason = reason, fires = df, us = du } end
      _last.fires[reason], _last.wall[reason] = r.fires, r.us
   end
   table.sort(list, function(a, b) return a.us > b.us end)
   local tot_f, tot_u = 0, 0
   for _, e in ipairs(list) do tot_f, tot_u = tot_f + e.fires, tot_u + e.us end
   log:always('V847SUM span_us=%s reasons=%d fires=%d wall_us=%d share=%s created=%d wrapped=%d persistent=%d table_fn=%d untimed=%d',
      tostring(span), #list, tot_f, tot_u, (span and span > 0) and string.format('%.3f%%', 100 * tot_u / span) or 'nil',
      _c.created, _c.wrapped, _c.persistent, _c.table_fn, _c.untimed)
   for i = 1, math.min(V847.TOP, #list) do
      local e = list[i]
      log:always('V847TOP #%d us=%d fires=%d mean_us=%.1f share=%s reason=%s', i, e.us, e.fires, e.us / e.fires,
         (span and span > 0) and string.format('%.3f%%', 100 * e.us / span) or 'nil', e.reason)
   end
   _last.us = now
end

function V847.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v847_census', false) ~= true then return end
   local ok, err = pcall(function()
      local gs = radiant._sv and radiant._sv.game_state_time_tracker
      assert(type(gs) == 'table', 'game state TimeTracker missing')
      local C = getmetatable(gs)
      assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'TimeTracker class not reachable')
      assert(rawget(C, '_aoc_v847') == nil, 'already installed')
      local orig = rawget(C, 'set_timer')
      assert(type(orig) == 'function', 'set_timer missing')
      local d = debug.getinfo(orig, 'S')
      assert(tostring(d.source):gsub('\\', '/'):find('radiant/controllers/time_tracker_controller', 1, true)
         and d.linedefined == 154 and d.lastlinedefined == 181, 'set_timer is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      assert(Clock.certify(), 'host clock unavailable: ' .. tostring(Clock.reason and Clock.reason()))
      rawset(C, '_aoc_v847', true)
      rawset(C, 'set_timer', V847._set_timer_wrapper(orig))
      _last.us = Clock.now_us()
      radiant.set_realtime_interval('aoc v847 census dump', V847.INTERVAL_MS, function() pcall(V847._dump) end)
   end)
   log:always('PATCH v847_census %s', ok and 'INSTALLED (timer callbacks timed per reason; V847SUM/V847TOP every 60 s)' or ('SKIPPED (fault: ' .. tostring(err) .. ')'))
end

return V847
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb5d7e63
