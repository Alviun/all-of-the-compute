--[[
   V313FIX3 -- patrol route exhaustion recovery, v3 (gate v313_fix3,
   default OFF until the G-702 matrix is green). Never coexists with
   v313_fix (v1) or v313_fix2 (v2).

   Why v3: v1 and v2 both treated the FIRST exhausted callback of a
   segment search as terminal (reap, mark the object failed, move on).
   R244 (1154/0) and R258b-2 (1027/0) show that this cascades through
   every patrol target within a second and no route is ever produced.
   Source mechanism: components/pathfinder/astar_search.lua:144-155 fans
   ONE native "search exhausted" out to EVERY destination of the shared
   per-(entity, start) A* search -- other think branches from the same
   ai.CURRENT.location share it -- and patrol waypoints are reachable by
   construction (ai/actions/patrol_helpers.lua:44-52 prunes points that
   are not standable or not topology-connected). Stock's exhausted_cb is
   therefore a no-op (get_patrol_route_action.lua:170-172) and the
   original V-313 defect is only the case where a LATER segment becomes
   truly unreachable and the action hangs forever.

   v3 keeps v2's owned search-attempt record and its exact stock replica
   of _find_path (:121-187), and changes ONLY the exhausted policy:

     exhausted (attempt live, token match)
        -> count it; if no wait is pending, arm ONE bounded realtime
           wait (BASE_MS * n, capped) -- stock semantics meanwhile: the
           native search stays registered and may still solve.
     wait fires (attempt still live, same token, segment still unsolved)
        -> re-validate the segment's finish point with the exact prune
           predicates. Connected and exhaustion number n <= MAX_RESTARTS
           (exactly MAX_RESTARTS restarts): restart just this segment (own
           handle + proxy reaped, same start). Otherwise: terminal -- reap
           own handles, mark the object failed for this thinking session,
           resume stock selection once (deferred). The deferred resume runs
           ONLY for the exact attempt object and token (G-708 p1): a nil
           current attempt after stop_thinking never authorizes re-entry.
     success -> cancels any pending wait (segment advanced).
     live re-entry (G-708 p2): stock assigns _patrollable_object BEFORE
           calling _find_path. Same object as the live attempt -> coalesce
           (return true, nothing changes). A DIFFERENT object -> the live
           attempt is cancelled and reaped atomically (_new_attempt) and
           the new object is searched, so the stock field, the search and
           the think output always name the same object.

   Record fields (per attempt): token, po, pathfinder, proxy, status,
   exhaustions, wait_timer, segment (index of the segment being
   searched). stop_thinking kills the attempt FIRST (timer, handles),
   then runs the stock chain; the session-failed set clears there.
]]

local V313F3 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v313fix3'))
local _installed = false

local BASE_MS = 500          -- first wait after an exhaustion
local MAX_WAIT_MS = 5000     -- cap per wait
local MAX_RESTARTS = 3       -- exactly three segment restarts; the fourth
                             -- exhaustion of a still-connected finish is terminal
-- Test-only injection (read once at install): see find_next_path.
local INJECT_EXHAUST = false

local _c = {
   searches = 0, coalesced = 0, replaced = 0, stale_dropped = 0, seg_exhausted = 0,
   waits = 0, solved_during_wait = 0, seg_restarts = 0, terminal = 0, cap_terminals = 0,
   resumes = 0, failed_skips = 0, reaps = 0, think_outputs = 0, output_mismatch = 0,
}
V313F3.counters = _c

-- Pure policy for a fired wait: `n` is the exhaustion number of the
-- current segment (1-based), `connected` the prune-predicate result.
local function _decide(n, connected)
   if not connected then
      return 'terminal'
   end
   if n <= MAX_RESTARTS then
      return 'restart'
   end
   return 'terminal'
end

-- The deferred terminal resume may act only for the exact attempt object
-- and the exact token; nil (after stop_thinking) is never a match.
local function _resume_guard(self, attempt, token)
   return self._sperf_attempt ~= nil and self._sperf_attempt == attempt
      and self._sperf_token == token
end

local function _kill_timer(attempt)
   if attempt and attempt.wait_timer then
      pcall(function() attempt.wait_timer:destroy() end)
      attempt.wait_timer = nil
   end
end

