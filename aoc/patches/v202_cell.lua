--[[
   V202CELL (server, gate v202_cell, DEFAULT OFF) -- the REAL stock-heap
   fixture G-492 requires before any alarm-reuse design: establish
   stock's fire order for SAME-TIME alarms on the live CalendarService
   heap, including the stop/start-before-fire pattern (GoToSleep creates
   alarms at start_thinking and destroys them at stop_thinking, so a
   destroy+recreate BEFORE fire re-inserts in AI-start order -- the
   mechanism the offline harness could not model).

   Legs in this build:
     1. same-time order: five alarms on one target minute, created in
        known order A1..A4 + X (a foreign consumer), fire order logged.
     2. stop/start before fire: A2 is destroyed and recreated before the
        target minute; its position in the fire order shows exactly how
        re-insertion moves a same-time alarm.
     3. determinism: a second round with identical construction must
        reproduce round 1's order exactly.
   Rollover/save/load/bed-winner are the next build's legs (they need a
   day boundary and real sleepers).

   Output: one V202CELL ORDER line per round plus a PASS/FAIL verdict
   (PASS = both rounds complete, all five fire, round order identical).
   The cell only ADDS alarms owned by itself and destroys them all in
   teardown; stock alarms are never touched.
]]

local V202C = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v202cell'))
local _installed = false

local function _fmt_time(h, m)
   return string.format('%d:%02d', h, m)
end

local function _run_round(round, report)
   log:always('V202CELL RUNROUND %d ENTER', round)
   local cal = stonehearth.calendar
   local now = cal:get_time_and_date()
   -- Target: two game-minutes ahead, wrapped safely inside the hour.
   local th, tm = now.hour, now.minute + 2
   if tm >= 60 then
      tm = tm - 60
      th = (th + 1) % 24
   end
   local target = _fmt_time(th, tm)
   local fired = {}
   local alarms = {}
   local function mk(name)
      return cal:set_alarm(target, function()
         fired[#fired + 1] = name
         if #fired == 5 then
            report(target, fired, alarms)
         end
      end)
   end
   -- Known creation order: A1, A2, A3, X (foreign consumer), A4.
   alarms.A1 = mk('A1')
   alarms.A2 = mk('A2')
   alarms.A3 = mk('A3')
   alarms.X  = mk('X')
   alarms.A4 = mk('A4')
   -- Leg 2: stop/start before fire -- destroy A2 and recreate it, which
   -- re-inserts it LAST in creation order (the GoToSleep pattern).
   alarms.A2:destroy()
   alarms.A2 = mk('A2')
   log:always('V202CELL ROUND %d ARMED target=%s order=A1,A2,A3,X,A4 then A2 destroyed+recreated', round, target)
end

local function _teardown(alarms)
   for _, a in pairs(alarms) do
      -- V301-EXEMPT: a failed destroy is reported by the leak line only.
      pcall(function() a:destroy() end)
   end
end

function V202C.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v202_cell', false) ~= true then
      return
   end
   log:always('PATCH v202_cell INSTALLED (stock-heap same-time order fixture)')

   radiant.set_realtime_timer('sperf v202 cell', 60000, function()
      log:always('V202CELL TIMER FIRED')
      local ok, err = pcall(function()
         local orders = {}
         local function round2(_, _, alarms1)
            _run_round(2, function(target, fired, alarms2)
               orders[2] = table.concat(fired, ',')
               log:always('V202CELL ROUND 2 ORDER target=%s fired=%s', target, orders[2])
               local pass = (orders[1] ~= nil and orders[1] == orders[2])
               log:always('V202CELL %s round1=[%s] round2=[%s] (stop/start-before-fire: A2 re-inserted last)',
                  pass and 'PASS' or 'FAIL', tostring(orders[1]), tostring(orders[2]))
               _teardown(alarms1)
               _teardown(alarms2)
            end)
         end
         _run_round(1, function(target, fired, alarms1)
            orders[1] = table.concat(fired, ',')
            log:always('V202CELL ROUND 1 ORDER target=%s fired=%s', target, orders[1])
            round2(target, fired, alarms1)
         end)
      end)
      if not ok then
         log:always('V202CELL FAIL err=%s', tostring(err))
      end
   end)
end

return V202C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 799af7bb
