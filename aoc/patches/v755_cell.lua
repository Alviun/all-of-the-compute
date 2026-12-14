--[[
   V-755 cell (route aoc:drive_v755 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). Real BuildingCompletionJob instances (the live class) on one disposable empty Build2 building
   (BuildingService:_create_new_building), with real realtime timers. A late final congregation is the second
   _start_unveil call that the congregate task's completion callback makes (building_completion_job.lua:74-80); the
   cell makes both calls -- the 30 s timeout's and the last completion's -- in the same tick, before the first 100 ms
   interval fire, which is when the stock overwrite orphans an interval.
     nc       no celebration: after both starts the orphaned interval re-runs _finish_unveil every 100 ms in stock
              (unveil events keep coming); the fix sends exactly one
     cel      celebration: the 7 s celebrate timer finishes; in stock the orphaned interval keeps calling
              _poof_next_supports afterwards; the fix none
     destroy  a start after destroy: stock arms a new interval and sends an unveil; the fix nothing
     restore  a start after restore: stock adds an unveil to restore's; the fix nothing
   setup arms all four, state reads the counts, cleanup destroys listeners, jobs and the building (a stock orphan
   interval cannot be reached and is left to the end of the boot -- it is the defect).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v755_cell'))
local Point3 = _radiant.csg.Point3
local JOB_PATH = 'stonehearth.components.building2.building_completion_job'

local fx = {}

local function _job(J, building, celebrate)
   local job = J(building, Point3(0, 0, 0), celebrate and 20 or 5, celebrate and 30000 or 100)
   local rec = { job = job, events = 0, poof = 0 }
   rec.listener = radiant.events.listen(job, 'stonehearth:build2:building_unveil', function() rec.events = rec.events + 1 end)
   local orig_poof = J._poof_next_supports
   rawset(job, '_poof_next_supports', function(self, ...) rec.poof = rec.poof + 1; return orig_poof(self, ...) end)
   return rec
end

function CELL.setup()
   assert(fx.building == nil, 'already set up')
   local V = require 'patches.v755_unveil'
   local J = radiant.mods.require(JOB_PATH)
   V._cell_active = true
   local bid = stonehearth.building:_create_new_building('player_1')
   local building = stonehearth.building:get_building(bid)
   assert(building and building:is_valid(), 'no disposable building')
   fx.building = building
   fx.recs = {}
   local nc = _job(J, building, false)
   nc.job:start()
   nc.job:_start_unveil(false)
   nc.job:_start_unveil(false)
   fx.recs.nc = nc
   local cel = _job(J, building, true)
   cel.job:start()
   cel.job:_start_unveil(true)
   cel.job:_start_unveil(true)
   fx.recs.cel = cel
   local de = _job(J, building, false)
   de.job:start()
   de.job:destroy()
   de.job:_start_unveil(false)
   fx.recs.destroy = de
   local re = _job(J, building, false)
   re.job:restore()
   re.job:_start_unveil(false)
   fx.recs.restore = re
   fx.r0 = radiant.get_realtime()
   return { building = building:get_id(), wrapped_n = rawget(J, '_aoc_v755') == true and 1 or 0, dup0 = V.counters.dup_unveil }
end

function CELL.state()
   local V = require 'patches.v755_unveil'
   local out = { real_s = radiant.get_realtime() - (fx.r0 or 0), dup_unveil = V.counters.dup_unveil, unveils = V.counters.unveils,
                 ignored_start = V.counters.ignored_start, faults = V.counters.faults }
   for name, rec in pairs(fx.recs or {}) do
      out[name .. '_events'] = rec.events
      out[name .. '_poof'] = rec.poof
      out[name .. '_timer_n'] = rawget(rec.job, '_poof_supports_timer') ~= nil and 1 or 0
      out[name .. '_phase'] = tostring(V._phase and V._phase[rec.job])
   end
   return out
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   for _, rec in pairs(fx.recs or {}) do
      pcall(function() rec.listener:destroy() end)
      pcall(function() rec.job:destroy() end)
   end
   pcall(function()
      if fx.building and fx.building:is_valid() then
         radiant.entities.destroy_entity(fx.building)
         if not fx.building:is_valid() then out.destroyed_n = 1 end
      end
   end)
   pcall(function() require('patches.v755_unveil')._cell_active = false end)
   fx = {}
   log:always('V755CELL cleanup destroyed=%d', out.destroyed_n)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v755_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file de3a9e88
