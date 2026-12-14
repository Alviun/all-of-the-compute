--[[
   Setup for the deterministic benchmark village.

   Zones, water, craft orders, and buildings require service calls rather than
   world JSON. Setup staggers these calls after world creation and logs each
   guarded step:

      BENCH setup=farm ok=true
      BENCH setup=building ok=false err=...

   Relevant engine references:
     farm      farming_service.lua:31, farming_test.lua:51-67
     orders    ai_perf_autotests.lua:44-62, craft_order_list.lua:113
     water     water_autotests.lua:8-40, hydrology_service.lua:797
     building  building_service.lua:440,166 (build2 template path)
     pasture   shepherd_test.lua:44-58 (use terrain lookup for height)
     trapping  autotest env create_trapping_grounds pattern
     mining    mining_service.lua:176 dig_region
]]

local Point2 = _radiant.csg.Point2
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench'))

local VillageSetup = {}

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
   local size = { x = w, y = h }   -- .y is the Z extent for farms
   local entity
   if _is_ace() then
      entity = stonehearth.farming:create_new_field(SESSION, location, size, 'farm', 0)
   else
      entity = stonehearth.farming:create_new_field(SESSION, location, size)
   end
   entity:get_component('stonehearth:farmer_field'):set_crop(nil, nil, crop)
   if radiant.util.get_config('v200_smoke_fallowfarm', false) == true then
      local reg = require 'lib.smoke_registry'
      table.insert(reg.farms, { id = entity:get_id(), fallow = false })
   end
end

local function _create_lake(x, z, w, h, depth, water_height)
   local y = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)).y
   local cube = Cube3(Point3(x, y - depth, z), Point3(x + w, y, z + h))
   radiant.terrain.subtract_cube(cube)
   -- Keep terrain edits and water creation on separate ticks.
   -- This callback runs outside _step, so it needs its own error boundary.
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
      recipe['workshop'] = { uri = uri }   -- json string -> { uri = } (required by add_order)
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
   -- dig_region returns the mining-zone ENTITY (mining_service.lua:176-244;
   -- nil if the region clipped to empty or insta-mine is on)
   local zone = stonehearth.mining:dig_region(PLAYER, region)
   local WorkCounters = require 'lib.work_counters'
   WorkCounters.register_mining_zone(zone)
end

-- Build complete roofed houses on a repeatable treadmill. Programmatic room and
-- roof data avoids template anchors that only the client placement tool adjusts.
-- This mirrors add_room_command and add_roof_command (building_service.lua:825-865).
-- The room must commit before the roof transaction because roof support reads
-- materialized blueprint entities. Teardown must use destroy_building;
-- blow_up_building refunds materials and breaks the closed economy.
local WALL_BRUSH = 'stonehearth:build:brushes:wall:wooden_wall'
local COLUMN_BRUSH = '#332B1F'
local FLOOR_BRUSH = 'stonehearth:build:brushes:pattern:wood_dark_diagonal'
local ROOF_BRUSH = 'stonehearth:build:brushes:roof:wooden_peaked_roof'

local ROOF_OPTIONS = {
   gradient   = { left = true, right = true },                 -- gables front/back
   margin     = { left = 1, right = 1, front = 1, back = 1 },  -- 1-block eaves OUTWARD
   y_offset   = 0,
   slope      = 1,
   max_height = 5,
   drop_walls = true,                                          -- gable walls under the peak
}

local HOUSE_TEARDOWN_DELAY_MS = 3000   -- let building_complete side effects settle
local HOUSE_REBUILD_DELAY_MS = 2000    -- let entity destruction settle
local HOUSE_STATUS_POLL_MS = 120000    -- plan-failure watchdog cadence

