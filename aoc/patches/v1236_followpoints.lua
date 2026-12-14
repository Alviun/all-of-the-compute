--[[
   V-1236 ACE's walk reads its path points once per mover (gate v1236_fix, default on; kill switch
   mods.aoc.v1236_fix=false; server; ACE only; MP runs ACE's body via lib.mp_gate).

   ACE's FollowPathAction:run (monkey_patches/ace_follow_path_action.lua:18-174) builds pursuing_changed_cb (:88-125),
   which the native mover calls at every step the walker takes. It calls self._mover:get_path_points(), which builds a
   new Lua table with a new Point3 for every point of the whole path, to read the two points around the current index
   and hand the table to set_current_path. A path of n points costs n such tables. Measured on Cyber's 105-citizen
   save (CR-489, cells_fix_20261119_083911): 1.77 % of the server thread's work in that callback alone.

   Fix: _replica below is ACE's run line for line (generated from the file, pinned by body hash) except that the
   callback keeps the points each mover read in _points_of, a table weak by mover, and reads them again only for
   another mover. The path of a FollowPath never changes after it is made (a new path is a new mover), and nothing
   writes into the table (the ladder check reads two points; set_current_path copies, or with R-191 keeps a
   reference). The mover must not be held from the callback: the native mover holds the callback through the
   registry, so an upvalue holding the mover is a cycle the collector never frees (0.97.6-0.97.8 kept every walk's
   mover, points and callbacks that way: 33 -> 5,090 in 25 minutes on Sumter, heap census 2026-11-22). Install
   order: before V-869, whose outer wrapper then wraps this run (it accepts it through the _aoc_v1236 marker and the
   ACE body pinned here).
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

-- ACE's file locals (ace_follow_path_action.lua:1-16), the same modules
local build_util = require 'stonehearth.lib.build_util'
local FollowPath = require 'stonehearth.ai.lib.follow_path'
local Path = _radiant.sim.Path
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('follow_path'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local exists_in_world = radiant.entities.exists_in_world
local get_parent = radiant.entities.get_parent
local get_root_entity = radiant.entities.get_root_entity
local get_world_speed = radiant.entities.get_world_speed
local get_posture = radiant.entities.get_posture
local MAX_SIGNIFICANT_PATH_LENGTH = 1000  -- All distances above this are insignificant.

local V = {}
local vlog = require('lib.quiet_log').wrap(radiant.log.create_logger('v1236'))
V.PIN = { 'stonehearth_ace/monkey_patches/ace_follow_path_action.lua', 18, 174, '3e81679a:7601' }
local _installed, _wrapped = false, false
local _c = { runs = 0, fetched = 0, reused = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _ace_run = nil
-- the points each mover read, weak by mover so that a stopped mover is freed as in ACE's body
local _points_of = setmetatable({}, { __mode = 'k' })
V._points_of = _points_of

-- ACE's run, ace_follow_path_action.lua:18-174 (the only change is marked AOC V-1236)
local function _replica(self, ai, entity, args)
   local parent = get_parent(entity)

   if parent ~= get_root_entity() then
      local mount_component = parent and parent:get_component('stonehearth:mount')
      local user = mount_component and mount_component:get_user()
      if entity == user then
         log:error('%s auto dismounting from %s', entity, parent)
         mount_component:dismount()
      else
         log:error('%s cannot follow path because it is not a child of the root entity; parent = %s', tostring(entity), tostring(parent))
         ai:abort('cannot follow path because entity is not a child of the root entity')
      end
   end

   local path = args.path

   log:detail('following path: %s', path)
   if path:is_empty() then
      log:detail('path is empty. returning')
      return
   end

   local pathfinder_component = entity:add_component('stonehearth:pathfinder')
   local speed = get_world_speed(entity)
   local arrived = false
   self._is_suspended = false

   local arrived_fn = function()
      arrived = true
      if self._is_suspended then
         self._is_suspended = false
         ai:resume('mover finished')
      end
   end

   local aborted_fn = function(message)
      log:detail('mover aborted (path may no longer be traversable)')
      ai:abort('follow_path mover aborted reason: ' .. tostring(message))
   end

   local unstick_cb = function()
      stonehearth.physics:unstick_entity(entity)
   end

   -- see if the path from prev_point to next_point overlaps a ladder
   local get_ladder_normal = function(prev_point, next_point)
      -- prev_point.y may be > or < next_point.y.  construct_cube3 will work
      -- for either case (the Cube3 constructor will not)
      local cube = _radiant.csg.construct_cube3(prev_point, next_point + Point3(1, 0, 1), 0)
      local entities = radiant.terrain.get_entities_in_cube(cube)
      for id, entity in pairs(entities) do
         local ladder = entity:get_component('stonehearth:ladder')
         if ladder then
            return ladder:get_normal()
         elseif entity:get_component('vertical_pathing_region') then
            -- if there's a vertical_pathing_region component, try to get the normal from the entity's facing
            local rotation = 0
            -- recursively check up until the root entity, adding facing at every step
            while entity and entity ~= radiant.entities.get_root_entity() do
               rotation = rotation + entity:add_component('mob'):get_facing()
               entity = get_parent(entity)
            end

            return build_util.rotation_to_normal(rotation)
         end
      end 
      return false;
   end

   -- AOC V-1236: the mover's path is fixed for its life, so its points are read once per mover (get_path_points()
   -- builds a new table of new Point3 for the whole path on every call); kept weak by mover, never in an upvalue
   local pursuing_changed_cb = function()
      if self._mover then
         local points = _points_of[self._mover]
         if points == nil then
            points = self._mover:get_path_points()
            _points_of[self._mover] = points
            _c.fetched = _c.fetched + 1
         else
            _c.reused = _c.reused + 1
         end
         local index = self._mover:get_current_path_index()
         local stop_index = self._mover:get_stop_index()

         local posture_override = nil
         local last_point, next_point = points[index-1], points[index]

         if next_point and last_point then
            -- if we're moving directly up or down and are standing on a 
            -- ladder, switch our posture to stonehearth:climb_ladder_*
            if next_point.x == last_point.x and
               next_point.z == last_point.z and
               math.abs(next_point.y - last_point.y) == 1 then
               local normal = get_ladder_normal(next_point, last_point)
               if normal then
                  local degrees = build_util.normal_to_rotation(normal:scaled(-1))
                  radiant.entities.turn_to(entity, degrees)
                  if next_point.y > last_point.y then
                     posture_override = 'stonehearth:climb_ladder_up'
                  else
                     posture_override = 'stonehearth:climb_ladder_down'
                  end
               end
            end
         end
         
         if posture_override ~= self._posture_override then
            if self._posture_override then
               self._posture_component:unset_posture(self._posture_override)
            end
            if posture_override then
               self._posture_component:set_posture(posture_override)
            end
            self._posture_override = posture_override
         end
         pathfinder_component:set_current_path(points, index, stop_index)
      end
   end

   self._mover = FollowPath(entity, speed, path)
                     :set_stop_distance(args.stop_distance)
                     :set_arrived_cb(arrived_fn)
                     :set_aborted_cb(aborted_fn)
                     :set_unstick_cb(unstick_cb)
                     :set_pursuing_changed_cb(pursuing_changed_cb)
                     :start()

   pathfinder_component:set_mover(self._mover)

   if args.grid_location_changed_cb then
      -- trace entity location before checking early exit, so that we fire the callback at least once
      self._grid_location_trace = radiant.entities.trace_grid_location(entity, 'chase entity')
         :on_changed(function()
               local stop = args.grid_location_changed_cb()
               if stop then
                  if self._mover then
                     self._mover:stop()
                     log:debug('grid location changed callback requested stop')
                  end
                  arrived_fn()
               end
            end)
         :push_object_state()
   end

   if arrived then
      log:detail('mover finished synchronously because entity is already at destination')
   else
      self._posture = get_posture(entity)
      self._posture_listener = radiant.events.listen(entity, 'stonehearth:posture_changed', self, self._on_posture_changed)

      self._animation_mood = self:_get_animation_mood(entity)
      self._mood_listener = radiant.events.listen(entity, 'stonehearth:mood_changed', self, self._on_mood_changed)

      self._speed_listener = radiant.events.listen(entity, 'stonehearth:attribute_changed:speed', self, self._on_speed_changed)
      self:_start_move_effect()

      pursuing_changed_cb()
      self._is_suspended = true
      ai:suspend('waiting for mover to finish')
   end

   -- stop isn't called until all actions in a compound action finish, so stop the effect here now
   self:stop(ai, entity, args)
end

V._replica = _replica

function V._run(self, ai, entity, args)
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return _ace_run(self, ai, entity, args)
   end
   _c.runs = _c.runs + 1
   if _c.delivered == 0 and _c.reused > 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() vlog:always('V1236 DELIVERED #1 a walk read its path points once instead of at every step') end)
   end
   return _replica(self, ai, entity, args)
end

function V._install(F)
   assert(type(F) == 'table', 'FollowPathAction missing')
   assert(rawget(F, '_aoc_v1236') == nil, 'already patched')
   assert(rawget(F, '_aoc_v869') == nil, 'V-869 already wraps run: V-1236 must install first')
   local live = rawget(F, 'run')
   local ok, why = TIG._matches(live, V.PIN)
   assert(ok, 'run is not ACE\'s pinned body: ' .. tostring(why))
   _ace_run = live
   rawset(F, '_aoc_v1236', true)
   rawset(F, '_aoc_v1236_ace_run', live)
   rawset(F, '_aoc_v1236_run', V._run)
   rawset(F, 'run', V._run)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      vlog:always('PATCH v1236_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1236_fix', true) == false then
      vlog:always('PATCH v1236_fix SKIPPED (kill switch mods.aoc.v1236_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.ai.actions.follow_path_action')) end)
   _wrapped = ok
   if not ok then
      vlog:always('PATCH v1236_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1236', _c) end)
   vlog:always('PATCH v1236_fix INSTALLED (a walk reads its path points once per mover instead of at every step; MP runs ACE\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 076fa0d4
