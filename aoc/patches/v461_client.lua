--[[
   V461CLIENT (client, gate v461_client, default OFF) -- G-655/C-596
   tool 2 for the V-461 CEF-collapse class: a client-Lua heartbeat that
   does NOT touch the browser page or the bridge. When the CEF renderer
   dies around bench-complete, these rows keep flowing while EXITPATH/
   V083LEDGER FINAL vanish -- separating "live client VM, dead CEF"
   from "dead client". Observer-only; no reload, no self-heal (per the
   C-596 readback: observer-only is default until process/epoch
   ownership is proven).
]]

local V461C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v461c'))
local _installed = false

function V461C.install(ctx)
   if ctx ~= 'client' or _installed then
      return
   end
   _installed = true
   if radiant.util.get_config('v461_client', false) ~= true then
      return
   end
   local ticks = 0
   -- Same client-VM interval form as v220_client's counter reporter
   -- (proven live in both fresh and loaded worlds).
   radiant.set_realtime_interval('v461 client heartbeat', 10000, function()
      ticks = ticks + 1
      if ticks % 3 == 0 then
         log:always('V461CLIENT alive tick=%d', ticks)
      end
   end)
   log:always('PATCH v461_client INSTALLED (client-VM heartbeat every 30 s; observer only)')
end

return V461C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f7b8cfe4
