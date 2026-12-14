--[[
   V-622 (gate v622_fix, default ON since 2026-09-11 after the batch148 fix/control cells; kill
   switch mods.aoc.v622_fix=false; blue contract 2026-09-11): the stock WorkerPermitManager
   (lib/worker/worker_permit_manager.lua) stops its expire timer at the top of every
   _expire_work_permits sweep (:27-28). An OUTSIDER's is_work_available (:56-76) or begin_working
   (:78-110) on a full project runs that sweep, finds every permit still valid, returns false --
   and never re-arms the timer that end_working armed (:126-130). The wake that would have
   expired the finishing worker's permit and reconsidered the project (:49-52) is lost until some
   other caller happens to sweep again.

   Fix: two wrappers on the live class (MPGate.latched() is the first branch and delegates to the
   shipped body). After the shipped body returned exactly false and no _expire_timer exists, the
   known _start_expire_timer (:142-160) runs once; it creates a timer only when some permit has a
   future expire_time, so a full project without pending expiries stays timer-free as shipped.

   Second named change (G-914 GO, 2026-09-11): _expire_work_permits (:27-54) is replaced by a
   pinned private replica whose only difference is the boundary at :36, `expire_time <= now`
   instead of `<`. The deadline is `now + realtime_to_game_seconds(4)` (:126-130), tick-aligned at
   the shipped speeds, the TimeTracker fires when `expire <= now` (time_tracker_controller.lua:83)
   with that same `now`, so the re-armed (or shipped) timer callback ran with now == deadline and
   the strict comparison expired nothing: a wake that released no permit (batch146). Timer stop,
   log lines, counts and the reconsider transition (:49-52) are the shipped lines; MP runs the
   shipped body. Nothing else changes: the four-second grace (:1), the MAXIMUM deadline (:150),
   the holder renewal (:63-67, :83-89), the acquire transition (:104-108), _max_workers and
   destroy are the shipped bodies.

   One bounded `V622 DELIVERED #1` receipt the first time a natural denied query re-arms a timer
   the shipped body had left dead; cell provenance goes to cell_rearmed. Boundary expiries (a
   permit released at exactly its deadline) are counted in boundary_expiries / cell_boundary_expiries.
]]

local MPGate = require 'lib.mp_gate'

local V622 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v622'))
local _installed = false
local _c = { queries = 0, acquires = 0, denied = 0, rearmed = 0, no_future_expiry = 0, already_armed = 0, cell_rearmed = 0, delivered = 0, delegated_mp = 0,
             sweeps = 0, boundary_expiries = 0, cell_boundary_expiries = 0 }
V622.counters = _c
V622._cell_active = false

local SRC = 'worker_permit_manager'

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

-- After a denied outsider call: re-arm through the shipped _start_expire_timer when the sweep
-- left no timer. The shipped body decides whether any future expiry exists.
local function _rearm(self, branch)
   _c.denied = _c.denied + 1
   if self._expire_timer ~= nil then
      _c.already_armed = _c.already_armed + 1
      return
   end
   self:_start_expire_timer()
   if self._expire_timer == nil then
      _c.no_future_expiry = _c.no_future_expiry + 1
      return
   end
   if V622._cell_active then
      _c.cell_rearmed = _c.cell_rearmed + 1
   else
      _c.rearmed = _c.rearmed + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V622 DELIVERED #1 denied %s on a full project re-armed the permit expire timer the shipped sweep had stopped (project %s)', branch, tostring(self._project_entity))
      end
   end
end

-- Replica of _expire_work_permits (:27-54); the one change is `<=` at the :36 boundary, so a
-- permit whose deadline equals the callback's `now` expires at the wake. `self` is the live manager.
function V622._expire_replica(self)
   self:_stop_expire_timer()

   local now = stonehearth.calendar:get_elapsed_time()

   local old_count = 0
   local valid_count = 0
   for id, permit in pairs(self._work_permits) do
      old_count = old_count + 1
      if permit.expire_time and permit.expire_time <= now then
         if permit.expire_time == now then
            if V622._cell_active then
               _c.cell_boundary_expiries = _c.cell_boundary_expiries + 1
            else
               _c.boundary_expiries = _c.boundary_expiries + 1
            end
         end
         -- we can totally take this guy's permit!  go ahead and expire it, too.
         if permit.worker then
            self:_log('debug', 'expiring %s permit', permit.worker)
         end
         self._work_permits[id] = nil
      else
         valid_count = valid_count + 1
      end
   end

   -- if we were maxed out but are no longer, re-trigger on the project so the
   -- bfs can start looking for it again.
   if old_count == self._max_workers and valid_count < self._max_workers then
      self:_log('debug', 'reconsidering, since work is available')
      stonehearth.ai:reconsider_entity(self._project_entity, 'work is now available')
   end
   return valid_count, old_count
end

-- Wraps the two outsider entry points and the sweep on the live class; exposed for the offline test.
function V622._wrap(C)
   assert(type(C) == 'table', 'WorkerPermitManager missing')
   assert(rawget(C, '_aoc_v622') == nil, 'already patched')
   local old_available = _pin(C.is_work_available, 'is_work_available', 56, 76)
   local old_begin = _pin(C.begin_working, 'begin_working', 78, 110)
   local old_sweep = _pin(C._expire_work_permits, '_expire_work_permits', 27, 54)
   -- The contract the re-arm and the replica rely on, in the shapes this fix was written against.
   _pin(C.end_working, 'end_working', 112, 133)
   _pin(C._stop_expire_timer, '_stop_expire_timer', 135, 140)
   _pin(C._start_expire_timer, '_start_expire_timer', 142, 160)
   _pin(C._log, '_log', 22, 25)
   C._aoc_v622 = true
   C._expire_work_permits = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_sweep(self)
      end
      _c.sweeps = _c.sweeps + 1
      return V622._expire_replica(self)
   end
   C.is_work_available = function(self, worker)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_available(self, worker)
      end
      _c.queries = _c.queries + 1
      local available = old_available(self, worker)
      if available == false then
         _rearm(self, 'query')
      end
      return available
   end
   C.begin_working = function(self, worker)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_begin(self, worker)
      end
      _c.acquires = _c.acquires + 1
      local granted = old_begin(self, worker)
      if granted == false then
         _rearm(self, 'acquire')
      end
      return granted
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.lib.worker.worker_permit_manager')
   V622._wrap(C)
end

function V622.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v622_fix', true) ~= true then
      log:always('PATCH v622_fix SKIPPED (kill switch mods.aoc.v622_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v622_fix %s', ok and 'INSTALLED (denied worker permit queries re-arm the expire timer the sweep stopped; a permit expires at exactly its deadline; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v622', _c) end)
   end
end

return V622
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 30ec3095
