-- Player installs default to quiet; benchmark mode enables counters.

local TelemetryGate = {}

local _cached = nil

function TelemetryGate.enabled()
   if _cached ~= nil then
      return _cached
   end
   -- Never tail-call get_config (fixed stack level).
   local on = radiant.util.get_config('telemetry_enabled', false)
   local bench = radiant.util.get_config('benchmark', false)
   local result = (on == true) or (bench == true)
   _cached = result
   return result
end

return TelemetryGate
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c8b6c148
