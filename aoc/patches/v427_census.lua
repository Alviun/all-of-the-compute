--[[
   V427CENSUS (gate v427_census, default OFF) -- read-only counters for
   Building2 ComputePlanJob's scalar adjacency frontier (V-427). The
   scalar per-point loop is file-local (_wire_topology_paths_to_root,
   plan_job.lua:535-578), so the census wraps the surfaces it reaches:

     * _radiant.sim.adjacency.query_sync  -- calls, returned/nil paths,
       REPEATED (start,point) keys (bounded map), wall inside plan runs
     * _radiant.sim.topology.are_connected / are_all_connected -- the
       needs_scaffolding split (all_connected == scaffolding base)
     * ComputePlanJob:run / compute_build_up_plan -- plan runs + wall

   Diagnostics only; never default on; no behavior change (every wrap
   delegates verbatim, Lua-called surfaces only). FINAL prints at
   aoc:benchmark:complete. The bench village builds houses, so a plain
   smoke is a natural carrier; the small/large/fragmented/500-BID
   scenario matrix is a later, separately-driven leg per the verdict.
]]

local V427 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v427'))
local _installed = false

local _c = {
   plan_runs = 0, plan_wall_us = 0,
   buildup_runs = 0, buildup_wall_us = 0,
   qs_calls = 0, qs_paths = 0, qs_nil = 0,
   qs_repeats = 0, qs_keys = 0,
   qs_in_plan = 0, qs_wall_us = 0,
   topo_connected = 0, topo_all_connected = 0,
   err = 0,
}

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local now = SP.pick_clock()
   if now then _clock = function() return now() * 1000000 end end
end)

local KEY_CAP = 4096
local _seen = {}
local _in_plan = 0

local function _install()
   local PlanJob = radiant.mods.require('stonehearth.components.building2.plan.jobs.plan_job')
   assert(type(PlanJob) == 'table', 'ComputePlanJob saknas')
   assert(type(PlanJob.run) == 'function', 'run saknas')
   assert(type(PlanJob.compute_build_up_plan) == 'function', 'compute_build_up_plan saknas')
   assert(rawget(PlanJob, '_sperf_v427') == nil, 'already wrapped')
   local adj = _radiant.sim.adjacency
   assert(type(adj) == 'table' and type(adj.query_sync) == 'function', 'adjacency.query_sync saknas')
   local topo = _radiant.sim.topology
   assert(type(topo) == 'table' and type(topo.are_connected) == 'function'
      and type(topo.are_all_connected) == 'function', 'topology-ytor saknas')
   PlanJob._sperf_v427 = true

   local old_run = PlanJob.run
   PlanJob.run = function(self, ...)
      _c.plan_runs = _c.plan_runs + 1
      _in_plan = _in_plan + 1
      local t0 = _clock and _clock()
      local a, b, c2, d = old_run(self, ...)
      if t0 then _c.plan_wall_us = _c.plan_wall_us + (_clock() - t0) end
      _in_plan = _in_plan - 1
      return a, b, c2, d
   end

   local old_bup = PlanJob.compute_build_up_plan
   PlanJob.compute_build_up_plan = function(self, ...)
      _c.buildup_runs = _c.buildup_runs + 1
      local t0 = _clock and _clock()
      local a, b, c2, d = old_bup(self, ...)
      if t0 then _c.buildup_wall_us = _c.buildup_wall_us + (_clock() - t0) end
      return a, b, c2, d
   end

   local old_qs = adj.query_sync
   adj.query_sync = function(start_point, point, nav_grid_id, ...)
      _c.qs_calls = _c.qs_calls + 1
      if _in_plan > 0 then _c.qs_in_plan = _c.qs_in_plan + 1 end
      -- Repeated-key census (bounded): the scalar frontier re-queries
      -- identical (start,point) pairs across rounds.
      local okK = pcall(function()
         local k = tostring(start_point) .. '|' .. tostring(point)
         if _seen[k] then
            _c.qs_repeats = _c.qs_repeats + 1
         elseif _c.qs_keys < KEY_CAP then
            _seen[k] = true
            _c.qs_keys = _c.qs_keys + 1
         end
      end)
      if not okK then _c.err = _c.err + 1 end
      -- Old-body wall (G-643/G-644 batch): time spent INSIDE the
      -- native query itself, so the memoization net can be judged
      -- against real per-query cost rather than plan-level wall.
      local q0 = _clock and _clock()
      local path = old_qs(start_point, point, nav_grid_id, ...)
      if q0 then _c.qs_wall_us = _c.qs_wall_us + (_clock() - q0) end
      if path then _c.qs_paths = _c.qs_paths + 1 else _c.qs_nil = _c.qs_nil + 1 end
      return path
   end

   local old_tc = topo.are_connected
   topo.are_connected = function(...)
      _c.topo_connected = _c.topo_connected + 1
      return old_tc(...)
   end
   local old_tac = topo.are_all_connected
   topo.are_all_connected = function(...)
      _c.topo_all_connected = _c.topo_all_connected + 1
      return old_tac(...)
   end
end

local function _row(tag)
   log:always('V427CENSUS %s plan_runs=%d plan_wall_us=%d buildup_runs=%d buildup_wall_us=%d qs_calls=%d qs_in_plan=%d qs_wall_us=%d qs_paths=%d qs_nil=%d qs_repeats=%d qs_keys=%d topo_connected=%d topo_all_connected=%d err=%d',
      tag, _c.plan_runs, _c.plan_wall_us, _c.buildup_runs, _c.buildup_wall_us,
      _c.qs_calls, _c.qs_in_plan, _c.qs_wall_us, _c.qs_paths, _c.qs_nil,
      _c.qs_repeats, _c.qs_keys, _c.topo_connected, _c.topo_all_connected, _c.err)
end

function V427.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v427_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v427_census %s%s',
      ok and 'INSTALLED (read-only PlanJob-/adjacency-/topologiraknare, diagnostiklage)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V427
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9d083578
