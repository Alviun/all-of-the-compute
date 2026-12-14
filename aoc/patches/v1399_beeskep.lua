--[[
   V-1403 A bee skep builds its list of candidate plants once per update (server; ACE only; MPGate first;
   mods.aoc.v1403_fix, default on; Alviun 2026-11-27: build it).

   ACE's BeeSkepComponent:_update (bee_skep_component.lua:84-147, ACE 0.9.6.22b and later) counts its candidates with a
   traversal and, for every target it draws, builds a new list of all remaining keys: 128 candidates and four draws
   visit 634 keys. Fix: ACE's _update line for line with the list built once and the drawn entry removed from it.
   Setting a key to nil does not reorder a Lua table, so the list after each removal is the one ACE's next traversal
   would build: the same draws pick the same targets, with the same random numbers in the same order. The sheltered
   branch is ACE's, with its own sheltered status (_update_status_buff(nil, true)).

   2026-12-02 (removal group 1, Alviun): V-1399 (a sheltered skep's status) and V-1400 (pollination held to the quality
   cap) lived here for ACE 0.9.6.22 and reported SKIPPED since ACE 0.9.6.22b does both itself; they and the pre-22b
   path (V-1432's fusion) are gone. On a body that is not ACE 0.9.6.22b's, V-1403 reports SKIPPED and changes nothing.
   The file keeps its name so the entry script and the cells stay as they are.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1399'))
local _installed = false
local _c = { mp = 0, v1403_updates = 0 }
V.counters = _c
V._cell_active = false

local SKEP_SRC = 'components/bee_skep/bee_skep_component.lua'
V.PINS = {
   update_b = { SKEP_SRC, 84, 147, '5b016658:2987' },    -- ACE 0.9.6.22b
   status_b = { SKEP_SRC, 251, 275, '40eae883:1020' },
}

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- ACE's BeeSkepComponent:_update (:84-147) line for line, except the candidate list, built once
local rng = _radiant.math.get_default_rng()
local skep_log = require('lib.quiet_log').wrap(radiant.log.create_logger('bee_skep_component'))
function V._update_replica(self)
   -- Don't update if paused (this shouldn't even run)
   if self._sv._paused then
      skep_log:info('bee skep %s is paused and will not update!', self._entity)
      return
   end

   -- a skep that isn't placed or valid for w/e reason shouldn't update
   local location = radiant.entities.get_world_grid_location(self._entity)
   if not location or not self._entity:is_valid() then
      skep_log:error('bee skep %s is not valid!', self._entity)
      return
   end

   -- if the skep is covered/sheltered, it should automatically fail updating
   if stonehearth.terrain:is_sheltered(location + (Point3.unit_y * 3)) then
      skep_log:info('bee skep %s is sheltered and loses score!', self._entity)
      self._sv._score = math.max(0, (self._sv._score - self._score_loss))
      self:_update_status_buff(nil, true)
      self:_score_check()
      return
   end

   local pollinations = rng:get_int(1, self._max_pollinations)
   local target_entities = {}
   local potential_targets = radiant.terrain.get_entities_in_cube(self._search_cube:translated(location), function(entity)
      return self:_can_pollinate(entity)
   end)

   -- the keys once, in the order of the table's own traversal
   local keys = {}
   for id in pairs(potential_targets) do
      keys[#keys + 1] = id
   end
   self:_update_status_buff(#keys)

   while #keys > 0 and #target_entities < pollinations do
      local index = rng:get_int(1, #keys)
      table.insert(target_entities, potential_targets[keys[index]])
      table.remove(keys, index)
   end
   _c.v1403_updates = _c.v1403_updates + 1

   if next(target_entities) then
      for _, target in ipairs(target_entities) do
         self:_pollinate_target(target)
      end
      skep_log:info('bee skep %s pollinated %s targets!', self._entity, tostring(#target_entities))
      self:_score_check()
   else
      skep_log:info('bee skep %s could not find any targets!', self._entity)
      self._sv._score = math.max(0, (self._sv._score - self._score_loss))
      self:_score_check()
   end
end

function V._wrap_replica(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      return V._update_replica(self)
   end
end

-- exposed for the offline test: C is the skep class
function V._install(C)
   assert(type(C) == 'table', 'the bee skep class is missing')
   assert(rawget(C, '_aoc_v1399') == nil, 'already patched')
   local ok, why = V._pinned(C._update, V.PINS.update_b)
   assert(ok, '_update is not ACE 0.9.6.22b\'s body: ' .. tostring(why))
   ok, why = V._pinned(C._update_status_buff, V.PINS.status_b)
   assert(ok, '_update_status_buff is not ACE 0.9.6.22b\'s body: ' .. tostring(why))
   C._aoc_v1399 = true
   C._update = V._wrap_replica(C._update)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1403_fix', true) == false then
      log:always('PATCH v1403_fix SKIPPED (kill switch mods.aoc.v1403_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth_ace.components.bee_skep.bee_skep_component'))
   end)
   log:always('PATCH v1403_fix %s', ok and 'INSTALLED (a bee skep builds its list of candidate plants once per update)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v1399', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 420d27e6