local function _build_house(x1, z1, x2, z2)
   local RoomData = require 'stonehearth.lib.building.room_data'
   local RoofData = require 'stonehearth.lib.building.roof_data'
   local mutation_utils = require 'stonehearth.lib.building.mutation_utils'

   local y = radiant.terrain.get_point_on_terrain(Point3(x1, 0, z1)).y
   local building_id = stonehearth.building:_create_new_building(PLAYER)

   -- Destroy a partial building before propagating setup failure.
   local ok, err = pcall(function()

   -- Transaction 1: room, with the floor at y and walls at y+1 through y+6.
   stonehearth.building:_begin_command(building_id)
   local room_bid = stonehearth.building:get_next_bid()
   local room = RoomData.Make(building_id, room_bid,
      Point3(x1, y, z1), Point3(x2, y, z2),
      WALL_BRUSH, COLUMN_BRUSH, FLOOR_BRUSH, false)
   mutation_utils.create(room)
   stonehearth.building:_commit_data(building_id)   -- materializes blueprint entities
   stonehearth.building:_end_command(building_id)

   -- Transaction 2: roof at y+7, with is_fusing kept false.
   stonehearth.building:_begin_command(building_id)
   local roof_bid = stonehearth.building:get_next_bid()
   local roof = RoofData.Make(building_id, roof_bid,
      Point3(x1, y + 7, z1), Point3(x2, y + 7, z2),
      ROOF_OPTIONS, false, ROOF_BRUSH, WALL_BRUSH, COLUMN_BRUSH)
   mutation_utils.create(roof)
   stonehearth.building:_commit_data(building_id)
   stonehearth.building:_end_command(building_id)

   -- Record the wood bill to validate treadmill capacity.
   local building = stonehearth.building:get_building(building_id)
   local resources = building:get('stonehearth:build2:building'):get_costs()
   log:always('BENCH house=planned building_id=%s wood_stacks=%s',
      tostring(building_id), tostring(resources['wood resource'] or 0))

   -- ACE's build() 3rd param (insert_craft_requests) only affects auto-queued
   -- craft products; wood has no auto_queue_crafter_job -> nil is correct.
   local status = stonehearth.building:build(building_id)
   if status ~= stonehearth.constants.building.plan_job_status.WORKING then
      error('build() returned plan_job_status=' .. tostring(status))
   end

   end)   -- End protected setup.
   if not ok then
      pcall(function()
         stonehearth.building:destroy_building(building_id)
      end)
      error(err)
   end
   return building_id
end

local function _destroy_house(building_id)
   local ok, err = pcall(function()
      if not stonehearth.building:get_building(building_id) then
         error('no building ' .. tostring(building_id))
      end
      stonehearth.building:destroy_building(building_id)
   end)
   log:always('BENCH house=teardown ok=%s building_id=%s%s',
      tostring(ok), tostring(building_id), ok and '' or (' err=' .. tostring(err)))
   return ok
end

-- Endless deterministic lifecycle per site: build -> workers construct ->
-- building_complete (scaffolding down) -> teardown -> identical replacement.
-- Plan failure emits no event; the status poll detects NONE and restarts the site.
local function _start_house_cycle(site, x1, z1, x2, z2)
   local WorkCounters = require 'lib.work_counters'
   local one_cycle
   one_cycle = function()
      local building_id
      local ok, err = pcall(function()
         building_id = _build_house(x1, z1, x2, z2)
      end)
      if not ok or not building_id then
         log:always('BENCH house=build_failed site=%s err=%s', tostring(site), tostring(err))
         return   -- do not loop a broken setup
      end
      log:always('BENCH house=started site=%s building_id=%s', tostring(site), tostring(building_id))

      local building = stonehearth.building:get_building(building_id)
      WorkCounters.register_building(building)

      local done = false
      radiant.events.listen_once(building, 'stonehearth:build2:building_complete', function()
         done = true
         log:always('BENCH house=complete site=%s building_id=%s', tostring(site), tostring(building_id))
         radiant.set_realtime_timer('bench house teardown', HOUSE_TEARDOWN_DELAY_MS, function()
            _destroy_house(building_id)
            radiant.set_realtime_timer('bench house rebuild', HOUSE_REBUILD_DELAY_MS, function()
               one_cycle()
            end)
         end)
      end)

      -- A NONE status after build returned WORKING indicates a silent plan failure.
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
               return   -- torn down elsewhere; completion path owns the restart
            end
            local st = b:get('stonehearth:build2:building'):get_building_status()
            log:always('BENCH house=status site=%s building_id=%s status=%s',
               tostring(site), tostring(building_id), tostring(st))
            if st == stonehearth.constants.building.building_status.NONE then
               log:always('BENCH house=plan_failed site=%s -- restarting site', tostring(site))
               _destroy_house(building_id)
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