-- Reap the record's OWN handles exactly once (v2 form + the wait timer).
local function _reap(self, attempt)
   if not attempt then return end
   _kill_timer(attempt)
   if attempt.pathfinder then
      pcall(function() attempt.pathfinder:destroy() end)
      if rawget(self, '_pathfinder') == attempt.pathfinder then
         self._pathfinder = nil
      end
      attempt.pathfinder = nil
      _c.reaps = _c.reaps + 1
   end
   if attempt.proxy then
      if rawget(self, '_proxy_entity') == attempt.proxy then
         pcall(function() self:_destroy_proxy_entity() end)
      else
         pcall(function()
            if attempt.proxy:is_valid() then
               radiant.entities.destroy_entity(attempt.proxy)
            end
         end)
      end
      attempt.proxy = nil
   end
end

local function _new_attempt(self, po)
   local old = self._sperf_attempt
   if old then
      old.status = 'dead'
      _reap(self, old)
   end
   local token = (self._sperf_token or 0) + 1
   self._sperf_token = token
   local attempt = { token = token, po = po, pathfinder = nil, proxy = nil,
                     status = 'live', exhaustions = 0,
                     wait_timer = nil, segment = 0 }
   self._sperf_attempt = attempt
   return attempt
end

V313F3._test = { new_attempt = _new_attempt, reap = _reap, kill_timer = _kill_timer,
                 decide = _decide, resume_guard = _resume_guard, MAX_RESTARTS = MAX_RESTARTS }

