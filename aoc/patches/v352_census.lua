--[[
   V-352 census probe (shadow-only, gate v352_census, default OFF).
   Every killable entity entering a citizen's sight sensor gets its own
   player-ID trace stored in the observer's _entity_traces, and friendly
   targets additionally get a battery listener
   (aggro_observer.lua:107-211). Contract (Verified V-352): census FIRST
   -- per-observer and total handle counts, create/destroy rates and
   callback recipients in peace (and later a scripted siege). No
   behavior change: pure post-wraps that count and delegate; every
   original return value passes through untouched.
]]

local V352 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false
local _c = { trace_creates = 0, trace_removes = 0, battery_creates = 0,
             battery_removes = 0, ally_battery_cbs = 0, observers = 0,
             err = 0 }
V352.counters = _c

-- Live per-observer census (weak keys: dead observers drop out).
local _live = setmetatable({}, { __mode = 'k' })

local function _install()
   local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   assert(type(AO) == 'table', 'AggroObserver saknas')
   assert(rawget(AO, '_sperf_v352') == nil, 'already installed')
   for _, m in ipairs({ '_trace_entity_in_sensor', '_remove_entity_traces',
                        '_add_battery_trace', '_remove_battery_trace',
                        '_on_ally_battery', 'post_activate' }) do
      assert(type(AO[m]) == 'function', m .. ' saknas')
   end
   local d = debug.getinfo(AO._trace_entity_in_sensor, 'S')
   assert(d.short_src:find('aggro_observer', 1, true),
      'kropp flyttad: ' .. tostring(d.short_src))
   AO._sperf_v352 = true

   local old_trace = AO._trace_entity_in_sensor
   AO._trace_entity_in_sensor = function(self, target, ...)
      _c.trace_creates = _c.trace_creates + 1
      local b = _live[self]
      if b then b.traces = b.traces + 1 end
      return old_trace(self, target, ...)
   end
   local old_rm = AO._remove_entity_traces
   AO._remove_entity_traces = function(self, id, ...)
      _c.trace_removes = _c.trace_removes + 1
      local b = _live[self]
      if b then b.traces = b.traces - 1 end
      return old_rm(self, id, ...)
   end
   local old_ab = AO._add_battery_trace
   AO._add_battery_trace = function(self, target, ...)
      _c.battery_creates = _c.battery_creates + 1
      local b = _live[self]
      if b then b.battery = b.battery + 1 end
      return old_ab(self, target, ...)
   end
   local old_rb = AO._remove_battery_trace
   AO._remove_battery_trace = function(self, target, ...)
      _c.battery_removes = _c.battery_removes + 1
      local b = _live[self]
      if b then b.battery = b.battery - 1 end
      return old_rb(self, target, ...)
   end
   local old_cb = AO._on_ally_battery
   AO._on_ally_battery = function(self, context, ...)
      _c.ally_battery_cbs = _c.ally_battery_cbs + 1
      return old_cb(self, context, ...)
   end
   local old_pa = AO.post_activate
   AO.post_activate = function(self, ...)
      _c.observers = _c.observers + 1
      _live[self] = { traces = 0, battery = 0 }
      return old_pa(self, ...)
   end

   radiant.set_realtime_interval('sperf v352 census', 60000, function()
      -- Ground-truth live census: COUNT the observers' actual
      -- _entity_traces/_battery_listeners tables instead of the
      -- incremental tallies (first run proved _remove_entity_traces
      -- fires for ids without traces -> the running count went
      -- negative; the SS54 rule says fix the instrument, not the data).
      local n, tot_t, tot_b, max_t = 0, 0, 0, 0
      for obs, _ in pairs(_live) do
         n = n + 1
         local ok = pcall(function()
            -- Ground truth (aggro_observer.lua:126-211): player-ID
            -- traces live as _entity_traces[id].player_id_trace and
            -- battery listeners as _entity_traces[id].battery_trace.
            local per = 0
            if type(obs._entity_traces) == 'table' then
               for _, traces in pairs(obs._entity_traces) do
                  if type(traces) == 'table' then
                     if traces.player_id_trace then per = per + 1 end
                     if traces.battery_trace then tot_b = tot_b + 1 end
                  end
               end
            end
            tot_t = tot_t + per
            if per > max_t then max_t = per end
         end)
         if not ok then _c.err = _c.err + 1 end
      end
      log:always('V352CENSUS SUMMARY observers_live=%d live_traces=%d live_battery=%d max_per_obs=%d trace_calls=%d rm_calls=%d bat_add_calls=%d bat_rm_calls=%d ally_cbs=%d err=%d',
         n, tot_t, tot_b, max_t, _c.trace_creates, _c.trace_removes,
         _c.battery_creates, _c.battery_removes, _c.ally_battery_cbs, _c.err)
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v352', _c)
   end)
end

function V352.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v352_census', false) ~= true then
      log:always('PATCH v352_census SKIPPED (gate off; census-first per Verified)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v352_census %s%s',
      ok and 'INSTALLED (aggro handle census, no behavior change)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V352
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b739e17f
