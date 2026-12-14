
local Point3 = _radiant.csg.Point3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v168'))

local V168 = {}

local _installed = false
local _c = {
   v168_updates = 0,
   v168_true = 0,
   v168_false = 0,
   v168_cat_citizen = 0,
   v168_cat_animal = 0,
   v168_cat_aquatic = 0,
   v168_cat_other = 0,
   v168_sampled = 0,
   v168_wall_us = 0,
   v168_wall_us_max = 0,
   v168_no_clock = 0,
   v168_err = 0,
}
local _cats = {}

local function _classify(entity)
   local id = entity:get_id()
   local cat = _cats[id]
   if cat then
      return cat
   end
   cat = 'other'
   local ok = pcall(function()
      if entity:get_component('stonehearth:job') then
         cat = 'citizen'
         return
      end
      if entity:get_component('stonehearth_ace:aquatic_object') then
         cat = 'aquatic'
         return
      end
      local catalog = stonehearth.catalog and stonehearth.catalog:get_catalog_data(entity:get_uri())
      if catalog and catalog.player_id == 'animals' then
         cat = 'animal'
      end
   end)
   if not ok then
      _c.v168_err = _c.v168_err + 1
   end
   _cats[id] = cat
   return cat
end

local function _census()
   local Service = radiant.mods.require('stonehearth.services.server.swimming.swimming_service')
   assert(type(Service) == 'table', 'SwimmingService class is missing')
   assert(type(Service._update) == 'function', '_update is missing')
   assert(type(Service._is_swimming) == 'function', '_is_swimming is missing')
   assert(rawget(Service, '_sperf_v168') == nil, 'already patched')
   Service._sperf_v168 = true

   local host = rawget(_G, '_host')
   local now_us = host and host.get_realtime_us and function()
      return host:get_realtime_us()
   end or nil
   if not now_us then
      _c.v168_no_clock = 1
   end

   local old_update = Service._update
   Service._update = function(self, entity, location)
      local ok = pcall(function()
         _c.v168_updates = _c.v168_updates + 1
         local cat = _classify(entity)
         if cat == 'citizen' then
            _c.v168_cat_citizen = _c.v168_cat_citizen + 1
         elseif cat == 'animal' then
            _c.v168_cat_animal = _c.v168_cat_animal + 1
         elseif cat == 'aquatic' then
            _c.v168_cat_aquatic = _c.v168_cat_aquatic + 1
         else
            _c.v168_cat_other = _c.v168_cat_other + 1
         end
      end)
      if not ok then _c.v168_err = _c.v168_err + 1 end
      local ret = old_update(self, entity, location)
      return ret
   end

   local old_is = Service._is_swimming
   Service._is_swimming = function(self, entity, location)
      local sample = now_us and (_c.v168_updates % 16 == 0)
      local t0 = sample and now_us() or nil
      local swimming = old_is(self, entity, location)
      local ok = pcall(function()
         if t0 then
            local dt = now_us() - t0
            _c.v168_sampled = _c.v168_sampled + 1
            _c.v168_wall_us = _c.v168_wall_us + dt
            if dt > _c.v168_wall_us_max then
               _c.v168_wall_us_max = dt
            end
         end
         if swimming then
            _c.v168_true = _c.v168_true + 1
         else
            _c.v168_false = _c.v168_false + 1
         end
      end)
      if not ok then _c.v168_err = _c.v168_err + 1 end
      return swimming
   end
end

-- ---------------------------------------------------------------- FIXTUR
local _fx = {
   moves = 0, wet_true = 0, wet_false = 0, dry_false = 0, dry_true = 0,
   err = 0,
}

