--[[
   V-1048 read-only census (gate v1048_census, default off; server, ACE only; no product change).

   ACE's FindEntityTypeInStorage (monkey_patches/ace_find_entity_type_in_storage_action.lua:6-61) scans the storage's
   matching items once; when every one is leased by somebody else it publishes nothing and installs no wake. This
   counts, in a real town, how often a think ends that way and what ends the wait:
     dead_leased   a think without output while at least one matching item was leased by another citizen
     freed         such a wait during which one of those items became leasable again (polled every 250 ms)
     restarted / stopped   the same action instance thought again / was stopped
     stranded      the time from "an item is free again" to the restart or stop: the wait V-1048 would remove
   Rows: V1048CENSUS every 60 real seconds (cumulative), V1048ROW for the first 40 waits that had a freed item.
   start_thinking is wrapped pass-through; stop_thinking, which the class does not define, is added as a no-op that
   only closes the record. The storage's own filter cache is read, never evaluated again.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1048c'))
local _installed = false
local _c = { starts = 0, outputs = 0, dead_other = 0, dead_leased = 0, freed = 0, restarted = 0, stopped = 0,
   stranded_ms = 0, stranded_max_ms = 0, waited_ms = 0, rows = 0, faults = 0 }
V.counters = _c
local POLL_MS = 250

local _open = setmetatable({}, { __mode = 'k' })   -- action instance -> its open wait

local function _now() return radiant.get_realtime() end

local function _close(self, how)
   local rec = _open[self]
   if rec == nil then return end
   _open[self] = nil
   local t = _now()
   local waited = (t - rec.t0) * 1000
   _c.waited_ms = _c.waited_ms + waited
   if how == 'restart' then _c.restarted = _c.restarted + 1 else _c.stopped = _c.stopped + 1 end
   if rec.freed_at then
      local stranded = (t - rec.freed_at) * 1000
      _c.stranded_ms = _c.stranded_ms + stranded
      if stranded > _c.stranded_max_ms then _c.stranded_max_ms = stranded end
      if _c.rows < 40 then
         _c.rows = _c.rows + 1
         log:always('V1048ROW how=%s waited_ms=%.0f stranded_ms=%.0f entity=%s storage=%s leased_items=%d',
            how, waited, stranded, tostring(rec.entity), tostring(rec.storage), rec.n)
      end
   end
end

local function _classify(self, ai, entity, args)
   local storage = args.storage and args.storage:get_component('stonehearth:storage')
   if not storage then return end
   local cache = storage:_get_filter_cache(args.filter_fn)
   local passed = cache and cache.passed
   if type(passed) ~= 'table' then return end
   local mine = args.ignore_reserved_from_self and ai.CURRENT and ai.CURRENT.self_reserved or nil
   local blocked, n = {}, 0
   for id, item in pairs(passed) do
      if item:is_valid() and not (mine and mine[id] ~= nil) then
         if stonehearth.ai:can_acquire_ai_lease(item, entity, args.owner_player_id) then
            _c.outputs = _c.outputs + 1
            return
         end
         blocked[id] = item
         n = n + 1
      end
   end
   if n == 0 then
      _c.dead_other = _c.dead_other + 1
      return
   end
   _c.dead_leased = _c.dead_leased + 1
   _open[self] = { t0 = _now(), entity = entity, owner = args.owner_player_id, storage = args.storage, items = blocked, n = n }
end

local function _poll()
   local t = _now()
   for self, rec in pairs(_open) do
      if not rec.freed_at then
         if not (rec.entity and rec.entity:is_valid()) then
            _open[self] = nil
         else
            for _, item in pairs(rec.items) do
               if item:is_valid() and stonehearth.ai:can_acquire_ai_lease(item, rec.entity, rec.owner) then
                  rec.freed_at = t
                  _c.freed = _c.freed + 1
                  break
               end
            end
         end
      end
   end
end

local function _report()
   local t = _now()
   local open, open_freed, open_max = 0, 0, 0
   for _, rec in pairs(_open) do
      open = open + 1
      if rec.freed_at then
         open_freed = open_freed + 1
         local age = (t - rec.freed_at) * 1000
         if age > open_max then open_max = age end
      end
   end
   log:always('V1048CENSUS starts=%d outputs=%d dead_other=%d dead_leased=%d freed_while_waiting=%d restarted=%d stopped=%d waited_ms_sum=%.0f stranded_ms_sum=%.0f stranded_ms_max=%.0f open=%d open_freed=%d open_stranded_ms_max=%.0f faults=%d',
      _c.starts, _c.outputs, _c.dead_other, _c.dead_leased, _c.freed, _c.restarted, _c.stopped, _c.waited_ms, _c.stranded_ms, _c.stranded_max_ms,
      open, open_freed, open_max, _c.faults)
end
V._report = _report
V._poll = _poll

function V._install(C)
   assert(type(C) == 'table' and type(C.start_thinking) == 'function', 'FindEntityTypeInStorage.start_thinking missing')
   assert(rawget(C, '_aoc_v1048c') == nil, 'already patched')
   local start, stop = C.start_thinking, C.stop_thinking
   C._aoc_v1048c = true
   C.start_thinking = function(self, ai, entity, args)
      _c.starts = _c.starts + 1
      if not pcall(_close, self, 'restart') then _c.faults = _c.faults + 1 end
      local a, b = start(self, ai, entity, args)
      if not pcall(_classify, self, ai, entity, args) then _c.faults = _c.faults + 1 end
      return a, b
   end
   C.stop_thinking = function(self, ...)
      if not pcall(_close, self, 'stop') then _c.faults = _c.faults + 1 end
      if stop then return stop(self, ...) end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1048_census', false) ~= true then return end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.actions.find_entity_type_in_storage_action'))
      radiant.set_realtime_interval('aoc v1048 census poll', POLL_MS, function() pcall(_poll) end)
      radiant.set_realtime_interval('aoc v1048 census report', 60000, function() pcall(_report) end)
   end)
   log:always('PATCH v1048_census %s', ok and 'INSTALLED (read-only: storage item searches that end without output while their items are leased, and what ends the wait)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9fa7667
