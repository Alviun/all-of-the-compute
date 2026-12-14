
local V073 = {}

local _installed = false
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v073shadow'))

local _live = setmetatable({}, { __mode = 'k' })
local c = { starts = 0, stops = 0, live = 0, peak = 0, releases = 0,
            res_releases = 0, fanout = 0, pred_hits = 0, actual_hits = 0,
            max_same_id = 0 }
V073.counters = c

function V073._register(s)
   if not _live[s] then
      _live[s] = true
      c.starts = c.starts + 1
      c.live = c.live + 1
      if c.live > c.peak then c.peak = c.live end
   end
end

function V073._deregister(s)
   if _live[s] then
      _live[s] = nil
      c.stops = c.stops + 1
      c.live = c.live - 1
   end
end

local function _lease_name()
   local n = stonehearth.ai and rawget(stonehearth.ai, 'RESERVATION_LEASE_NAME')
   if type(n) == 'string' then return n end
   local ok, v = pcall(function() return stonehearth.constants.ai.RESERVATION_LEASE_NAME end)
   if ok and type(v) == 'string' then return v end
   return nil
end
V073._lease_name = _lease_name

function V073._on_release(e)
   c.releases = c.releases + 1
   if e and e.lease_name ~= nil and e.lease_name == _lease_name() then
      c.res_releases = c.res_releases + 1
      local s_now = 0
      local pred = 0
      for s in pairs(_live) do
         s_now = s_now + 1
         local ok = pcall(function()
            if s._solutions and s._solutions[e.entity_id] then
               pred = pred + 1
            end
         end)
         local _ = ok
      end
      c.fanout = c.fanout + s_now
      c.pred_hits = c.pred_hits + pred
      if pred > c.max_same_id then c.max_same_id = pred end
   end
end

local function _install()
   local IS = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   assert(type(IS) == 'table', 'IpfSearch saknas')
   assert(rawget(IS, '_sperf_v073') == nil, 'already installed')
   local function _owned(fn, l1)
      local d = debug.getinfo(fn, 'S')
      if d.short_src:find('aoc/patches/', 1, true) then return true end
      return d.short_src:find('ipf_search', 1, true) and d.linedefined == l1
   end
   assert(_owned(IS._start_pathfinder, 109), '_start_pathfinder okand agare: '
      .. tostring(debug.getinfo(IS._start_pathfinder, 'S').short_src))
   assert(_owned(IS._stop_pathfinder, 162), '_stop_pathfinder okand agare: '
      .. tostring(debug.getinfo(IS._stop_pathfinder, 'S').short_src))
   assert(_owned(IS._on_leased_solution_ready, 233), '_on_leased_solution_ready okand agare: '
      .. tostring(debug.getinfo(IS._on_leased_solution_ready, 'S').short_src))
   assert(type(_lease_name()) == 'string', 'leasenamnet kan inte losas (varken service eller constants)')
   log:always('V073SHADOW DIAG service_attr=%s constants=%s',
      tostring(stonehearth.ai.RESERVATION_LEASE_NAME),
      tostring(stonehearth.constants.ai.RESERVATION_LEASE_NAME))
   IS._sperf_v073 = true

   local old_start = IS._start_pathfinder
   IS._start_pathfinder = function(self, ...)
      local r = old_start(self, ...)
      V073._register(self)
      return r
   end

   local old_stop = IS._stop_pathfinder
   IS._stop_pathfinder = function(self, ...)
      V073._deregister(self)
      return old_stop(self, ...)
   end

   local old_ready = IS._on_leased_solution_ready
   IS._on_leased_solution_ready = function(self, ...)
      c.actual_hits = c.actual_hits + 1
      return old_ready(self, ...)
   end

   radiant.events.listen(radiant, 'stonehearth:lease_released', V073._on_release)

   radiant.set_realtime_timer('v073 selftest', 2000, function()
      local ok, err = pcall(function()
         local f1 = setmetatable({ _solutions = { [-73073] = { dst = false } } }, { __index = IS })
         local f2 = setmetatable({ _solutions = {} }, { __index = IS })
         V073._register(f1)
         V073._register(f2)
         local base_fan = c.fanout
         local base_pred = c.pred_hits
         radiant.events.trigger(radiant, 'stonehearth:lease_released',
            { lease_name = _lease_name(), entity_id = -73073 })
         assert(c.fanout - base_fan >= 2, 'fanout rorde sig inte')
         assert(c.pred_hits - base_pred == 1, 'pred_hits=' .. (c.pred_hits - base_pred))
         local base_res = c.res_releases
         radiant.events.trigger(radiant, 'stonehearth:lease_released',
            { lease_name = 'sperf_v073_other', entity_id = -73073 })
         assert(c.res_releases == base_res, 'leasenamnsgrinden lacker')
         V073._deregister(f1)
         V073._deregister(f2)
      end)
      log:always('V073SHADOW SELFTEST %s%s', ok and 'GRON' or 'ROD',
         ok and '' or (' err=' .. tostring(err)))
      c.releases = 0
      c.res_releases = 0
      c.fanout = 0
      c.pred_hits = 0
      c.actual_hits = 0
      c.max_same_id = 0
   end)

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v073 shadow', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V073SHADOW %s starts=%d stops=%d live=%d peak=%d releases=%d res_releases=%d fanout=%d pred_hits=%d actual_hits=%d max_same_id=%d',
            finished and 'FINAL' or 'SUMMARY', c.starts, c.stops, c.live,
            c.peak, c.releases, c.res_releases, c.fanout, c.pred_hits,
            c.actual_hits, c.max_same_id)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

function V073.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v073_shadow', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v073_shadow %s%s',
      ok and 'INSTALLED (read-only broker shadow, selftest gron)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V073
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 53eeb7e7
