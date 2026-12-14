--[[
   V-453 host cell on demand (route aoc:drive_v453 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). The REAL stock GetPrimaryTarget class on a
   disposable citizen whose own ai thread is parked in a cell-owned hold action (the component
   stays intact), a REAL combat_state primary target (stonehearth.combat:set_primary_target,
   whose async primary_target_changed event is the real listener carrier), REAL sight
   (radiant.entities.can_see through the citizen's sensor) and the real one-game-loop delay. An
   ai shell plays the ai: its clear_think_output stops the action synchronously, exactly what
   the real ai does when the frame drops.
     setup    the three citizens, the hold, the primary target T1 -- nothing thinks yet: the sight
              sensor registers freshly placed citizens on a later loop (batch152: the deferred
              first update ran before T1 was visible, produced nothing and left nothing to clear)
     start    (a later call) instance A: start_thinking (output arrives on the next loop);
              instance B: a shell whose FIRST set_think_output stops the action inside the
              initial update (init-set-stop)
     probe    (a later call) A produced one output and is ready; B: shipped leaves a listener in
              the stopped instance (:21 assigns after stop nil'ed it), the fix leaves none; then A
              is retargeted to T2 (the real async event)
     result   (a later call) A's retarget ran the reentrant clear -> stop: shipped writes once
              more into the stopped ai and leaves _ready true; the fix writes nothing
     cleanup  stop both, clear the primary target, release the hold, destroy the three citizens
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local fx = {}

local Hold = radiant.class()
Hold.name = 'aoc v453 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v453 cell hold')
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

-- The ai shell: clear_think_output stops the action synchronously (mode 'stop'); with
-- stop_on_first_set the first set_think_output stops it (the init-set-stop shape).
local function _shell(action, entity, opts)
   local ai = { sets = 0, clears = 0, stopped = 0, sets_after_stop = 0, aborts = 0 }
   function ai:set_think_output(o)
      self.sets = self.sets + 1
      if self.stopped > 0 then self.sets_after_stop = self.sets_after_stop + 1 end
      if opts and opts.stop_on_first_set and self.stopped == 0 then
         self.stopped = self.stopped + 1
         action:stop_thinking(self, entity, {})
      end
   end
   function ai:clear_think_output()
      self.clears = self.clears + 1
      if self.stopped == 0 then
         self.stopped = self.stopped + 1
         action:stop_thinking(self, entity, {})
      end
   end
   function ai:abort(why) self.aborts = self.aborts + 1 end
   return ai
end

local function _citizen(pos)
   local pop = stonehearth.population:get_population('player_1')
   local c = pop:create_new_citizen()
   radiant.terrain.place_entity(c, pos)
   return c
end

function CELL.setup(arg)
   local V = require 'patches.v453_targetepoch'
   local ok, r = pcall(function()
      local out = {}
      local C = radiant.mods.require('stonehearth.ai.actions.combat.get_primary_target_action')
      fx.C = C
      local d = debug.getinfo(C.start_thinking, 'S')
      out.wrapper_n = d.short_src:find('v453_targetepoch', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('get_primary_target_action', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 20, tonumber(arg and arg.dz) or 20)
      fx.who = _citizen(origin)
      fx.t1 = _citizen(_ground(origin, 3, 0))
      fx.t2 = _citizen(_ground(origin, 0, 3))
      -- park the observer's own ai thread; the component stays intact
      local aic = fx.who:get_component('stonehearth:ai')
      if aic then
         aic:add_custom_action(Hold)
         fx.hold_added = true
      end
      out.hold_added = fx.hold_added and 1 or 0
      stonehearth.combat:set_primary_target(fx.who, fx.t1)
      out.target_set = (stonehearth.combat:get_primary_target(fx.who) == fx.t1) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.start()
   local ok, r = pcall(function()
      local out = {}
      local C = assert(fx.C, 'no class from setup')
      assert(fx.who and fx.who:is_valid() and fx.t1 and fx.t1:is_valid(), 'fixture entities gone')
      out.can_see_t1 = radiant.entities.can_see(fx.who, fx.t1) and 1 or 0
      -- instance A: retarget -> clear -> stop later; instance B: init-set-stop. Both carry the
      -- cell mark, so only their suppressions book cell provenance (the village's own instances
      -- keep theirs).
      fx.a = C()
      fx.a._aoc_v453_cell = true
      fx.ai_a = _shell(fx.a, fx.who, nil)
      fx.a:start_thinking(fx.ai_a, fx.who, {})
      fx.b = C()
      fx.b._aoc_v453_cell = true
      fx.ai_b = _shell(fx.b, fx.who, { stop_on_first_set = true })
      fx.b:start_thinking(fx.ai_b, fx.who, {})
      out.a_sets_sync = fx.ai_a.sets
      out.b_sets_sync = fx.ai_b.sets
      out.a_timer = fx.a._delay_start_timer and 1 or 0
      out.b_timer = fx.b._delay_start_timer and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.probe()
   local V = require 'patches.v453_targetepoch'
   local ok, r = pcall(function()
      local out = {}
      assert(fx.a and fx.b, 'no instances from setup')
      out.can_see_t1 = radiant.entities.can_see(fx.who, fx.t1) and 1 or 0
      out.can_see_t2 = radiant.entities.can_see(fx.who, fx.t2) and 1 or 0
      out.sets_before = fx.ai_a.sets
      out.ready_before = fx.a._ready and 1 or 0
      out.a_listener = fx.a._target_changed_trace and 1 or 0
      -- B: the first set stopped the action inside the initial update
      out.b_sets = fx.ai_b.sets
      out.b_stopped = fx.ai_b.stopped
      out.b_thinking = fx.b._is_thinking and 1 or 0
      out.b_listener_after_init_stop = fx.b._target_changed_trace and 1 or 0
      -- A: the real retarget (async primary_target_changed reaches the listener next loop)
      stonehearth.combat:set_primary_target(fx.who, fx.t2)
      out.retarget_ok = (stonehearth.combat:get_primary_target(fx.who) == fx.t2) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.result()
   local V = require 'patches.v453_targetepoch'
   local ok, r = pcall(function()
      local out = {}
      assert(fx.a, 'no instance from setup')
      out.sets = fx.ai_a.sets
      out.clears = fx.ai_a.clears
      out.stopped = fx.ai_a.stopped
      out.sets_after_stop = fx.ai_a.sets_after_stop
      out.ready = fx.a._ready and 1 or 0
      out.thinking = fx.a._is_thinking and 1 or 0
      out.listener_left = fx.a._target_changed_trace and 1 or 0
      out.timer_left = fx.a._delay_start_timer and 1 or 0
      local c = V.counters
      out.starts = c.starts; out.updates = c.updates; out.stops = c.stops; out.outputs = c.outputs
      out.stale_timer = c.stale_timer; out.stale_after_clear = c.stale_after_clear; out.stale_after_update = c.stale_after_update; out.stale_listener = c.stale_listener
      out.retired_handles = c.retired_handles; out.release_failures = c.release_failures
      out.suppressed = c.suppressed; out.cell_suppressed = c.cell_suppressed; out.delivered = c.delivered; out.delegated_mp = c.delegated_mp
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local V = require 'patches.v453_targetepoch'
   local out = { destroyed_n = 0 }
   V._cell_active = false
   pcall(function() if fx.a and fx.ai_a and fx.ai_a.stopped == 0 then fx.a:stop_thinking(fx.ai_a, fx.who, {}) end end)
   pcall(function() if fx.b and fx.ai_b and fx.ai_b.stopped == 0 then fx.b:stop_thinking(fx.ai_b, fx.who, {}) end end)
   -- a leaked shipped listener (B) is destroyed here so the disposable world stays clean
   pcall(function() if fx.b and fx.b._target_changed_trace then fx.b._target_changed_trace:destroy(); fx.b._target_changed_trace = nil end end)
   pcall(function() if fx.who and fx.who:is_valid() then stonehearth.combat:set_primary_target(fx.who, nil) end end)
   pcall(function()
      if fx.hold_added and fx.who and fx.who:is_valid() then
         local aic = fx.who:get_component('stonehearth:ai')
         if aic then aic:remove_custom_action(Hold) end
      end
   end)
   for _, k in ipairs({ 't1', 't2', 'who' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v453_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 983730ad
