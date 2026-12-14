--[[
   CR-346 clear-item admission census for V-1103 (gate cr346k_census, default off; server; read-only).
   ACE's ClearItem:start_thinking (clear_item_action.lua 27-41) publishes its per-work-player filter for every
   empty-handed worker; the compound then starts drop_carrying_now, abort_on_event_triggered and
   find_path_to_entity_type ('finding clearable items'), which registers an item-path-finder search.
   Counted, with the town's clear demand at that moment:
     thinks / carrying / pubs / pubs_empty   ClearItem thinks, withheld (carrying) and published ones, published while
                                             the worker's player had no clear request
     fp_starts / fp_empty / fp_us            find_path starts of the clear branch, those without demand, their Lua wall
     filter_*                                calls, passes and wall of the clear filter (the permanent spatial cache's
                                             own evaluations; filter_wrapped=0 when the filter existed before install)
     demand / demand_max                     live clear requests (TaskTracker request/cancel wrappers)
     scans / scan_demand / drift / scan_us   one whole-world task-tracker scan per minute: requests found, live-index
                                             mismatches (0 = the live index is complete), scan wall
   Every wrapper keeps the original call, arguments, returns and errors. One CR346K row per minute.
]]

local CR346K = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346k'))
local HC = require 'lib.host_clock'
local ACT = 'stonehearth:clear_item'
local DESC = 'finding clearable items'
local _installed = false
local _seeded = false
local _c = { thinks = 0, carrying = 0, pubs = 0, pubs_empty = 0, fp_starts = 0, fp_empty = 0, fp_us = 0,
             filter_wrapped = 0, filter_calls = 0, filter_pass = 0, filter_us = 0,
             demand = 0, demand_max = 0, scans = 0, scan_demand = 0, drift = 0, scan_us = 0, faults = 0 }
CR346K.counters = _c
local _live = setmetatable({}, { __mode = 'k' })   -- task tracker component -> requesting player (clear only)

local function _count_live()
   local n = 0
   for _ in pairs(_live) do n = n + 1 end
   _c.demand = n
   if n > _c.demand_max then _c.demand_max = n end
   return n
end

local function _demand_for(player)
   for _, p in pairs(_live) do
      if p == player then return true end
   end
   return false
end

-- whole-world scan: exact clear requests now; the live index is compared, then re-seeded from it
local function _scan()
   local t0 = HC.now_us()
   local found = {}
   local n = 0
   for _, entity in pairs(_radiant.sim.get_all_entities()) do
      local tt = entity:is_valid() and entity:get_component('stonehearth:task_tracker')
      if tt then
         local sv = tt._sv
         if sv and sv.task_player_id ~= nil and sv.task_category == nil and sv.task_activity_name == ACT then
            found[tt] = sv.task_player_id
            n = n + 1
         end
      end
   end
   if _seeded then
      for tt, p in pairs(found) do if _live[tt] ~= p then _c.drift = _c.drift + 1 end end
      for tt in pairs(_live) do if found[tt] == nil then _c.drift = _c.drift + 1 end end
   end
   for tt in pairs(_live) do _live[tt] = nil end
   for tt, p in pairs(found) do _live[tt] = p end
   _seeded = true
   _c.scans = _c.scans + 1
   _c.scan_demand = n
   _c.scan_us = _c.scan_us + (HC.elapsed_us(t0) or 0)
   _count_live()
end

