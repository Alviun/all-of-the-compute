--[[
   V-1052 A farmer whose basket takes no more does not go to the next crop first (kill switch v1052_fix=false; server,
   MPGate first; Alviun 2026-11-10: "Bör ju fixas, och gå snabbare för bonden").

   The harvest loop (harvest_crop_adjacent.lua:135-143) calls _move_to_next_available_crop after every crop, whatever
   the basket holds: the next crop is searched (V-861's choice or the stock path search), reserved and walked to, and
   only then does _harvest_one_time ask _can_carry_more and end the loop (:70-75; ACE :50-55). The walk and the
   reservation are wasted, and the basket is dropped a crop further on.

   Fix: before the next crop is chosen, the same question is asked with what the farmer carries now. When nothing more
   fits, self._crop is cleared as the stock body's first statement does (:202), nothing is searched or reserved, the
   loop ends and the stock tail (:147-152) drops the basket from where he stands. Any fault, a farmer carrying nothing
   and every other case runs the body that was installed before (V-861's or stock's). The basket is dropped one crop
   earlier on purpose; a carried load that would change during that walk is no longer waited for.
   Installed after V-861 and V-1053, so the question includes V-1053's exact fit.
]]

local MPGate = require 'lib.mp_gate'

local V1052 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1052'))
local _installed = false
local _c = { asked = 0, skipped = 0, moved = 0, empty = 0, mp = 0, faults = 0, delivered = 0 }
V1052.counters = _c
V1052._cell_active = false

local CLASS = 'stonehearth.ai.actions.harvest_crop_adjacent'
local FILE = 'ai/actions/harvest_crop_adjacent'

-- true when the farmer carries something that takes no further load
function V1052._full(self, entity)
   local carrying = radiant.entities.get_carrying(entity)
   if not carrying then
      _c.empty = _c.empty + 1
      return false
   end
   if type(self._spawn_count) ~= 'number' then return false end
   return not self:_can_carry_more(entity, carrying)
end

function V1052._wrap(prev)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev(self, ai, entity, args, ...)
      end
      _c.asked = _c.asked + 1
      local ok, full = pcall(V1052._full, self, entity)
      if not ok then _c.faults = _c.faults + 1 end
      if not (ok and full) then
         _c.moved = _c.moved + 1
         return prev(self, ai, entity, args, ...)
      end
      self._crop = nil
      _c.skipped = _c.skipped + 1
      if not V1052._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1052 DELIVERED #1 a farmer with a full basket dropped it without going to the next crop first') end)
      end
   end
end

local function _is(fn, first, last)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) ~= nil and d.linedefined == first and d.lastlinedefined == last
end

function V1052._install(C)
   assert(type(C) == 'table', 'HarvestCropAdjacent missing')
   assert(rawget(C, '_aoc_v1052') == nil, 'already patched')
   -- the loop and its tail this fix relies on
   assert(_is(rawget(C, 'run'), 126, 153), 'run is not the stock body')
   assert(type(C._can_carry_more) == 'function', '_can_carry_more missing')
   local prev = rawget(C, '_move_to_next_available_crop')
   local owner = _is(prev, 201, 235) and 'stock' or (rawget(C, '_aoc_v861') == true and type(prev) == 'function' and 'V-861') or nil
   assert(owner, '_move_to_next_available_crop is neither the stock body nor V-861')
   C._aoc_v1052 = true
   C._move_to_next_available_crop = V1052._wrap(prev)
   return owner
end

function V1052.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1052_fix', true) == false then
      log:always('PATCH v1052_fix SKIPPED (kill switch mods.aoc.v1052_fix=false)')
      return
   end
   local ok, owner = pcall(function() return V1052._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1052', _c) end) end
   log:always('PATCH v1052_fix %s', ok and ('INSTALLED (a farmer whose basket takes no more drops it without going to the next crop; next crop by ' .. tostring(owner) .. '; MP keeps stock)')
      or ('SKIPPED err=' .. tostring(owner)))
end

return V1052
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f1bd488b
