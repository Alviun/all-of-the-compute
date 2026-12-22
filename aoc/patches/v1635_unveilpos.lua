--[[
   V-1635 A resource without a position no longer stops a building's completion (gate v1635_fix, default on; kill switch
   mods.aoc.v1635_fix=false; server; with and without ACE; MPGate first).

   When a building is finished, BuildingCompletionJob:_start_unveil (building_completion_job.lua:116) gathers the
   resources and golems left in the building's bounds and teleports them to the town's landing point
   (_collect_and_teleport_resources, :201-239). Its filter takes each one's grid location and lowers it by one (:214-215);
   an entity the bounds query returns without a grid location raises there (field group b88321cc, Codex G-1555), so
   _start_unveil stops before the timer that removes the scaffolding and ladders (:118) and, without a celebration,
   before _finish_unveil (building_complete). ACE does not replace the method; V-755 calls it through the class.

   Fix: a wrapper on the class's _collect_and_teleport_resources. For the one bounds query the body makes
   (radiant.terrain.get_entities_in_cube, looked up at call time), the filter it passes is asked only about entities
   that have a grid location; an entity without one is not chosen (the game's filter chooses no entity that is not a
   resource or golem, and cannot place one without a position). The query is swapped back before it runs, so nothing
   else ever sees the swap, and it is put back if the body returns or raises before reaching it. Pinned on the game's
   body; any other body keeps the game's.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1635'))

local CLASS = 'stonehearth.components.building2.building_completion_job'
V.PIN = { 'stonehearth/components/building2/building_completion_job.lua', 201, 239, '893bba33:2184' }

local _installed = false
local _c = { calls = 0, passed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

local function _guard(pred)
   return function(e, ...)
      if radiant.entities.get_world_grid_location(e) == nil then
         -- counted only where the game's filter raises (a resource or golem); the answer is the same for anything else
         if radiant.entities.get_category(e) ~= 'resources' and not string.find(e:get_uri(), 'stonehearth:monsters:golems') then return false end
         _c.passed = _c.passed + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1635 DELIVERED #1 a building\'s completion passed over a resource without a position (the game raised at building_completion_job.lua:215)') end)
         end
         return false
      end
      return pred(e, ...)
   end
end

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      local terrain = radiant.terrain
      local query = terrain.get_entities_in_cube
      local once
      once = function(cube, pred, ...)
         if terrain.get_entities_in_cube == once then terrain.get_entities_in_cube = query end
         return query(cube, type(pred) == 'function' and _guard(pred) or pred, ...)
      end
      terrain.get_entities_in_cube = once
      local r = { pcall(orig, self, ...) }
      if terrain.get_entities_in_cube == once then terrain.get_entities_in_cube = query end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
end

function V._install(C)
   assert(type(C) == 'table', 'BuildingCompletionJob missing')
   assert(rawget(C, '_aoc_v1635') == nil, 'already patched')
   local fn = rawget(C, '_collect_and_teleport_resources')
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, '_collect_and_teleport_resources is not the game\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1635', true)
   rawset(C, '_collect_and_teleport_resources', V._wrap(fn))
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1635_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1635_fix', true) == false then
      log:always('PATCH v1635_fix SKIPPED (kill switch mods.aoc.v1635_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v1635_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1635', _c) end)
   log:always('PATCH v1635_fix INSTALLED (a building\'s completion passes over a resource without a position; MP runs the game\'s)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 19c4a001
