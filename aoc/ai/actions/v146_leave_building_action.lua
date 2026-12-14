--[[
   V-146: before sleeping on the ground, walk off an unfinished building (aoc/patches/v146_sleepground.lua adds the step
   and owns the plan). Ready only when the patch's planner returns a spot: clear terrain within its radius, connected to
   the citizen. The walk is built here as ACE's find_path_to_location builds it (a transient entity at the spot whose
   destination and adjacent are that block, find_path_to_entity, follow_path) and not through
   stonehearth:find_path_to_location: stock's compound reads ai.ARGS.entity, which that action does not have
   (find_path_to_location_action.lua:44-46), so without ACE, whose override reads ai.PREV.entity, it fails. The stock
   sleep sequence follows.
]]

local Point3 = _radiant.csg.Point3

local V146LeaveBuilding = radiant.class()

V146LeaveBuilding.name = 'aoc leave the building to sleep'
V146LeaveBuilding.does = 'aoc:v146:leave_building'
V146LeaveBuilding.args = {}
V146LeaveBuilding.priority = 1

-- the spot itself as destination and adjacent (find_path_to_location_action.lua:19-31)
local ORIGIN = _radiant.sim.alloc_region3()
ORIGIN:modify(function(cursor)
      cursor:add_point(Point3.zero)
   end)

function V146LeaveBuilding:start_thinking(ai, entity, args)
   local api = V146LeaveBuilding._aoc_v146
   local ok, plan = pcall(function() return api and api.plan(ai, entity) end)
   if ok and plan then
      ai:set_think_output({
         location = plan.location,
         options = { destination_region = ORIGIN, adjacent_region = ORIGIN },
      })
   end
end

function V146LeaveBuilding:start(ai, entity, args)
   local api = V146LeaveBuilding._aoc_v146
   if api then pcall(api.on_start, entity) end
end

local ai = stonehearth.ai
return ai:create_compound_action(V146LeaveBuilding)
         :execute('stonehearth:create_entity', {
            location = ai.PREV.location,
            options = ai.PREV.options,
         })
         :execute('stonehearth:find_path_to_entity', {
            destination = ai.PREV.entity,
         })
         :execute('stonehearth:follow_path', {
            path = ai.PREV.path,
         })
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2500a17f
