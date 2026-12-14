
local Point2 = _radiant.csg.Point2
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench'))

local StressSetup = {}

local PLAYER = 'player_1'
local SESSION = { player_id = PLAYER }

local function _step(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('BENCH setup=%s ok=true', name)
   else
      log:always('BENCH setup=%s ok=false err=%s', name, tostring(err))
   end
end

local function _is_ace()
   return rawget(_G, 'stonehearth_ace') ~= nil
end

local function _create_farm(x, z, w, h, crop)
   local location = { x = x, y = 1, z = z }
   local size = { x = w, y = h }
   local entity
   if _is_ace() then
      entity = stonehearth.farming:create_new_field(SESSION, location, size, 'farm', 0)
   else
      entity = stonehearth.farming:create_new_field(SESSION, location, size)
   end
   entity:get_component('stonehearth:farmer_field'):set_crop(nil, nil, crop)
end

local function _create_lake(x, z, w, h, depth, water_height)
   local y = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y
   local cube = Cube3(Point3(x, y - depth, z), Point3(x + w, y, z + h))
   radiant.terrain.subtract_cube(cube)
   radiant.events.listen_once(radiant, 'radiant:gameloop:end', function()
      local ok, err = pcall(function()
         cube.max.y = cube.min.y + math.floor(water_height) + 1
         stonehearth.hydrology:create_water_body_with_region(Region3(cube), water_height)
      end)
      if not ok then
         log:always('BENCH setup=pond_water ok=false err=%s', tostring(err))
      end
   end)
end

local function _queue_craft_order(recipe_path, order_type, amount)
   local recipe = radiant.resources.load_json(recipe_path)
   local uri = recipe['workshop']
   if uri then
      recipe['workshop'] = { uri = uri }
   end
   local condition
   if order_type == 'maintain' then
      condition = { type = 'maintain', at_least = amount }
   else
      condition = { type = 'make', amount = amount }
   end
   local job_info = stonehearth.job:get_job_info(PLAYER, 'stonehearth:jobs:carpenter')
   job_info:get_order_list():add_order(PLAYER, recipe, condition)
end

local function _create_pasture(x, z, w, h, animal)
   local location = radiant.terrain.get_point_on_terrain(Point3(x, 1, z))
   local entity = stonehearth.shepherd:create_new_pasture(SESSION, location, { x = w, z = h })
   entity:get_component('stonehearth:shepherd_pasture')
         :set_pasture_type_command(SESSION, nil, animal)
end

local function _create_trapping_grounds(x, z, w, h)
   local location = radiant.terrain.get_point_on_terrain(Point3(x, 1, z))
   stonehearth.trapping:create_trapping_grounds(PLAYER, location, { x = w, z = h })
end

local function _create_mine(x1, z1, x2, z2, depth)
   local y = radiant.terrain.get_point_on_terrain(Point3(x1, 0, z1)).y
   local region = Region3(Cube3(Point3(x1, y - depth, z1), Point3(x2, y, z2)))
   local zone = stonehearth.mining:dig_region(PLAYER, region)
   local WorkCounters = require 'lib.work_counters'
   WorkCounters.register_mining_zone(zone)
end

-- Build room and roof data through BuildingService transactions.
local WALL_BRUSH = 'stonehearth:build:brushes:wall:wooden_wall'
local COLUMN_BRUSH = '#332B1F'
local FLOOR_BRUSH = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local ROOF_BRUSH = 'stonehearth:build:brushes:roof:wooden_peaked_roof'

local ROOF_OPTIONS = {
   gradient   = { left = true, right = true },
   margin     = { left = 1, right = 1, front = 1, back = 1 },
   y_offset   = 0,
   slope      = 1,
   max_height = 5,
   drop_walls = true,
}

local function _plan_house(x1, z1, x2, z2)
   local RoomData = require 'stonehearth.lib.building.room_data'
   local RoofData = require 'stonehearth.lib.building.roof_data'
   local mutation_utils = require 'stonehearth.lib.building.mutation_utils'

   local y = radiant.terrain.get_point_on_terrain(Point3(x1, 0, z1)).y
   local building_id = stonehearth.building:_create_new_building(PLAYER)

   local ok, err = pcall(function()
      stonehearth.building:_begin_command(building_id)
      local room_bid = stonehearth.building:get_next_bid()
      local room = RoomData.Make(building_id, room_bid,
         Point3(x1, y, z1), Point3(x2, y, z2),
         WALL_BRUSH, COLUMN_BRUSH, FLOOR_BRUSH, false)
      mutation_utils.create(room)
      stonehearth.building:_commit_data(building_id)
      stonehearth.building:_end_command(building_id)

      stonehearth.building:_begin_command(building_id)
      local roof_bid = stonehearth.building:get_next_bid()
      local roof = RoofData.Make(building_id, roof_bid,
         Point3(x1, y + 7, z1), Point3(x2, y + 7, z2),
         ROOF_OPTIONS, false, ROOF_BRUSH, WALL_BRUSH, COLUMN_BRUSH)
      mutation_utils.create(roof)
      stonehearth.building:_commit_data(building_id)
      stonehearth.building:_end_command(building_id)
   end)
   if not ok then
      pcall(function()
         stonehearth.building:destroy_building(building_id)
      end)
      error(err)
   end
   return building_id
end

local function _instabuild_house(x1, z1, x2, z2)
   local building_id = _plan_house(x1, z1, x2, z2)
   local building = stonehearth.building:get_building(building_id)
   building:get('stonehearth:build2:building'):instabuild()
   return building_id
end

local HOUSE_W = 8
local INSTA_SITES = {}
do
   local rows = { 66, 78, 90, 102 }
   local xs = { -70, -55, -40, -25, -10, 5, 20, 35, 50, 65 }
   for _, z in ipairs(rows) do
      for _, x in ipairs(xs) do
         if not (z == 66 and x == -10) then
            INSTA_SITES[#INSTA_SITES + 1] = { x, z }
         end
      end
   end
   INSTA_SITES[#INSTA_SITES + 1] = { 80, 102 }   -- Replaces (-10, 66).
end

local function _start_house_cycle(site, x1, z1, x2, z2)
   local VillageSetup = nil
   local WorkCounters = require 'lib.work_counters'
   local HOUSE_TEARDOWN_DELAY_MS = 3000
   local HOUSE_REBUILD_DELAY_MS = 2000
   local HOUSE_STATUS_POLL_MS = 120000
   local one_cycle
   one_cycle = function()
      local building_id
      local ok, err = pcall(function()
         building_id = _plan_house(x1, z1, x2, z2)
         local status = stonehearth.building:build(building_id)
         if status ~= stonehearth.constants.building.plan_job_status.WORKING then
            error('build() returned plan_job_status=' .. tostring(status))
         end
      end)
      if not ok or not building_id then
         log:always('BENCH house=build_failed site=%s err=%s', tostring(site), tostring(err))
         return
      end
      log:always('BENCH house=started site=%s building_id=%s', tostring(site), tostring(building_id))
      local building = stonehearth.building:get_building(building_id)
      WorkCounters.register_building(building)
      local done = false
      radiant.events.listen_once(building, 'stonehearth:build2:building_complete', function()
         done = true
         log:always('BENCH house=complete site=%s building_id=%s', tostring(site), tostring(building_id))
         radiant.set_realtime_timer('bench house teardown', HOUSE_TEARDOWN_DELAY_MS, function()
            pcall(function()
               stonehearth.building:destroy_building(building_id)
            end)
            radiant.set_realtime_timer('bench house rebuild', HOUSE_REBUILD_DELAY_MS, function()
               one_cycle()
            end)
         end)
      end)
      local poll
      poll = function()
         if done then
            return
         end
         radiant.set_realtime_timer('bench house planwatch', HOUSE_STATUS_POLL_MS, function()
            if done then
               return
            end
            local b = stonehearth.building:get_building(building_id)
            if not b then
               return
            end
            local st = b:get('stonehearth:build2:building'):get_building_status()
            if st == stonehearth.constants.building.building_status.NONE then
               log:always('BENCH house=plan_failed site=%s -- restarting site', tostring(site))
               pcall(function()
                  stonehearth.building:destroy_building(building_id)
               end)
               radiant.set_realtime_timer('bench house restart', HOUSE_REBUILD_DELAY_MS, function()
                  one_cycle()
               end)
               return
            end
            poll()
         end)
      end
      poll()
   end
   one_cycle()
end

function StressSetup.run()
   log:always('BENCH setup_phase=begin spec=stress_v2 ace=%s', tostring(_is_ace()))

   radiant.set_realtime_timer('bench setup workshop link (early)', 3000, function()
      _step('workshop_link', function()
         local town = stonehearth.town:get_town(PLAYER)
         if not town then
            error('no town')
         end
         local bench = nil
         for _, entity in pairs(_radiant.sim.get_all_entities()) do
            if entity and entity:is_valid()
                  and entity:get_uri() == 'stonehearth:carpenter:workbench'
                  and radiant.entities.get_world_grid_location(entity) then
               bench = entity
               break
            end
         end
         if not bench then
            error('no placed carpenter workbench found')
         end
         for _, citizen in town:get_citizens():each() do
            if citizen and citizen:is_valid() then
               local job = citizen:get_component('stonehearth:job')
               local crafter = citizen:get_component('stonehearth:crafter')
               if job and crafter and job:get_job_uri() == 'stonehearth:jobs:carpenter' then
                  crafter:set_current_workshop(bench)
               end
            end
         end
      end)
   end)

   radiant.set_realtime_timer('bench setup farms', 2000, function()
      _step('farm_turnip', function()
         _create_farm(64, 30, 11, 11, 'stonehearth:crops:turnip_crop')
      end)
      _step('farm_carrot', function()
         _create_farm(64, 46, 11, 11, 'stonehearth:crops:carrot_crop')
      end)
   end)

   radiant.set_realtime_timer('bench setup water', 4000, function()
      _step('pond', function()
         _create_lake(40, 10, 8, 8, 4, 3)
      end)
   end)

   radiant.set_realtime_timer('bench setup crafting', 6000, function()
      _step('craft_orders', function()
         _queue_craft_order('/stonehearth/jobs/carpenter/recipes/not_much_of_a_bed_recipe.json', 'make', 99)
         _queue_craft_order('/stonehearth/jobs/carpenter/recipes/wooden_sword_recipe.json', 'make', 99)
      end)
   end)

   radiant.set_realtime_timer('bench setup pasture', 8000, function()
      _step('pasture', function()
         _create_pasture(-16, 64, 12, 12, 'stonehearth:sheep')
      end)
   end)

   radiant.set_realtime_timer('bench setup trapping', 10000, function()
      _step('trapping_grounds', function()
         _create_trapping_grounds(-80, -30, 16, 16)
      end)
   end)

   radiant.set_realtime_timer('bench setup mining', 12000, function()
      _step('mine_east', function()
         _create_mine(70, -50, 88, -36, 9)
      end)
      _step('mine_west', function()
         _create_mine(-100, 36, -86, 50, 9)
      end)
   end)

   radiant.set_realtime_timer('bench setup instabuild', 14000, function()
      local i = 0
      local next_house
      next_house = function()
         i = i + 1
         local site = INSTA_SITES[i]
         if not site then
            log:always('BENCH setup=instabuild_done count=%d', #INSTA_SITES)
            return
         end
         _step('insta_house_' .. i, function()
            _instabuild_house(site[1], site[2], site[1] + HOUSE_W - 1, site[2] + HOUSE_W - 1)
         end)
         radiant.set_realtime_timer('bench insta next', 400, next_house)
      end
      next_house()
   end)

   radiant.set_realtime_timer('bench setup building', 36000, function()
      _step('house_1', function()
         _start_house_cycle(1, -110, -66, -103, -59)
      end)
      _step('house_2', function()
         _start_house_cycle(2, -110, -50, -103, -43)
      end)
      _step('house_3', function()
         _start_house_cycle(3, -110, -34, -103, -27)
      end)
   end)

   radiant.set_realtime_timer('bench setup done', 40000, function()
      log:always('BENCH setup_phase=done')
      local ready_nonce = radiant.util.get_config('benchmark_run_nonce', 'none')
      log:always('BENCH event=ready nonce=%s', tostring(ready_nonce))
   end)

   radiant.set_realtime_timer('bench setup carpenter boost', 42000, function()
      _step('carpenter_boost', function()
         local town = stonehearth.town:get_town(PLAYER)
         if not town then
            error('no town')
         end
         local boosted = false
         for _, citizen in town:get_citizens():each() do
            if citizen and citizen:is_valid() then
               local job = citizen:get_component('stonehearth:job')
               if job and job:get_job_uri() == 'stonehearth:jobs:carpenter' then
                  job:add_exp(1000, false)
                  boosted = true
               end
            end
         end
         if not boosted then
            error('no carpenter found')
         end
         local inventory = stonehearth.inventory:get_inventory(PLAYER)
         for n = 0, 7 do
            local entity = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = PLAYER })
            radiant.terrain.place_entity(entity, Point3(14 + (n % 4), 1, 6 + math.floor(n / 4)))
            if inventory and not inventory:contains_item(entity) then
               inventory:add_item(entity)
            end
         end
      end)
   end)
end

return StressSetup
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cdf70626
