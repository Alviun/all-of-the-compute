--[[
   V-1464 A crop that is gone, has lost its crop component or is no longer the field's crop at that spot when the
   farmer's fiddle animation ends is not harvested: the round ends with false (gate v1464_fix, default on; kill switch
   mods.aoc.v1464_fix=false; server; MPGate first).

   ACE's AceHarvestCropAdjacent:_harvest_one_time (monkey_patches/ace_harvest_crop_adjacent.lua:45-129) plays the fiddle
   effect, which yields, and then reads the crop's uri, its crop component and the spawn count without asking whether
   the crop is still there. A crop removed or replaced during the animation threw "attempt to index a nil value" in
   the spawn count (diagnostics 2026-11-28, 3 times, 2 players; AOC's V-1080 copy of the count, the same in ACE's body),
   and with another plant on the same tile the field harvested the new one with the old one's count (Codex G-1385,
   48 pairs). This copy asks, right after the animation and before the first uri, amount or random draw: is the crop
   valid, does it have its crop component, and is it still the field's crop at the location; if not, the round
   returns false like a farmer who cannot carry more: no field change, no harvest event, no random draw, and the game's
   run loop ends and stop() releases the location. Everything else is ACE's body line for line. Pinned to ACE's body
   (span and body hash); the game's own body without ACE is not wrapped.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1464'))
local _installed = false
local _c = { calls = 0, mp = 0, lost_gone = 0, lost_component = 0, lost_replaced = 0, delivered = 0, cell_lost = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'ace_harvest_crop_adjacent.lua', 45, 129, 'c41900ae:1684' }   -- ACE 0.9.6.21b, 0.9.6.22 and 0.9.6.22b
-- ACE 0.9.6.23b returns false for a crop gone or without its component itself; this copy does the same and also for a crop
-- replaced on its tile, so the copy stands over that body too
V.PIN_23B = { 'ace_harvest_crop_adjacent.lua', 45, 137, '703354c0:1796' }

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   local q = V.PIN_23B
   if src:sub(-#q[1]) == q[1] and d.linedefined == q[2] and d.lastlinedefined == q[3] and h == q[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- why the crop can no longer be harvested in this round, or nil
function V._lost(self)
   local crop = self._crop
   if not crop or not crop:is_valid() then return 'gone' end
   if not crop:get_component('stonehearth:crop') then return 'component' end
   local field, loc = self._farmer_field, self._location
   if field and loc then
      local ok, at = pcall(field.crop_at, field, loc)
      if not ok or not at or not at:is_valid() or at:get_id() ~= crop:get_id() then return 'replaced' end
   end
   return nil
end

local function _count_lost(why)
   if V._cell_active then
      _c.cell_lost = _c.cell_lost + 1
      return
   end
   _c['lost_' .. why] = _c['lost_' .. why] + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1464 DELIVERED #1 a crop %s during the fiddle animation was not harvested (the round ended)',
         why == 'gone' and 'removed' or (why == 'component' and 'without its crop component' or 'replaced on its tile')) end)
   end
end

-- ACE's body (ace_harvest_crop_adjacent.lua:45-80; the rest of it is comments) with the check after the animation
local function harvest_one_time(self, ai, entity)
   assert(self._crop and self._crop:is_valid())

   local carrying = radiant.entities.get_carrying(entity)

   -- make sure we can pick up more of the crop
   if carrying then
      if not self:_can_carry_more(entity, carrying) then
         return false
      end
   end

   -- all good!  harvest once
   radiant.entities.turn_to_face(entity, self._crop)
   ai:execute('stonehearth:run_effect', { effect = 'fiddle' })

   -- V-1464: the animation yielded; the crop may have gone or been replaced meanwhile
   local why = V._lost(self)
   if why then
      _count_lost(why)
      return false
   end

   local crop_uri = self._crop:get_uri()
   local crop_comp = self._crop:get_component('stonehearth:crop')
   local is_megacrop = crop_comp and crop_comp:is_megacrop()

   local harvest_count = self:_get_actual_spawn_count(entity)
   local result = self._farmer_field:try_harvest_crop(entity, self._location.x - self._origin.x + 1, self._location.z - self._origin.z + 1, harvest_count)

   if result then
      if is_megacrop then
         local megacrop_data = radiant.entities.get_entity_data(self._crop, 'stonehearth_ace:megacrop') or {}
         if megacrop_data.effect then
            ai:execute('stonehearth:run_effect', { effect = megacrop_data.effect })
         end
      end

      --Fire the event that describes the harvest
      radiant.events.trigger(entity, 'stonehearth:harvest_crop', {crop_uri = crop_uri})
      return true
   end
end
V._replica = harvest_one_time

function V._wrap(old)
   return function(self, ai, entity)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ai, entity)
      end
      _c.calls = _c.calls + 1
      return harvest_one_time(self, ai, entity)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'HarvestCropAdjacent missing')
   assert(rawget(C, '_aoc_v1464_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._harvest_one_time)
   assert(ok, '_harvest_one_time is not ACE\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1464_installed', true)
   C._harvest_one_time = V._wrap(C._harvest_one_time)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1464_fix', true) == false then
      log:always('PATCH v1464_fix SKIPPED (kill switch mods.aoc.v1464_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.actions.harvest_crop_adjacent'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1464', _c) end) end
   log:always('PATCH v1464_fix %s', ok and 'INSTALLED (a crop gone or replaced during the fiddle animation is not harvested)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file add784f2
