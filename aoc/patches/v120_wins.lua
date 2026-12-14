--[[
   Server lifecycle fixes for threat traces and ACE observers.

   Replacement trackers own every handle they create. Destroy paths are
   idempotent, and ACE-owned methods are version-locked.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v120'))

local V120 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- =========================================================================
-- Fix the menace listener handle assignment in the vanilla observer replica.
-- =========================================================================
local function _k3_menace_listener_fix()
   local Obs = radiant.mods.require('stonehearth.ai.observers.avoid_threatening_entities_observer')
   assert(type(Obs._observe_threat) == 'function', '_observe_threat missing')
   assert(type(Obs._unobserve_threat) == 'function', '_unobserve_threat missing')
   assert(type(Obs._on_threat_location_changed) == 'function', '_on_threat_location_changed missing')
   assert(type(Obs._on_threat_menace_changed) == 'function', '_on_threat_menace_changed missing')
   assert(rawget(Obs, '_sperf_old__observe_threat') == nil, 'already patched')

   -- ThreatTracker is file-local, so provide the minimal equivalent rather
   -- than delegating once and leaving the first tracker unpatched.
   local function SperfThreatTracker(threat)
      local traces = {}
      return {
         _traces = traces,   -- Keep the original field name for inspection.
         get_threat = function() return threat end,
         save_trace = function(_, name, trace) traces[name] = trace end,
         destroy = function()
            for name, trace in pairs(traces) do
               trace:destroy()
               traces[name] = nil
            end
         end,
      }
   end

   Obs._sperf_old__observe_threat = Obs._observe_threat
   Obs._observe_threat = function(self, threat)
      local threat_id = threat:get_id()

      -- Preserve avoid_threatening_entities_observer.lua:235-256 with owned traces.
      -- Store menace_trace in the final slot; stock overwrites the wrong handle.
      -- Stock :252 stored the location trace again and orphaned the listener.
      if not self._threats[threat_id] then
         local threat_tracker = SperfThreatTracker(threat)

         local location_trace = radiant.entities.trace_grid_location(threat, 'avoid threatening entities')
            :on_changed(function()
                  self:_on_threat_location_changed(threat)
               end
            )
         threat_tracker:save_trace('location', location_trace)

         local menace_trace = radiant.events.listen(threat, 'stonehearth:attribute_changed:menace', function()
               self:_on_threat_menace_changed(threat, threat_id)
            end
         )
         threat_tracker:save_trace('menace', menace_trace)

         self._threats[threat_id] = threat_tracker
      end
   end
end

-- =========================================================================
-- Create the combat grid trace only while a target exists.
-- =========================================================================
local function _k4_find_target_trace_gate()
   _assert_ace_version()
   local Obs = radiant.mods.require('stonehearth.ai.observers.find_target_observer')
   assert(type(Obs._trace_entity_location) == 'function', '_trace_entity_location missing')
   assert(type(Obs._destroy_entity_location_trace) == 'function', '_destroy_entity_location_trace missing')
   assert(type(Obs._attack_target) == 'function', '_attack_target missing')
   assert(type(Obs._on_grid_location_changed) == 'function', '_on_grid_location_changed missing')
   assert(rawget(Obs, '_sperf_old__attack_target') == nil, 'already patched')

   -- The callback exits before state mutation when no target exists (:284).
   Obs._sperf_old__trace_entity_location = Obs._trace_entity_location
   Obs._trace_entity_location = function(self)
      if not self._current_target then
         return   -- Create the trace only when a target exists.
      end
      if self._entity_location_trace then
         return
      end
      return self:_sperf_old__trace_entity_location()
   end

   -- _attack_target is the transition point for _current_target in both trees.
   Obs._sperf_old__attack_target = Obs._attack_target
   Obs._attack_target = function(self, target)
      local result = self:_sperf_old__attack_target(target)
      if self._current_target then
         self:_trace_entity_location()          -- Idempotent once installed.
      else
         self:_destroy_entity_location_trace()  -- Nil-safe.
      end
      return result
   end
end

function V120.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('v0.12.0 bundle installing (%s)', tostring(ctx))
   _fix('k3_menace_listener_fix', _k3_menace_listener_fix)
   if rawget(_G, 'stonehearth_ace') then
      _fix('k4_find_target_trace_gate', _k4_find_target_trace_gate)
   end
end

return V120
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b1d44ffe
