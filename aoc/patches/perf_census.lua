
local Census = {}

local _installed = false
local CAP = 600   -- Cap unique keys; overflow goes to __overflow.

local _events = {}
local _listens = {}
local _timers = {}
local _entdata = {}
local _regions = { calls = 0, samples = {} }

local function _bump(t, key)
   if t[key] then
      t[key] = t[key] + 1
      return
   end
   local n = 0
   for _ in pairs(t) do
      n = n + 1
   end
   if n >= CAP then
      t.__overflow = (t.__overflow or 0) + 1
   else
      t[key] = 1
   end
end

local function _top(t, k)
   local arr = {}
   for name, count in pairs(t) do
      arr[#arr + 1] = { name = name, count = count }
   end
   table.sort(arr, function(a, b) return a.count > b.count end)
   local out = {}
   for i = 1, math.min(k, #arr) do
      out[#out + 1] = string.format('%s=%d', arr[i].name, arr[i].count)
   end
   return table.concat(out, ' ')
end

local function _install(log)
   local ev = radiant.events
   local old_trigger = ev.trigger
   local old_trigger_async = ev.trigger_async
   local old_listen = ev.listen
   local old_listen_once = ev.listen_once
   ev.trigger = function(obj, event, ...)
      _bump(_events, tostring(event))
      local rets = { old_trigger(obj, event, ...) }
      return unpack(rets)
   end
   ev.trigger_async = function(obj, event, ...)
      _bump(_events, tostring(event))
      local rets = { old_trigger_async(obj, event, ...) }
      return unpack(rets)
   end
   ev.listen = function(obj, event, ...)
      _bump(_listens, tostring(event))
      local rets = { old_listen(obj, event, ...) }
      return unpack(rets)
   end
   ev.listen_once = function(obj, event, ...)
      _bump(_listens, tostring(event))
      local rets = { old_listen_once(obj, event, ...) }
      return unpack(rets)
   end

   local cal = stonehearth.calendar
   for _, name in ipairs({ 'set_timer', 'set_interval', 'set_alarm',
                           'set_persistent_timer', 'set_persistent_interval',
                           'set_persistent_alarm' }) do
      local old = cal[name]
      if type(old) == 'function' then
         cal[name] = function(self, a, ...)
            _bump(_timers, name .. ':' .. tostring(a))
            local rets = { old(self, a, ...) }
            return unpack(rets)
         end
      end
   end

   -- 4: one get_entity_data call per key; see entities.lua:640-660.
   local old_ged = radiant.entities.get_entity_data
   radiant.entities.get_entity_data = function(arg0, key, throw_error)
      _bump(_entdata, tostring(key))
      local r = old_ged(arg0, key, throw_error)
      return r
   end

   local ok_ts = pcall(function()
      local TS = radiant.mods.require('stonehearth.services.server.terrain.terrain_service')
      local old_ur = TS._update_regions
      TS._update_regions = function(self)
         _regions.calls = _regions.calls + 1
         if _regions.calls % 50 == 1 and #_regions.samples < 6
            and type(debug) == 'table' and type(debug.traceback) == 'function' then
            local okt, tb = pcall(debug.traceback, '', 2)
            if okt and type(tb) == 'string' then
               _regions.samples[#_regions.samples + 1] = tb:gsub('%s+', ' '):sub(1, 320)
            end
         end
         return old_ur(self)
      end
   end)
   if not ok_ts then
      log:always('PERFCENSUS regions-wrapper hoppades over')
   end
end

local function _report(log, final)
   local tag = final and 'FINAL' or 'SUMMARY'
   log:always('PERFCENSUS %s EVENTS %s', tag, _top(_events, 40))
   log:always('PERFCENSUS %s LISTENS %s', tag, _top(_listens, 30))
   log:always('PERFCENSUS %s TIMERS %s', tag, _top(_timers, 30))
   log:always('PERFCENSUS %s ENTDATA %s', tag, _top(_entdata, 30))
   log:always('PERFCENSUS %s REGIONS calls=%d', tag, _regions.calls)
   if final then
      for i, s in ipairs(_regions.samples) do
         log:always('PERFCENSUS REGTRACE %d: %s', i, s)
      end
   end
end

function Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('perf_census'))
   local enabled = radiant.util.get_config('perf_census', false) == true
   if not enabled then
      return
   end

   local ok, err = pcall(_install, log)
   log:always('PATCH perf_census %s%s',
      ok and 'INSTALLED (research volume census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('perf census report', 120000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _report(log, finished)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 93179030
