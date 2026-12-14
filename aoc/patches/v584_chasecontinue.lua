--[[
   V-584 (gate v584_fix, default ON since 2026-09-11 after the batch151 fix/control cells; kill switch
   mods.aoc.v584_fix=false; blue contract 2026-09-11, G-913 round 4; G-917 correction 2026-09-11): stock ChaseEntity:run
   (ai/actions/chase_entity_action.lua:277-399) follows a partial path (older target positions
   still in the history) and, when the mover arrives, asks _try_recalculate_path (:142-154) for a
   continuation. The arrival callback (:350-366) only tests the returned path for truthiness
   (:356) and never assigns it, so the next mover (:347) is built on the OLD self._path: the
   chaser re-walks its previous partial path instead of the continuation the search returned.

   Fix: a wrapper on the live class's run (MPGate.latched() first -> shipped) whose body is the
   shipped :277-399 line for line except for three ownership additions the contract names:
     - a private run token per run (a new run retires the previous one; live() is the token
       being active AND still the instance's current token);
     - a per-mover iteration identity with an arrived latch: arrival runs only for the live run,
       the current mover and a first arrival; it latches before the search, re-checks the owner
       after the search and, on a found continuation, assigns it to self._path before the next
       mover is built (the returned path is assigned whether it aliases the current one or not);
     - abort, unstick, pursuing and grid-location callbacks bind their exact mover/run and are
       inert for a stale one; loop and suspend require the live token; the final cleanup runs
       only while this run still owns the current run;
     - the suspend after mover:start is taken only while that mover has NOT arrived yet: the Lua
       FollowPath delivers rrived synchronously from start when the entity already stands at the
       stop point (ai/lib/follow_path.lua:63-65); after such an arrival on a partial path the
       continuation is assigned, finished is still false and nothing would ever resume the thread.
   destroy (ChaseEntity is radiant.class, commons.lua:29: the user body stays in the destroy slot;
   an unclasslib class would carry it in __user_destroy -- the slot is resolved, never assumed) is
   wrapped to invalidate the token BEFORE the shipped body, so a native stop fault
   propagates with the token already dead and self._mover retained as owner debt (no retry).
   Search order, producers, min distance, leash, stop distance, speed, posture/effect, pursuing
   path and initial mover timing are the shipped lines. Unknown class/dependency shapes keep the
   shipped bodies with one SKIPPED row; multiplayer runs the shipped bodies.

   Mover identity is compared with rawequal (2026-09-19 player report, release-949 x64: "No such operator
   defined" at :176 as an ogre fight ended). With mods.stonehearth.use_cpp_follow_path (the default) FollowPath is
   the native luabind class _radiant.sim.FollowPath (ai/lib/follow_path.lua:2-3); `~=` between two DIFFERENT
   native movers (a late callback of the previous mover after the next one was built) reaches luabind's __eq,
   which has no operator== for FollowPath and throws. The same object and nil never reach the metamethod, which is
   why the cells (one mover at a time) and every non-stale callback were silent. rawequal asks the identity
   question without a metamethod; the stale callback is then counted and ignored as intended.

   One bounded `V584 DELIVERED #1` receipt the first time a natural arrival assigns a found
   continuation the shipped body would have dropped; cell provenance (the global flag or an
   instance the harness marked _aoc_v584_cell) goes to cell_continuations. V584._observer is a
   cell-only hook (mover built, continuation assigned), nil in product.
]]

local MPGate = require 'lib.mp_gate'

local V584 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v584'))
local _installed = false
local _c = { runs = 0, movers = 0, arrivals = 0, stale_callbacks = 0, continuations = 0, cell_continuations = 0, finished_no_path = 0, destroys = 0, delivered = 0, delegated_mp = 0 }
V584.counters = _c
V584._cell_active = false
V584._observer = nil   -- cell-only observer(kind, self, path, mover); nil in product; errors never escape

-- The observer runs inside live ai threads (every chase in the world while a cell has it set):
-- it receives the instance so the cell can ignore foreign runs, and a fault in it is swallowed.
local function _observe(kind, self, path, mover)
   local ob = V584._observer
   if ob then
      pcall(ob, kind, self, path, mover)
   end
end

local SRC = 'chase_entity_action'
local FollowPath = nil   -- bound at install from the same module the shipped action requires

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- Replica of ChaseEntity:run (:277-399) with the run token, the mover identity/arrived latch
-- and the continuation assignment. `self` is the live action instance.
function V584._run(self, ai, entity, args)
   local previous = self._aoc_v584_run_token
   if previous then
      previous.active = false   -- a new run on the same instance retires the old one
   end
   local token = { active = true }
   self._aoc_v584_run_token = token
   local function live()
      return token.active and self._aoc_v584_run_token == token
   end
   _c.runs = _c.runs + 1
   -- Cell provenance: the harness marks its own instance; the global flag serves the offline test.
   local cell_owned = V584._cell_active or self._aoc_v584_cell == true

   local parent = radiant.entities.get_parent(entity)
   if parent ~= radiant.entities.get_root_entity() then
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

   self._is_suspended = false
   self._log:info('chase entity run (towards %s)', args.target)
   ai:set_debug_progress('run towards ' .. tostring(args.target))
   self._speed = radiant.entities.get_world_speed(entity)
   local finished = false

   ai:set_status_text_key('stonehearth:ai.actions.status_text.chase_entity', { target = args.target })

   if args.grid_location_changed_cb then
      -- trace entity location before checking early exit, so that we fire the callback at least once
      self._trace_entity = radiant.entities.trace_grid_location(self._entity, 'chase entity')
         :on_changed(function()
               if not live() then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               local stop = args.grid_location_changed_cb(self._entity, args.target)
               if not live() then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               if stop then
                  finished = true
                  if self._mover then
                     self._mover:stop()
                     if self._is_suspended then
                        self._is_suspended = false
                        ai:resume('grid location changed callback requested stop')
                     end
                  end
               end
            end)
         :push_object_state()
   end

   if not finished then
      finished = not self:_should_start(entity, args)
   end

   if not finished then
      assert(not self._posture_listener, 'posture listener already exists on ChaseEntity run')
      assert(not self._speed_listener, 'speed listener already exists on ChaseEntity run')
      self._posture_listener = radiant.events.listen(entity, 'stonehearth:posture_changed', self, self._on_posture_changed)
      self._speed_listener = radiant.events.listen(entity, 'stonehearth:attribute_changed:speed', self, self._on_speed_changed)
      self:_start_run_effect(entity)
   end

   while not finished and live() do
      if self:_path_is_outside_leash(self._path) then
         ai:abort('path is outside leash')
         break
      end

      local is_partial_path = next(self._target_location_history) ~= nil
      local stop_distance = is_partial_path and 0 or args.stop_distance
      local move_on_current_gameloop = false

      -- if there was a delay resuming the ai thread after finding a new path, make up for it by moving
      -- on the current gameloop to avoid hitching
      if self._mover_stop_time and self._mover_stop_time ~= radiant.gamestate.now() then
         move_on_current_gameloop = true
      end

      -- One identity per mover: callbacks of an older mover are inert, arrival latches once.
      -- V-1213: the callbacks reach their mover through a weak slot, never as an upvalue. The native FollowPath keeps
      -- its callbacks, so a callback holding the mover made a cycle the collector never broke: every mover leaked
      -- with its path. While the mover is current, self._mover holds it.
      local iteration = { arrived = false }
      local slot = setmetatable({}, { __mode = 'v' })
      local function current()
         local m = slot.m
         return m ~= nil and rawequal(self._mover, m)
      end
      local mover
      _c.movers = _c.movers + 1

      -- we want to ai:execute('stonehearth:follow_path'), but need the ability to terminate the move early
      mover = FollowPath(entity, self._speed, self._path)
         :set_stop_distance(stop_distance)
         :set_move_on_current_gameloop(move_on_current_gameloop)
         :set_arrived_cb(function()
               if not live() or not current() or iteration.arrived then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               iteration.arrived = true
               _c.arrivals = _c.arrivals + 1
               if is_partial_path then
                  -- we only recalculate the path if the target moves.
                  -- if it stopped when there was no direct path, try one last time to reach it.
                  local found_path = self:_try_recalculate_path()
                  if not live() or not current() then
                     _c.stale_callbacks = _c.stale_callbacks + 1
                     return   -- the run was destroyed or replaced during the search
                  end
                  -- we're done if no path could be found. let start_thinking find an a_star path or new target.
                  finished = not found_path
                  if found_path then
                     -- V-584: the shipped :356 only tested found_path; the next mover then re-walked
                     -- the old self._path. The continuation is the path the next mover follows.
                     self._path = found_path
                     _observe('continuation', self, found_path, slot.m)
                     if cell_owned then
                        _c.cell_continuations = _c.cell_continuations + 1
                     else
                        _c.continuations = _c.continuations + 1
                        if _c.delivered == 0 then
                           _c.delivered = 1
                           log:always('V584 DELIVERED #1 chase continuation assigned for %s: the next mover follows the found path instead of the old partial path', tostring(entity))
                        end
                     end
                  else
                     _c.finished_no_path = _c.finished_no_path + 1
                  end
               else
                  -- path was complete and mover finished. yay!
                  finished = true
               end
               self._log:info('mover stopped', self._entity)
               if self._is_suspended then
                  self._is_suspended = false
                  ai:resume('mover stopped')
               end
            end)
         :set_aborted_cb(function(reason)
               if not live() or not current() then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               self._log:info('mover aborted - %s', tostring(reason))
               ai:abort('chase_entity mover aborted - ' .. tostring(reason))
            end)
         :set_unstick_cb(function()
               if not live() or not current() then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               stonehearth.physics:unstick_entity(entity)
            end)
         :set_pursuing_changed_cb(function()
               if not live() or not current() then
                  _c.stale_callbacks = _c.stale_callbacks + 1
                  return
               end
               if self._mover then
                  local points = self._mover:get_path_points()
                  local index = self._mover:get_current_path_index()
                  local stop_index = self._mover:get_stop_index()
                  entity:add_component('stonehearth:pathfinder')
                           :set_current_path(points, index, stop_index)
               end
            end)
      slot.m = mover
      _observe('mover', self, self._path, mover)
      self._mover = mover

      self._log:debug('starting mover', self._entity);
      self._mover:start()

      -- don't suspend the thread if the mover finished immediately (we arrived before starting)
      -- G-917: nor after a synchronous arrival on a partial path (the continuation is assigned,
      -- finished is false, no resume would follow): the loop builds the next mover instead.
      if not finished and not iteration.arrived and live() then
         self._log:detail('suspending ai while waiting for mover', self._entity)
         self._is_suspended = true
         ai:suspend('waiting for mover to stop')
         self._log:detail('ai resumed', self._entity)
      end
   end

   -- Destroy all traces when we're done.
   -- Don't wait for the stop which is called when the entire compound action is finished.
   -- Only while this run still owns the instance: a same-instance restart must not lose its run.
   if live() then
      self:destroy()
   end
end

-- Wraps run and destroy on the live class; exposed for the offline test. `follow_path` is the
-- FollowPath the shipped action was built against (the same module).
function V584._wrap(C, follow_path)
   assert(type(C) == 'table', 'ChaseEntity missing')
   assert(rawget(C, '_aoc_v584') == nil, 'already patched')
   assert(follow_path ~= nil, 'FollowPath dependency missing')
   local old_run = _pin(C.run, 'run', 277, 399)
   -- radiant.class (commons.lua:29) keeps the user destroy under destroy; unclasslib would rename
   -- it to __user_destroy behind a dispatcher. Resolve the slot the live class actually uses.
   local slot = (type(rawget(C, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
   local old_destroy = _pin(rawget(C, slot), slot, 451, 467)
   -- The bodies the replica calls, in the shapes it was written against.
   _pin(C._try_recalculate_path, '_try_recalculate_path', 142, 154)
   _pin(C._should_start, '_should_start', 401, 418)
   _pin(C._start_run_effect, '_start_run_effect', 420, 428)
   _pin(C._path_is_outside_leash, '_path_is_outside_leash', 237, 245)
   _pin(C.stop, 'stop', 442, 449)
   _pin(C._destroy_mover, '_destroy_mover', 491, 496)
   FollowPath = follow_path
   C._aoc_v584 = true
   C.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_run(self, ai, entity, args)
      end
      return V584._run(self, ai, entity, args)
   end
   C[slot] = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_destroy(self, ...)
      end
      _c.destroys = _c.destroys + 1
      local token = self._aoc_v584_run_token
      if token then
         token.active = false   -- before the shipped body: a throwing native stop leaves the token dead
      end
      return old_destroy(self, ...)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.chase_entity_action')
   local follow_path = radiant.mods.require('stonehearth.ai.lib.follow_path')
   V584._wrap(C, follow_path)
end

function V584.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v584_fix', true) ~= true then
      log:always('PATCH v584_fix SKIPPED (kill switch mods.aoc.v584_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v584_fix %s', ok and 'INSTALLED (chase continuation: the found path is assigned before the next mover; run/mover generations guard stale callbacks; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v584', _c) end)
   end
end

return V584
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f17e8319
