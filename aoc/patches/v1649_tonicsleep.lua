--[[
   V-1649 Energy tonics keep a hearthling awake longer (gate v1649_fix, default on; kill switch mods.aoc.v1649_fix=false;
   server; MPGate first).

   The game once kept sleepiness as an attribute and turned it into a resource (attributes_component.lua:546-551 takes the
   old attribute out of saves). The effects that change how sleepy someone is still change the attribute: the Energy
   Tonic halves it, ACE's Enhanced Energy Tonic takes it to 40 percent, ACE's Devoted (Gilded) to 90 percent, and the
   aftereffects of the strong tonics and of the Nightsight Tonic raise it. Nothing reads that attribute, so "Sleepiness is
   reduced" gives nothing.

   Fix: the factor counts on what a waking hour adds (SleepinessObserver:_on_hourly, stock :52-61, ACE around it). The
   body reads the amount from constants.sleep.HOURLY_SLEEPINESS; for the length of that one call the constant carries the
   factor, and it is put back also after a fault. "10% longer before needing to sleep" is that number: 1/0.9.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1649'))
local _installed = false
local _c = { hours = 0, less = 0, more = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.NAME = 'sleepiness'

V._deps = {
   sleep = function() return stonehearth.constants.sleep end,
}

-- the factor on one waking hour, or nil without one
function V.factor(entity)
   local attributes = entity and entity:is_valid() and entity:get_component('stonehearth:attributes')
   local list = attributes and attributes._modifiers and attributes._modifiers[V.NAME]
   if not list or #list == 0 then return nil end
   local factor = 1
   for _, modifier in ipairs(list) do
      local m = modifier:get_multiply_by()
      if m and m >= 0 then factor = factor * m end
   end
   if factor == 1 then return nil end
   return factor
end

function V._install(C)
   assert(type(C) == 'table', 'SleepinessObserver missing')
   assert(rawget(C, '_aoc_v1649') == nil, 'already patched')
   local orig = C._on_hourly
   assert(type(orig) == 'function', '_on_hourly missing')
   assert(type(V._deps.sleep().HOURLY_SLEEPINESS) == 'number', 'HOURLY_SLEEPINESS missing')
   rawset(C, '_aoc_v1649', true)
   C._on_hourly = function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      local ok, factor = pcall(V.factor, self._sv and self._sv.entity)
      if not ok then
         _c.faults = _c.faults + 1
         return orig(self, ...)
      end
      if not factor then return orig(self, ...) end
      local sleep = V._deps.sleep()
      local hour = sleep.HOURLY_SLEEPINESS
      sleep.HOURLY_SLEEPINESS = hour * factor
      -- V301-EXEMPT: raised again unchanged below, after the constant is put back.
      local done, err = pcall(orig, self, ...)
      sleep.HOURLY_SLEEPINESS = hour
      if not done then error(err, 0) end
      _c.hours = _c.hours + 1
      if factor < 1 then _c.less = _c.less + 1 else _c.more = _c.more + 1 end
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1649 DELIVERED #1 a waking hour of %s counts x%.2f (was 1)', tostring(self._sv.entity), factor) end)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1649_fix', true) == false then
      log:always('PATCH v1649_fix SKIPPED (kill switch mods.aoc.v1649_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.observers.sleepiness_observer'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1649', _c) end) end
   log:always('PATCH v1649_fix %s', ok and 'INSTALLED (effects on sleepiness count on every waking hour)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ce439c2a
