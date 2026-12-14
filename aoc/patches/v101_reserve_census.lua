--[[
   V-101 (gate v101_census, default OFF): shared AI targets are only
   reserved AFTER the hearthling has walked the whole way. ACE's
   ground pickup runs find -> path -> follow_path and only then
   reserve_entity (pickup_item_type_action.lua:55-72; same order in
   both drop-and-pickup variants and vanilla storage pickup). The
   temp lease taken in start_thinking lasts 1000 ms
   (reserve_entity.lua:28-33); the permanent one is taken in start
   (:83-90), where a loser aborts -- after paying the walk.

   This census measures that exact waste, read-only:
     - rejects   : start_thinking could not take the temp lease
     - aborts    : start() lost the permanent lease AFTER the walk
     - contested : distinct targets that more than one entity tried
                   to reserve within the same window
     - walk_lost : aborts on targets some other entity had reached
   Nothing is reserved, released or reordered by this module.
]]

local V101 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v101'))
local _installed = false
local _c = {
   think_calls = 0, rejects = 0,
   start_calls = 0, aborts = 0,
   contested_targets = 0, walk_lost = 0, err = 0,
}
V101.counters = _c

-- target id -> { last entity id, distinct attempt count }
local _attempts = {}

local function _tid(e)
   local ok, id = pcall(function() return e:get_id() end)
   return ok and id or nil
end

local function _note_attempt(target, entity)
   local t = _tid(target)
   local e = _tid(entity)
   if not t then
      return
   end
   local rec = _attempts[t]
   if not rec then
      _attempts[t] = { who = e, n = 1 }
   elseif rec.who ~= e then
      rec.who = e
      rec.n = rec.n + 1
      if rec.n == 2 then
         -- Second distinct entity going for the same target.
         _c.contested_targets = _c.contested_targets + 1
      end
   end
end

local function _install()
   local RE = radiant.mods.require('stonehearth.ai.actions.reserve_entity')
   assert(type(RE) == 'table', 'ReserveEntity saknas')
   assert(rawget(RE, '_sperf_v101') == nil, 'already censused')
   local st, s = RE.start_thinking, RE.start
   assert(type(st) == 'function' and type(s) == 'function',
      'start_thinking/start saknas')
   RE._sperf_v101 = true

   RE.start_thinking = function(self, ai, entity, args, ...)
      _c.think_calls = _c.think_calls + 1
      pcall(function() _note_attempt(args.entity, entity) end)
      local r = st(self, ai, entity, args, ...)
      pcall(function()
         if not self._temp_lease then
            _c.rejects = _c.rejects + 1
         end
      end)
      return r
   end

   RE.start = function(self, ai, entity, args, ...)
      _c.start_calls = _c.start_calls + 1
      local r = s(self, ai, entity, args, ...)
      pcall(function()
         if not self._permanent_lease then
            -- The walk is already paid for at this point.
            _c.aborts = _c.aborts + 1
            local t = _tid(args.entity)
            local rec = t and _attempts[t]
            if rec and rec.n > 1 then
               _c.walk_lost = _c.walk_lost + 1
            end
         end
      end)
      return r
   end
end

function V101.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v101_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v101_census %s%s',
      ok and 'INSTALLED (reserve-after-walk-census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      require('lib.perf_counters').register('v101', _c)
   end)
   radiant.set_realtime_interval('v101 census summary', 60000, function()
      local tracked = 0
      for _ in pairs(_attempts) do tracked = tracked + 1 end
      log:always('V101COUNTERS SUMMARY think=%d rejects=%d start=%d aborts=%d contested=%d walk_lost=%d spar=%d',
         _c.think_calls, _c.rejects, _c.start_calls, _c.aborts,
         _c.contested_targets, _c.walk_lost, tracked)
   end)
end

return V101
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 20b17418