function V313F3.txn_body(t)
   local GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   -- Stock path (get_patrol_route_action.lua:1 requires 'ai.actions.patrol_helpers').
   local PatrolHelpers = radiant.mods.require('stonehearth.ai.actions.patrol_helpers')
   t:preflight(function()
      assert(type(GPR) == 'table', 'get_patrol_route_action saknas')
      assert(rawget(GPR, '_sperf_v313') == nil, 'v1 ar aktiv -- ingen samexistens')
      assert(rawget(GPR, '_sperf_v313f2') == nil, 'v2 ar aktiv -- ingen samexistens')
      assert(rawget(GPR, '_sperf_v313f3') == nil, 'already patched')
      assert(type(PatrolHelpers) == 'table', 'patrol_helpers saknas')
      assert(type(GPR._find_path) == 'function', '_find_path saknas')
      -- Line-lock the replicated body (stock :121-187, release-949). ACE
      -- patches start_thinking/stop_thinking only.
      local df = debug.getinfo(GPR._find_path, 'S')
      assert(df.short_src:find('get_patrol_route_action', 1, true)
         and df.linedefined == 121 and df.lastlinedefined == 187,
         '_find_path okand kropp: ' .. tostring(df.short_src) .. ':' .. tostring(df.linedefined))
      for _, name in ipairs({ 'stop_thinking', '_check_for_patrol_route',
                              '_destroy_proxy_entity', '_create_patrol_point_entity',
                              '_set_think_output' }) do
         assert(type(GPR[name]) == 'function', name .. ' saknas')
      end
      assert(type(PatrolHelpers.prune_unreachable_points) == 'function'
         and type(PatrolHelpers.order_waypoints) == 'function'
         and type(PatrolHelpers.prune_waypoints) == 'function',
         'PatrolHelpers-form driftad')
      assert(type(radiant.terrain.is_standable) == 'function'
         and _radiant.sim.topology and type(_radiant.sim.topology.are_connected) == 'function',
         'prune-predikaten saknas')
   end)
   t:sentinel(GPR, '_sperf_v313f3', true)

   t:mut(GPR, '_sperf_v313f3_old_find', GPR._find_path)
   t:mut(GPR, '_find_path', function(self, start_location, patrollable_object, waypoints)
      -- (a) session-failed skip: stock's selection loop advances.
      if self._sperf_failed and self._sperf_failed[patrollable_object] then
         _c.failed_skips = _c.failed_skips + 1
         return false
      end
      -- (b) re-entry while an attempt is live (ACE's party_changed listener,
      -- or a hint). Stock has ALREADY set self._patrollable_object to the
      -- object it passes here. Same object: coalesce, nothing changes. A
      -- different object: fall through -- _new_attempt below cancels and
      -- reaps the live attempt atomically before the new search, so field,
      -- search and output stay on one object (G-708 p2).
      local cur = self._sperf_attempt
      if cur and cur.status == 'live' then
         if cur.po == patrollable_object then
            _c.coalesced = _c.coalesced + 1
            return true
         end
         _c.replaced = _c.replaced + 1
      end

      _c.searches = _c.searches + 1

      -- Stock body :124-142, verbatim.
      PatrolHelpers.prune_unreachable_points(self._entity, waypoints)
      if #waypoints == 0 then
         return false
      end
      PatrolHelpers.order_waypoints(self._entity, start_location, waypoints)
      local location = radiant.entities.get_world_grid_location(self._entity)
      if location ~= waypoints[1] then
         PatrolHelpers.prune_waypoints(waypoints, 9)
      end

      local attempt = _new_attempt(self, patrollable_object)
      local token = attempt.token

      -- Positive control only (INJECT_EXHAUST): every fifth search gets an
      -- unreachable first waypoint 200 blocks up, so the native search truly
      -- exhausts, the wait fires, is_standable fails and the terminal path
      -- (reap + session-failed + one deferred stock re-selection) runs.
      if INJECT_EXHAUST and (_c.searches % 5 == 0) then
         _c.injected_sky = (_c.injected_sky or 0) + 1
         waypoints[1] = waypoints[1] + _radiant.csg.Point3(0, 200, 0)
      end

      local paths = {}
      local waypoint_index = 1
      local find_next_path

      local function current(a_token)
         local a = self._sperf_attempt
         if not a or a.token ~= a_token or a.status ~= 'live' then
            _c.stale_dropped = _c.stale_dropped + 1
            return nil
         end
         return a
      end

      -- Terminal exhaustion (v2 form): reap own handles, mark the object
      -- failed for this thinking session, resume STOCK selection once.
      local function go_terminal(a)
         _c.terminal = _c.terminal + 1
         a.status = 'done'
         _reap(self, a)
         self._sperf_failed = self._sperf_failed or {}
         self._sperf_failed[patrollable_object] = true
         _c.resumes = _c.resumes + 1
         radiant.on_game_loop_once('v313f3 resume', function()
            -- Exact identity: the same attempt object AND token. After
            -- stop_thinking (attempt nil, token bumped) or a new attempt
            -- this callback belongs to a dead session and must do nothing.
            if not _resume_guard(self, a, token) then
               _c.stale_dropped = _c.stale_dropped + 1
               return
            end
            if not self._entity or not self._entity:is_valid() then
               return
            end
            self:_check_for_patrol_route()
            if not self._patrollable_object and not self._patrol_listener then
               self._patrol_listener = radiant.events.listen(
                  stonehearth.town_patrol,
                  'stonehearth:patrol_route_available',
                  self, self._check_for_patrol_route)
            end
         end)
      end

      find_next_path = function(start, finish)
         local segment = waypoint_index
         attempt.segment = segment

         local on_success = function(path)
            local a = current(token)
            if not a then return end
            if a.wait_timer then
               _c.solved_during_wait = _c.solved_during_wait + 1
               _kill_timer(a)
            end
            a.exhaustions = 0
            table.insert(paths, path)
            local next_start_location = path:get_finish_point()
            waypoint_index = waypoint_index + 1
            if waypoint_index <= #waypoints then
               find_next_path(next_start_location, waypoints[waypoint_index])
            else
               a.status = 'done'
               _c.think_outputs = _c.think_outputs + 1
               -- Ownership invariant (G-708 p2): the stock field must name
               -- the object this route was computed for. Counted, never
               -- corrected -- a nonzero count is a defect, not a repair.
               if self._patrollable_object ~= patrollable_object then
                  _c.output_mismatch = _c.output_mismatch + 1
               end
               self:_set_think_output(paths, patrollable_object)
            end
         end

         local on_exhausted = function()
            local a = current(token)
            if not a then return end
            if a.segment ~= segment then return end   -- late fan-out for an advanced segment
            _c.seg_exhausted = _c.seg_exhausted + 1
            if a.wait_timer then return end             -- one wait per exhaustion burst
            a.exhaustions = a.exhaustions + 1
            local n = a.exhaustions
            local wait_ms = math.min(MAX_WAIT_MS, BASE_MS * n)
            _c.waits = _c.waits + 1
            a.wait_timer = radiant.set_realtime_timer('v313f3 exhaustion wait', wait_ms, function()
               local a2 = current(token)
               if not a2 then return end
               a2.wait_timer = nil
               if a2.segment ~= segment then return end -- solved meanwhile
               local ent = self._entity
               local connected = ent and ent:is_valid() and finish ~= nil
                  and radiant.terrain.is_standable(ent, finish)
                  and _radiant.sim.topology.are_connected(ent, finish)
               local verdict = _decide(n, connected)
               if verdict == 'restart' then
                  -- Restart only this segment from the same start: reap
                  -- the own handle + proxy, then re-issue the search.
                  _c.seg_restarts = _c.seg_restarts + 1
                  if a2.pathfinder then
                     pcall(function() a2.pathfinder:destroy() end)
                     if rawget(self, '_pathfinder') == a2.pathfinder then
                        self._pathfinder = nil
                     end
                     a2.pathfinder = nil
                     _c.reaps = _c.reaps + 1
                  end
                  find_next_path(start, finish)
               else
                  if connected then
                     _c.cap_terminals = _c.cap_terminals + 1   -- restart cap reached
                  end
                  go_terminal(a2)
               end
            end)
         end

         self:_create_patrol_point_entity(finish)
         local pf = self._entity:add_component('stonehearth:pathfinder')
                       :find_path_to_entity(start, self._proxy_entity, on_success, on_exhausted)
         self._pathfinder = pf                -- stock field stays stock-true
         attempt.pathfinder = pf              -- record ownership
         attempt.proxy = self._proxy_entity   -- record ownership
         -- Positive control (gate v313_fix3_inject_exhaust, default OFF):
         -- a SYNCHRONOUS simulated exhausted fan-out right after the search
         -- starts (R268: a deferred one arrived after single-segment routes
         -- had already solved). Arms the wait; the real solve then cancels it
         -- (solved_during_wait). Together with the sky target below (every
         -- fifth search, see _find_path) the wait-fires -> re-validate ->
         -- terminal path is exercised too. Native search untouched.
         if INJECT_EXHAUST and segment == 1 then
            _c.injected = (_c.injected or 0) + 1
            on_exhausted()
         end
      end
      find_next_path(start_location, waypoints[waypoint_index])
      return true
   end)
   t:fault('after_find')

   local old_stop = GPR.stop_thinking
   t:mut(GPR, 'stop_thinking', function(self, ai, entity, args)
      local a = self._sperf_attempt
      if a then
         a.status = 'dead'
         self._sperf_token = (self._sperf_token or 0) + 1
         _reap(self, a)
         self._sperf_attempt = nil
      end
      self._sperf_failed = nil
      return old_stop(self, ai, entity, args)
   end)
   t:commit()
