--[[
   V-934 A finished building's ladders and scaffolding go at once instead of after the gathering (gate v934_fix; kill
   switch mods.aoc.v934_fix=false; SP only via lib.mp_gate; needs v755_fix and v904_fix).

   Defect (census part 7, build world 2026-11-01): BuildingCompletionJob:start (building_completion_job.lua:31-57) sends
   the citizens within the building bounds + 2 to the root point and starts the unveil (supports removed) only when every
   one of them has arrived, or after WAIT_FOR_CONGREGATE_TIMEOUT, 30 s REAL time (:12, :54). In 5 of 12 completions
   someone never arrived and the 30 s ran out: 33-37 s from plan done to building complete, 4-4.5 game hours at game
   speed 4 (about 1 at speed 1), while the finished building kept its scaffolding. The wait exists to get people off the
   building before its supports go.

   Fix: right after the job's start (R-755's start, stock start inside) a job still waiting for its gathering is checked
   every CHECK_MS real time with V-904's own test (V904.citizens_up: a citizen of the player 2+ blocks up within the
   bounds + 2). As soon as nobody is up, the unveil starts the way stock's timer starts it (:54-56): _start_unveil with
   stock's should_celebrate (:48-49). While someone is up nothing changes, and stock's 30 s timer stays armed as the cap,
   so the supports never go earlier than stock with anyone on the building (a celebrating job's 7 s celebrate timer ends
   the unveil whether or not V-904 still holds, so the check must come before the unveil, not inside it). The check
   retires itself once the job is no longer waiting. Gathering and celebration tasks, effect, timers and the resource
   teleport are stock. Without an active V-904 or R-755, in MP and for any other shape the stock wait stays.

   A citizen asleep in a bed (sleep_in_bed status) is not counted as up (census part 8, 2026-11-01: every completion
   that still reached the 30 s cap was held by citizens who had gone to sleep in the new beds, two blocks up on the
   building's own floor). They lie on the floor, not on a support, and never answer the gathering either, so stock
   waits out its whole 30 s for them and then removes the supports anyway. Sleeping on the ground up there
   (sleep_on_ground) still counts.
]]

local MPGate = require 'lib.mp_gate'

local V934 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v934'))
local _installed = false
local _active = false
local _c = { starts = 0, armed = 0, checks = 0, held = 0, in_bed = 0, early = 0, stock_first = 0, not_waiting = 0, no_v904 = 0,
             mp = 0, err = 0, delivered = 0 }
local SLEEP_IN_BED = 'stonehearth:ai.actions.status_text.sleep_in_bed'   -- sleep_in_bed_adjacent / sleep_in_current_bed
V934.counters = _c
V934._cell_active = false
V934.CHECK_MS = 250

local JOB_PATH = 'stonehearth.components.building2.building_completion_job'
-- building_completion_job.lua:14-15; R-755 pins start's body hash, so these are the values its :48-49 compares with
local DESERVE_CELEBRATION_TIME = 6 * 3600
local DESERVE_CELEBRATION_NODES = 10

function V934.should_celebrate(job)
   return job._num_plan_nodes > DESERVE_CELEBRATION_NODES and job._build_time > DESERVE_CELEBRATION_TIME
end

local function _receipt()
   if V934._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V934 DELIVERED #1 a finished building took its supports down without waiting for the gathering') end)
end

-- one check of a waiting job; true when the check is done (unveiled, or the job left 'waiting' another way)
function V934._tick(job, V755, V904, celebrate)
   if V755._phase[job] ~= 'waiting' or MPGate.latched() then
      _c.stock_first = _c.stock_first + 1   -- gathering complete, stock's 30 s cap, retired, or MP
      return true
   end
   _c.checks = _c.checks + 1
   local ok, up = pcall(V904.citizens_up, job)
   if not ok then _c.err = _c.err + 1; return true end   -- unknown: leave it to stock
   for _, c in ipairs(up) do
      local okS, key = pcall(function() return c:get_component('stonehearth:ai'):get_status_text_key() end)
      if not (okS and key == SLEEP_IN_BED) then _c.held = _c.held + 1; return false end
   end
   if #up > 0 then _c.in_bed = _c.in_bed + 1 end
   _c.early = _c.early + 1
   _receipt()
   job:_start_unveil(celebrate)
   return true
end

-- a post-call wrapper on R-755's start
function V934._wrap_start(old, V755, V904)
   return function(self, ...)
      old(self, ...)
      if not _active then return end
      if MPGate.latched() then _c.mp = _c.mp + 1; return end
      _c.starts = _c.starts + 1
      if not V904.is_active() then _c.no_v904 = _c.no_v904 + 1; return end
      -- a synchronous last arrival inside start already unveiled (R-755 runs it once start has returned)
      if V755._phase[self] ~= 'waiting' then _c.not_waiting = _c.not_waiting + 1; return end
      local celebrate = V934.should_celebrate(self)
      local h
      local ok = pcall(function()
         h = radiant.set_realtime_interval('v934 gathering check', V934.CHECK_MS, function()
            local okT, res = pcall(V934._tick, self, V755, V904, celebrate)
            if not okT then _c.err = _c.err + 1 end
            if (res == true or not okT) and h then h:destroy(); h = nil end
            if not okT then error(res, 0) end   -- an unveil fault is reported as stock's timer callback would
         end)
      end)
      if ok and h then _c.armed = _c.armed + 1 else _c.err = _c.err + 1 end   -- no check: stock's 30 s wait
   end
end

local function _install()
   local J = radiant.mods.require(JOB_PATH)
   assert(type(J) == 'table', 'BuildingCompletionJob missing')
   assert(rawget(J, '_aoc_v934') == nil, 'already patched')
   assert(rawget(J, '_aoc_v755') == true, 'R-755 not installed (V-934 needs its phase guard)')
   local V755 = require 'patches.v755_unveil'
   local V904 = require 'patches.v904_egress'
   assert(type(V755._phase) == 'table' and type(V904.is_active) == 'function' and type(V904.citizens_up) == 'function',
      'R-755 / V-904 surface missing')
   local old = rawget(J, 'start')
   assert(type(old) == 'function', 'start missing')
   rawset(J, '_aoc_v934', true)
   rawset(J, 'start', V934._wrap_start(old, V755, V904))
end

function V934.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v934_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v934_fix', true) == false then
      log:always('PATCH v934_fix SKIPPED (kill switch mods.aoc.v934_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v934_fix %s', ok and 'INSTALLED (a finished building takes its supports down as soon as nobody is up on it instead of waiting up to 30 s real time for the gathering; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v934', _c) end) end
end

V934._set_active = function(on) _active = on == true end

return V934
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 249c2ad1
