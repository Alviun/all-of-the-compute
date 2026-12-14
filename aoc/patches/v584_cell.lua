--[[
   V-584 host cell on demand (route aoc:drive_v584 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). The REAL stock ChaseEntity class runs on a
   disposable rabbit whose own ai thread is parked inside a cell-owned top-priority hold action
   (the stonehearth:ai component stays: batch149 showed a task feeder indexing a removed one,
   task_feeder.lua:91), so nothing else moves the mob; the REAL native FollowPath, the REAL direct
   path finder and the REAL target trace do the rest. A coroutine shell plays the ai thread:
   suspend yields, resume continues on the next game loop (never inside the native callback),
   abort/reject unwind the run.
     setup    a three-block-high terrain wall (occluder); the rabbit at C and a target item at L1
              in the open; the direct path A to L1 is computed, then the target moves to L2
              behind the wall. Nothing runs yet: the native navgrid publishes the moved item on a
              later game loop, and batch150 showed a same-loop search still pathing to the stale
              L1 (the trace's own recalculation then restarted the mover through :107-116, which
              is not the arrival path under test).
     start    (a later call) the history holds L2 -- exactly the state the shipped thinking
              leaves when the target slips out of sight after the path was found (the trace adds
              the location, :100, and the recalculation from the route finds nothing, so the
              history keeps it); the target trace is created and run starts: its first mover on A
              is the partial-path mover the defect needs (:293), the arrival at A's finish
              searches, finds the continuation B (A's finish -> L2 is in the open) and the shipped
              body builds the next mover on the OLD path A.
     result   finished?, every recalculation's outcome (through the instance's own
              _try_recalculate_path seam, both legs), movers and continuations from the module
              observer (fix leg), the rabbit's final grid location and distances. Fix: the second
              mover follows B and the rabbit ends adjacent to the target at L2. Control: the second
              mover re-walks A and the run finishes at A's finish, the target unreached.
     cleanup  stops the run, releases the hold, destroys rabbit and target; the wall stays in the
              disposable world.
   Provenance: the instance carries _aoc_v584_cell, so only this run books cell_continuations;
   natural chases in the same boot keep their own counters and receipt. The module observer
   reports every chase in the world while it is set: the cell records its own instance only and
   compares native Path identity with rawequal (batch150: `==` on two paths has no operator).
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local CHASER = 'stonehearth:rabbit'
local TARGET = 'stonehearth:resources:wood:oak_log'
-- Layout relative to the surface point S: C = S, L1 = S + (12, 0, 0), L2 = S + (12, 0, 6); the
-- wall covers x S+5..S+7, z S+2..S+8, three blocks high. The line from the route to L2 crosses
-- the wall; the line from A's finish (beside L1) to L2 does not.
local L1_DX, L2_DX, L2_DZ = 12, 12, 6
local WALL = { x0 = 5, x1 = 8, z0 = 2, z1 = 9, h = 3 }

local fx = {}
---@type table|nil
local st = nil

-- The rabbit's own ai thread parks inside this top-priority action for the cell's lifetime, so
-- the chase run is the only thing moving the mob while the stonehearth:ai component stays intact.
local Hold = radiant.class()
Hold.name = 'aoc v584 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v584 cell hold')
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

local function _surface(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

-- The ai shell the run sees. suspend yields the coroutine; resume continues it on the next game
-- loop exactly as the real thread scheduler would (never inside the native arrival callback).
local function _shell(state)
   local ai = {}
   function ai:set_debug_progress() end
   function ai:set_status_text_key() end
   function ai:reject(why) state.rejects = state.rejects + 1; state.reason = tostring(why); error('REJECT:' .. tostring(why), 0) end
   function ai:abort(why) state.aborts = state.aborts + 1; state.reason = tostring(why); error('ABORT:' .. tostring(why), 0) end
   function ai:suspend() state.suspends = state.suspends + 1; coroutine.yield() end
   function ai:resume()
      state.resumes = state.resumes + 1
      radiant.on_game_loop_once('v584 cell resume', function() state.step() end)
   end
   return ai
end

local function _pt(p)
   return p and string.format('(%d,%d,%d)', p.x, p.y, p.z) or ''
end

function CELL.setup(arg)
   local ok, r = pcall(function()
      local out = {}
      local C = radiant.mods.require('stonehearth.ai.actions.chase_entity_action')
      fx.C = C
      local d = debug.getinfo(C.run, 'S')
      out.wrapper_n = d.short_src:find('v584_chasecontinue', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('chase_entity_action', 1, true) and 1 or 0
      local s = _surface(_origin(), tonumber(arg and arg.dx) or 12, tonumber(arg and arg.dz) or 28)
      fx.c = Point3(s.x, s.y, s.z)
      fx.l1 = Point3(s.x + L1_DX, s.y, s.z)
      fx.l2 = Point3(s.x + L2_DX, s.y, s.z + L2_DZ)
      local kinds = radiant.terrain.get_block_types()
      local tag = kinds.rock_layer_1 or kinds.rock_layer_2 or kinds.soil_dark
      fx.wall = Cube3(Point3(s.x + WALL.x0, s.y, s.z + WALL.z0), Point3(s.x + WALL.x1, s.y + WALL.h, s.z + WALL.z1), tag)
      radiant.terrain.add_cube(fx.wall)
      out.wall = tostring(fx.wall)
      local chaser = radiant.entities.create_entity(CHASER)
      fx.chaser = chaser
      radiant.terrain.place_entity(chaser, fx.c)
      local aic = chaser:get_component('stonehearth:ai')
      if aic then
         aic:add_custom_action(Hold)
         fx.hold_added = true
      end
      out.hold_added = fx.hold_added and 1 or 0
      local target = radiant.entities.create_entity(TARGET)
      fx.target = target
      radiant.terrain.place_entity(target, fx.l1)
      out.chaser_at = _pt(radiant.entities.get_world_grid_location(chaser))
      out.target_at = _pt(radiant.entities.get_world_grid_location(target))
      out.l1 = _pt(fx.l1); out.l2 = _pt(fx.l2)
      -- The instance in the state start_thinking (:40-80) and start (:273-275) leave for run.
      local a = C()
      fx.action = a
      st = { suspends = 0, resumes = 0, aborts = 0, rejects = 0, bad_resumes = 0, recalcs = {}, movers = {}, continuations = {}, done = 0 }
      fx.ai = _shell(st)
      a._ai = fx.ai
      a._entity = chaser
      a._target = target
      a._is_thinking = false
      a._selected_to_run = true
      a._ignore_leash = true
      a._log = require('lib.quiet_log').wrap(radiant.log.create_logger('chase_entity'))
      a._aoc_v584_cell = true
      -- Every recalculation the run asks for, through the instance's own seam (both legs).
      a._try_recalculate_path = function(self)
         local p = C._try_recalculate_path(self)
         st.recalcs[#st.recalcs + 1] = { found = p and 1 or 0, finish = p and _pt(p:get_finish_point()) or '', now = radiant.gamestate.now() }
         return p
      end
      local A = a:_get_direct_path_to_entity(chaser, target)
      assert(A, 'no direct path from C to the target at L1')
      a._path = A
      fx.A = A
      out.a_start = _pt(A:get_start_point()); out.a_finish = _pt(A:get_finish_point()); out.a_distance = A:get_distance()
      -- The target slips out of sight: it moves to L2 behind the wall. The run starts in a later
      -- call, after the navgrid has published the move.
      radiant.entities.move_to_grid_aligned(target, fx.l2)
      local tpos = radiant.entities.get_world_grid_location(target)
      out.target_moved_to = _pt(tpos)
      out.target_moved = (tpos == fx.l2) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- G-957 native stale-mover arm (start with { stale = true }): right after the run started its first real mover, a
-- SECOND real native FollowPath (never started) becomes self._mover -- the replacement a restart leaves behind -- so
-- the first mover's own later callbacks meet two DIFFERENT luabind movers at the identity gate, the path of the
-- 2026-09-19 report. The same pair is the positive native control: `m1 ~= m2` under pcall must throw (luabind has
-- no operator== for FollowPath), while rawequal answers false without a metamethod.
local function _stale_swap(a, out)
   local m1 = a._mover
   assert(m1, 'no first mover to replace')
   local FollowPath = radiant.mods.require('stonehearth.ai.lib.follow_path')
   local m2 = FollowPath(fx.chaser, radiant.entities.get_world_speed(fx.chaser), fx.A)
   fx.m1, fx.m2 = m1, m2
   out.native_n = (type(m1) == 'userdata' and type(m2) == 'userdata') and 1 or 0
   out.rawequal_n = rawequal(m1, m2) and 1 or 0
   local okc, errc = pcall(function() return m1 ~= m2 end)
   out.cmp_threw_n = okc and 0 or 1
   out.cmp_err = okc and '' or tostring(errc)
   a._mover = m2
   out.swapped_n = rawequal(a._mover, m2) and 1 or 0
end

function CELL.start(arg)
   local V = require 'patches.v584_chasecontinue'
   local ok, r = pcall(function()
      local out = {}
      local a = assert(fx.action, 'no action from setup')
      local C, chaser, target = fx.C, fx.chaser, fx.target
      assert(chaser and chaser:is_valid() and target and target:is_valid(), 'fixture entities gone')
      out.target_at_start = _pt(radiant.entities.get_world_grid_location(target))
      -- The history holds L2 as the trace (:99-100) leaves it when the recalculation from the route
      -- finds nothing: the first mover is then the partial-path mover the defect needs (:293).
      a._target_location_history = { Point3(fx.l2.x, fx.l2.y, fx.l2.z) }
      out.history0_n = #a._target_location_history
      a:_trace_target_location()
      -- Every chase in the world reports here while the cell runs: only this instance is recorded,
      -- and native Path identity is compared with rawequal (batch150: `==` on two paths has no
      -- operator and threw inside a villager's ai thread).
      V._observer = function(kind, who, p, mover)
         if who ~= a then return end
         local row = { kind = kind, finish = p and _pt(p:get_finish_point()) or '', same_as_a = rawequal(p, fx.A) and 1 or 0, now = radiant.gamestate.now() }
         if kind == 'mover' then st.movers[#st.movers + 1] = row else st.continuations[#st.continuations + 1] = row end
      end
      local args = { target = target, stop_distance = 1 }
      local ai = fx.ai
      st.co = coroutine.create(function() C.run(a, ai, chaser, args) end)
      function st.step()
         if not st.co or coroutine.status(st.co) ~= 'suspended' then
            st.bad_resumes = st.bad_resumes + 1
            return
         end
         local okr, errr = coroutine.resume(st.co)
         if not okr then st.err = tostring(errr) end
         if coroutine.status(st.co) == 'dead' then
            st.done = 1
            st.done_now = radiant.gamestate.now()
         end
      end
      st.step()   -- the run starts: first mover on A, suspend yields
      out.suspends_after_start = st.suspends
      out.mover_after_start = a._mover and 1 or 0
      out.run_done_at_start = st.done
      out.start_err = st.err or ''
      st.stale0 = V.counters.stale_callbacks
      st.arrivals0 = V.counters.arrivals
      if arg and arg.stale and st.done == 0 then
         _stale_swap(a, out)
         out.movers_before_swap = #st.movers
      end
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.result()
   local V = require 'patches.v584_chasecontinue'
   local ok, r = pcall(function()
      local out = {}
      local a = assert(fx.action, 'no action from setup')
      assert(st, 'no run state from setup')
      out.done = st.done
      out.run_err = st.err or ''
      out.reason = st.reason or ''
      out.suspends = st.suspends; out.resumes = st.resumes; out.aborts = st.aborts; out.rejects = st.rejects; out.bad_resumes = st.bad_resumes
      out.recalcs_n = #st.recalcs
      local found_n = 0
      for i, rc in ipairs(st.recalcs) do
         out['recalc' .. i .. '_found'] = rc.found
         out['recalc' .. i .. '_finish'] = rc.finish
         found_n = found_n + rc.found
      end
      out.recalc_found_n = found_n
      out.last_recalc_found = (#st.recalcs > 0) and st.recalcs[#st.recalcs].found or -1
      out.movers_n = #st.movers
      for i, m in ipairs(st.movers) do
         out['mover' .. i .. '_finish'] = m.finish
         out['mover' .. i .. '_same_as_a'] = m.same_as_a
      end
      out.continuations_n = #st.continuations
      out.cont1_finish = st.continuations[1] and st.continuations[1].finish or ''
      out.mover2_follows_continuation = (st.movers[2] and st.continuations[1] and st.movers[2].finish == st.continuations[1].finish and st.movers[2].same_as_a == 0) and 1 or 0
      out.mover2_is_a = (st.movers[2] and st.movers[2].same_as_a == 1) and 1 or 0
      out.chaser_valid = (fx.chaser and fx.chaser:is_valid()) and 1 or 0
      out.target_valid = (fx.target and fx.target:is_valid()) and 1 or 0
      if out.chaser_valid == 1 then
         local cpos = radiant.entities.get_world_grid_location(fx.chaser)
         out.chaser_at = _pt(cpos)
         if cpos then
            out.dist_to_l1 = cpos:distance_to(fx.l1)
            out.dist_to_l2 = cpos:distance_to(fx.l2)
         end
      end
      if out.chaser_valid == 1 and out.target_valid == 1 then
         out.distance_to_target = radiant.entities.distance_between(fx.chaser, fx.target)
         out.target_at = _pt(radiant.entities.get_world_grid_location(fx.target))
      end
      out.mover_left = a._mover and 1 or 0
      out.history_left = a._target_location_history and #a._target_location_history or -1
      local c = V.counters
      out.runs = c.runs; out.movers = c.movers; out.arrivals = c.arrivals; out.stale = c.stale_callbacks
      out.continuations = c.continuations; out.cell_continuations = c.cell_continuations
      out.stale_delta = c.stale_callbacks - (st.stale0 or c.stale_callbacks)
      out.arrivals_delta = c.arrivals - (st.arrivals0 or c.arrivals)
      out.mover_is_m2 = (fx.m2 ~= nil and rawequal(a._mover, fx.m2)) and 1 or 0
      out.finished_no_path = c.finished_no_path; out.destroys = c.destroys; out.delivered = c.delivered; out.delegated_mp = c.delegated_mp
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local V = require 'patches.v584_chasecontinue'
   local out = { destroyed_n = 0, stopped_n = 0 }
   V._observer = nil
   -- Release the rabbit's own ai thread from the hold before the entity goes.
   pcall(function()
      if fx.hold_added and fx.chaser and fx.chaser:is_valid() then
         local aic = fx.chaser:get_component('stonehearth:ai')
         if aic then aic:remove_custom_action(Hold) end
         out.hold_removed = 1
      end
   end)
   local a = fx.action
   if a then
      -- stop as the compound would: the shipped stop clears the mover, traces and listeners
      local oks = pcall(function()
         if fx.chaser and fx.chaser:is_valid() then a:stop(nil, fx.chaser, nil) else a:destroy() end
      end)
      out.stopped_n = oks and 1 or 0
   end
   for _, k in ipairs({ 'chaser', 'target' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   fx = {}
   st = nil
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v584_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7272072d
