--[[
   V-1053 A harvest that fits the basket exactly is taken (kill switch v1053_fix=false; server, MPGate first; Alviun
   2026-11-10: "fixa ... Om du tycker det").

   HarvestCropAdjacent:_can_carry_more (harvest_crop_adjacent.lua:172-180; ACE keeps it) refuses when
   stacks + spawn_count >= max_stacks, so a load that would fill the basket exactly is refused: a level-1 farmer with a
   basket for 10 stops at 9 and drops it there (:147-152). The code's own comment says "make sure we can fit another
   load", and the stacks component accepts exactly its maximum (stacks_component.lua:27-48).

   Fix: when stock refuses and stacks + spawn_count == max_stacks, the load is admitted, but only when the real harvest
   cannot exceed that budget. With ACE the real count comes from _get_actual_spawn_count
   (ace_harvest_crop_adjacent.lua:146-163): at most the budget, except with the legacy farmer_harvest_increase perk
   (twice the crop's stacks). So: a megacrop keeps stock's answer; with the legacy perk twice the crop's stacks must
   fit the budget; the budget must still be the upper bound for this crop and this job (_get_num_to_increment again).
   Without a crop (the drop check after the loop, :148-149) only the perk decides. Without ACE the harvest adds exactly
   the budget (:83). Every other case, and a carried item without stacks, is stock's answer. Farmers carry one more
   load per basket on purpose.
]]

local MPGate = require 'lib.mp_gate'

local V1053 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1053'))
local _installed = false
local _c = { refused = 0, admitted = 0, megacrop = 0, perk = 0, bound = 0, mp = 0, faults = 0, delivered = 0 }
V1053.counters = _c
V1053._cell_active = false
V1053.LEGACY_PERK = 'farmer_harvest_increase'   -- ace_harvest_crop_adjacent.lua:152, harvest_crop_adjacent.lua:165

local CLASS = 'stonehearth.ai.actions.harvest_crop_adjacent'
local PIN = { 'ai/actions/harvest_crop_adjacent', 172, 180 }

-- stock refused: true when the next load fills the basket exactly and cannot overfill it
function V1053._exact_fit(self, entity, carrying)
   local budget = self._spawn_count
   if type(budget) ~= 'number' then return false end
   local sc = carrying:get_component('stonehearth:stacks')
   if not sc then return false end
   if sc:get_stacks() + budget ~= sc:get_max_stacks() then return false end
   if type(self._get_actual_spawn_count) ~= 'function' then
      return true   -- stock body: increment_carrying(entity, self._spawn_count)
   end
   local crop = self._crop
   local cc = crop and crop:is_valid() and crop:get_component('stonehearth:crop') or nil
   if crop and not cc then return false end
   if cc and cc:is_megacrop() then
      _c.megacrop = _c.megacrop + 1
      return false
   end
   local job = entity:get_component('stonehearth:job')
   if job and job:curr_job_has_perk(V1053.LEGACY_PERK) then
      if not cc or cc:get_stacks_per_harvest() * 2 > budget then
         _c.perk = _c.perk + 1
         return false
      end
   elseif cc and self:_get_num_to_increment(entity) > budget then
      _c.bound = _c.bound + 1
      return false
   end
   return true
end

function V1053._wrap(orig)
   return function(self, entity, carrying, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, entity, carrying, ...)
      end
      local r = orig(self, entity, carrying, ...)
      if r then return r end
      _c.refused = _c.refused + 1
      local ok, fit = pcall(V1053._exact_fit, self, entity, carrying)
      if not ok then
         _c.faults = _c.faults + 1
         return r
      end
      if not fit then return r end
      _c.admitted = _c.admitted + 1
      if not V1053._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1053 DELIVERED #1 a farmer took the load that fills the basket exactly (stock stops one short)') end)
      end
      return true
   end
end

function V1053._install(C)
   assert(type(C) == 'table', 'HarvestCropAdjacent missing')
   assert(rawget(C, '_aoc_v1053') == nil, 'already patched')
   local orig = rawget(C, '_can_carry_more')
   assert(type(orig) == 'function', '_can_carry_more missing')
   local d = debug.getinfo(orig, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(PIN[1], 1, true) and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3],
      '_can_carry_more is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(C._get_num_to_increment) == 'function', '_get_num_to_increment missing')
   C._aoc_v1053 = true
   C._can_carry_more = V1053._wrap(orig)
end

function V1053.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1053_fix', true) == false then
      log:always('PATCH v1053_fix SKIPPED (kill switch mods.aoc.v1053_fix=false)')
      return
   end
   local ok, err = pcall(function() V1053._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1053', _c) end) end
   log:always('PATCH v1053_fix %s', ok and 'INSTALLED (a harvest that fills the basket exactly is taken; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1053
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cfaca679
