--[[
   V-854 read-only census (gate v854_census, default OFF; server only; no product change). TaskAction._start_stop_thinking
   (stock task_action.lua:54-122; live owner chain V-160/V-172) and the execution frame calls under it are about 1-1.3 %
   of Ottoman's server thread on 0.93. The question: how much of that is churn, a task action that starts thinking and
   stops again soon after without running.

   Seam: an outermost pass-through on the live TaskAction._start_stop_thinking (installed after V-160 and V-172). Each
   call reads _thinking before and after the original: a start (false -> true), a stop (true -> false) or a no-op, with
   the host-clock wall (lib.host_clock) of each kind. A stop is bucketed by the real time since that action's start
   (< 100 ms, < 1 s, < 5 s, < 30 s, more), and the task names with the most starts are counted (bounded). A raise in
   the original passes through unchanged and loses only that call's bookkeeping.

   Every 60 real seconds one V854SUM row and up to TOP V854TOP rows. MP: no wrapping.
]]

local Clock = require 'lib.host_clock'
local MPGate = require 'lib.mp_gate'

local V854 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v854'))
local _installed = false
local _c = { calls = 0, starts = 0, stops = 0, noops = 0, us_start = 0, us_stop = 0, us_noop = 0, untimed = 0,
             s100ms = 0, s1s = 0, s5s = 0, s30s = 0, smore = 0, names_capped = 0 }
V854.counters = _c
V854.TOP = 12
V854.NAMES_MAX = 400
V854.INTERVAL_MS = 60000
local _names, _nnames = {}, 0      -- task name -> { starts, short } (short = stops within 1 s)
local _t0 = setmetatable({}, { __mode = 'k' })   -- action -> real ms of its last start

local function _name(self)
   local ok, n = pcall(function() return self._task:get_name() end)
   return ok and tostring(n) or '?'
end

local function _bucket(dt)
   if dt < 100 then _c.s100ms = _c.s100ms + 1
   elseif dt < 1000 then _c.s1s = _c.s1s + 1
   elseif dt < 5000 then _c.s5s = _c.s5s + 1
   elseif dt < 30000 then _c.s30s = _c.s30s + 1
   else _c.smore = _c.smore + 1 end
end

function V854._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      local before = rawget(self, '_thinking') == true
      local t0 = Clock.now_us()
      local res = { orig(self, ...) }
      local t1 = Clock.now_us()
      pcall(function()
         local after = rawget(self, '_thinking') == true
         local us = (t0 and t1) and (t1 - t0) or nil
         if not us then _c.untimed = _c.untimed + 1; us = 0 end
         _c.calls = _c.calls + 1
         if after and not before then
            _c.starts, _c.us_start = _c.starts + 1, _c.us_start + us
            _t0[self] = t1 and t1 / 1000 or nil
            local n = _name(self)
            local e = _names[n]
            if not e and _nnames < V854.NAMES_MAX then e = { starts = 0, short = 0 }; _names[n] = e; _nnames = _nnames + 1 end
            if e then e.starts = e.starts + 1 else _c.names_capped = _c.names_capped + 1 end
         elseif before and not after then
            _c.stops, _c.us_stop = _c.stops + 1, _c.us_stop + us
            local s = _t0[self]
            if s and t1 then
               local dt = t1 / 1000 - s
               _bucket(dt)
               if dt < 1000 then
                  local e = _names[_name(self)]
                  if e then e.short = e.short + 1 end
               end
            end
            _t0[self] = nil
         else
            _c.noops, _c.us_noop = _c.noops + 1, _c.us_noop + us
         end
      end)
      return unpack(res)
   end
end

local _last = { us = nil }
function V854._dump()
   local now = Clock.now_us()
   local span = (now and _last.us) and (now - _last.us) or nil
   _last.us = now
   local us = _c.us_start + _c.us_stop + _c.us_noop
   log:always('V854SUM span_us=%s calls=%d starts=%d stops=%d noops=%d wall_us=%d start_us=%d stop_us=%d noop_us=%d stop_after[<100ms=%d <1s=%d <5s=%d <30s=%d more=%d] names=%d capped=%d untimed=%d',
      tostring(span), _c.calls, _c.starts, _c.stops, _c.noops, us, _c.us_start, _c.us_stop, _c.us_noop,
      _c.s100ms, _c.s1s, _c.s5s, _c.s30s, _c.smore, _nnames, _c.names_capped, _c.untimed)
   local list = {}
   for n, e in pairs(_names) do list[#list + 1] = { n = n, starts = e.starts, short = e.short } end
   table.sort(list, function(a, b) return a.starts > b.starts end)
   for i = 1, math.min(V854.TOP, #list) do
      local e = list[i]
      log:always('V854TOP #%d starts=%d stopped_within_1s=%d task=%s', i, e.starts, e.short, e.n)
   end
end

function V854.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v854_census', false) ~= true then return end
   local ok, err = pcall(function()
      local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
      assert(type(TA) == 'table', 'TaskAction missing')
      assert(rawget(TA, '_aoc_v854') == nil, 'already installed')
      local orig = rawget(TA, '_start_stop_thinking')
      assert(type(orig) == 'function', '_start_stop_thinking missing')
      assert(Clock.certify(), 'host clock unavailable: ' .. tostring(Clock.reason and Clock.reason()))
      rawset(TA, '_aoc_v854', true)
      rawset(TA, '_start_stop_thinking', V854._wrap(orig))
      _last.us = Clock.now_us()
      radiant.set_realtime_interval('aoc v854 census dump', V854.INTERVAL_MS, function() pcall(V854._dump) end)
   end)
   log:always('PATCH v854_census %s', ok and 'INSTALLED (task action think starts/stops and their churn; V854SUM/V854TOP every 60 s)' or ('SKIPPED (fault: ' .. tostring(err) .. ')'))
end

return V854
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c35459e
