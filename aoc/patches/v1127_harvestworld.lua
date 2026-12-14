--[[
   V-1127 A farmer that has no place in the world ends the harvest instead of raising an engine error (kill switch
   mods.aoc.v1127_fix=false; server, MPGate first). From the voluntary diagnostics, 2026-11-14 (0.96.8).

   The harvest loop (harvest_crop_adjacent.lua:135-143) calls _move_to_next_available_crop after every crop. Its
   stock body (:201-235) starts a path search from the farmer (:205-208,
   pathfinder_component.lua:115 find_path_to_entity_sync); the native search raises
   "std::exception: 'source entity is not in the world'" when the farmer has no world position at that moment. The
   error unwinds the running action, and the frame that is then stopped reports a second error
   (find_path_to_entity.lua:186 "attempt to index field '_log'"): three of each in one player's session.

   Fix: a wrapper outside whatever holds the slot (the stock body, V-861, V-1052). A farmer without a world position
   gets self._crop = nil, the stock body's own first statement (:202): the loop ends and the stock tail (:147-152)
   runs as after the last crop. Nothing is searched or reserved. Every other call goes to the body that was
   installed before.
]]

local MPGate = require 'lib.mp_gate'

local V1127 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1127'))
local _installed = false
local _c = { asked = 0, stopped = 0, mp = 0, faults = 0, delivered = 0 }
V1127.counters = _c
V1127._cell_active = false

local CLASS = 'stonehearth.ai.actions.harvest_crop_adjacent'
local FILE = 'ai/actions/harvest_crop_adjacent'

V1127._deps = {
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
}

function V1127._wrap(prev)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev(self, ai, entity, args, ...)
      end
      _c.asked = _c.asked + 1
      local ok, loc = pcall(V1127._deps.location, entity)
      if not ok then _c.faults = _c.faults + 1 end
      if not ok or loc ~= nil then
         return prev(self, ai, entity, args, ...)
      end
      self._crop = nil
      _c.stopped = _c.stopped + 1
      if not V1127._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1127 DELIVERED #1 a farmer without a place in the world ended the harvest without a path search') end)
      end
   end
end

local function _stock(fn)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) ~= nil and d.linedefined == 201 and d.lastlinedefined == 235
end

local function _aoc_owned(fn)
   if type(fn) ~= 'function' then return false end
   return tostring(debug.getinfo(fn, 'S').source):gsub('\\', '/'):find('aoc/patches/', 1, true) ~= nil
end

function V1127._install(C)
   assert(type(C) == 'table', 'HarvestCropAdjacent missing')
   assert(rawget(C, '_aoc_v1127') == nil, 'already patched')
   local prev = rawget(C, '_move_to_next_available_crop')
   local owner = _stock(prev) and 'stock' or (_aoc_owned(prev) and 'AOC') or nil
   assert(owner, '_move_to_next_available_crop is neither the stock body nor an AOC wrapper')
   C._aoc_v1127 = true
   C._move_to_next_available_crop = V1127._wrap(prev)
   return owner
end

function V1127.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1127_fix', true) == false then
      log:always('PATCH v1127_fix SKIPPED (kill switch mods.aoc.v1127_fix=false)')
      return
   end
   local ok, owner = pcall(function() return V1127._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1127', _c) end) end
   log:always('PATCH v1127_fix %s', ok and ('INSTALLED (a farmer without a place in the world ends the harvest instead of an engine error; next crop by ' .. tostring(owner) .. '; MP keeps stock)')
      or ('SKIPPED err=' .. tostring(owner)))
end

return V1127
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4c68808f
