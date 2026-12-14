--[[
   Optional recipe-tree build and serialization census, disabled by default.
   Measures rebuild time and encoded size without changing JobInfo state.
]]

local json = require 'lib.json_encode'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v560census'))

local V560Census = {}

local _installed = false
local _c = {
   j66_builds = 0,
   j66_build_ms = 0,
}
local _trees = {}   -- job alias -> bytes from the latest build

local function _j66()
   local JIC = require 'stonehearth.services.server.job.job_info_controller'
   assert(type(JIC) == 'table', 'JobInfoController is missing')
   assert(type(JIC._build_craftable_recipe_list) == 'function',
      '_build_craftable_recipe_list is missing')
   assert(rawget(JIC, '_sperf_j66') == nil, 'already probed')
   JIC._sperf_j66 = true

   local old = JIC._build_craftable_recipe_list
   JIC._build_craftable_recipe_list = function(self, ...)
      local t0 = radiant.get_realtime()
      local rets = { old(self, ...) }
      _c.j66_builds = _c.j66_builds + 1
      _c.j66_build_ms = _c.j66_build_ms + (radiant.get_realtime() - t0) * 1000
      -- Full encoding is expensive, so it runs only inside this opt-in census.
      -- Encoding failures must not affect JobInfo behavior.
      pcall(function()
         -- Key by alias AND player: multiple populations instantiate the
         -- same job alias, and instance identity decides the real cost.
         local alias = tostring((self._sv and self._sv.alias) or 'unknown')
            .. '@' .. tostring((self._sv and self._sv.player_id) or '?')
         local rl = self._sv and self._sv.recipe_list
         if rl then
            _trees[alias] = #json.encode(rl)
         end
      end)
      return unpack(rets)
   end
end

local function _totals()
   local jobs, bytes, max_b = 0, 0, 0
   local max_job = '-'
   for alias, b in pairs(_trees) do
      jobs = jobs + 1
      bytes = bytes + b
      if b > max_b then
         max_b = b
         max_job = alias
      end
   end
   return jobs, bytes, max_b, max_job
end

function V560Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Do not tail-call get_config; its category lookup uses a fixed stack level.
   local enabled = radiant.util.get_config('v560_census', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(_j66)
   log:always('PATCH j66_recipe_tree_census %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v560census summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         local jobs, bytes, max_b, max_job = _totals()
         log:always('V560CENSUS %s j66_builds=%d j66_build_ms=%d j66_jobs=%d j66_bytes=%d j66_bytes_max=%d j66_max_job=%s',
            finished and 'FINAL' or 'SUMMARY',
            _c.j66_builds, _c.j66_build_ms, jobs, bytes, max_b, max_job)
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

return V560Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c50b137
