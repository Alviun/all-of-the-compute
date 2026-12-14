--[[
   V-1506 A new world's fish are measured in their water when the world is made (kill switch v1506_start_fix, default
   on; server, with ACE; a multiplayer session keeps the game's timing). B4NTO 2026-11-30: fish with hurt hearts under
   water in a brand new game. Not AOC's fault; fixed here on Alviun's word ("fixa felet oavsett vems fel").

   A new world creates its fish before their lake's water. Each fish's first water-signal measurement therefore finds
   no water: ACE's aquatic component marks it out of the water and gives it the suffocating buff
   (aquatic_object_component.lua:78-131). ACE corrects that at the next water-signal pass, which runs on the hydrology
   tick (water_signal_service.lua:59-64, 264-290), and the game stands paused until the banner is placed: measured in a
   new world, 11 of 11 fish carried the buff before the banner and 0 of 11 a minute after it (v143nw fishA,
   2026-11-30).

   Fix: when world generation completes and when a player has embarked, the water-signal service's own tick handler is
   called until it has made one pass (it counts ticks and works on every _update_frequency-th), a second of real time
   later so the game's own handlers of those events have run. The pass is the one the first hydrology tick would make;
   it only comes before the banner instead of after it. The pass reaches only signals beside a water the service has
   queued as changed (water_signal_service.lua:312-345): one fish of 55 stood beside a lake that was not (v143nw fishE,
   2026-11-30). So every water signal that still reports no water is then measured directly against the world, the
   measurement ACE makes when a signal is set up (water_signal.lua:63-69, 344-390); one that really stands dry stays
   dry. Unknown shapes, a missing service or an error leave the game as it is.
]]
local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1506'))
local _installed = false
local _c = { asks = 0, passes = 0, calls = 0, faults = 0, mp = 0, delivered = 0, direct = 0, found = 0 }
V.counters = _c
V.MAX_CALLS = 64   -- more than any update frequency ACE's setting allows; never loops on an unknown counter

V._deps = {
   service = function()
      local ace = rawget(_G, 'stonehearth_ace')
      return ace and ace.water_signal
   end,
   timer = function(ms, fn) return radiant.set_realtime_timer('aoc v1506 measure', ms, fn) end,
}

-- one pass of the service's own tick handler: it works when its tick counter is a multiple of its frequency
function V.measure()
   _c.asks = _c.asks + 1
   if MPGate.latched() then _c.mp = _c.mp + 1 return 'mp' end
   local svc = V._deps.service()
   if type(svc) ~= 'table' or type(svc._on_tick) ~= 'function' then return 'no service' end
   local freq = tonumber(rawget(svc, '_update_frequency'))
   local mod = tonumber(rawget(svc, '_update_tick_mod'))
   if not freq or freq < 1 or not mod or mod < 1 or type(rawget(svc, '_current_tick')) ~= 'number' then return 'unknown shape' end
   local n = 0
   repeat
      svc:_on_tick()
      n = n + 1
   until rawget(svc, '_current_tick') % freq == 0 or n >= V.MAX_CALLS
   _c.calls = _c.calls + n
   _c.passes = _c.passes + 1
   V._direct(svc)
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1506 DELIVERED #1 the water signals were measured when the world was made (%d measured directly, %d found water)', _c.direct, _c.found) end)
   end
   return 'pass'
end

-- every water signal that still reports no water measures itself against the world (ACE's own set-up measurement)
function V._direct(svc)
   local signals = rawget(svc, '_signals')
   if type(signals) ~= 'table' then return end
   for _, rec in pairs(signals) do
      local sig = type(rec) == 'table' and rec.signal or nil
      if sig ~= nil then
         local ok, want = pcall(function()
            return type(sig._on_tick_water_signal) == 'function' and sig:monitors_water() == true and sig:get_water_exists() ~= true
         end)
         if not ok then
            _c.faults = _c.faults + 1
         elseif want then
            _c.direct = _c.direct + 1
            if not pcall(sig._on_tick_water_signal, sig) then
               _c.faults = _c.faults + 1
            elseif sig:get_water_exists() == true then
               _c.found = _c.found + 1
            end
         end
      end
   end
end

function V._later()
   local ok = pcall(V._deps.timer, 1000, function()
      if not pcall(V.measure) then _c.faults = _c.faults + 1 end
   end)
   if not ok then _c.faults = _c.faults + 1 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1506_start_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1506_start_fix', true)
   if v == false then
      log:always('PATCH v1506_start_fix SKIPPED (kill switch mods.aoc.v1506_start_fix=false)')
      return
   end
   local svc = V._deps.service()
   if type(svc) ~= 'table' or type(svc._on_tick) ~= 'function' then
      log:always('PATCH v1506_start_fix SKIPPED (no ACE water-signal service)')
      return
   end
   local ok, err = pcall(function()
      radiant.events.listen(stonehearth.game_creation, 'stonehearth:world_generation_complete', function() V._later() end)
      radiant.events.listen(radiant, 'stonehearth_ace:player_embarked', function() V._later() end)
   end)
   if not ok then
      log:always('PATCH v1506_start_fix SKIPPED (%s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1506', _c) end)
   log:always('PATCH v1506_start_fix INSTALLED (a new world\'s water signals are measured when the world is made, before the banner)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 814b0de8
