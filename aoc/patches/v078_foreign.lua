--[[
   V-078 foreign-polarity injector (gate v078_foreign, default OFF;
   G-611). Installs a foreign wrapper on TaskFeeder._feed BEFORE
   V078Registry so the exact d.source chain guard must refuse the
   whole install (loud SKIP, pure stock).
]]

local V078F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v078foreign'))
local _installed = false

function V078F.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v078_foreign', false) ~= true then
      return
   end
   local ok, err = pcall(function()
      local TF = require 'stonehearth.services.server.tasks.task_feeder'
      local old = TF._feed
      TF._feed = function(self, worker, ...)
         return old(self, worker, ...)
      end
      log:always('V078FOREIGN body installed on _feed (the SKIP arm)')
      radiant.set_realtime_timer('aoc v078 foreign assert', 20000, function()
         local okA, errA = pcall(function()
            assert(rawget(TF, '_sperf_v078') == nil and rawget(TF, '_sperf_v078_fix') == nil,
               'v078 wrappade over foreign kropp')
         end)
         if okA then
            log:always('V078FOREIGN SKIP-POLARITET PASS (kedjeguarden vagrade)')
         else
            log:always('V078FOREIGN SKIP-POLARITET FAIL err=%s', tostring(errA))
         end
      end)
   end)
   if not ok then
      log:always('V078FOREIGN SKIPPED err=' .. tostring(err))
   end
end

return V078F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4dedd1a5
