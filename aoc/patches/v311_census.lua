
local V311C = {}

local _installed = false
local _c = {
   pfdirect_starts = 0, pfdirect_solved = 0, pfdirect_exhaust = 0,
   -- Counters owned by the FPTE action wrapper.
   fpte_starts = 0, fpte_restarts = 0,
   fpte_restart_age_ms = 0, fpte_restart_delta_x100 = 0,
   -- FPTRE and reach-family calls with reachable=true.
   fptre_starts = 0, fptre_solved = 0, fptre_exhaustions = 0,
   fptre_retry_1s = 0, fptre_retry_5s = 0, fptre_retry_30s = 0,
   fptre_repeat_1s = 0,
   census_err = 0,
   rst_load_n = 0, rst_load_steps = 0, rst_load_open = 0, rst_load_closed = 0,
   rst_steady_n = 0, rst_steady_steps = 0, rst_steady_open = 0, rst_steady_closed = 0,
   rst_meta_miss = 0,
   ex_load_n = 0, ex_load_steps = 0, ex_load_open = 0, ex_load_closed = 0,
   ex_steady_n = 0, ex_steady_steps = 0, ex_steady_open = 0, ex_steady_closed = 0,
   ex_meta_miss = 0,
   retry1s_load = 0, retry1s_steady = 0,
   shadow_checked = 0, shadow_noloc = 0, shadow_err = 0,
   shadow_conn_solved = 0, shadow_conn_exhaust = 0,
   shadow_disc_solved = 0, shadow_disc_exhaust = 0,
}
local _shadow_on = false
local _t_install = nil
local function _phase(now)
   if _t_install and (now - _t_install) < 180 then
      return 'load'
   end
   return 'steady'
end

-- "jid: 490 priority:... steps:0 astar ... open:1  closed:0 ...").
local function _parse_progress(pf)
   local ok, s = pcall(function()
      return tostring(pf:get_progress())
   end)
   if not ok or type(s) ~= 'string' then
      return nil
   end
   local steps = tonumber(s:match('steps:%s*(%d+)'))
   local open = tonumber(s:match('open:%s*(%d+)'))
   local closed = tonumber(s:match('closed:%s*(%d+)'))
   local jid = s:match('jid:%s*(%d+)')
   if steps == nil and open == nil and closed == nil then
      return nil
   end
   return steps or 0, open or 0, closed or 0, jid
end
V311C.counters = _c

local _ex_time = {}     -- Target ID to most recent exhaustion time.
local _last_time = {}   -- Target ID to most recent reach-search time.
local _map_n = 0
local MAP_CAP = 4096
local _top = {}         -- URI to reach-start count, capped at 40 keys.
local _top_n = 0
local _meta_logged = 0

local function _prune_maps(now)
   for id, t in pairs(_ex_time) do
      if now - t > 60 then
         _ex_time[id] = nil
      end
   end
   for id, t in pairs(_last_time) do
      if now - t > 60 then
         _last_time[id] = nil
      end
   end
   _map_n = 0
   for _ in pairs(_ex_time) do _map_n = _map_n + 1 end
   for _ in pairs(_last_time) do _map_n = _map_n + 1 end
end

local function _tally_top(uri)
   if _top[uri] ~= nil then
      _top[uri] = _top[uri] + 1
      return
   end
   if _top_n < 40 then
      _top[uri] = 1
      _top_n = _top_n + 1
   end
end

