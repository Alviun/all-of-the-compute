--[[
   Sacrificial-run probe for the boot trio's native question: does
   radiant:query_pathfinder_info exist and answer without killing the
   process? Native dump routes have crashed the engine before (0xc0000005
   from an interval-armed probe), so this fires once, only when its own
   config flag is set, in a run that is expected to be lost.
   Never combine with a measurement run.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bootprobe'))

local BootProbe = {}

local _installed = false

-- Keep this probe disabled by default. The stock `query_pf` command obtains
-- a native Point3 from an interactive world-location selector before calling
-- the route. This timer probe does not reproduce that contract, so its result
-- cannot attest the route. Test only in an expendable run through the stock
-- interactive flow. A previous 0xC0000409 crash occurred before this probe's
-- 90-second timer fired and was therefore unrelated to the route call.
function BootProbe.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('probe_pathfinder_info', false)
   if enabled ~= true then
      return
   end
   log:always('BOOTPROBE armed: one-shot query_pathfinder_info in 90 s (sacrificial run)')

   radiant.set_realtime_timer('sperf bootprobe oneshot', 90000, function()
      log:always('BOOTPROBE firing query_pathfinder_info NOW')
      local ok, err = pcall(function()
         local result = _radiant.call('radiant:query_pathfinder_info')
         if result and result.done then
            result:done(function(response)
               local keys = {}
               if type(response) == 'table' then
                  for k in pairs(response) do
                     keys[#keys + 1] = tostring(k)
                  end
               end
               log:always('BOOTPROBE response keys: %s', table.concat(keys, ', '))
            end)
         end
      end)
      log:always('BOOTPROBE call dispatched ok=%s%s', tostring(ok),
         ok and '' or (' err=' .. tostring(err)))
   end)
end

return BootProbe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75c8ab78
