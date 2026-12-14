--[[
   V-1054 A newly placed trap gets the level-5 trapper's arming bonus (kill switch v1054_fix=false; server, MPGate
   first; Alviun 2026-11-10: "V-1054: ja").

   BaitTrapComponent:initialize creates a trap armed with increased_trap_chance 0 (bait_trap_component.lua:9-17), and
   arm() reads the trapper_critter_enhancement perk only inside its "not armed" branch (:72-90). The normal producer,
   SetBaitTrapAdjacent, drops the new armed trap and then calls arm(worker)
   (set_bait_trap_adjacent_action.lua:60-64), so the perk is never read. A checked trap is killed, not armed again
   (check_bait_trap_adjacent_action.lua:47-48); only a placement interrupted at the bait animation (stop ->
   trigger(nil), set_bait_trap_adjacent_action.lua:67-77) reaches the branch on its retry. The "+25 % capture" the
   level-5 perk describes (stock and ACE job descriptions) therefore applies to almost no trap.

   Fix: arm() of a trap that is armed with bonus 0 reads the same perk of the same worker and stores the same 0.25
   before the stock body runs. A trap that is not armed takes stock's own branch untouched, and an existing bonus is
   never changed. Capture chance for level-5 trappers rises on purpose, and with it later random draws differ.
]]

local MPGate = require 'lib.mp_gate'

local V1054 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1054'))
local _installed = false
local _c = { arms = 0, applied = 0, no_perk = 0, stock_branch = 0, kept = 0, mp = 0, faults = 0, delivered = 0 }
V1054.counters = _c
V1054._cell_active = false
V1054.PERK = 'trapper_critter_enhancement'   -- bait_trap_component.lua:79
V1054.BONUS = 0.25                           -- bait_trap_component.lua:80

local CLASS = 'stonehearth.components.trapping.bait_trap_component'
local PIN = { 'components/trapping/bait_trap_component', 72, 90 }

-- true when the bonus was stored; stock's own branch, an existing bonus and a worker without the perk change nothing
function V1054._apply(self, trapper)
   local sv = self._sv
   if type(sv) ~= 'table' then return false end
   if sv.is_armed ~= true then
      _c.stock_branch = _c.stock_branch + 1
      return false
   end
   if sv.increased_trap_chance ~= 0 then
      _c.kept = _c.kept + 1
      return false
   end
   local job = trapper and trapper:get_component('stonehearth:job')
   if not (job and job:curr_job_has_perk(V1054.PERK)) then
      _c.no_perk = _c.no_perk + 1
      return false
   end
   sv.increased_trap_chance = V1054.BONUS
   self.__saved_variables:mark_changed()
   _c.applied = _c.applied + 1
   return true
end

function V1054._wrap(orig)
   return function(self, trapper, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, trapper, ...)
      end
      _c.arms = _c.arms + 1
      local ok, applied = pcall(V1054._apply, self, trapper)
      if not ok then
         _c.faults = _c.faults + 1
      elseif applied and not V1054._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1054 DELIVERED #1 a new trap got the level-5 trapper bonus (stock leaves it at 0)') end)
      end
      return orig(self, trapper, ...)
   end
end

function V1054._install(C)
   assert(type(C) == 'table', 'BaitTrapComponent missing')
   assert(rawget(C, '_aoc_v1054') == nil, 'already patched')
   local orig = rawget(C, 'arm')
   assert(type(orig) == 'function', 'arm missing')
   local d = debug.getinfo(orig, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(PIN[1], 1, true) and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3],
      'arm is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   C._aoc_v1054 = true
   C.arm = V1054._wrap(orig)
end

function V1054.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1054_fix', true) == false then
      log:always('PATCH v1054_fix SKIPPED (kill switch mods.aoc.v1054_fix=false)')
      return
   end
   local ok, err = pcall(function() V1054._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1054', _c) end) end
   log:always('PATCH v1054_fix %s', ok and 'INSTALLED (a newly placed trap gets the level-5 trapper bonus when it is armed; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1054
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file da601655
