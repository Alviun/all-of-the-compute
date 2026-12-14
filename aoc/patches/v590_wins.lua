--[[
   v0.59 correctness fixes.

   v155: ACE's _set_growth_timer applies the growth-period modifiers twice:
   it scales the base period (:169), takes the remainder, then scales the
   remainder AGAIN (:171) -- every modifier (town vitality bonus, custom and
   temporary multipliers, environmental modifier) is squared. The Evolve
   component applies them once, which is the intended semantics. The replica
   scales the BASE-period remainder exactly once. Existing timer deadlines
   are never migrated; only future timer computations are corrected.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v590wins'))

local V590Wins = {}

local _installed = false
local _c = {
   v155_timers_set = 0,
}

local function _v155()
   local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
   assert(type(GC) == 'table', 'GrowingComponent class is missing')
   assert(type(GC._set_growth_timer) == 'function', '_set_growth_timer is missing')
   assert(type(GC._calculate_growth_period) == 'function', '_calculate_growth_period is missing')
   assert(type(GC._get_base_growth_period) == 'function', '_get_base_growth_period is missing')
   -- Bodyguard: only replace the exact ACE body this replica mirrors.
   local info = debug.getinfo(GC._set_growth_timer)
   assert(info and info.short_src and info.short_src:find('ace_growing_component', 1, true),
      'live body is not the ACE variant (' .. tostring(info and info.short_src) .. ')')
   assert(info.linedefined == 163,
      'ACE body moved (linedefined=' .. tostring(info.linedefined) .. ', expected 163)')
   assert(rawget(GC, '_sperf_v155') == nil, 'already patched')
   GC._sperf_v155 = true

   GC._set_growth_timer = function(self)
      if self._sv._growth_timer then
         self._sv._growth_timer:destroy()
         self._sv._growth_timer = nil
      end
      if not self:is_finished() then
         -- Apply modifiers once by scaling the remaining base period. The
         -- replaced body applied the scale twice.
         local base = self:_get_base_growth_period()
         local remaining = math.max(0, base * (1 - self._sv._current_growth_recalculate_progress))
         local scaled_time_remaining = self:_calculate_growth_period(remaining)
         self._sv._growth_timer = stonehearth.calendar:set_persistent_timer(
            'GrowingComponent grow_callback', scaled_time_remaining, radiant.bind(self, '_grow'))
         _c.v155_timers_set = _c.v155_timers_set + 1
      end
   end
end

function V590Wins.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('v155_fix', true)
   if enabled ~= true then
      log:always('PATCH v155_growth_timer SKIPPED (disabled via config v155_fix)')
      return
   end
   local ok, err = pcall(_v155)
   log:always('PATCH v155_growth_timer %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v590w', _c)
   end)
end

return V590Wins
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 916c0ec8
