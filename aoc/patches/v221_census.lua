--[[
   V-221 (gate v221_census, default OFF): four separate native traces
   are opened against the SAME citizen sight sensor -- AggroObserver
   (aggro_observer.lua:52-65), FindTargetObserver (ACE override body
   :44), FindHealableTargetObserver (:42) and PopulationFaction's
   threat monitor (population_faction.lua:744). The PerceptionHub fix
   needs a measured baseline first: how many entities actually carry
   2/3/4 concurrent sight traces in a live world, and that opens and
   closes stay balanced.

   Census only -- pure +1 wrappers around the exact open/close sites,
   no behavior change. Per-entity multiplicity is recomputed at each
   summary from the live open-state, so the distribution line is a
   direct read of the redundancy V-221 would collapse (3H+M -> H).
]]

local V221 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v221'))
local _installed = false
local _c = {
   agg_open = 0, agg_close = 0,
   ft_open = 0, ft_close = 0,
   heal_open = 0, heal_close = 0,
   pop_open = 0,
   err = 0,
}
V221.counters = _c

-- Live open-state per entity id, per source.
local _agg, _ft, _heal = {}, {}, {}
-- Weak set of PopulationFaction instances seen opening traces; their
-- live _sensor_traces tables are read directly at summary time.
local _pops = setmetatable({}, { __mode = 'k' })

local function _eid(entity)
   local ok, id = pcall(function() return entity:get_id() end)
   return ok and id or nil
end

local function _wrap_pair(cls, open_m, close_m, trace_field, get_entity, book, ok, ck)
   local old_open = cls[open_m]
   assert(type(old_open) == 'function', open_m .. ' saknas')
   cls[open_m] = function(self, ...)
      local r = old_open(self, ...)
      if self[trace_field] then
         local id = _eid(get_entity(self))
         if id then
            book[id] = true
            _c[ok] = _c[ok] + 1
         end
      end
      return r
   end
   local old_close = cls[close_m]
   assert(type(old_close) == 'function', close_m .. ' saknas')
   cls[close_m] = function(self, ...)
      if self[trace_field] then
         local id = _eid(get_entity(self))
         if id and book[id] then
            book[id] = nil
            _c[ck] = _c[ck] + 1
         end
      end
      return old_close(self, ...)
   end
end

local function _install()
   local AGG = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   local FTO = radiant.mods.require('stonehearth.ai.observers.find_target_observer')
   local FHT = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
   local POP = radiant.mods.require('stonehearth.services.server.population.population_faction')
   assert(type(AGG) == 'table' and type(FTO) == 'table'
      and type(FHT) == 'table' and type(POP) == 'table', 'klasser saknas')

   _wrap_pair(AGG, '_add_sensor_trace', '_remove_sensor_trace', '_sensor_trace',
      function(self) return self._sv._entity end, _agg, 'agg_open', 'agg_close')
   -- FTO/FHT open in activate and close in _unsubscribe_from_events
   -- (find_target_observer.lua:44/:108-110, find_healable :42/:135-137).
   _wrap_pair(FTO, 'activate', '_unsubscribe_from_events', '_sight_sensor_trace',
      function(self) return self._entity end, _ft, 'ft_open', 'ft_close')
   _wrap_pair(FHT, 'activate', '_unsubscribe_from_events', '_sight_sensor_trace',
      function(self) return self._entity end, _heal, 'heal_open', 'heal_close')

   local old_mon = POP._monitor_citizen
   assert(type(old_mon) == 'function', '_monitor_citizen saknas')
   POP._monitor_citizen = function(self, citizen, ...)
      local r = old_mon(self, citizen, ...)
      if self._sensor_traces then
         _pops[self] = true
         local id = _eid(citizen)
         if id and self._sensor_traces[id] then
            _c.pop_open = _c.pop_open + 1
         end
      end
      return r
   end
end

local function _summary(tag)
   local ok, err = pcall(function()
      -- Pop's live per-citizen trace set, read straight from the
      -- service instances (closes happen inside its cleanup body).
      local popLive = {}
      local popCount = 0
      for pop in pairs(_pops) do
         local t = pop._sensor_traces
         if type(t) == 'table' then
            for id in pairs(t) do
               popLive[id] = true
               popCount = popCount + 1
            end
         end
      end
      local dist = { 0, 0, 0, 0 }
      local seen = {}
      local function bump(id)
         if not seen[id] then
            local m = (_agg[id] and 1 or 0) + (_ft[id] and 1 or 0)
               + (_heal[id] and 1 or 0) + (popLive[id] and 1 or 0)
            if m >= 1 then dist[math.min(m, 4)] = dist[math.min(m, 4)] + 1 end
            seen[id] = true
         end
      end
      for id in pairs(_agg) do bump(id) end
      for id in pairs(_ft) do bump(id) end
      for id in pairs(_heal) do bump(id) end
      for id in pairs(popLive) do bump(id) end
      log:always('V221COUNTERS %s agg=%d/%d ft=%d/%d heal=%d/%d pop_opens=%d pop_live=%d mult n1=%d n2=%d n3=%d n4=%d',
         tag, _c.agg_open, _c.agg_close, _c.ft_open, _c.ft_close,
         _c.heal_open, _c.heal_close, _c.pop_open, popCount,
         dist[1], dist[2], dist[3], dist[4])
   end)
   if not ok then
      _c.err = _c.err + 1
      log:always('V221COUNTERS ERR %s', tostring(err))
   end
end

function V221.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v221_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v221_census %s%s',
      ok and 'INSTALLED (sight-trace fanout census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   radiant.set_realtime_interval('v221 census summary', 60000, function()
      _summary('SUMMARY')
      if rawget(_G, 'aoc') and aoc.benchmark_done then
         _summary('FINAL')
      end
   end)
end

return V221
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f5c3cf56
