--[[
   V-1094 An equipped consumable makes its recheck function only when it can be used (gate v1094_fix, default on;
   kill switch mods.aoc.v1094_fix=false; server; ACE only; MPGate latched: ACE's body).

   ACE's UseConsumableOnCondition:_consider_using (data/buffs/scripts/use_consumable_on_condition.lua:97-104) runs on
   every change of the watched resource (for example health) and on every buff added or removed on the wearer. It
   makes a new closure first and then calls it once; only a true answer sends the closure on with the event
   'stonehearth_ace:equipped_consumable:usable'. The replica evaluates the condition once in the same way and makes the
   same closure only for a true answer, so a negative check allocates nothing; every positive check still sends a new
   function that reads the condition when it is called. Pinned by span and body hash; another body keeps ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1094'))
local _installed = false
local _c = { calls = 0, negative = 0, positive = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local PATH = 'stonehearth_ace.data.buffs.scripts.use_consumable_on_condition'
V.PIN = { 'UC', '_consider_using', { 'stonehearth_ace/data/buffs/scripts/use_consumable_on_condition.lua' }, 97, 104, '9b770979:491' }
local _ace = nil

-- ACE use_consumable_on_condition.lua:97-104 with the closure made after a true answer
local function _replica(self)
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return _ace(self)
   end
   _c.calls = _c.calls + 1
   if self:_consider_using_condition(self._use_condition) then
      _c.positive = _c.positive + 1
      local check_fn = function()
         return self:_consider_using_condition(self._use_condition)
      end
      radiant.events.trigger_async(self._entity, 'stonehearth_ace:equipped_consumable:usable', check_fn)
   else
      _c.negative = _c.negative + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1094 DELIVERED #1 an equipped consumable checked its condition without making a function it did not need') end)
      end
   end
end
V._replica = _replica

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1094_fix', true) == false then
      log:always('PATCH v1094_fix SKIPPED (kill switch mods.aoc.v1094_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local UC = radiant.mods.require(PATH)
      assert(type(UC) == 'table', 'UseConsumableOnCondition missing')
      assert(rawget(UC, '_aoc_v1094') == nil, 'already patched')
      local live = rawget(UC, '_consider_using')
      local V098 = require 'patches.v098_lazy_matmap'   -- the span and body-hash matcher (not a tail call)
      local okp, why = V098.matches(live, V.PIN)
      assert(okp, '_consider_using is not ACE\'s pinned body: ' .. tostring(why))
      _ace = live
      rawset(UC, '_aoc_v1094', true)
      rawset(UC, '_aoc_v1094_ace', live)
      rawset(UC, '_consider_using', _replica)
   end)
   if not ok then
      log:always('PATCH v1094_fix SKIPPED (%s)', (tostring(err):gsub('^.-:%d+: ', '')))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1094', _c) end)
   log:always('PATCH v1094_fix INSTALLED (an equipped consumable makes its recheck function only when it can be used; MP runs ACE\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d1d3a6a4
