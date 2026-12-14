--[[
   Tests whether a transient datastore enters the save graph and whether the
   client can trace it. The store remains outside saved variables.

   The save check requires both the probe marker and a known saved control
   marker. The client check obtains the store through a call handler and waits
   for its first trace payload.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v066probe'))

local V066Probe = {}

local _installed = false
local _store = nil   -- Module-local ownership is the condition under test.

V066Probe.MARKER = 'SPERF_V066_TRANSIENT_MARKER_7f3a9c'

function V066Probe.get_store()
   return _store
end

function V066Probe.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- get_config depends on a fixed stack level and must not be tail-called.
   local enabled = radiant.util.get_config('v066_probe', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(function()
      _store = radiant.create_datastore()
      _store:set_data({
         sperf_v066_marker = V066Probe.MARKER,
         created_at = tostring(radiant.get_realtime()),
      })
   end)
   log:always('PATCH v066_probe %s%s', ok and 'INSTALLED (transient store created with data marker)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V066Probe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f21227e7
