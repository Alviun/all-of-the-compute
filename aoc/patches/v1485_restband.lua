--[[
   V-1485 A combat job rests until its own rest threshold (kill switch v1485_fix, default on, Alviun 2026-11-30: "yes fixa
   det"; server; MPGate first; ACE only).

   ACE's rest_when_injured_action.lua starts the rest of a combat job below COMBAT_REST_WHEN_INJURED_PERCENTAGE (0.9,
   ACE data/constants.json), every other job below REST_WHEN_INJURED_PERCENTAGE (0.5). The rest effect
   (ace_run_rest_effect_action.lua:22-36, or V-1012's replica of it) ends as soon as health is at or above
   STOP_RESTING_PERCENTAGE (0.85, the game's constants, not changed by ACE) with no condition to cure, and it asks that
   first thing in run (:14). A soldier between 0.85 and 0.9 therefore walks to a bed, lies down, runs no rest at all and
   gets up still below 0.9, so the rest starts again (cells_fix_20261130_070920: three combat jobs at 0.87, every rest 0
   game seconds). The base game has one threshold for everybody (0.5) and no such band.

   Fix: an outermost wrapper on the live _on_status_changed. While the rest has not ended, for an entity whose own start
   threshold (the one rest_when_injured picks: COMBAT_REST_WHEN_INJURED_PERCENTAGE for a combat job, else
   REST_WHEN_INJURED_PERCENTAGE) lies above STOP_RESTING_PERCENTAGE and whose health share is at or above the stop line
   but below its start threshold, the rest goes on exactly as the body's own "not yet" branch does
   (_create_status_unchanged_timer, :32), so ACE's four-hour "status unchanged" end still applies. Every other case
   runs the body unchanged; ordinary jobs (0.5 < 0.85) never enter the band.
]]

local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1485'))
local _installed = false
local _c = { calls = 0, held = 0, mp = 0, live_off = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local CLASS = 'stonehearth.ai.actions.health.run_rest_effect_action'

-- the start threshold rest_when_injured_action.lua picks for this entity; nil when it cannot be read
function V._start(entity)
   if not (entity and entity.is_valid and entity:is_valid()) then return nil end
   local job = entity:get_component('stonehearth:job')
   local info = job and job:get_job_info()
   local H = stonehearth.constants.health
   if info and info:is_combat_job() then return H.COMBAT_REST_WHEN_INJURED_PERCENTAGE end
   return H.REST_WHEN_INJURED_PERCENTAGE
end

function V._wrap(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      -- the live switch (lib/live_switch.lua): off, ACE's rest test as shipped
      if not LiveSwitch.on('v1485_fix') then
         _c.live_off = _c.live_off + 1
         return old(self, ...)
      end
      _c.calls = _c.calls + 1
      if not self._signaled then
         local entity = self._entity
         local ok, start = pcall(V._start, entity)
         local stop = stonehearth.constants.health.STOP_RESTING_PERCENTAGE
         if ok and type(start) == 'number' and type(stop) == 'number' and start > stop then
            local pct = radiant.entities.get_health_percentage(entity)
            if type(pct) == 'number' and pct >= stop and pct < start then
               _c.held = _c.held + 1
               self:_create_status_unchanged_timer()
               if _c.delivered == 0 and not V._cell_active then
                  _c.delivered = 1
                  pcall(function() log:always('V1485 DELIVERED #1 a combat job at %.2f health went on resting toward its own threshold %.2f', pct, start) end)
               end
               return
            end
         end
      end
      return old(self, ...)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table' and type(C._on_status_changed) == 'function', 'RunRestEffect._on_status_changed missing')
   assert(type(C._create_status_unchanged_timer) == 'function', 'RunRestEffect._create_status_unchanged_timer missing (not ACE)')
   assert(rawget(C, '_aoc_v1485_installed') == nil, 'already patched')
   rawset(C, '_aoc_v1485_installed', true)
   C._on_status_changed = V._wrap(C._on_status_changed)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1485_fix', true) == false then
      log:always('PATCH v1485_fix SKIPPED (kill switch mods.aoc.v1485_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      local H = stonehearth.constants.health
      assert(type(H.COMBAT_REST_WHEN_INJURED_PERCENTAGE) == 'number' and type(H.STOP_RESTING_PERCENTAGE) == 'number', 'rest thresholds missing')
      V._install(radiant.mods.require(CLASS))
   end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1485', _c) end)
      LiveSwitch.register('v1485_fix', true)
   end
   log:always('PATCH v1485_fix %s', ok and 'INSTALLED (a combat job rests until its own rest threshold instead of getting up at the general stop line)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1711823d