end

local function _counters_row()
   return string.format('searches=%d coalesced=%d replaced=%d stale_dropped=%d seg_exhausted=%d waits=%d solved_during_wait=%d seg_restarts=%d terminal=%d cap_terminals=%d resumes=%d failed_skips=%d reaps=%d think_outputs=%d output_mismatch=%d injected=%d injected_sky=%d',
      _c.searches, _c.coalesced, _c.replaced, _c.stale_dropped, _c.seg_exhausted, _c.waits,
      _c.solved_during_wait, _c.seg_restarts, _c.terminal, _c.cap_terminals, _c.resumes,
      _c.failed_skips, _c.reaps, _c.think_outputs, _c.output_mismatch, _c.injected or 0, _c.injected_sky or 0)
end

local function _install()
   INJECT_EXHAUST = radiant.util.get_config('v313_fix3_inject_exhaust', false) == true
   if INJECT_EXHAUST then
      log:always('V313F3 INJECT-EXHAUST ARMED (test-only: synchronous simulated exhaustion per first segment + sky target every fifth search)')
   end
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v313_fix3', V313F3.txn_body)
   if not ok then
      error(err, 0)
   end
   -- Bounded diagnostics only in benchmark boots: one aggregate row per
   -- minute when counters moved, one FINAL row at completion.
   if radiant.util.get_config('benchmark', false) == true then
      local last = ''
      radiant.set_realtime_interval('v313f3 counters', 60000, function()
         local s = _counters_row()
         if s ~= last then
            last = s
            log:always('V313F3 counters %s', s)
         end
      end)
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         log:always('V313F3 FINAL %s', _counters_row())
      end)
   end
end

function V313F3.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v313_fix3', true) ~= true then
      log:always('PATCH v313_fix3 SKIPPED (gate off; awaiting G-702 verification matrix)')
      return
   end
   if radiant.util.get_config('v313_fix', false) == true
      or radiant.util.get_config('v313_fix2', false) == true then
      log:always('PATCH v313_fix3 SKIPPED (v1/v2 explicitly on -- no coexistence)')
      return
   end
   local ok, err = pcall(_install)
   if ok then
      log:always('PATCH v313_fix3 INSTALLED (bounded exhaustion wait + prune re-validation; stock selection untouched)')
   else
      log:always('PATCH v313_fix3 SKIPPED err=%s', tostring(err))
   end
end

return V313F3
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 34b8fa3a
