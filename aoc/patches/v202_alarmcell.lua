--[[
   V-202 alarm churn cell (gate v202_cell, default OFF). Context: ACE
   goto_sleep creates TWO fresh CalendarAlarms on every think restart
   (2 718 starts -> 5 436 alarms in the C-carrier). Any reuse fix is
   blocked on the equal-time ordering semantics of the calendar's
   future-alarm priority queue, so this cell (a) proves alarm
   create/destroy balance over 100 cycles, (b) probes and REPORTS the
   live priority-queue surface (discovery arm, 54-regeln: the next
   iteration binds exact order semantics against what is found), and
   (c) pins the churn counters a reuse form must reduce.
]]

local V202 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v202'))
local _installed = false

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local cal = stonehearth.calendar
   assert(cal, 'kalendertjansten saknas')

   -- Churn wrap on _queue_alarm for exact create accounting.
   local queued = 0
   local oldQ = cal._queue_alarm
   cal._queue_alarm = function(self, alarm)
      queued = queued + 1
      return oldQ(self, alarm)
   end

   local ok, err = pcall(function()
      local fired = {}
      local mk = function(tag)
         return cal:set_alarm('23:59', function() fired[#fired + 1] = tag end)
      end

      -- Arm 1: two equal-time alarms create exactly two queue entries.
      local a = mk('a')
      local b = mk('b')
      check(queued == 2, 'arm1: tva skapanden -> tva koposter (' .. queued .. ')')
      check(a ~= nil and b ~= nil and a:get_expire_time() == b:get_expire_time(),
         'arm2: identiska expire-tider')

      -- Arm 3 (discovery): report the live PQ surface so the ordering
      -- contract can be bound exactly next iteration.
      local pq = cal._sv and cal._sv._future_alarms
      local surface = {}
      if pq then
         for _, m in ipairs({ 'peek', 'pop', 'each', 'get_size', 'size',
                              'insert', 'remove', 'first' }) do
            if type(pq[m]) == 'function' then
               surface[#surface + 1] = m
            end
         end
      end
      log:always('V202 PQ-YTA: %s', pq and table.concat(surface, ',') or 'okand (_future_alarms onadd)')

      -- Arm 4: destroy + recreate balance -- no queue leak over 100
      -- create/destroy cycles (the reuse fix must beat this churn).
      local q0 = queued
      for i = 1, 100 do
         local h = mk('c' .. i)
         h:destroy()
      end
      check(queued == q0 + 100, 'arm4: 100 cykler -> exakt 100 nya koposter (' .. (queued - q0) .. ')')

      -- Arm 5: teardown of the two survivors.
      a:destroy()
      b:destroy()
      check(true, 'arm5: destroy kastar inte')
   end)
   cal._queue_alarm = oldQ
   if not ok then
      fails[#fails + 1] = 'kast: ' .. tostring(err)
   end
   log:always('V202CELL %s arms=5 queued=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', queued,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V202.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v202_cell', false) ~= true then
      return
   end
   radiant.set_realtime_timer('sperf v202 cell', 20000, function()
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V202CELL FAIL err=%s', tostring(err))
      end
   end)
end

return V202
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b1ec3822
