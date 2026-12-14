--[[
   Call-context counters for the ACE restock scan, without a queue replica.
   the ACE restock scan. Answers whether the track carries: exact
   (item_id,is_primary) duplicate evals within one _get_next_restockable_item
   call, expensive-helper visit counts while the context is active, HQ/LQ
   queue sizes before/after, pick outcome and outer wall-us. The full
   replica is built only if this shows a material duplicate share.
   Watchdog stays a separate path: helper calls OUTSIDE the scan context
   are counted under out_* and never merged into the scan totals.
   Live bodies read 2026-08-16 (ACE override
   stonehearth_ace/services/server/inventory/restock_director.lua):
     _get_next_restockable_item@611  _eval_item_for_restocking@696
     _is_storage_higher_priority_for_item@861  _rate_storage_for_item@1062
     _are_reachable@1189
   Gate k043_census, default off. Do not use it in benchmark verdict runs.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('k043'))

local K043 = {}

local _installed = false
local _c = {
   calls = 0, picked = 0, empty = 0,
   evals = 0, dup_evals = 0,
   reach = 0, prio = 0, rate = 0,
   out_reach = 0, out_prio = 0, out_rate = 0, out_evals = 0,
   wall_us = 0, wall_us_max = 0,
   hq_drained = 0, lq_drained = 0,
   err = 0, no_clock = 0,
}

local function _census()
   local RD = require 'stonehearth_ace.services.server.inventory.restock_director'
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_sperf_k043') == nil, 'already installed')
   for name, want in pairs({
      _get_next_restockable_item = 621,
      _eval_item_for_restocking = 706,
      _is_storage_higher_priority_for_item = 871,
      _rate_storage_for_item = 1072,
      _are_reachable = 1199,
   }) do
      local fn = RD[name]
      assert(type(fn) == 'function', name .. ' missing')
      local di = debug.getinfo(fn, 'S')
      -- short_src TRUNCATES long paths ('...h_ace/services/...'), so match
      -- the tail that always survives -- never the mod-name prefix.
      local is_ace = di.short_src:find('ace/services/server/inventory/restock_director', 1, true)
         and di.linedefined == want
      -- The SCAN slot is legitimately wrapped by our own z40 callrate
      -- counter (v520_wins.lua) -- our context wraps that wrapper, which
      -- delegates to the original, so context semantics stay exact. Any
      -- UNKNOWN owner still refuses.
      local is_own_wrapper = name == '_get_next_restockable_item'
         and di.short_src:find('aoc/patches/', 1, true)
      assert(is_ace or is_own_wrapper,
         name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   end
   RD._sperf_k043 = true

   local host = rawget(_G, '_host')
   local now_us = host and host.get_realtime_us and function()
      return host:get_realtime_us()
   end or nil
   if not now_us then
      _c.no_clock = 1
   end

   -- One active scan context at a time (the scan is synchronous).
   local ctx = nil

   local function qsize(q)
      local ok, n = pcall(function() return q:get_size() end)
      return ok and n or -1
   end

   local old_scan = RD._get_next_restockable_item
   RD._get_next_restockable_item = function(self, ...)
      local my = { seen = {} }
      local hq0, lq0
      pcall(function()
         hq0 = qsize(self._restockable_high_quality_items_queue)
         lq0 = qsize(self._restockable_items_queue)
      end)
      ctx = my
      local t0 = now_us and now_us() or nil
      local rets = { old_scan(self, ...) }
      if t0 then
         local dt = now_us() - t0
         _c.wall_us = _c.wall_us + dt
         if dt > _c.wall_us_max then
            _c.wall_us_max = dt
         end
      end
      ctx = nil
      pcall(function()
         _c.calls = _c.calls + 1
         if rets[1] ~= nil then
            _c.picked = _c.picked + 1
         else
            _c.empty = _c.empty + 1
         end
         local hq1 = qsize(self._restockable_high_quality_items_queue)
         local lq1 = qsize(self._restockable_items_queue)
         if hq0 and hq0 >= 0 and hq1 >= 0 then
            _c.hq_drained = _c.hq_drained + math.max(0, hq0 - hq1)
         end
         if lq0 and lq0 >= 0 and lq1 >= 0 then
            _c.lq_drained = _c.lq_drained + math.max(0, lq0 - lq1)
         end
      end)
      return unpack(rets)
   end

   local old_eval = RD._eval_item_for_restocking
   RD._eval_item_for_restocking = function(self, item, is_primary, ...)
      local ok = pcall(function()
         if ctx then
            _c.evals = _c.evals + 1
            local id = item and item.get_id and item:get_id() or nil
            if id then
               local key = tostring(id) .. ':' .. tostring(is_primary and 1 or 0)
               if ctx.seen[key] then
                  _c.dup_evals = _c.dup_evals + 1
               else
                  ctx.seen[key] = true
               end
            end
         else
            _c.out_evals = _c.out_evals + 1
         end
      end)
      if not ok then
         _c.err = _c.err + 1
      end
      return old_eval(self, item, is_primary, ...)
   end

   for fname, inKey, outKey in (function()
      local defs = {
         { '_are_reachable', 'reach', 'out_reach' },
         { '_is_storage_higher_priority_for_item', 'prio', 'out_prio' },
         { '_rate_storage_for_item', 'rate', 'out_rate' },
      }
      local i = 0
      return function()
         i = i + 1
         local d = defs[i]
         if d then
            return d[1], d[2], d[3]
         end
      end
   end)() do
      local old = RD[fname]
      RD[fname] = function(self, ...)
         if ctx then
            _c[inKey] = _c[inKey] + 1
         else
            _c[outKey] = _c[outKey] + 1
         end
         return old(self, ...)
      end
   end
end

function K043.install(ctxName)
   if _installed or ctxName ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('k043_census', false)
   if enabled ~= true then
      log:always('PATCH k043_census SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_census)
   log:always('PATCH k043_census %s%s',
      ok and 'INSTALLED (restock scan call-context counters, phase A)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf k043 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('K043CENSUS %s calls=%d picked=%d empty=%d evals=%d dup_evals=%d reach=%d prio=%d rate=%d out=(%d/%d/%d/%d) wall_ms=%.1f max_ms=%.2f hq_drained=%d lq_drained=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.calls, _c.picked, _c.empty, _c.evals, _c.dup_evals,
            _c.reach, _c.prio, _c.rate,
            _c.out_evals, _c.out_reach, _c.out_prio, _c.out_rate,
            _c.wall_us / 1000, _c.wall_us_max / 1000,
            _c.hq_drained, _c.lq_drained, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return K043
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3ef8b2c
