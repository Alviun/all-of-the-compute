--[[
   V-1470 The physics service's loose push picks its square without a table per candidate (kill switch v1470_fix,
   default on; server; MPGate first; live switch). Codex G-1387 point 5.
   Stock PhysicsService:_bump_to_standable_location (physics_service.lua:284-335) runs when an entity must be pushed
   loose: for the 25 squares around it, a closure builds an { location, score } table per candidate, then table.sort
   orders the 25 tables by score and takes the first. The replica below is :284-335 line for line with the locations and
   scores kept in two arrays and the sort run over their indices with the same comparison on the scores. table.sort's
   comparisons depend only on the compared values, so the indices end in the same order the tables did and the first is
   the same square, ties included; the standable-point queries, distances, penalties and the move are stock's, in the
   same order. The game's debug library has no getupvalue: Point3 is _radiant.csg.Point3 as the file takes it, the
   two penalty functions are the file's own :263-282 line for line, and the debug line goes to this module's logger
   (off like stock's 'physics' logger unless raised); _physics is read as a global as stock reads it.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local qlog = require('lib.quiet_log').wrap(radiant.log.create_logger('v1470'))
local _installed = false
local _c = { calls = 0, tables_saved = 0, mp = 0, live_off = 0 }
V.counters = _c
V.PIN = { 'stonehearth/services/server/physics/physics_service.lua', 284, 335, '0d9b8569:2179' }

-- physics_service.lua:263-282, line for line (file locals of the push)
local Point3 = _radiant.csg.Point3
local function get_bump_penalty_normal(origin, candidate)
   local origin_y = origin.y
   local candidate_y = candidate.y

   if origin_y == candidate_y then
      return 0.0
   end

   if origin_y > candidate_y then
      return 0.5
   end

   -- origin_y < candidate_y
   return 1.0
end

local function get_bump_penalty_favor_up(origin, candidate)
   local new_origin = origin + Point3.unit_y
   return get_bump_penalty_normal(new_origin, candidate)
end
V._penalties = { normal = get_bump_penalty_normal, favor_up = get_bump_penalty_favor_up }
V._deps = {
   resolve = function()
      return { Point3 = Point3, get_bump_penalty_normal = get_bump_penalty_normal, get_bump_penalty_favor_up = get_bump_penalty_favor_up,
               log = require('lib.quiet_log').wrap(radiant.log.create_logger('physics')) }
   end,
}
local function _upvalues(fn, names)
   local out = V._deps.resolve()
   for _, n in ipairs(names) do assert(out[n] ~= nil, 'file local ' .. n .. ' missing') end
   return out
end
V._upvalues = _upvalues

-- physics_service.lua:284-335
function V._make(u)
   local Point3, get_bump_penalty_normal, get_bump_penalty_favor_up, log = u.Point3, u.get_bump_penalty_normal, u.get_bump_penalty_favor_up, u.log
   return function(self, entity)
      local mob = entity:add_component('mob')
      local radius = 2
      local current = mob:get_world_location()
      local current_grid_location = current:to_closest_int()
      local search_origin = current_grid_location
      local bump_penalty_fn

      if _physics:get_standable_point(entity, current_grid_location) == current_grid_location then
         -- Even though the current location is standable, someone wanted us to find a better location.
         -- Let's bump up one block to see if we can find a better position.
         -- Used when tiny objects are stuck inside platforms (roofs).
         search_origin = search_origin + Point3.unit_y
         bump_penalty_fn = get_bump_penalty_favor_up
      else
         bump_penalty_fn = get_bump_penalty_normal
      end

      local locations, scores, order = {}, {}, {}
      local n = 0
      -- could be faster with an early exit or expanding radius search, but unstick doesn't run very often
      for j = -radius, radius do
         for i = -radius, radius do
            local direction = Point3(i, 0, j)
            local candidate = _physics:get_standable_point(entity, search_origin + direction)
            -- note that this uses the non-grid-aligned location, so it will favor
            -- some directions, which is what we want
            local distance = current:distance_to(candidate)
            local distance_penalty = bump_penalty_fn(current, candidate)
            local score = distance + distance_penalty
            n = n + 1
            locations[n] = candidate
            scores[n] = score
            order[n] = n
         end
      end
      _c.tables_saved = _c.tables_saved + n

      table.sort(order, function(a, b)
            return scores[a] < scores[b]
         end)

      -- pick the candidate with the lowest score
      local selected = locations[order[1]]

      log:debug('bumping %s to %s', entity, selected)
      mob:move_to(selected)
   end
end

function V._wrap(orig, replica)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1470_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      return replica(self, ...)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'PhysicsService missing')
   assert(rawget(C, '_aoc_v1470_installed') == nil, 'already patched')
   local orig = C._bump_to_standable_location
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_bump_to_standable_location is not the pinned stock body: ' .. tostring(why))
   local replica = V._make(_upvalues(orig, { 'Point3', 'get_bump_penalty_normal', 'get_bump_penalty_favor_up', 'log' }))
   rawset(C, '_aoc_v1470_installed', true)
   C._bump_to_standable_location = V._wrap(orig, replica)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1470_fix', true) == false then
      qlog:always('PATCH v1470_fix SKIPPED (kill switch mods.aoc.v1470_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.services.server.physics.physics_service')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1470', _c) end)
      LiveSwitch.register('v1470_fix', true)
   end
   qlog:always('PATCH v1470_fix %s', ok and 'INSTALLED (a loose push sorts its 25 squares by index without a table per candidate)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ae148e7a
