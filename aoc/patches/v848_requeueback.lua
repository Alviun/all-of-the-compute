--[[
   V-848 (gate v848_fix, default on, kill switch mods.aoc.v848_fix=false; SP-only via lib.mp_gate). Restock errand
   generation cost 1.3 % of Ottoman's server thread, about 70 % of it calls that found no restockable item, plus the
   'requeue failed restock items' (0.15 %) and watchdog timers. ACE's director (restock_director.lua:587-614) re-queues
   every failed item in batches of 30 each 5 or 10 game minutes (FAILED_ITEM_REQUEUE_SHORT_DELAY / _DELAY) whether or not
   anything changed, re-evaluates them against every storage filter and fails them again. ACE has no other way back for
   an item that failed on a full storage: its fullness listener (:472-481) acts only when a storage becomes full.

   Fix: the failed-item requeue backs off while it achieves nothing. Each time the requeue is scheduled and no errand was
   created and no full storage of that player lost an item since the previous scheduling, the delay doubles (5, 10, 20,
   40 game minutes, at most CAP); an errand or freed space resets it. When a full storage loses an item
   (ace_storage_component.lua:651-661, where ACE fires fullness_changed false) every director of that player whose requeue
   waits longer than ACE's short delay gets it rescheduled at the short delay at once, so an item that only waited for
   space is retried no later than stock. Storage additions and filter changes keep ACE's own immediate requeue. The
   schedule, batch size, order, rating and evaluation are ACE's; only the waiting time between two passes grows.
]]

local MPGate = require 'lib.mp_gate'

local V848 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v848'))
local _installed = false
local _c = { scheduled = 0, backed_off = 0, resets = 0, kicks = 0, space_freed = 0, mp = 0, faults = 0, delivered = 0,
             reboot_holds = 0, futile_rebuilds = 0 }
V848.counters = _c
V848.REMOVE_PIN = { 'SC', 'remove_item', { 'monkey_patches/ace_storage_component.lua' }, 651, 707, 'f2cdee24:1998' }
V848.MAX_STEPS = 3          -- 2^3 = 8 x the short delay (40 minutes), then CAP
V848.CAP_S = 3600           -- one game hour

local _st = setmetatable({}, { __mode = 'k' })   -- director -> { streak, errand_id, space, factor }
local _space = {}                                  -- player id -> count of full storages that lost an item
local _directors = setmetatable({}, { __mode = 'k' })

V848._deps = {
   parse = function(d) return stonehearth.calendar:parse_duration(d) end,
   short = function() return stonehearth.constants.inventory.restock_director.FAILED_ITEM_REQUEUE_SHORT_DELAY end,
   long = function() return stonehearth.constants.inventory.restock_director.FAILED_ITEM_REQUEUE_DELAY end,
}

local function _secs(d)
   if type(d) == 'number' then return d end
   return V848._deps.parse(d)
end

function V848._wrap_request(orig)
   return function(self, delay, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, delay, ...)
      end
      if self._failed_item_requeue_timer then
         return orig(self, delay, ...)   -- stock returns at once
      end
      local ok, scaled = pcall(function()
         _directors[self] = true
         local pid = tostring(rawget(self, '_player_id'))
         local st = _st[self]
         local eid, space = rawget(self, '_current_errand_id'), _space[pid] or 0
         if not st then
            st = { streak = 0, errand_id = eid, space = space, factor = 1 }
            _st[self] = st
         elseif st.errand_id == eid and st.space == space then
            st.streak = math.min(st.streak + 1, V848.MAX_STEPS)
         else
            if st.streak > 0 then _c.resets = _c.resets + 1 end
            st.streak, st.errand_id, st.space = 0, eid, space
         end
         -- the delay ACE would pick (restock_director.lua:593)
         local base = _secs(delay or (next(self._errands) and V848._deps.long()) or V848._deps.short())
         local factor = 2 ^ st.streak
         st.factor = factor
         return math.min(base * factor, math.max(base, V848.CAP_S))
      end)
      if not ok then
         _c.faults = _c.faults + 1
         return orig(self, delay, ...)
      end
      _c.scheduled = _c.scheduled + 1
      local st = _st[self]
      if st and st.factor > 1 then
         _c.backed_off = _c.backed_off + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V848 DELIVERED #1 a restock director that achieved nothing waited %.0f game seconds instead of the stock delay', scaled) end)
         end
      end
      return orig(self, scaled, ...)
   end
end

-- a full storage lost an item: every director of its player that waits longer than the short delay retries now
function V848._space_freed(pid, request)
   _space[pid] = (_space[pid] or 0) + 1
   _c.space_freed = _c.space_freed + 1
   for d in pairs(_directors) do
      local st = _st[d]
      if st and st.factor > 1 and tostring(rawget(d, '_player_id')) == pid and d._failed_item_requeue_timer then
         local t = d._failed_item_requeue_timer
         d._failed_item_requeue_timer = nil
         pcall(function() t:destroy() end)
         st.streak, st.factor = 0, 1
         _c.kicks = _c.kicks + 1
         request(d, V848._deps.short())
      end
   end
end

function V848._wrap_remove(orig, request)
   return function(self, id, ...)
      local freed = false
      if not MPGate.latched() then
         local ok, full = pcall(function() return self._sv.items[id] ~= nil and self:is_full() end)
         freed = ok and full or false
      end
      local res = { orig(self, id, ...) }
      if freed then
         pcall(function() V848._space_freed(tostring(self._entity:get_player_id()), request) end)
      end
      return unpack(res)
   end
