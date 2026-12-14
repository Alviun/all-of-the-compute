--[[
   Server hot-path fixes for mining, farming, building, and AI bookkeeping.

   Replicas retain event ordering and exception behavior. ACE-owned targets are
   version-locked; vanilla targets use method-shape guards.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v110'))

local V110 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

-- Distinguish a version-lock skip from a real patch failure.
local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- =========================================================================
-- Batch the mining service's per-point optimization into one loop flush.
-- mining_service.lua:773-781 and :831-839 remain vanilla-owned under ACE.
-- Only these two methods feed the queue in ACE's mining service.
-- Instant mining also feeds the queue once per point and is batched here.
-- =========================================================================
local function _g4_mining_optimize_batch()
   if rawget(_G, 'stonehearth_ace') then
      _assert_ace_version()
   end
   local MiningService = radiant.mods.require('stonehearth.services.server.mining.mining_service')
   assert(type(MiningService.mine_point) == 'function', 'mine_point missing')
   assert(type(MiningService._update_interior_region) == 'function', '_update_interior_region missing')
   assert(type(MiningService._get_interior_column) == 'function', '_get_interior_column missing')
   assert(rawget(MiningService, '_ace_old_mine_point') == nil, 'ACE now patches mine_point -- re-verify')
   assert(rawget(MiningService, '_ace_old__update_interior_region') == nil, 'ACE now patches _update_interior_region -- re-verify')
   assert(rawget(MiningService, '_sperf_old_mine_point') == nil, 'already patched')

   MiningService._sperf_old_mine_point = MiningService.mine_point
   MiningService._sperf_old__update_interior_region = MiningService._update_interior_region

   MiningService._sperf_flush_optimize = function(self)
      if rawget(self, '_sperf_flush_pending') then
         return
      end
      rawset(self, '_sperf_flush_pending', true)
      radiant.on_game_loop_once('sperf g4 mining optimize flush', function()
            rawset(self, '_sperf_flush_pending', false)
            if rawget(self, '_sperf_mined_dirty') then
               rawset(self, '_sperf_mined_dirty', false)
               self._mined_region:optimize_changed_tiles('MiningService:_add_to_mined_region')
            end
            if rawget(self, '_sperf_interior_dirty') then
               rawset(self, '_sperf_interior_dirty', false)
               -- Stock operations :836-837, now once per loop rather than per point.
               self._interior_tiles:optimize_changed_tiles('optimizing mining interior tiles')
               self._interior_tiles:clear_changed_set()
            end
         end)
   end

   -- Preserve mining_service.lua:773-781 with deferred per-point optimization.
   MiningService.mine_point = function(self, point)
      radiant.terrain.subtract_point(point)
      self._mined_region:add_point(point)
      rawset(self, '_sperf_mined_dirty', true)
      self:_update_interior_region(point)
      self:_sperf_flush_optimize()
   end

   -- Preserve :831-839 without per-point optimize and clear calls.
   MiningService._update_interior_region = function(self, mined_point)
      local cube = self:_get_interior_column(mined_point)
      if cube then
         self._interior_tiles:add_cube(cube)
         rawset(self, '_sperf_interior_dirty', true)
         self:_sperf_flush_optimize()
      end
   end
end

-- =========================================================================
-- ACE-locked replica of the pasture stray-task update.
-- _collect_strays (ace_shepherd_pasture_component.lua:796-828) + prune/
-- Install this dedupe only with ACE; vanilla lacks the target path.
-- Sleep and Y-extrusion behavior remain in the original method.
-- =========================================================================
local function _g7_pasture_stray_task_hygiene()
   _assert_ace_version()
   local Pasture = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   local sleeping_lib = radiant.mods.require('stonehearth_ace.ai.lib.sleeping_lib')
   assert(type(Pasture._collect_strays) == 'function', '_collect_strays missing')
   assert(type(Pasture.set_collect_strays_enabled) == 'function', 'ACE variant expected (set_collect_strays_enabled)')
   assert(type(Pasture._ace_old__create_stray_timer) == 'function', 'ACE variant expected (_ace_old__create_stray_timer)')
   assert(type(sleeping_lib.is_sleepy_enough_to_sleep) == 'function', 'sleeping_lib fn missing')
   assert(rawget(Pasture, '_sperf_g7_installed') == nil, 'already patched')
   Pasture._sperf_g7_installed = true

   Pasture._collect_strays = function(self)
      -- Release inactive one-shot tasks after completion or destruction.
      local alive = {}
      for _, task in ipairs(self._added_pasture_tasks) do
         if task:is_active() then
            table.insert(alive, task)
         end
      end
      self._added_pasture_tasks = alive

      local stray_tasks = rawget(self, '_sperf_stray_tasks')
      if not stray_tasks then
         stray_tasks = {}
         rawset(self, '_sperf_stray_tasks', stray_tasks)
      end
      for id, task in pairs(stray_tasks) do
         if not task:is_active() then
            stray_tasks[id] = nil
         end
      end

      if not next(self._sv.tracked_critters) then
         return
      end

      -- Hoist values that stock recomputes for every creature (:804-814); V-1070: read at the first animal that needs them
      local world_region_shape, town = nil, nil

      for id, critter_data in pairs(self._sv.tracked_critters) do
         local critter = critter_data.entity

         -- ACE: also check if the critter is sleeping; don't try to collect it if so
         -- Do not create a duplicate task while one is still active.
         if critter and critter:is_valid() and not stray_tasks[id]
               and not sleeping_lib.is_sleepy_enough_to_sleep(critter) then
            local critter_location = radiant.entities.get_world_grid_location(critter)
            if critter_location then -- Critter location can be nil if the critter is an egg that is being moved.
               local equipment_component = critter:get_component('stonehearth:equipment')
               local pasture_collar = equipment_component:has_item_type('stonehearth:pasture_equipment:tag')
               local shepherded_animal_component = pasture_collar:get_component('stonehearth:shepherded_animal')

               if not world_region_shape then
                  local region_shape = self._entity:add_component('region_collision_shape'):get_region():get()
                  local pasture_location = radiant.entities.get_world_grid_location(self._entity)
                  world_region_shape = region_shape:translated(pasture_location):extruded('y', 10, 10)
                  town = stonehearth.town:get_town(self._entity)
               end
               if not world_region_shape:contains(critter_location) and shepherded_animal_component:can_follow() then
                  local find_stray_task = town:create_task_for_group(
                     'stonehearth:task_groups:herding',
                     'stonehearth:find_stray_animal',
                     {animal = critter, pasture = self._entity})
                        :set_source(critter)
                        :once()
                        :start()

                  -- Keep ACE's task list insertion for its cancellation path.
                  -- set_collect_strays_enabled (:774-782) scans the same state.
                  table.insert(self._added_pasture_tasks, find_stray_task)
                  stray_tasks[id] = find_stray_task
               end
            end
         end
      end
   end
end

local function _e17_score_json_copy()
   local ScoreComponent = radiant.mods.require('stonehearth.components.score.score_component')
   assert(type(ScoreComponent._parse_score_data) == 'function', '_parse_score_data missing')
   assert(type(ScoreComponent._add_or_update_score_data) == 'function', '_add_or_update_score_data missing')
   assert(rawget(ScoreComponent, '_sperf_old__parse_score_data') == nil, 'already patched')

   ScoreComponent._sperf_old__parse_score_data = ScoreComponent._parse_score_data
   ScoreComponent._parse_score_data = function(self, json)
      -- load_json returns a shared table; give each component its own copy.
      -- Preserve nil unchanged so stock failure behavior remains intact.
      -- Preserve vanilla semantics when the component block is absent.
      if json then
         json = radiant.deep_copy(json)
      end
      return self:_sperf_old__parse_score_data(json)
   end
end

-- =========================================================================
-- Vanilla-locked replica of the healable predicate without eager debug work.
-- Preserve :213-238 minus four redundant calls; ACE patches activate only.
-- _get_target_score, _heal_target, and _find_target, but not _is_healable.
-- =========================================================================
local function _e16s_healable_log_strip()
   local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
   assert(type(Obs._is_healable) == 'function', '_is_healable missing')
   assert(type(Obs._on_added_to_sensor) == 'function', '_on_added_to_sensor missing')
   assert(rawget(Obs, '_ace_old__is_healable') == nil, 'ACE now patches _is_healable')
   assert(rawget(Obs, '_sperf_is_healable_stripped') == nil, 'already patched')
   Obs._sperf_is_healable_stripped = true

   Obs._is_healable = function(self, target)
      if not target or not target:is_valid() then
         return false
      end

      local entity_data = radiant.entities.get_entity_data(target, 'stonehearth:healable')
      if entity_data and entity_data.healable_by_anyone == false then
         if not stonehearth.combat:entity_can_target_type(self._entity, entity_data.target_type) then
            return false
         end
      end

      local attributes_component = target:get_component('stonehearth:attributes')
      if not attributes_component then
         return false
      end

      local health = radiant.entities.get_health(target)
      local is_healable = health and health > 0
      return is_healable
   end
end

-- =========================================================================
-- ACE-locked planter expiry replica. The callback releases only its own
-- one-shot handle; destroying the quality timer would stop decay until load.
-- =========================================================================
local function _a16_planter_quality_timer()
   _assert_ace_version()
   local Planter = radiant.mods.require('stonehearth_ace.components.herbalist_planter.herbalist_planter_component')
   assert(type(Planter._set_recently_tended_timer) == 'function', '_set_recently_tended_timer missing')
   assert(type(Planter._destroy_recently_tended_timer) == 'function', '_destroy_recently_tended_timer missing')
   assert(type(Planter.get_last_tended) == 'function', 'get_last_tended missing')
   assert(type(Planter._reconsider) == 'function', '_reconsider missing')
   assert(rawget(Planter, '_sperf_a16_installed') == nil, 'already patched')
   Planter._sperf_a16_installed = true

   Planter._set_recently_tended_timer = function(self)
      self:_destroy_recently_tended_timer()

      local duration = self._tend_hard_cooldown - (stonehearth.calendar:get_elapsed_time() - self:get_last_tended())
      if duration > 0 then
         self._recently_tended_timer = stonehearth.calendar:set_timer('herbalist_planter recently tended',
               -- Re-arm the remaining cooldown after load, not a full new cooldown.
               duration,
               function()
                  -- Replace only the flag timer, never the decay interval.
                  if self._recently_tended_timer then
                     self._recently_tended_timer:destroy()
                     self._recently_tended_timer = nil
                  end
                  self:_reconsider()
               end)
      end

      -- Preserve stock behavior (:653-661).
      local expendable = self._entity:get_component('stonehearth:expendable_resources')
      if expendable and self._planted_crop_stats then
         self._quality_modification_timer = stonehearth.calendar:set_interval('herbalist_planter periodic quality modification',
            self._quality_modification_interval,
            function()
               expendable:modify_value('tend_quality', self._quality_modification_rate)
            end)
      end
   end
end

-- =========================================================================
-- Mirror whether connection graphs exist into a datastore.
-- The client skips selection RPCs only when this flag is explicitly false;
-- missing server state therefore fails open to stock behavior.
-- =========================================================================
local function _t5_server_graph_flag()
   _assert_ace_version()
   local ConnectionService = radiant.mods.require('stonehearth_ace.services.server.connection.connection_service')
   assert(type(ConnectionService._create_new_graph) == 'function', '_create_new_graph missing')
   assert(type(ConnectionService._remove_graph) == 'function', '_remove_graph missing')
   assert(rawget(ConnectionService, '_sperf_old__create_new_graph') == nil, 'already patched')

   -- Start unknown so loaded graphs retain the stock selection path until census.
   local store = radiant.create_datastore()
   store:set_data({ any_graphs = nil })   -- nil means unknown; the client fails open.
   aoc._t5_flag_store = store   -- Read by the call handler.

   local function update_flag(svc)
      local any = next(svc._graphs) ~= nil
      local data = store:get_data()
      if not data or data.any_graphs ~= any then
         store:set_data({ any_graphs = any })
      end
   end

   ConnectionService._sperf_old__create_new_graph = ConnectionService._create_new_graph
   ConnectionService._create_new_graph = function(self, ...)
      local graph = self:_sperf_old__create_new_graph(...)
      update_flag(self)
      return graph
   end

   ConnectionService._sperf_old__remove_graph = ConnectionService._remove_graph
   ConnectionService._remove_graph = function(self, ...)
      self:_sperf_old__remove_graph(...)
      update_flag(self)
   end

   -- Poll briefly because companion mods do not receive the game's load event.
   local tries = 0
   local poll = nil
   poll = radiant.set_realtime_interval('sperf t5 flag init', 2000, function()
      tries = tries + 1
      local svc = rawget(_G, 'stonehearth_ace') and stonehearth_ace.connection
      if svc and svc._graphs then
         update_flag(svc)
         poll:destroy()
         poll = nil
      elseif tries >= 15 then   -- Stop after about 30 seconds and leave the flag unknown.
         poll:destroy()         -- The client then falls back to the stock RPC.
         poll = nil
      end
   end)
end

function V110.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('v0.11.0 bundle installing (%s)', tostring(ctx))
   _fix('g4_mining_optimize_batch', _g4_mining_optimize_batch)
   _fix('e17_score_json_copy', _e17_score_json_copy)
   _fix('e16s_healable_log_strip', _e16s_healable_log_strip)
   if rawget(_G, 'stonehearth_ace') then
      _fix('g7_pasture_stray_task_hygiene', _g7_pasture_stray_task_hygiene)
      _fix('a16_planter_quality_timer', _a16_planter_quality_timer)
      _fix('t5_server_graph_flag', _t5_server_graph_flag)
   end
end

return V110
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3ef84141
