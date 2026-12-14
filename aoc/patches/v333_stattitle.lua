--[[
   V-333 (G-331, green C) read-only census of the stat -> title event
   chain. Path-trace:
     statistics_component.lua:79-87  every stat change triggers
       'stonehearth_ace:stat_changed' (async unless sync passed)
     titles_component.lua:19,224-234 TitlesComponent handles it per
       entity: population:get_titles_for_statistic
     ace_population_faction.lua:545-565 registry lookup
       titles[category][name]; nil = the stat has no title mapping,
       empty result = value below every rank threshold, nonempty =
       granted title ranks.
   G-331 forbids any event gate until third-party listeners and the
   net cost are settled; this module MEASURES only:
     - events fired (sync/async split) and producer callsites
     - per-handler classification: registry_miss / below_next /
       same_rank / new_rank (vs the entity's current titles)
     - handler wall in microseconds (hi-res clock via SubProfiler)
   The classification lookup runs the same pure registry function the
   stock handler runs (double lookup, census-gated only).
   Gate: v333_census (default off). ACE-only.
]]

local V333 = {}

local _installed = false
local _c = {
   events = 0, events_sync = 0, events_async = 0,
   handler_calls = 0, handler_us = 0, lookup_us = 0,
   registry_miss = 0, below_next = 0, same_rank = 0, new_rank = 0,
   no_population = 0, err = 0,
}
V333.counters = _c

local _clock = nil
-- V301-EXEMPT: clock failure is observable as clock=none in the census line.
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   if type(picked) == 'function' then
      _clock = picked
   end
end)

-- Producer callsites, capped.
local _sites = {}
local _site_n = 0
local SITE_CAP = 128

local function _tally_site()
   local site = '~unknown'
   -- V301-EXEMPT: failure is observable as the ~unknown site bucket.
   pcall(function()
      local dbg = rawget(_G, 'debug')
      if type(dbg) == 'table' and type(dbg.getinfo) == 'function' then
         -- Fixed level math fails through the pcall C-frame (first
         -- smoke attributed everything to our own wrapper): walk up
         -- instead until the frame is outside this file and the
         -- statistics component -- that frame is the real producer.
         for lvl = 2, 12 do
            local info = dbg.getinfo(lvl, 'Sl')
            if info == nil then
               break
            end
            local src = tostring(info.short_src)
            if not src:find('v333_stattitle', 1, true)
                  and not src:find('statistics_component', 1, true)
                  and src ~= '[C]' then
               site = src .. ':' .. tostring(info.currentline)
               break
            end
         end
      end
   end)
   local n = _sites[site]
   if n == nil then
      if _site_n >= SITE_CAP then
         site = '~overflow'
         n = _sites[site] or 0
      else
         _site_n = _site_n + 1
         n = 0
      end
   end
   _sites[site] = n + 1
end