end

-- ---------------------------------------------------------------- watchdog reboots
-- ACE's watchdog (ace_inventory.lua:170-190) destroys and rebuilds a director that has items queued and no success for
-- 3 game hours (on Ottoman about 225 ms per rebuild). A rebuilt director that again never succeeds gains nothing from
-- the next rebuild, so the time the watchdog reads is moved on: after n such futile rebuilds in a row for the same
-- player and director type, a director that has not succeeded reports MAX_IDLE_S * (2^n - 1) later (at most
-- REBOOT_CAP_S), i.e. rebuilds at 3, 6, 12, then every 24 game hours. A success resets the run; the watchdog's own
-- condition and rebuild are ACE's.
-- Default OFF (sub-gate v848_watchdog, true enables): Alviun's binding decision G1176 (2026-10-20, V-761) keeps the
-- watchdog's recovery rule and rejects exactly this 3 -> 6 -> 12 -> 24 game hour backoff, because a rebuilt director can
-- stick again before its first success and then still needs the next rebuild. With it off neither method is wrapped.
V848.MAX_IDLE_S = 10800
V848.REBOOT_CAP_S = 86400
local _futile = {}                                   -- 'player|type' -> futile rebuilds in a row
local _seen = setmetatable({}, { __mode = 'k' })     -- director -> { t0, extra }

local function _key(d) return tostring(rawget(d, '_player_id')) .. '|' .. tostring(rawget(d, '_director_name')) end

function V848._wrap_last_success(orig)
   return function(self, ...)
      local t = orig(self, ...)
      if MPGate.latched() or type(t) ~= 'number' then return t end
      local st = _seen[self]
      if not st then
         local n = _futile[_key(self)] or 0
         st = { t0 = t, extra = math.min(V848.MAX_IDLE_S * (2 ^ n - 1), V848.REBOOT_CAP_S) }
         _seen[self] = st
      end
      if st.extra > 0 and t == st.t0 then
         _c.reboot_holds = _c.reboot_holds + 1
         return t + st.extra
      end
      return t
   end
end

function V848._wrap_destroy(orig)
   return function(self, ...)
      local st = _seen[self]
      if st and not MPGate.latched() then
         local key = _key(self)
         if rawget(self, '_last_success_time') == st.t0 then
            _futile[key] = (_futile[key] or 0) + 1
            _c.futile_rebuilds = _c.futile_rebuilds + 1
         else
            _futile[key] = 0
         end
      end
      return orig(self, ...)
   end
end

function V848._watchdog_on() return radiant.util.get_config('v848_watchdog', false) == true end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v848') == nil, 'already patched')
   local req = rawget(RD, '_request_process_failed_items')
   assert(type(req) == 'function', '_request_process_failed_items missing')
   local d = debug.getinfo(req, 'S')
   assert(tostring(d.source):find('stonehearth_ace', 1, true) and tostring(d.source):find('restock_director', 1, true)
      and ((d.linedefined == 587 and d.lastlinedefined == 614) or (d.linedefined == 604 and d.lastlinedefined == 631)), '_request_process_failed_items is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   assert(type(SC) == 'table', 'StorageComponent missing')
   local rem = rawget(SC, 'remove_item')
   assert(type(rem) == 'function', 'remove_item missing')
   -- ACE 0.9.6.23's body (one line up from 0.9.6.22's, the text the same), pinned by file, lines and body hash
   local okr, whyr = require('patches.v098_lazy_matmap').matches(rem, V848.REMOVE_PIN)
   assert(okr, 'remove_item is not the ACE body: ' .. tostring(whyr))
   local gls, des = rawget(RD, 'get_last_success_time'), rawget(RD, 'destroy')
   local d3 = debug.getinfo(gls, 'S')
   assert(tostring(d3.source):find('restock_director', 1, true) and ((d3.linedefined == 315 and d3.lastlinedefined == 317) or (d3.linedefined == 325 and d3.lastlinedefined == 327)),
      'get_last_success_time is not the ACE body: ' .. tostring(d3.short_src) .. ':' .. tostring(d3.linedefined))
   -- destroy is only observed before it runs (two field reads), so any owner chain is accepted: V-439 and V-167 wrap
   -- the ACE body (restock_director.lua:113-135) before this installs
   assert(type(des) == 'function', 'destroy missing')
   rawset(RD, '_aoc_v848', true)
   local wrapped = V848._wrap_request(req)
   rawset(RD, '_request_process_failed_items', wrapped)
   V848.watchdog = V848._watchdog_on()
   if V848.watchdog then
      rawset(RD, 'get_last_success_time', V848._wrap_last_success(gls))
      rawset(RD, 'destroy', V848._wrap_destroy(des))
   end
   rawset(SC, 'remove_item', V848._wrap_remove(rem, function(dir, delay) return dir:_request_process_failed_items(delay) end))
end

function V848.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v848_fix', true) == false then
      log:always('PATCH v848_fix SKIPPED (kill switch mods.aoc.v848_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v848_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v848', _c) end)
   log:always('PATCH v848_fix INSTALLED (failed-item requeue doubles its wait while it creates no errand, at most %d game s; a full storage losing an item retries at once; watchdog rebuild backoff %s; MP keeps stock)', V848.CAP_S,
      V848.watchdog and string.format('ON (v848_watchdog=true, every %d game s at most)', V848.REBOOT_CAP_S) or 'off (G1176)')
end

return V848
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4ea8def1
