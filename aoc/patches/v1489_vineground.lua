--[[
   V-1489 A vine's horizontal-walk spread does not put its child over stone (gate v1489_fix, default on; kill switch
   mods.aoc.v1489_fix=false; server, with ACE, MPGate first).

   ACE's VineComponent:_grow_via_horizontal_walk (vine_component.lua:476-521), the spread of lingonberries and daisies,
   tests the ground under its end cell only when the walk reaches max_steps (:478-489: a growable surface within the
   drop). When a deeper step finds nowhere to grow, the walk falls back to the cell it stands on (:515-517: "return
   location, try_dir") without that test, so at a grass edge the child can be placed over stone, where it has no
   surface to draw on (Codex G-1394, research/ace_bugpass_20261130/world_vine_ground.lua).

   Fix: ACE's body line for line, but the fallback cell gets the same ground test as the max-step end: a growable surface
   within the drop gives the cell above it, a blocked cell or none gives no spot. A refused fallback ends the walk where
   ACE returned its cell: the levels below min_steps return nothing at once instead of trying another direction, and
   the levels at or past it try their own fallback, which draws no random number. So the shared random stream sees
   exactly ACE's draws, and the walk gives a cell over growable ground or none. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local rng = _radiant.math.get_default_rng()   -- the same shared stream ACE's file holds (:11)

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1489'))
local _installed = false
local _c = { walks = 0, fallback_kept = 0, fallback_refused = 0, delegated_mp = 0, delivered = 0 }
local _refused = false   -- a deeper level refused its fallback in the current walk
V.counters = _c
V._cell_active = false

-- ACE's tables (vine_component.lua:24-39)
local _directions = {
   ['x-'] = Point3(-1, 0, 0),
   ['x+'] = Point3(1, 0, 0),
   ['z-'] = Point3(0, 0, -1),
   ['z+'] = Point3(0, 0, 1),
   ['y-'] = Point3(0, -1, 0),
   ['y+'] = Point3(0, 1, 0)
}
local _opposite_direction = {
   ['x-'] = 'x+',
   ['x+'] = 'x-',
   ['z-'] = 'z+',
   ['z+'] = 'z-',
   ['y-'] = 'y+',
   ['y+'] = 'y-'
}

local SRC = 'components/vine/vine_component'

-- the max-step branch's ground test (:479-488) for a cell: the cell above a growable surface within the drop, or nil
local function _ground(self, location)
   for i = 1, self._spread_function.max_drop + 1 do
      local test_location = location:translated(Point3(0, -i, 0))
      local neighbor = self:_eval_neighbor_at(test_location)
      if neighbor.is_growable_surface then
         return test_location:translated(Point3(0, 1, 0))
      elseif neighbor.blocked then
         return nil
      end
   end
   return nil
end

-- ACE's _grow_via_horizontal_walk (:476-521) with the fallback's ground test
function V.walk(self, neighbors, location, step_num, step_dirs)
   if step_num == 0 then _refused = false end
   if step_num >= self._spread_function.max_steps then
      -- try to grow here; since min_steps >= 1, we already know that this space is clear of obstacles
      -- just need to check if the max_drop and terrain type constraints are met
      for i = 1, self._spread_function.max_drop + 1 do
         local test_location = location:translated(Point3(0, -i, 0))
         local neighbor = self:_eval_neighbor_at(test_location)
         if neighbor.is_growable_surface then
            return test_location:translated(Point3(0, 1, 0))
         elseif neighbor.blocked then
            return
         end
      end
   else

      while true do
         if #step_dirs < 1 then
            return
         end

         local try_dir_index = rng:get_int(1, #step_dirs)
         local try_dir = step_dirs[try_dir_index]
         local new_dirs = {}
         for _, dir in ipairs(step_dirs) do
            if dir ~= _opposite_direction[try_dir] then
               table.insert(new_dirs, dir)
            end
         end
         table.remove(step_dirs, try_dir_index)

         local step_location = location:translated(_directions[try_dir])
         local neighbor = neighbors[tostring(step_location)] or self:_eval_neighbor_at(step_location)
         neighbors[tostring(step_location)] = neighbor

         if not neighbor.blocked then
            local grow_location = self:_grow_via_horizontal_walk(neighbors, step_location, step_num + 1, new_dirs)

            if grow_location then
               return grow_location, try_dir
            elseif step_num >= self._spread_function.min_steps then
               local ground = _ground(self, location)
               if ground then
                  _c.fallback_kept = _c.fallback_kept + 1
                  return ground, try_dir
               end
               _refused = true
               _c.fallback_refused = _c.fallback_refused + 1
               if not V._cell_active and _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V1489 DELIVERED #1 a vine did not spread its child over ground it cannot grow on')
               end
               return
            elseif _refused then
               -- ACE returned the refused cell from here without another draw
               return
            end
         end
      end
   end
end

function V._wrap(C)
   if type(C) ~= 'table' then error('VineComponent missing', 0) end
   if rawget(C, '_aoc_v1489') ~= nil then error('already patched', 0) end
   local old = C._grow_via_horizontal_walk
   if type(old) ~= 'function' then error('_grow_via_horizontal_walk missing', 0) end
   local d = debug.getinfo(old, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find(SRC, 1, true) and d.linedefined == 476 and d.lastlinedefined == 521) then
      error('_grow_via_horizontal_walk is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   C._aoc_v1489 = true
   V._old = old
   C._grow_via_horizontal_walk = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      local neighbors, location, step_num = ...
      if step_num == 0 then
         _c.walks = _c.walks + 1
         _refused = false
      end
      return V.walk(self, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1489_fix', true) == false then
      log:always('PATCH v1489_fix SKIPPED (kill switch mods.aoc.v1489_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require('stonehearth_ace.components.vine.vine_component')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1489', _c) end) end
   log:always('PATCH v1489_fix %s', ok and 'INSTALLED (a vine\'s walk falls back only to a cell over ground it can grow on; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 01c0c813
