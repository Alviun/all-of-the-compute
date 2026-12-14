--[[
   Job status census (gate jobstatus_census, default off; measurement only, changes nothing). Every SAMPLE_MS real ms
   each player_1 citizen's job uri and AI status text key (AIComponent:get_status_text_key) are tallied; once a minute
   one JOBSTATUS row per job lists its samples and its most frequent statuses. Built for V-870's harvest question
   (2026-10-29): which statuses farmers and workers spend their time in with and without the far-area hold.
]]

local JobStatus = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('jobstatus'))
local _installed = false
local _tally = {}     -- job uri -> { n = samples, s = { [status] = count } }
local _c = { samples = 0, err = 0 }
JobStatus.counters = _c
JobStatus.TOP = 8
JobStatus.SAMPLE_MS = 2000

local function _sample()
   local pop = stonehearth.population:get_population('player_1')
   if not pop then return end
   for _, c in pop:get_citizens():each() do
      local ok = pcall(function()
         if not (c and c:is_valid()) then return end
         local job = c:get_component('stonehearth:job')
         local uri = job and job:get_job_uri() or 'none'
         local ai = c:get_component('stonehearth:ai')
         local k = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or 'none'
         local t = _tally[uri]
         if not t then t = { n = 0, s = {} }; _tally[uri] = t end
         t.n = t.n + 1
         t.s[k] = (t.s[k] or 0) + 1
         _c.samples = _c.samples + 1
      end)
      if not ok then _c.err = _c.err + 1 end
   end
end

local function _rows()
   for uri, t in pairs(_tally) do
      local list = {}
      for k, v in pairs(t.s) do list[#list + 1] = { k = k, v = v } end
      table.sort(list, function(a, b) return a.v > b.v end)
      local parts = {}
      for i = 1, math.min(JobStatus.TOP, #list) do
         parts[#parts + 1] = string.format('%s=%.1f%%', list[i].k, 100 * list[i].v / t.n)
      end
      log:always('JOBSTATUS job=%s samples=%d %s', uri, t.n, table.concat(parts, ' '))
   end
end

function JobStatus.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('jobstatus_census', false) ~= true then
      log:always('PATCH jobstatus_census SKIPPED (default off; census only)')
      return
   end
   JobStatus._sampler = radiant.set_realtime_interval('jobstatus census sample', JobStatus.SAMPLE_MS, function() pcall(_sample) end)
   JobStatus._writer = radiant.set_realtime_interval('jobstatus census rows', 60000, function() pcall(_rows) end)
   log:always('PATCH jobstatus_census INSTALLED (citizen job and status samples every %d ms, JOBSTATUS rows every 60 s)', JobStatus.SAMPLE_MS)
end

return JobStatus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 89d8c330