local function _fixture()
   -- The bank pond comes from _create_lake(40, 10, 8, 8, ...).
   -- Cover x 41-47 and z 11-17; the dry route crosses the farm area.
   local wet_points = {
      Point3(42, 0, 12), Point3(44, 0, 13), Point3(46, 0, 15),
   }
   local dry_points = {
      Point3(20, 0, 40), Point3(24, 0, 42), Point3(28, 0, 44),
   }

   local subjects = {}
   local steps = {}

   local function _push_route(name, entity)
      for _, list in ipairs({ { pts = wet_points, wet = true }, { pts = dry_points, wet = false } }) do
         for _, p in ipairs(list.pts) do
            table.insert(steps, function()
               local pos = radiant.terrain.get_point_on_terrain(p)
               radiant.entities.move_to(entity, pos)
               _fx.moves = _fx.moves + 1
            end)
            table.insert(steps, function()
               local state = stonehearth.swimming and stonehearth.swimming._sv
                  and stonehearth.swimming._sv.swimming_state[entity:get_id()]
               if list.wet then
                  if state == true then
                     _fx.wet_true = _fx.wet_true + 1
                  else
                     _fx.wet_false = _fx.wet_false + 1
                  end
               else
                  if state == true then
                     _fx.dry_true = _fx.dry_true + 1
                  else
                     _fx.dry_false = _fx.dry_false + 1
                  end
               end
            end)
         end
      end
   end

   local ok1 = pcall(function()
      local rabbit = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      radiant.terrain.place_entity(rabbit, radiant.terrain.get_point_on_terrain(Point3(20, 0, 40)))
      subjects.rabbit = rabbit
      _push_route('rabbit', rabbit)
   end)
   if not ok1 then _fx.err = _fx.err + 1 end

   local ok2 = pcall(function()
      for _, entity in pairs(_radiant.sim.get_all_entities()) do
         if entity and entity:is_valid() and entity:get_component('stonehearth:job')
               and radiant.entities.has_free_will(entity) then
            subjects.citizen = entity
            _push_route('citizen', entity)
            break
         end
      end
      assert(subjects.citizen, 'ingen medborgare funnen')
   end)
   if not ok2 then _fx.err = _fx.err + 1 end

   local carp_tracked = false
   local ok3 = pcall(function()
      local carp = radiant.entities.create_entity('stonehearth_ace:fish:carp', { owner = '' })
      radiant.terrain.place_entity(carp, radiant.terrain.get_point_on_terrain(Point3(44, 0, 13)))
      subjects.carp = carp
      carp_tracked = radiant.entities.has_free_will(carp) and true or false
      if carp_tracked then
         _push_route('carp', carp)
      end
   end)
   if not ok3 then _fx.err = _fx.err + 1 end

   local i = 0
   local interval = nil
   interval = radiant.set_realtime_interval('v168fx steps', 700, function()
      i = i + 1
      local step = steps[i]
      if step then
         local ok = pcall(step)
         if not ok then _fx.err = _fx.err + 1 end
      else
         interval:destroy()
         interval = nil
         pcall(function()
            if subjects.rabbit and subjects.rabbit:is_valid() then
               radiant.entities.destroy_entity(subjects.rabbit)
            end
            if subjects.carp and subjects.carp:is_valid() then
               radiant.entities.destroy_entity(subjects.carp)
            end
         end)
         log:always('V168FIXTURE RESULT moves=%d wet_true=%d wet_false=%d dry_false=%d dry_true=%d carp_tracked=%s census_updates=%d census_true=%d census_false=%d sampled=%d wall_us=%d wall_us_max=%d ferr=%d cerr=%d',
            _fx.moves, _fx.wet_true, _fx.wet_false, _fx.dry_false, _fx.dry_true,
            tostring(carp_tracked), _c.v168_updates, _c.v168_true, _c.v168_false,
            _c.v168_sampled, _c.v168_wall_us, _c.v168_wall_us_max, _fx.err, _c.v168_err)
      end
   end)
end

function V168.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   if radiant.util.get_config('v168_census', false) ~= true then
      local fx = radiant.util.get_config('v168_fixture', false)
      if fx ~= true then
         log:always('PATCH v168_census SKIPPED (kraver explicit v168_census=true)')
         return
      end
   end
   local ok, err = pcall(_census)
   log:always('PATCH v168_census %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   local enabled = radiant.util.get_config('v168_fixture', false)
   if enabled ~= true then
      log:always('PATCH v168_fixture SKIPPED (gate off)')
   else
      log:always('PATCH v168_fixture INSTALLED (armed; waiting for setup)')
      radiant.set_realtime_timer('v168fx arm', 90000, function()
         local ok_fx = pcall(_fixture)
         if not ok_fx then
            log:always('V168FIXTURE RESULT INCONCLUSIVE (fixturstart kastade)')
         end
      end)
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v168', _c)
   end)
end

return V168
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7a8897ae