-- Pure classification, exposed for the control. titles_result is what
-- get_titles_for_statistic returned; current is the entity's
-- _sv.titles map (title -> rank).
function V333._classify(titles_result, current)
   if titles_result == nil then
      return 'miss'
   end
   local any = false
   local is_new = false
   for title, rank in pairs(titles_result) do
      any = true
      local cur = current and current[title]
      if cur == nil or cur < rank then
         is_new = true
      end
   end
   if not any then
      return 'below'
   end
   return is_new and 'new' or 'same'
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local Stats = radiant.mods.require('stonehearth_ace.components.statistics.statistics_component')
   assert(type(Stats) == 'table', 'StatisticsComponent saknas')
   assert(type(Stats._trigger_on_changed) == 'function', '_trigger_on_changed saknas')
   assert(rawget(Stats, '_sperf_v333') == nil, 'already patched')
   Stats._sperf_v333 = true

   -- M16 quarantine (2026-08-20): the first Ottoman leg with the
   -- getinfo stack WALK in this hot path died 0xC0000409 (native
   -- fastfail, stonehearthd.dll+0x169CE4, dump 28560). Attribution is
   -- UNPROVEN, but the walk (up to 12 debug.getinfo per event at
   -- Ottoman volume) is the new variable -- so callsite tallying is
   -- behind its OWN sub-gate and off by default; the classification
   -- census carries no getinfo at all. Bisect one variable at a time.
   local sites_on = radiant.util.get_config('v333_sites', false) == true
   local old_trigger = Stats._trigger_on_changed
   Stats._trigger_on_changed = function(self, category, name, value, sync)
      local okc = pcall(function()
         _c.events = _c.events + 1
         if sync then
            _c.events_sync = _c.events_sync + 1
         else
            _c.events_async = _c.events_async + 1
         end
         if sites_on then
            _tally_site()
         end
      end)
      if not okc then
         _c.err = _c.err + 1
      end
      return old_trigger(self, category, name, value, sync)
   end

   local Titles = radiant.mods.require('stonehearth_ace.components.titles.titles_component')
   assert(type(Titles) == 'table', 'TitlesComponent saknas')
   assert(type(Titles._on_stat_changed) == 'function', '_on_stat_changed saknas')
   assert(rawget(Titles, '_sperf_v333') == nil, 'titles already patched')
   Titles._sperf_v333 = true

   local old_handler = Titles._on_stat_changed
   Titles._on_stat_changed = function(self, args)
      _c.handler_calls = _c.handler_calls + 1
      local okc = pcall(function()
         local t0 = _clock and _clock() or nil
         local population = stonehearth.population:get_population(self._entity:get_player_id())
         if population == nil then
            _c.no_population = _c.no_population + 1
            return
         end
         local titles = population:get_titles_for_statistic(self._entity, args)
         if t0 then
            _c.lookup_us = _c.lookup_us + math.floor((_clock() - t0) * 1000000 + 0.5)
         end
         local class = V333._classify(titles, self._sv and self._sv.titles)
         if class == 'miss' then
            _c.registry_miss = _c.registry_miss + 1
         elseif class == 'below' then
            _c.below_next = _c.below_next + 1
         elseif class == 'same' then
            _c.same_rank = _c.same_rank + 1
         else
            _c.new_rank = _c.new_rank + 1
         end
      end)
      if not okc then
         _c.err = _c.err + 1
      end
      if _clock then
         local t0 = _clock()
         local r = old_handler(self, args)
         _c.handler_us = _c.handler_us + math.floor((_clock() - t0) * 1000000 + 0.5)
         return r
      end
      return old_handler(self, args)
   end
end

-- FINDINGS section 54 control: every class must be produced exactly,
-- and the alarm direction is a promotion misread as a no-op (a new
-- rank classified 'same' would hide the entire net cost question).
local function _run_control(log)
   local fails = {}
   local function check(cond, label)
      if not cond then
         fails[#fails + 1] = label
      end
   end
   check(V333._classify(nil, {}) == 'miss', 'miss_klassad')
   check(V333._classify({}, {}) == 'below', 'below_klassad')
   check(V333._classify({ hunter = 2 }, { hunter = 2 }) == 'same', 'same_klassad')
   check(V333._classify({ hunter = 2 }, { hunter = 1 }) == 'new', 'ranghojning_ar_new')
   check(V333._classify({ hunter = 1 }, {}) == 'new', 'ny_titel_ar_new')
   check(V333._classify({ hunter = 1, baker = 1 }, { hunter = 1 }) == 'new', 'delvis_ny_ar_new')
   log:always('V333CONTROL %s legs=6%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   return #fails == 0
end

local function _start_telemetry(log)
   -- 5 s tick, SUMMARY every 12th, FINAL within 5 s of benchmark_done.
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v333 census', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      local tag = finished and 'FINAL' or 'SUMMARY'
      log:always('V333CENSUS %s events=%d sync=%d async=%d handler_calls=%d handler_us=%d lookup_us=%d miss=%d below=%d same=%d new=%d no_pop=%d clock=%s err=%d',
         tag, _c.events, _c.events_sync, _c.events_async,
         _c.handler_calls, _c.handler_us, _c.lookup_us,
         _c.registry_miss, _c.below_next, _c.same_rank, _c.new_rank,
         _c.no_population, _clock and 'hi' or 'none', _c.err)
      pcall(function()
         local arr = {}
         for k, n in pairs(_sites) do
            arr[#arr + 1] = { k = k, n = n }
         end
         table.sort(arr, function(a, b) return a.n > b.n end)
         local parts = {}
         for i = 1, math.min(10, #arr) do
            parts[#parts + 1] = arr[i].k .. '=' .. arr[i].n
         end
         log:always('V333SITES %s [%s]', tag, table.concat(parts, ' | '))
      end)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function V333.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v333'))

   if radiant.util.get_config('v333_census', false) ~= true then
      log:always('PATCH v333_census SKIPPED (gate off)')
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v333_census SKIPPED (ACE not present)')
      return
   end

   local okc = pcall(_run_control, log)
   if not okc then
      log:always('V333CONTROL FAIL err=pcall')
   end

   local ok, err = pcall(_install)
   log:always('PATCH v333_census %s%s',
      ok and 'INSTALLED (read-only stat->title chain census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   _start_telemetry(log)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v333', _c)
   end)
end

return V333
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7017cc90