-- Runs all spec v1 setup steps, staggered to avoid one giant spike frame.
function VillageSetup.run()
   log:always('BENCH setup_phase=begin spec=village_v1 ace=%s', tostring(_is_ace()))

   -- Repair the microworld's workshop entity reference before craft orders run.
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
         _create_farm(30, 26, 11, 11, 'stonehearth:crops:turnip_crop')
      end)
      _step('farm_carrot', function()
         _create_farm(44, 26, 11, 11, 'stonehearth:crops:carrot_crop')
      end)
      -- G-694 farm-UI smoke fixture (gate v200_smoke_fallowfarm, default
      -- off): one field WITHOUT set_crop, so selecting it exercises the
      -- real placement-path palette (auto-open while has_set_crop=false).
      if radiant.util.get_config('v200_smoke_fallowfarm', false) == true then
         _step('farm_fallow_smoke', function()
            local location = { x = 58, y = 1, z = 26 }
            local size = { x = 7, y = 7 }
            local entity
            if _is_ace() then
               entity = stonehearth.farming:create_new_field(SESSION, location, size, 'farm', 0)
            else
               entity = stonehearth.farming:create_new_field(SESSION, location, size)
            end
            local reg = require 'lib.smoke_registry'
            table.insert(reg.farms, { id = entity:get_id(), fallow = true })
         end)
      end
   end)

   radiant.set_realtime_timer('bench setup water', 4000, function()
      _step('pond', function()
         _create_lake(40, 10, 8, 8, 4, 3)
      end)
   end)

   radiant.set_realtime_timer('bench setup crafting', 6000, function()
      _step('craft_orders', function()
         _queue_craft_order('/stonehearth/jobs/carpenter/recipes/not_much_of_a_bed_recipe.json', 'make', 99)
         _queue_craft_order('/stonehearth/jobs/carpenter/recipes/wooden_sword_recipe.json', 'make', 49)
      end)
   end)

   radiant.set_realtime_timer('bench setup pasture', 8000, function()
      _step('pasture', function()
         _create_pasture(-16, 36, 12, 12, 'stonehearth:sheep')
      end)
   end)

   radiant.set_realtime_timer('bench setup trapping', 10000, function()
      _step('trapping_grounds', function()
         _create_trapping_grounds(-56, -6, 14, 14)
      end)
   end)

   radiant.set_realtime_timer('bench setup mining', 12000, function()
      _step('mine', function()
         -- 18x14x9 down to y=1, above bedrock: about 2,270 blocks.
         -- Sized for 2x speed across the measurement window and kept clear
         -- of the eastern wall at x=36..38.
         _create_mine(40, -26, 58, -12, 9)
      end)
   end)

   radiant.set_realtime_timer('bench setup building', 14000, function()
      -- Three complete 8x8 houses cycle through build and teardown.
      -- Their footprints leave at least two blocks around the roof overhang.
      _step('house_1', function()
         _start_house_cycle(1, -52, -34, -45, -27)
      end)
      _step('house_2', function()
         _start_house_cycle(2, -52, -20, -45, -13)
      end)
      _step('house_3', function()
         _start_house_cycle(3, -30, 44, -23, 51)
      end)
   end)

   radiant.set_realtime_timer('bench setup done', 16000, function()
      -- The workshop link is repaired earlier; this only closes setup.
      log:always('BENCH setup_phase=done')
      local ready_nonce = radiant.util.get_config('benchmark_run_nonce', 'none')
      log:always('BENCH event=ready nonce=%s', tostring(ready_nonce))
   end)

   radiant.set_realtime_timer('bench setup carpenter boost', 18000, function()
      _step('carpenter_boost', function()
         -- Seed carpenter level and nearby wood so crafting stays active.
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
                  log:always('BENCH carpenter_level=%s', tostring(job:get_current_job_level()))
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
            radiant.terrain.place_entity(entity, Point3(12 + (n % 4), 1, 4 + math.floor(n / 4)))
            if inventory and not inventory:contains_item(entity) then
               inventory:add_item(entity)
            end
         end
      end)
   end)
end

return VillageSetup
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9ee1b387