local function _install(log)
   local PF = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PF) == 'table' and type(PF.find_path_to_entity) == 'function',
      'PathfinderComponent.find_path_to_entity saknas')
   assert(rawget(PF, '_sperf_v311c') == nil, 'already wrapped')
   PF._sperf_v311c = true
   local old_fpe = PF.find_path_to_entity

   PF.find_path_to_entity = function(self, location, destination, on_success, on_exhausted, reachable)
      local kind = reachable and 'reach' or 'direct'
      local tid = nil
      local uri = nil
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         tid = destination:get_id()
         uri = destination:get_uri()
      end)
      local now = radiant.get_realtime()
      if kind == 'reach' then
         _c.fptre_starts = _c.fptre_starts + 1
         if uri then
            _tally_top(uri)
         end
         if tid then
            local ex = _ex_time[tid]
            if ex then
               local dt = now - ex
               if dt <= 1 then
                  _c.fptre_retry_1s = _c.fptre_retry_1s + 1
                  if _phase(now) == 'load' then
                     _c.retry1s_load = _c.retry1s_load + 1
                  else
                     _c.retry1s_steady = _c.retry1s_steady + 1
                  end
               end
               if dt <= 5 then
                  _c.fptre_retry_5s = _c.fptre_retry_5s + 1
               end
               if dt <= 30 then
                  _c.fptre_retry_30s = _c.fptre_retry_30s + 1
               end
            end
            local last = _last_time[tid]
            if last and (now - last) <= 1 then
               _c.fptre_repeat_1s = _c.fptre_repeat_1s + 1
            end
            _last_time[tid] = now
            _map_n = _map_n + 1
            if _map_n > MAP_CAP then
               _prune_maps(now)
            end
         end
      else
         _c.pfdirect_starts = _c.pfdirect_starts + 1
      end

      local pf_box = {}
      if _shadow_on and kind == 'reach' then
         local okS, pred = pcall(function()
            local dloc = radiant.entities.get_world_grid_location(destination)
            if not dloc then
               return nil
            end
            return _radiant.sim.topology.are_strictly_connected(location, dloc, 0)
         end)
         if not okS then
            _c.shadow_err = _c.shadow_err + 1
         elseif pred == nil then
            _c.shadow_noloc = _c.shadow_noloc + 1
         else
            _c.shadow_checked = _c.shadow_checked + 1
            pf_box.shadow_pred = pred and 'conn' or 'disc'
         end
      end

      local wrapped_success = function(path)
         if kind == 'reach' then
            _c.fptre_solved = _c.fptre_solved + 1
            if pf_box.shadow_pred == 'conn' then
               _c.shadow_conn_solved = _c.shadow_conn_solved + 1
            elseif pf_box.shadow_pred == 'disc' then
               _c.shadow_disc_solved = _c.shadow_disc_solved + 1
            end
         else
            _c.pfdirect_solved = _c.pfdirect_solved + 1
         end
         return on_success(path)
      end
      local wrapped_exhausted = function()
         if kind == 'reach' then
            _c.fptre_exhaustions = _c.fptre_exhaustions + 1
            local tnow = radiant.get_realtime()
            if tid then
               _ex_time[tid] = tnow
            end
            -- v2: attribute exhaustion cost by explored nodes and phase.
            if pf_box.shadow_pred == 'conn' then
               _c.shadow_conn_exhaust = _c.shadow_conn_exhaust + 1
            elseif pf_box.shadow_pred == 'disc' then
               _c.shadow_disc_exhaust = _c.shadow_disc_exhaust + 1
            end
            local steps, open, closed
            if pf_box.pf then
               steps, open, closed = _parse_progress(pf_box.pf)
            end
            if steps == nil then
               _c.ex_meta_miss = _c.ex_meta_miss + 1
            elseif _phase(tnow) == 'load' then
               _c.ex_load_n = _c.ex_load_n + 1
               _c.ex_load_steps = _c.ex_load_steps + steps
               _c.ex_load_open = _c.ex_load_open + open
               _c.ex_load_closed = _c.ex_load_closed + closed
            else
               _c.ex_steady_n = _c.ex_steady_n + 1
               _c.ex_steady_steps = _c.ex_steady_steps + steps
               _c.ex_steady_open = _c.ex_steady_open + open
               _c.ex_steady_closed = _c.ex_steady_closed + closed
            end
         else
            _c.pfdirect_exhaust = _c.pfdirect_exhaust + 1
         end
         return on_exhausted()
      end
      return (function(...)
         if select('#', ...) >= 1 then
            pf_box.pf = select(1, ...)
         end
         return ...
      end)(old_fpe(self, location, destination, wrapped_success, wrapped_exhausted, reachable))
   end

   -- Wrapper 2: classify V-311 restarts in FindPathToEntity.
   local FPTE = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
   assert(type(FPTE) == 'table', 'FindPathToEntity saknas')
   for name, want in pairs({ _start_pathfinder = 59, _on_position_changed = 144,
                             _cleanup = 170 }) do
      local fn = FPTE[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.source:find('find_path_to_entity.lua', 1, true)
         and not d.source:find('reachable', 1, true)
         and d.linedefined == want,
         name .. ' moved/wrapped: ' .. tostring(d.source) .. '@' .. tostring(d.linedefined))
   end
   assert(rawget(FPTE, '_sperf_v311c') == nil, 'FPTE already wrapped')
   FPTE._sperf_v311c = true

   local old_start = FPTE._start_pathfinder
   FPTE._start_pathfinder = function(self, ai)
      _c.fpte_starts = _c.fpte_starts + 1
      if self._sperf311_restarting then
         self._sperf311_restarting = nil
         _c.fpte_restarts = _c.fpte_restarts + 1
         local t0 = self._sperf311_t0
         if t0 then
            _c.fpte_restart_age_ms = _c.fpte_restart_age_ms
               + math.floor((radiant.get_realtime() - t0) * 1000)
         end
         local loc0 = self._sperf311_loc0
         if loc0 and self._location then
            _c.fpte_restart_delta_x100 = _c.fpte_restart_delta_x100
               + math.floor(self._location:distance_to(loc0) * 100)
         end
      end
      self._sperf311_t0 = radiant.get_realtime()
      self._sperf311_loc0 = self._location
      local was_restart = (self._sperf311_old ~= nil)
      local r = old_start(self, ai)
      -- Job-bound restart pairing: read the NEW pathfinder's jid/steps
      -- right after start; steps must be 0 (fresh job) and jid unique.
      if was_restart then
         local oldj = self._sperf311_old
         self._sperf311_old = nil
         -- V301-EXEMPT: a failed read only skips this sample.
         pcall(function()
            if not self._pathfinder then return end
            local nsteps, _, _, njid = _parse_progress(self._pathfinder)
            if nsteps == nil then return end
            _c.job_pairs = (_c.job_pairs or 0) + 1
            if njid ~= nil and oldj.jid ~= nil and njid ~= oldj.jid then
               _c.job_new_jid = (_c.job_new_jid or 0) + 1
            end
            if nsteps == 0 then
               _c.job_steps0 = (_c.job_steps0 or 0) + 1
            end
            local wall_us = 0
            if oldj.t0 then
               wall_us = math.floor((radiant.get_realtime() - oldj.t0) * 1000000)
               _c.job_wall_us = (_c.job_wall_us or 0) + wall_us
            end
            _c.job_samples = (_c.job_samples or 0) + 1
            if _c.job_samples <= 50 or _c.job_samples % 100 == 0 then
               log:always('V311JOB old_jid=%s old_steps=%s old_open=%s old_closed=%s new_jid=%s new_steps=%d uniq=%s wall_us=%d',
                  tostring(oldj.jid), tostring(oldj.steps), tostring(oldj.open),
                  tostring(oldj.closed), tostring(njid), nsteps,
                  tostring(njid ~= nil and oldj.jid ~= nil and njid ~= oldj.jid),
                  wall_us)
            end
         end)
      end
      return r
   end

   local old_opc = FPTE._on_position_changed
   FPTE._on_position_changed = function(self, ai)
      self._sperf311_restarting = true
      local r = old_opc(self, ai)
      self._sperf311_restarting = nil
      return r
   end

   local old_cleanup = FPTE._cleanup
   FPTE._cleanup = function(self)
      if self._sperf311_restarting and self._pathfinder then
         if _meta_logged < 5 then
            -- V301-EXEMPT: Failures are reported through the owning result channel.
            pcall(function()
               _meta_logged = _meta_logged + 1
               local md = self._pathfinder:get_pathfinder_metadata()
               log:always('V311META sample=%d meta=%s progress=%s',
                  _meta_logged, tostring(md), tostring(self._pathfinder:get_progress()))
            end)
         end
         local steps, open, closed, jid = _parse_progress(self._pathfinder)
         -- G-492/V-311 job binding: stash the dying job's identity and
         -- state; the restart side of _start_pathfinder pairs it with
         -- the NEW job's jid/steps and the restart wall span.
         self._sperf311_old = { jid = jid, steps = steps, open = open,
                                closed = closed, t0 = radiant.get_realtime() }
         if steps == nil then
            _c.rst_meta_miss = _c.rst_meta_miss + 1
         else
            local now = radiant.get_realtime()
            if _phase(now) == 'load' then
               _c.rst_load_n = _c.rst_load_n + 1
               _c.rst_load_steps = _c.rst_load_steps + steps
               _c.rst_load_open = _c.rst_load_open + open
               _c.rst_load_closed = _c.rst_load_closed + closed
            else
               _c.rst_steady_n = _c.rst_steady_n + 1
               _c.rst_steady_steps = _c.rst_steady_steps + steps
               _c.rst_steady_open = _c.rst_steady_open + open
               _c.rst_steady_closed = _c.rst_steady_closed + closed
            end
         end
      end
      return old_cleanup(self)
   end
