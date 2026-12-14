--[[
   V-840 census (investigate; gate mods.aoc.v840_census, default off; observation only). Townbench on/off in Alviun's
   town 2026-10-27 (1792965012415sp_20261027_125901): with AOC 71-105 items restocked per leg against 188-192 without,
   and 12-14 % of citizen samples idle against 3 %, across every job. Question: do restock errands that no worker is
   admitted to (V-784's admission and same-query memo gate refuse _are_reachable for a worker that just failed) stay in
   the director and fill its errand limit (one per enabled restock worker, restock_director.lua:1109-1115), so the
   director stops generating errands while workers idle? In stock such an errand fails on the next worker's attempt
   (_on_errand_failed, :909-938) and frees its slot.

   Every 2 s real, per non-NPC player's RESTOCK director: errands, the limit, errands leased or started, unleased errands,
   unleased errands that every enabled restock worker is refused (the live _are_reachable, with all wrappers), their age
   since first seen, and enabled restock workers standing idle. Pass-through counts: take_errand_to_consider calls and
   empty answers (also while errands exist), finish_errand, _on_errand_failed. V840SUM once a minute. Nothing changes.
]]

local V840 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v840'))
local _installed = false
local _c = { samples = 0, errands = 0, limit = 0, leased = 0, unleased = 0, refused_all = 0, full = 0,
             age10 = 0, age60 = 0, age300 = 0, age_more = 0, workers = 0, idle_workers = 0,
             takes = 0, take_none = 0, take_none_busy = 0, finishes = 0, failures = 0, err = 0 }
V840.counters = _c
local _first = {}    -- director key .. errand id -> real time first seen
local IDLE = 'stonehearth:ai.actions.status_text.idle'

local function _workers(player_id)
   local town = stonehearth.town:get_town(player_id)
   local tg = town and town:get_task_group('stonehearth:task_groups:restock')
   if not tg then return {} end
   local disabled = tg:get_disabled_workers() or {}
   local out = {}
   for id, w in pairs(tg:get_workers() or {}) do
      if not disabled[id] and w:is_valid() then out[#out + 1] = w end
   end
   return out
end

local function _sample_director(dir, player_id, now)
   local errands = rawget(dir, '_errands') or {}
   local ws = _workers(player_id)
   local limit = math.max(1, #ws)
   local n = 0
   local seen = {}
   for eid, errand in pairs(errands) do
      n = n + 1
      local key = tostring(dir) .. ':' .. tostring(eid)
      seen[key] = true
      _first[key] = _first[key] or now
      local leased = errand.executor ~= nil and (errand.lease_expiry == nil or errand.lease_expiry > radiant.gamestate.now())
      if leased then
         _c.leased = _c.leased + 1
      else
         _c.unleased = _c.unleased + 1
         local age = now - _first[key]
         local k = (age < 10 and 'age10') or (age < 60 and 'age60') or (age < 300 and 'age300') or 'age_more'
         _c[k] = _c[k] + 1
         local item = errand.main_item
         local any = false
         if item and item:is_valid() then
            for _, w in ipairs(ws) do
               local ok, r = pcall(dir._are_reachable, dir, item, w)
               if ok and r then any = true; break end
            end
         end
         if not any then _c.refused_all = _c.refused_all + 1 end
      end
   end
   for key in pairs(_first) do
      if key:find(tostring(dir) .. ':', 1, true) == 1 and not seen[key] then _first[key] = nil end
   end
   _c.errands = _c.errands + n
   _c.limit = _c.limit + limit
   if n >= limit then _c.full = _c.full + 1 end
   for _, w in ipairs(ws) do
      _c.workers = _c.workers + 1
      local ai = w:get_component('stonehearth:ai')
      if ai and ai:get_status_text_key() == IDLE then _c.idle_workers = _c.idle_workers + 1 end
   end
end

local function _sample()
   _c.samples = _c.samples + 1
   local now = radiant.get_realtime()
   local rtype = stonehearth.constants.inventory.restock_director.types.RESTOCK
   for player_id, pop in pairs(stonehearth.population:get_all_populations()) do
      if not pop:is_npc() then
         local inv = stonehearth.inventory:get_inventory(player_id)
         local dir = inv and inv:get_restock_director(rtype)
         if dir then _sample_director(dir, player_id, now) end
      end
   end
end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table' and type(RD.take_errand_to_consider) == 'function' and type(RD.finish_errand) == 'function'
      and type(RD._on_errand_failed) == 'function', 'RestockDirector surface missing')
   local o_take, o_finish, o_fail = RD.take_errand_to_consider, RD.finish_errand, RD._on_errand_failed
   RD.take_errand_to_consider = function(self, entity, maybe, ...)
      local id, errand, score = o_take(self, entity, maybe, ...)
      pcall(function()
         _c.takes = _c.takes + 1
         if not id then
            _c.take_none = _c.take_none + 1
            if next(rawget(self, '_errands') or {}) ~= nil then _c.take_none_busy = _c.take_none_busy + 1 end
         end
      end)
      return id, errand, score
   end
   RD.finish_errand = function(self, ...)
      _c.finishes = _c.finishes + 1
      return o_finish(self, ...)
   end
   RD._on_errand_failed = function(self, ...)
      _c.failures = _c.failures + 1
      return o_fail(self, ...)
   end
end

function V840.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v840_census', false) ~= true then return end   -- no row when off
   local ok, err = pcall(_install)
   log:always('PATCH v840_census %s', ok and 'INSTALLED (restock errands against the limit, errands every worker is refused, idle restock workers; observation only)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   radiant.set_realtime_interval('v840 census sample', 2000, function()
      if not pcall(_sample) then _c.err = _c.err + 1 end
   end)
   radiant.set_realtime_interval('v840 census summary', 60000, function()
      pcall(function()
         local s = math.max(1, _c.samples)
         log:always('V840SUM samples=%d errands_avg=%.2f limit_avg=%.2f full=%d leased=%d unleased=%d refused_all=%d age[<10=%d <60=%d <300=%d more=%d] workers=%d idle_workers=%d takes=%d take_none=%d take_none_busy=%d finishes=%d failures=%d err=%d',
            _c.samples, _c.errands / s, _c.limit / s, _c.full, _c.leased, _c.unleased, _c.refused_all, _c.age10, _c.age60,
            _c.age300, _c.age_more, _c.workers, _c.idle_workers, _c.takes, _c.take_none, _c.take_none_busy, _c.finishes,
            _c.failures, _c.err)
      end)
   end)
end

return V840
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ba748e97
