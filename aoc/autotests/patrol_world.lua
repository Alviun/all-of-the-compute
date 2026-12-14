--[[
   AOC autotest world generator: a flat 128x128 grass plate (tiny_world.lua
   form). autotest_framework.env.create_world() calls this after clearing the
   world between tests; each test then builds its own fixture (footmen,
   stockpiles) with the autotest env helpers.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local WORLD_SIZE = 128

local function create_world(environment)
   stonehearth.world_generation:create_empty_world()
   local block_types = radiant.terrain.get_block_types()

   local region3 = Region3()
   region3:add_cube(Cube3(Point3(0, -2, 0), Point3(WORLD_SIZE, 0, WORLD_SIZE), block_types.bedrock))
   region3:add_cube(Cube3(Point3(0, 0, 0), Point3(WORLD_SIZE, 9, WORLD_SIZE), block_types.soil_dark))
   region3:add_cube(Cube3(Point3(0, 9, 0), Point3(WORLD_SIZE, 10, WORLD_SIZE), block_types.grass))

   local terrain = radiant._root_entity:add_component('terrain')
   local offset = Point3(-WORLD_SIZE / 2, 0, -WORLD_SIZE / 2)
   terrain:add_tile(region3:translated(offset))
end

return create_world
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file db75cdc6