end

local function _start_telemetry(log)
   -- 5 s tick, SUMMARY every 12th tick, FINAL within 5 s of benchmark_done
   -- (a 60 s tick loses the FINAL line: save_pair kills the game 5 s after
   -- BENCH RESULT -- standard pattern per v150_wins._start_counter_reporting)
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v311 census', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      local avg_age = 0
      local avg_delta = 0
      if _c.fpte_restarts > 0 then
         avg_age = math.floor(_c.fpte_restart_age_ms / _c.fpte_restarts)
         avg_delta = (_c.fpte_restart_delta_x100 / _c.fpte_restarts) / 100.0
      end
      log:always('V311CENSUS %s fpte_starts=%d restarts=%d restart_avg_age_ms=%d restart_avg_delta=%.2f pfdirect_starts=%d solved=%d exhaust=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.fpte_starts, _c.fpte_restarts, avg_age, avg_delta,
         _c.pfdirect_starts, _c.pfdirect_solved, _c.pfdirect_exhaust)
      local parts = {}
      local shown = 0
      for uri, n in pairs(_top) do
         if n >= 25 and shown < 8 then
            parts[#parts + 1] = uri .. '=' .. n
            shown = shown + 1
         end
      end
      log:always('V312CENSUS %s starts=%d solved=%d exhaust=%d retry1s=%d retry5s=%d retry30s=%d repeat1s=%d top=[%s]',
         finished and 'FINAL' or 'SUMMARY',
         _c.fptre_starts, _c.fptre_solved, _c.fptre_exhaustions,
         _c.fptre_retry_1s, _c.fptre_retry_5s, _c.fptre_retry_30s,
         _c.fptre_repeat_1s, table.concat(parts, ' '))
      local tag = finished and 'FINAL' or 'SUMMARY'
      log:always('V311THROWN %s load_n=%d load_steps=%d load_open=%d load_closed=%d steady_n=%d steady_steps=%d steady_open=%d steady_closed=%d meta_miss=%d',
         tag, _c.rst_load_n, _c.rst_load_steps, _c.rst_load_open, _c.rst_load_closed,
         _c.rst_steady_n, _c.rst_steady_steps, _c.rst_steady_open, _c.rst_steady_closed,
         _c.rst_meta_miss)
      log:always('V311JOBS %s pairs=%d new_jid=%d steps0=%d wall_ms=%.1f',
         tag, _c.job_pairs or 0, _c.job_new_jid or 0, _c.job_steps0 or 0,
         (_c.job_wall_us or 0) / 1000)
      log:always('V312EXCOST %s load_n=%d load_steps=%d load_open=%d load_closed=%d steady_n=%d steady_steps=%d steady_open=%d steady_closed=%d retry1s_load=%d retry1s_steady=%d meta_miss=%d',
         tag, _c.ex_load_n, _c.ex_load_steps, _c.ex_load_open, _c.ex_load_closed,
         _c.ex_steady_n, _c.ex_steady_steps, _c.ex_steady_open, _c.ex_steady_closed,
         _c.retry1s_load, _c.retry1s_steady, _c.ex_meta_miss)
      if _shadow_on then
         log:always('V317SHADOW %s checked=%d conn_solved=%d conn_exhaust=%d disc_solved=%d disc_exhaust=%d noloc=%d err=%d',
            tag, _c.shadow_checked, _c.shadow_conn_solved, _c.shadow_conn_exhaust,
            _c.shadow_disc_solved, _c.shadow_disc_exhaust, _c.shadow_noloc, _c.shadow_err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function V311C.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v311c'))

   if radiant.util.get_config('v311_census', false) ~= true then
      log:always('PATCH v311_census SKIPPED (gate off)')
      return
   end
   _t_install = radiant.get_realtime()
   _shadow_on = radiant.util.get_config('v317_shadow', false) == true
   if _shadow_on then
      log:always('V317SHADOW enabled (read-only topology oracle vs A* outcome)')
   end
   local ok, err = pcall(_install, log)
   log:always('PATCH v311_census %s%s',
      ok and 'INSTALLED (read-only pathfinder start/restart/retry census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      _start_telemetry(log)
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v311c', _c)
      end)
   end
end

return V311C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c75f782
