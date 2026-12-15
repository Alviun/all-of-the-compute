--[[
   World server work, batch 3 of 2026-11-25. Three fixes, each with its own kill switch, INSTALLED/SKIPPED row,
   MPGate.latched_for first and one bounded receipt (never while V._cell_active). The replicas are the reference bodies
   with the edits named here (cut from the files and lines in each pin; offline: tools/tests/v1097_world.test.lua runs
   each against the real body and checks the replica text against the reference lines).
   V-1097 (v1097_fix) SandstormWeather and TitanstormWave (sandstorm.lua 82-179, titanstorm_wave.lua 74-174; ACE leaves
     both classes) derive the displacement's length every update and its cross+normalized side vector in both spawn and
     move, and the titan wave rotates that vector per lane every update. Those are pure functions of the displacement's
     three components and their results are only read (each lane builds a new point from them; the engine's
     Quaternion:rotate takes the point by value). The replicas keep them per storm object (not saved) for the exact
     components last seen, -0 told from 0; any change, also the wave's in-place normalize and V-609's write-back,
     recomputes. Collision, rays, damage, rng and order are untouched. The file locals the bodies read are copied;
     initialize (pinned) is run on a probe table at install to check the spacing and the wave's speed.
   V-1056 (v1056_fix, a correctness change) CalendarService:convert_to_date and :get_converted_elapsed_time
     (calendar_service.lua 210-236) split with `elapsed_seconds > TIME_DURATIONS[v]`, so exactly one unit was not
     counted in it: 3600 s gave 0 h 60 min, 86400 s 0 d 24 h, and the long form dropped an exact hour. Now `>=`. Server
     only (the calendar is a server service); its callers: the nutrition observer's first-day test (an exact 86400 s
     now counts as a day), ACE's crop details for the farm window (an exactly 24 h crop shows 1 day, not 24 hours),
     the calendar's format_remaining_time (encounter progress in the debug tools), the happiness duration text (its
     only caller is commented out) and get_custom_game_info_command (no caller in stock or ACE). A call with a value
     that is not a number runs the original, which raises as before.
   V-1325 (v1325_fix) HydrologyService:_evaporate_from_water_bodies (hydrology_service.lua 555-560, run by stock and
     ACE _on_tick every 10 game seconds) asks every water body's check_evaporate (water_component.lua 562-572), which
     passes only when the body's last evaporation is EVAPORATION_PERIOD and its last added water EVAPORATION_DELAY
     game seconds back. A full pass also records the earliest time any body can pass both (in memory only): until then
     the pass is skipped. Why that is the stock outcome: every writer of the two stamps in stock, ACE and AOC writes the
     current game time (create, _mark_water_added, evaporate, the old-save fixup), which never moves a body's due time
     earlier while the clock runs forward and no stamp is ahead of it (a pass that reads a stamp ahead of its own time
     publishes nothing); a body created later is due at least max(PERIOD, DELAY) after the pass, and the hint is
     capped there; a body leaving only raises the minimum. The hint is dropped and a full pass runs: at
     start and after a load (memory), when a body is created (_create_water_body_internal, also during a pass: a
     generation check keeps the pass from publishing), when the clock reads earlier than before, when a constant
     changed, when the bodies table or the service is another, and while any method on the path is not a pinned body
     (check_evaporate, create, evaporate (stock, ACE's two, V-1222's wrapper), _mark_water_added (stock, ACE), the
     calendar's get_elapsed_time and get_seconds_since, the creation hook). A skip needs a margin of one game second
     plus a relative 1e-9 before the hint, so floating point rounding cannot move a boundary across it. Not covered:
     code outside those methods that writes a past time straight into a body's _sv stamps (none in stock, ACE, AOC),
     and a clock that steps back and forward again between two passes (the game's tick clock never does).
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1097'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V = {}
local _installed = false
local _c = { storm_updates = 0, lengths_kept = 0, lengths_made = 0, bases_kept = 0, bases_made = 0, lanes_kept = 0, lanes_made = 0,
             splits = 0, exact_units = 0,
             water_passes = 0, passes_skipped = 0, passes_run = 0, bodies_run = 0, bodies_skipped = 0, stamped_now = 0,
             hint_published = 0, hint_unpublished = 0, hint_resets = 0, path_other = 0, clock_back = 0,
             audit_skips = 0, audit_bodies = 0, audit_due = 0, audit_faults = 0,
             delivered_v1097 = 0, delivered_v1056 = 0, delivered_v1325 = 0 }
V.counters = _c
V._cell_active = false
V._audit = false   -- V-1325's cell: every skipped pass checks each body's stock test, reads only
V.on = {}
V.orig = {}

local function _receipt(key, msg, ...)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   local args = { ... }
   pcall(function() log:always('%s DELIVERED #1 ' .. msg, key:upper(), unpack(args)) end)
end
local function _matches(fn, pin)
   return require('patches.thought_icon_guard')._matches(fn, pin)
end
local function _lines(fn, suffix, first, last)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src:sub(-#suffix) == suffix and d.linedefined == first and d.lastlinedefined == last
end
local function _finite(x)
   return type(x) == 'number' and x == x and x > -math.huge and x < math.huge
end

local SS_PATH = 'stonehearth.data.weather.sandstorm.sandstorm'
local TW_PATH = 'stonehearth.data.weather.titanstorm.titanstorm_wave'
local CS_PATH = 'stonehearth.services.server.calendar.calendar_service'
local HS_PATH = 'stonehearth.services.server.hydrology.hydrology_service'
local WC_PATH = 'stonehearth.components.water.water_component'
local SSF, TWF = 'stonehearth/data/weather/sandstorm/sandstorm.lua', 'stonehearth/data/weather/titanstorm/titanstorm_wave.lua'
local CSF, HSF = 'stonehearth/services/server/calendar/calendar_service.lua', 'stonehearth/services/server/hydrology/hydrology_service.lua'
local WCF = 'stonehearth/components/water/water_component.lua'
local AWF, AHF = 'stonehearth_ace/monkey_patches/ace_water_component.lua', 'stonehearth_ace/monkey_patches/ace_hydrology_service.lua'

-- class path, slot, { source suffix, first, last, body hash }
V.PINS97 = {
   { SS_PATH, '_update', { SSF, 82, 98, '9b175e21:951' }, 'ss_update' },
   { SS_PATH, '_spawn_missing_stormicles', { SSF, 100, 125, '2c266735:1673' }, 'ss_spawn' },
   { SS_PATH, '_move_stormicles', { SSF, 127, 179, '25f62946:2426' }, 'ss_move' },
   { TW_PATH, '_update', { TWF, 74, 90, '524330e9:998' }, 'tw_update' },
   { TW_PATH, '_spawn_missing_wavicles', { TWF, 92, 118, 'dc43281b:1863' }, 'tw_spawn' },
   { TW_PATH, '_move_wavicles', { TWF, 120, 174, '45d197f1:2545' }, 'tw_move' },
}
V.PINS97_INIT = { ss = { SSF, 22, 32, 'ef372f3b:663' }, tw = { TWF, 23, 36, 'eb111990:723' } }
V.PIN_ROTATE = { 'radiant/lib/math.lua', 87, 91, 'e28df9e5:329' }
V.PINS56 = {
   short = { CSF, 210, 221, '8174822b:563' },
   long = { CSF, 224, 236, '3e3ae573:610' },
   durations = { CSF, 657, 659, '3a1a3b9e:104' },
}
V.PINS25 = {
   sweep = { HSF, 555, 560, '4c60741d:451' },
   check = { WCF, 562, 572, '0bcb4698:521' },
   create = { WCF, 33, 38, 'c9d61ade:491' },
   elapsed = { CSF, 205, 207, '152aea1f:179' },
   since = { CSF, 263, 266, '831645d0:169' },
   hook = { { AHF, 322, 325, 'b1c5f70a:533' }, { HSF, 810, 840, '91fd4d31:1444' } },
}
-- the two stamp writers' accepted bodies: each writes the current game time
V.WRITERS = {
   evaporate = { { WCF, 574, 584, '09cc3093:440' }, { AWF, 329, 343, 'be1c5512:566' }, { AWF, 329, 343, 'fa4f7ffb:521' } },   -- third: ACE 0.9.6.23b
   mark = { { WCF, 557, 560, '53c292ce:290' }, { AWF, 324, 327, '1b5d12e2:217' } },
}
-- V-1222's wrapper around ACE's pinned evaporate (aoc/patches/v1222_spongerain.lua, V._wrap's closure)
V.PIN_V1222 = { 'aoc/patches/v1222_spongerain.lua', 45, 66 }

------------------------------------------------------------------------------------------------------------ V-1097
local K97 = {}   -- rotate: the pinned radiant.math.rotate_about_y_axis

local function _same(g, x, y, z)
   return g.x == x and g.y == y and g.z == z
      and (x ~= 0 or 1 / x == 1 / g.x) and (y ~= 0 or 1 / y == 1 / g.y) and (z ~= 0 or 1 / z == 1 / g.z)
end
-- the storm object's entry for the displacement's current components; any other components start a new entry
local function _geo(self, d)
   local g = rawget(self, '_aoc_v1097')
   if not g then
      g = { lanes = {} }
      rawset(self, '_aoc_v1097', g)
   end
   local x, y, z = d.x, d.y, d.z
   if g.x == nil or not _same(g, x, y, z) then
      g.x, g.y, g.z, g.len, g.right, g.lanes = x, y, z, nil, nil, {}
   end
   return g
end
local function _kept()
   _receipt('v1097', 'a storm reused the direction geometry it had derived for the same displacement')
end
local function _len(self, d)
   local g = _geo(self, d)
   local l = g.len
   if l then
      _c.lengths_kept = _c.lengths_kept + 1
      _kept()
      return l
   end
   l = d:length()
   g.len = l
   _c.lengths_made = _c.lengths_made + 1
   return l
end
local function _right(self, d)
   local g = _geo(self, d)
   local r = g.right
   if r then
      _c.bases_kept = _c.bases_kept + 1
      _kept()
      return r
   end
   r = d:cross(Point3(0, 1, 0))
   r:normalize()
   g.right = r
   _c.bases_made = _c.bases_made + 1
   return r
end
-- a lane's turned side vector: kept only for the side vector object this storm's entry holds
local function _lane(self, right_vector, degrees)
   local rotate = radiant.math.rotate_about_y_axis
   local g = rawget(self, '_aoc_v1097')
   if rotate ~= K97.rotate or not g or not rawequal(right_vector, g.right) or degrees == 0 then
      return rotate(right_vector, degrees)
   end
   local v = g.lanes[degrees]
   if v then
      _c.lanes_kept = _c.lanes_kept + 1
      return v
   end
   v = rotate(right_vector, degrees)
   g.lanes[degrees] = v
   _c.lanes_made = _c.lanes_made + 1
   return v
end
V._geo, V._len, V._right, V._lane = _geo, _len, _right, _lane

local RaycastLib   -- bound at install: the module both weather files require
V.R97 = {}

-- sandstorm.lua's file locals (9-20) as the three bodies read them
do
local STORMICLE_COUNT = 25
local STORMICLE_SPACING = 10
local STORMICLE_SPEED_PER_STEP = 0.8
local STORMICLE_DESCENT_PER_STEP = 0.225
local DELAY_BEFORE_DESTROY = '20m'  -- Up to how long it takes particles to disperse after all stormicles stop emitting.
local STORMICLE_ENTITY = 'stonehearth:weather:sandstorm:sandstormicle'
local MAX_STEP_HEIGHT = 25
-- initialize's impact cube (22-32, IMPACT_HEIGHT 5) is the install's check of the spacing
V.SS_HALF = { STORMICLE_SPACING / 2, 5, STORMICLE_SPACING / 2 }

-- V-1097: sandstorm.lua 82-98, the length kept
local function SS_update(self)
   self._sv._t = self._sv._t + STORMICLE_SPEED_PER_STEP / _len(self, self._sv._total_displacement)   -- V-1097: kept for the same components
   -- t can go beyond 1, since the center of the storm may have reached the target,
   -- but one of the sides is still on the map. Wait for all stormicles to die.
   self:_spawn_missing_stormicles()
   self:_move_stormicles()
   self:_apply_stormicle_damage()
   if not next(self._sv._stormicles_active) then
      -- All stormicles have left the map. There may still be particles hanging around so give them a moment to disperse.
      self._sv._start_location = nil
      self._sv._total_displacement = nil
      self._sv._t = nil
      self._sv._move_interval:destroy()
      self._sv._move_interval = nil
      self._sv._end_timer = stonehearth.calendar:set_persistent_timer('sandstorm end', DELAY_BEFORE_DESTROY, radiant.bind(self, '_end_sandstorm'))
   end
end
-- V-1097: sandstorm.lua 100-125, the side vector kept
local function SS_spawn(self)
   local terrain_bounds = stonehearth.terrain:get_bounds()
   local center_location = self._sv._start_location + self._sv._total_displacement * self._sv._t
   local right_vector = _right(self, self._sv._total_displacement)   -- V-1097: kept for the same components

   for i = -STORMICLE_COUNT / 2, STORMICLE_COUNT / 2 do
      if not self._sv._stormicles[i] then
         local location = center_location + right_vector * STORMICLE_SPACING * i

         if terrain_bounds:contains(location) then
            location = radiant.terrain.get_point_on_terrain(location)

            local stormicle = radiant.entities.create_entity(STORMICLE_ENTITY)
            local facing = math.atan2(-self._sv._total_displacement.z, self._sv._total_displacement.x) - math.atan2(1, 0)
            if facing < 0 then
               facing = facing + 2 * math.pi
            end
            radiant.terrain.place_entity_at_exact_location(stormicle, location, { facing = facing * 180 / math.pi })

            self._sv._stormicles[i] = stormicle
            self._sv._stormicles_active[i] = true
         end
      end
   end
end
-- V-1097: sandstorm.lua 127-179, the side vector kept
local function SS_move(self)
   local terrain_bounds = stonehearth.terrain:get_bounds()
   local center_location = self._sv._start_location + self._sv._total_displacement * self._sv._t
   local right_vector = _right(self, self._sv._total_displacement)   -- V-1097: kept for the same components
   
   for i = -STORMICLE_COUNT / 2, STORMICLE_COUNT / 2 do
      if self._sv._stormicles[i] and self._sv._stormicles_active[i] then
         local location = center_location + right_vector * STORMICLE_SPACING * i
         
         if terrain_bounds:contains(location) then
            local old_location = radiant.entities.get_world_location(self._sv._stormicles[i])
            location.y = old_location.y

            if RaycastLib.is_sight_blocked_by_terrain_or_building(old_location, location) then
               -- Can't go straight forward.
               -- Can we ascend?
               local upward_location = Point3(location)
               upward_location.y = upward_location.y + MAX_STEP_HEIGHT
               local valid_upward_location
               _physics:walk_line(location, upward_location, function(point)
                     if RaycastLib.is_terrain_or_building(point) then
                        return false
                     else
                        valid_upward_location = point
                        return true
                     end
                  end, 0)
               location = valid_upward_location
            else
               -- We can go straight forward!
               -- Should we be descending too?
               local downward_location = Point3(location)
               downward_location.y = downward_location.y - STORMICLE_DESCENT_PER_STEP
               if not RaycastLib.is_sight_blocked_by_terrain_or_building(location, downward_location) then
                  location = downward_location
               end
            end
         else
            location = nil
         end

         if location then
            radiant.entities.move_to(self._sv._stormicles[i], location)
         else
            -- End of the line. Keep alive, but don't move/damage, and stop emitting new particles.
            self._sv._stormicles_active[i] = nil  -- not false, so the table is empty when none are active
            local effect_list = self._sv._stormicles[i]:get_component('effect_list')
            effect_list:remove_effect(select(2, effect_list:first_effect()))
         end
      end
   end
end
V.R97.ss_update, V.R97.ss_spawn, V.R97.ss_move = SS_update, SS_spawn, SS_move
end

-- titanstorm_wave.lua's file locals (11-21) as the three bodies read them
do
local WAVICLE_COUNT = 25
local WAVICLE_SPACING = 10
local WAVICLE_CURVE_DEGREES = -2
local WAVICLE_SPEED_PER_STEP = 1.6
local WAVICLE_DESCENT_PER_STEP = 0.4
local DELAY_BEFORE_DESTROY = '20m'  -- Up to how long it takes particles to disperse after all wavicle stop emitting.
local WAVICLE_ENTITY = 'stonehearth:weather:titanstorm:wavicle'
local MAX_STEP_HEIGHT = 25
-- initialize's impact cube (23-36, IMPACT_HEIGHT 1) is the install's check of the spacing and the speed
V.TW_HALF = { WAVICLE_SPACING / 2, 1, WAVICLE_SPEED_PER_STEP }

-- V-1097: titanstorm_wave.lua 74-90, the length kept
local function TW_update(self)
   self._sv._t = self._sv._t + WAVICLE_SPEED_PER_STEP / _len(self, self._sv._total_displacement)   -- V-1097: kept for the same components
   -- t can go beyond 1, since the center of the storm may have reached the target,
   -- but one of the sides is still on the map. Wait for all wavicles to die.
   self:_spawn_missing_wavicles()
   self:_move_wavicles()
   self:_apply_wavicle_damage()
   if self._sv._spawned_first and not next(self._sv._wavicles_active) then
      -- All wavicles have left the map. There may still be particles hanging around so give them a moment to disperse.
      self._sv._start_location = nil
      self._sv._total_displacement = nil
      self._sv._t = nil
      self._sv._move_interval:destroy()
      self._sv._move_interval = nil
      self._sv._end_timer = stonehearth.calendar:set_persistent_timer('titanstorm wave end', DELAY_BEFORE_DESTROY, radiant.bind(self, '_end_wave'))
   end
end
-- V-1097: titanstorm_wave.lua 92-118, the side vector and each lane's turn kept
local function TW_spawn(self)
   local terrain_bounds = stonehearth.terrain:get_bounds()
   local center_location = self._sv._start_location + self._sv._total_displacement * self._sv._t
   local right_vector = _right(self, self._sv._total_displacement)   -- V-1097: kept for the same components

   for i = -WAVICLE_COUNT / 2, WAVICLE_COUNT / 2 do
      if not self._sv._wavicles[i] then
         local location = center_location + (_lane(self, right_vector,i*WAVICLE_CURVE_DEGREES)) * WAVICLE_SPACING * i

         if terrain_bounds:contains(location) then
            location = radiant.terrain.get_point_on_terrain(location)

            local wavicle = radiant.entities.create_entity(WAVICLE_ENTITY, { owner = 'titans' })
            local facing = math.atan2(-self._sv._total_displacement.z, self._sv._total_displacement.x) - math.atan2(1, 0)
            if facing < 0 then
               facing = facing + 2 * math.pi
            end
            radiant.terrain.place_entity_at_exact_location(wavicle, location, { facing = facing * 180 / math.pi })

            self._sv._wavicles[i] = wavicle
            self._sv._wavicles_active[i] = true
            self._sv._spawned_first = true
         end
      end
   end
end
-- V-1097: titanstorm_wave.lua 120-174, the side vector and each lane's turn kept
local function TW_move(self)
   local terrain_bounds = stonehearth.terrain:get_bounds()
   local center_location = self._sv._start_location + self._sv._total_displacement * self._sv._t
   local right_vector = _right(self, self._sv._total_displacement)   -- V-1097: kept for the same components
   
   for i = -WAVICLE_COUNT / 2, WAVICLE_COUNT / 2 do
      if self._sv._wavicles[i] and self._sv._wavicles_active[i] then
         local location = center_location + (_lane(self, right_vector,i*WAVICLE_CURVE_DEGREES)) * WAVICLE_SPACING * i
         
         if terrain_bounds:contains(location) then
            local old_location = radiant.entities.get_world_location(self._sv._wavicles[i])
            location.y = old_location.y

            if RaycastLib.is_sight_blocked_by_terrain_or_building(old_location, location) then
               -- Can't go straight forward.
               -- Can we ascend?
               local upward_location = Point3(location)
               upward_location.y = upward_location.y + MAX_STEP_HEIGHT
               local valid_upward_location
               _physics:walk_line(location, upward_location, function(point)
                     if RaycastLib.is_terrain_or_building(point) then
                        return false
                     else
                        valid_upward_location = point
                        return true
                     end
                  end, 0)
               location = valid_upward_location
            else
               -- We can go straight forward!
               -- Should we be descending too?
               local downward_location = Point3(location)
               downward_location.y = downward_location.y - WAVICLE_DESCENT_PER_STEP
               if not RaycastLib.is_sight_blocked_by_terrain_or_building(location, downward_location) then
                  location = downward_location
               end
            end
         else
            location = nil
         end

         if location then
            radiant.entities.move_to(self._sv._wavicles[i], location)
            --debug visualization of position
            --stonehearth.debug_shapes:show_box(location, _radiant.csg.Color4(0, 255, 0, 255), 2500)
         else
            -- End of the line. Keep alive, but don't move/damage, and stop emitting new particles.
            self._sv._wavicles_active[i] = nil  -- not false, so the table is empty when none are active
            local effect_list = self._sv._wavicles[i]:get_component('effect_list')
            effect_list:remove_effect(select(2, effect_list:first_effect()))
         end
      end
   end
end
V.R97.tw_update, V.R97.tw_spawn, V.R97.tw_move = TW_update, TW_spawn, TW_move
end

local function _w97(orig, replica, count)
   return function(self, ...)
      if MPGate.latched_for('v1097_fix') then return orig(self, ...) end
      if count then _c.storm_updates = _c.storm_updates + 1 end
      return replica(self, ...)
   end
end

-- the probe table's impact cube against one built from the copied locals (the pinned initialize, no side effects)
local function _probe(C, pin, half)
   local f = rawget(C, 'initialize')
   local ok, why = _matches(f, pin)
   assert(ok, 'initialize is not the pinned body: ' .. tostring(why))
   local p = { _sv = {} }
   f(p)
   local a, b = p._impact_search_cube, Cube3(Point3.zero):inflated(Point3(half[1], half[2], half[3]))
   assert(a and a.min.x == b.min.x and a.min.y == b.min.y and a.min.z == b.min.z and a.max.x == b.max.x and a.max.y == b.max.y
      and a.max.z == b.max.z, 'the file spacing or speed differs from the copied locals')
end

local function _install1097()
   local plan = {}
   for _, P in ipairs(V.PINS97) do
      local C = radiant.mods.require(P[1])
      assert(type(C) == 'table', P[1] .. ' missing')
      local f = rawget(C, P[2])
      local ok, why = _matches(f, P[3])
      assert(ok, P[2] .. ' is not the pinned body ' .. P[3][1] .. ':' .. P[3][2] .. '-' .. P[3][3] .. ' (read ' .. tostring(why) .. ')')
      plan[#plan + 1] = { C = C, name = P[2], f = f, id = P[4] }
   end
   local okr, whyr = _matches(radiant.math.rotate_about_y_axis, V.PIN_ROTATE)
   assert(okr, 'rotate_about_y_axis is not the pinned body (read ' .. tostring(whyr) .. ')')
   _probe(radiant.mods.require(SS_PATH), V.PINS97_INIT.ss, V.SS_HALF)
   _probe(radiant.mods.require(TW_PATH), V.PINS97_INIT.tw, V.TW_HALF)
   local rl = radiant.mods.require('stonehearth.ai.lib.raycast_lib')
   assert(type(rl) == 'table' and type(rl.is_sight_blocked_by_terrain_or_building) == 'function', 'raycast_lib missing')
   RaycastLib = rl
   K97.rotate = radiant.math.rotate_about_y_axis
   for _, p in ipairs(plan) do
      V.orig[p.id] = p.f
      p.C[p.name] = _w97(p.f, V.R97[p.id], p.name == '_update')
   end
end

------------------------------------------------------------------------------------------------------------ V-1056
local TIMESTEPS = {'day', 'hour', 'minute', 'second'}
local LONG_TIMESTEPS = {'year', 'month', 'day', 'hour'}
local TIME_DURATIONS   -- the calendar's own table, from its pinned get_time_durations

local function _exact(v)
   _c.exact_units = _c.exact_units + 1
   _receipt('v1056', 'a duration of exactly one %s was split as one %s (stock gave none and spilled it into the next unit)', v, v)
end

-- V-1056: calendar_service.lua 210-221 with >=
local function R1056_short(self, elapsed_seconds)
   local values = {}
   for _, v in ipairs(TIMESTEPS) do
      local count = 0
      if elapsed_seconds >= TIME_DURATIONS[v] then   -- V-1056: exactly one unit counts in that unit (stock: >)
         if elapsed_seconds == TIME_DURATIONS[v] then _exact(v) end
         count = math.floor(elapsed_seconds / TIME_DURATIONS[v])
         elapsed_seconds = elapsed_seconds - (count * TIME_DURATIONS[v])
      end
      values[v] = count
   end
   return values
end
-- V-1056: calendar_service.lua 224-236 with >=
local function R1056_long(self)
   local elapsed_seconds = self:get_elapsed_time()
   local values = {}
   for _, v in ipairs(LONG_TIMESTEPS) do
      local count = 0
      if elapsed_seconds >= TIME_DURATIONS[v] then   -- V-1056: exactly one unit counts in that unit (stock: >)
         if elapsed_seconds == TIME_DURATIONS[v] then _exact(v) end
         count = math.floor(elapsed_seconds / TIME_DURATIONS[v])
         elapsed_seconds = elapsed_seconds - (count * TIME_DURATIONS[v])
      end
      values[v] = count
   end
   return values
end
V.R56 = { short = R1056_short, long = R1056_long }

local function _install1056()
   local C = radiant.mods.require(CS_PATH)
   assert(type(C) == 'table', 'CalendarService missing')
   local got = {}
   for _, k in ipairs({ 'short', 'long', 'durations' }) do
      local name = ({ short = 'convert_to_date', long = 'get_converted_elapsed_time', durations = 'get_time_durations' })[k]
      local f = rawget(C, name)
      local ok, why = _matches(f, V.PINS56[k])
      assert(ok, name .. ' is not the pinned body (read ' .. tostring(why) .. ')')
      got[k] = f
   end
   local td = got.durations(nil)
   assert(type(td) == 'table', 'TIME_DURATIONS missing')
   TIME_DURATIONS = td
   V.orig.convert_to_date, V.orig.get_converted_elapsed_time = got.short, got.long
   local short, long = got.short, got.long
   C.convert_to_date = function(self, elapsed_seconds, ...)
      if MPGate.latched_for('v1056_fix') or type(elapsed_seconds) ~= 'number' or type(TIME_DURATIONS.second) ~= 'number' then
         return short(self, elapsed_seconds, ...)
      end
      _c.splits = _c.splits + 1
      return R1056_short(self, elapsed_seconds)
   end
   C.get_converted_elapsed_time = function(self, ...)
      if MPGate.latched_for('v1056_fix') or type(TIME_DURATIONS.second) ~= 'number' then return long(self, ...) end
      _c.splits = _c.splits + 1
      return R1056_long(self)
   end
end

------------------------------------------------------------------------------------------------------------ V-1325
local K25 = {}                 -- the pinned path, bound at install
local W = { T = nil, gen = 0, n = 0 }   -- the hint: T, margin, svc, bodies, P, D, seen, n
local OK_FN = { evaporate = {}, mark = {} }
local BAD_FN = setmetatable({}, { __mode = 'k' })

local function _writer_ok(fn, kind)
   if OK_FN[kind][fn] then return true end
   if type(fn) ~= 'function' or BAD_FN[fn] then return false end
   for _, pin in ipairs(V.WRITERS[kind]) do
      if _matches(fn, pin) then
         OK_FN[kind][fn] = true
         return true
      end
   end
   local P = V.PIN_V1222
   if kind == 'evaporate' and rawget(K25.WC, '_aoc_v1222') == true and _lines(fn, P[1], P[2], P[3]) then
      OK_FN[kind][fn] = true
      return true
   end
   BAD_FN[fn] = true
   return false
end
-- every method a skip relies on is still the pinned one
local function _path_ok(self)
   local WC, cal = K25.WC, stonehearth.calendar
   return rawget(WC, 'check_evaporate') == K25.check and rawget(WC, 'create') == K25.create
      and _writer_ok(rawget(WC, 'evaporate'), 'evaporate') and _writer_ok(rawget(WC, '_mark_water_added'), 'mark')
      and cal ~= nil and cal.get_elapsed_time == K25.elapsed and cal.get_seconds_since == K25.since
      and self._create_water_body_internal == K25.hook
end
V._path_ok = _path_ok

local function _pass_begin(self)
   W.T = nil
   local p = { gen = W.gen, n = 0, hit = 0, T = math.huge, ok = false, bodies = self._sv._water_bodies }
   local c = stonehearth.constants
   local h = type(c) == 'table' and c.hydrology
   if type(h) == 'table' and type(p.bodies) == 'table' and getmetatable(p.bodies) == nil and _path_ok(self) then
      p.P, p.D, p.s0 = h.EVAPORATION_PERIOD, h.EVAPORATION_DELAY, stonehearth.calendar:get_elapsed_time()
      p.ok = _finite(p.P) and p.P > 0 and _finite(p.D) and p.D > 0 and _finite(p.s0)
   end
   return p
end
-- after check_evaporate: the earliest time this body passes both of its tests (a stamp ahead of the pass's time, left
-- by a clock that went back, could later be rewritten lower: no hint then)
local function _pass_body(p, water_component)
   p.n = p.n + 1
   if not p.ok then return end
   local sv = water_component._sv
   local e, a = sv._last_evaporation_time, sv._last_added_time
   if _finite(e) and _finite(a) and e <= p.s0 and a <= p.s0 then
      if e == p.s0 then p.hit = p.hit + 1 end
      local due = math.max(e + p.P, a + p.D)
      if due < p.T then p.T = due end
   else
      p.ok = false
   end
end
local function _pass_end(self, p)
   _c.passes_run = _c.passes_run + 1
   _c.bodies_run = _c.bodies_run + p.n
   _c.stamped_now = _c.stamped_now + p.hit
   if not p.ok or p.gen ~= W.gen or not rawequal(self._sv._water_bodies, p.bodies) then
      _c.hint_unpublished = _c.hint_unpublished + 1
      return
   end
   -- a body created after this pass is due at least max(PERIOD, DELAY) after it
   local cap = p.s0 + math.max(p.P, p.D)
   local T = p.T < cap and p.T or cap
   W.T, W.margin = T, 1 + 1e-9 * math.abs(T)
   W.svc, W.bodies, W.P, W.D, W.seen, W.n = self, p.bodies, p.P, p.D, p.s0, p.n
   _c.hint_published = _c.hint_published + 1
end

-- V-1325: hydrology_service.lua 555-560, the same pass recording the earliest time any body can evaporate
local function R1325(self)
   local pass = _pass_begin(self)
   for id, entity in pairs(self._sv._water_bodies) do
      local water_component = entity:add_component('stonehearth:water')
      water_component:check_evaporate()
      _pass_body(pass, water_component)   -- V-1325: reads this body's two stamps
   end
   _pass_end(self, pass)
end
V.R25 = R1325
V.W = W

-- the time now when this pass may be skipped
local function _skip_now(self)
   local T = W.T
   if T == nil then return nil end
   if not rawequal(W.svc, self) or not rawequal(self._sv._water_bodies, W.bodies) then
      W.T = nil
      return nil
   end
   if not _path_ok(self) then
      _c.path_other = _c.path_other + 1
      W.T = nil
      return nil
   end
   local h = stonehearth.constants.hydrology
   if h.EVAPORATION_PERIOD ~= W.P or h.EVAPORATION_DELAY ~= W.D then
      W.T = nil
      return nil
   end
   local now = stonehearth.calendar:get_elapsed_time()
   if not _finite(now) or not (now >= W.seen) then
      _c.clock_back = _c.clock_back + 1
      W.T = nil
      return nil
   end
   W.seen = now
   if now + W.margin < T then return now end
   return nil
end

-- the cell's check on a skipped pass: check_evaporate's two tests on every body, reads only
local function _audit(self)
   _c.audit_skips = _c.audit_skips + 1
   local cal = stonehearth.calendar
   for _, entity in pairs(self._sv._water_bodies) do
      _c.audit_bodies = _c.audit_bodies + 1
      local wc = entity:is_valid() and entity:get_component('stonehearth:water')
      if wc and not (cal:get_seconds_since(wc._sv._last_evaporation_time) < W.P)
            and not (cal:get_seconds_since(wc._sv._last_added_time) < W.D) then
         _c.audit_due = _c.audit_due + 1
      end
   end
end

local function W1325(orig)
   return function(self, ...)
      if MPGate.latched_for('v1325_fix') then return orig(self, ...) end
      _c.water_passes = _c.water_passes + 1
      local now = _skip_now(self)
      if now then
         _c.passes_skipped = _c.passes_skipped + 1
         _c.bodies_skipped = _c.bodies_skipped + W.n
         if V._audit and not pcall(_audit, self) then _c.audit_faults = _c.audit_faults + 1 end
         if W.n > 0 then
            _receipt('v1325', 'an evaporation pass over %d water bodies was skipped: none can evaporate for %.0f more game seconds', W.n, W.T - now)
         end
         return
      end
      return R1325(self, ...)
   end
end
-- a body that enters the set ends the hint before it is published, also when it is made during a pass
local function H1325(orig)
   return function(self, ...)
      if MPGate.latched_for('v1325_fix') then return orig(self, ...) end
      W.gen = W.gen + 1
      if W.T ~= nil then
         W.T = nil
         _c.hint_resets = _c.hint_resets + 1
      end
      return orig(self, ...)
   end
end

local function _install1325()
   local HS, WC, CS = radiant.mods.require(HS_PATH), radiant.mods.require(WC_PATH), radiant.mods.require(CS_PATH)
   assert(type(HS) == 'table' and type(WC) == 'table' and type(CS) == 'table', 'hydrology, water or calendar class missing')
   local function pinned(C, name, pin)
      local f = rawget(C, name)
      local ok, why = _matches(f, pin)
      assert(ok, name .. ' is not the pinned body ' .. pin[1] .. ':' .. pin[2] .. '-' .. pin[3] .. ' (read ' .. tostring(why) .. ')')
      return f
   end
   local P = V.PINS25
   local sweep = pinned(HS, '_evaporate_from_water_bodies', P.sweep)
   local hook, why = rawget(HS, '_create_water_body_internal'), nil
   local hook_ok = false
   for _, pin in ipairs(P.hook) do
      local ok, w = _matches(hook, pin)
      if ok then hook_ok = true; break end
      why = w
   end
   assert(hook_ok, '_create_water_body_internal is not a pinned body (read ' .. tostring(why) .. ')')
   K25.WC = WC
   K25.check = pinned(WC, 'check_evaporate', P.check)
   K25.create = pinned(WC, 'create', P.create)
   K25.elapsed = pinned(CS, 'get_elapsed_time', P.elapsed)
   K25.since = pinned(CS, 'get_seconds_since', P.since)
   assert(_writer_ok(rawget(WC, 'evaporate'), 'evaporate'), 'evaporate is not an accepted body')
   assert(_writer_ok(rawget(WC, '_mark_water_added'), 'mark'), '_mark_water_added is not an accepted body')
   local h = stonehearth.constants and stonehearth.constants.hydrology
   assert(type(h) == 'table' and _finite(h.EVAPORATION_PERIOD) and h.EVAPORATION_PERIOD > 0 and _finite(h.EVAPORATION_DELAY)
      and h.EVAPORATION_DELAY > 0, 'the evaporation constants are not positive numbers')
   V.orig.sweep, V.orig.create_body = sweep, hook
   HS._evaporate_from_water_bodies = W1325(sweep)
   HS._create_water_body_internal = H1325(hook)
   K25.hook = HS._create_water_body_internal
end

------------------------------------------------------------------------------------------------------------ install
local TEXT = {
   v1097_fix = 'a sandstorm or titanstorm wave keeps its direction geometry (length, side vector, each lane\'s turn) while its displacement is unchanged; same storms',
   v1056_fix = 'the calendar splits a duration of exactly one unit into that unit (1 hour, not 60 minutes)',
   v1325_fix = 'the evaporation pass is skipped while no water body can evaporate yet (hint in memory; a full pass at start, after a new body and on any unpinned path); same evaporation',
}

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1097_fix', 'v1056_fix', 'v1325_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local INSTALL = { v1097_fix = _install1097, v1056_fix = _install1056, v1325_fix = _install1325 }
   for _, k in ipairs(keys) do
      if radiant.util.get_config(k, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      else
         local ok, err = pcall(INSTALL[k])
         if ok then
            V.on[k] = true
            log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
         else
            log:always('PATCH %s SKIPPED err=%s', k, tostring(err))
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('v1097', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1097_fix', 'v1056_fix', 'v1325_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   o.hint = W.T ~= nil and 1 or 0
   o.hint_bodies = W.n
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 062f4080