local function _install()
   HC.certify()
   local TT = radiant.mods.require('stonehearth.components.task_tracker.task_tracker_component')
   assert(type(TT) == 'table' and type(TT.request_task) == 'function' and type(TT.cancel_current_task) == 'function', 'TaskTracker missing')
   local o_req, o_cancel = TT.request_task, TT.cancel_current_task
   TT.request_task = function(self, player_id, category, name, ...)
      local r = { o_req(self, player_id, category, name, ...) }
      pcall(function()
         if r[1] and category == nil and name == ACT then _live[self] = player_id; _count_live() end
      end)
      return unpack(r)
   end
   TT.cancel_current_task = function(self, ...)
      pcall(function() if _live[self] ~= nil then _live[self] = nil; _count_live() end end)
      return o_cancel(self, ...)
   end

   local factory = radiant.mods.require('stonehearth.ai.actions.clear_item_action')
   local cls = factory and factory._base_action
   assert(type(cls) == 'table' and type(rawget(cls, 'start_thinking')) == 'function', 'ClearItem start_thinking missing')
   local o_think = rawget(cls, 'start_thinking')
   cls.start_thinking = function(self, ai, entity, args)
      local carrying = ai and ai.CURRENT and ai.CURRENT.carrying
      local r = { o_think(self, ai, entity, args) }
      local ok = pcall(function()
         if not _seeded then _scan() end
         _c.thinks = _c.thinks + 1
         if carrying then _c.carrying = _c.carrying + 1; return end
         _c.pubs = _c.pubs + 1
         if not _demand_for(radiant.entities.get_work_player_id(entity)) then _c.pubs_empty = _c.pubs_empty + 1 end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return unpack(r)
   end

   local FP = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity_type')
   local fcls = FP and (rawget(FP, '_base_action') or FP)
   assert(type(fcls) == 'table' and type(rawget(fcls, 'start_thinking')) == 'function', 'FindPathToEntityType start_thinking missing')
   local o_fp = rawget(fcls, 'start_thinking')
   fcls.start_thinking = function(self, ai, entity, args)
      if not (args and args.description == DESC) then
         return o_fp(self, ai, entity, args)
      end
      local t0 = HC.now_us()
      local r = { o_fp(self, ai, entity, args) }
      local ok = pcall(function()
         _c.fp_starts = _c.fp_starts + 1
         _c.fp_us = _c.fp_us + (HC.elapsed_us(t0) or 0)
         if not _demand_for(args.owner_player_id) then _c.fp_empty = _c.fp_empty + 1 end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return unpack(r)
   end

   -- the clear filter is stored by filter_from_key on its first request; a wrapped implementation is offered every time
   local ai = stonehearth.ai
   local o_ffk = ai.filter_from_key
   ai.filter_from_key = function(svc, namespace, key, impl)
      if namespace ~= ACT or type(impl) ~= 'function' then
         return o_ffk(svc, namespace, key, impl)
      end
      local wrapped = function(item)
         local t0 = HC.now_us()
         local v = impl(item)
         _c.filter_calls = _c.filter_calls + 1
         if v then _c.filter_pass = _c.filter_pass + 1 end
         _c.filter_us = _c.filter_us + (HC.elapsed_us(t0) or 0)
         return v
      end
      local fn = o_ffk(svc, namespace, key, wrapped)
      if fn == wrapped then _c.filter_wrapped = _c.filter_wrapped + 1 end
      return fn
   end

   radiant.set_realtime_interval('aoc cr346k census', 60000, function()
      local ok = pcall(_scan)
      if not ok then _c.faults = _c.faults + 1 end
      log:always('CR346K thinks=%d carrying=%d pubs=%d pubs_empty=%d fp_starts=%d fp_empty=%d fp_us=%d filter_wrapped=%d filter_calls=%d filter_pass=%d filter_us=%d demand=%d demand_max=%d scans=%d scan_demand=%d drift=%d scan_us=%d faults=%d',
         _c.thinks, _c.carrying, _c.pubs, _c.pubs_empty, _c.fp_starts, _c.fp_empty, _c.fp_us, _c.filter_wrapped, _c.filter_calls,
         _c.filter_pass, _c.filter_us, _c.demand, _c.demand_max, _c.scans, _c.scan_demand, _c.drift, _c.scan_us, _c.faults)
   end)
end

function CR346K.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('cr346k_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346k_census %s', ok and 'INSTALLED (read-only: V-1103 clear-item admission without demand)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346K
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 57f901e2
