--[[
   V165PROFILE (server, gate v165_profile, DEFAULT OFF -- profiler,
   telemetry-quiet rule): the binding next phase for V-165 is a sampled
   nested phase profile of ACE's restock selection in a LARGE save,
   ranking queue-drain, filter/capacity, priority, topology/reachability
   and rating without double counting (VERIFIED V-165 "Safe next phase";
   the shortlist P1 contract). Rating is already exonerated in micro
   (3-10 us) but is measured again here for completeness.

   Measured spans (ACE restock_director.lua):
     parent  _get_next_restockable_item          (:611-694)
     eval    _eval_item_for_restocking           (:696-740)
     pred    first fast_call_filter_fn per eval  (:701)
     filter  subsequent fast_call_filter_fn      (:706)
     prio    _is_storage_higher_priority_for_item (:719)
     reach   _are_reachable                      (:720)
     rate    _rate_storage_for_item              (:721)
   Derived, no double counting:
     drain      = parent - sum(eval)   (queue pop/requeue overhead)
     eval_other = eval - sum(pred+filter+prio+reach+rate)
                  (capacity can_reserve_space + loop overhead)

   fast_call_filter_fn is wrapped GLOBALLY but times ONLY while a
   wrapped parent call is on the stack (depth counter); outside that
   window it is a pure pass-through. First fast_call in each eval is
   classified predicate, the rest filter (matches the exact body order).

   Report: one V165PROF line per phase every 60 s (n/sum_ms/p50/p95/
   p99/max us) plus the derived rows. Reservoir of 8000 samples per
   phase for percentiles; sum/count/max always exact.
]]

local V165P = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v165prof'))

local _installed = false

-- Microseconds via the shared profiler clock (seconds * 1e6); the
-- v067 census documents the unit trap (sub_profiler now() is SECONDS).
local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000000 end
   end
end)

-- G-492 read-only additions:
--   * clock/add calibration at install (V165CAL line) so phase sums can
--     be overhead-corrected: corrected = sum - n * (2*clock + add).
--   * would-hit counters: the wraps build memo KEYS but never serve a
--     cached result -- stock always runs; the counters answer "what
--     would a scan-local memo have hit" without any takeover.
local _cal = { clock_us = 0, add_us = 0 }
local _wh = { f_would = 0, f_calls = 0, r_would = 0, r_calls = 0 }
local _seenF = nil   -- [fn][item_id] = true   (read-only, per parent)
local _seenR = nil   -- [item_id..':'..storage_id] = true

local CAP = 8000
local function _phase()
   return { n = 0, sum = 0, max = 0, s = {} }
end
local P = {
   parent = _phase(), eval = _phase(), pred = _phase(),
   filter = _phase(), prio = _phase(), reach = _phase(), rate = _phase(),
}
V165P.phases = P

local function _add(ph, us)
   ph.n = ph.n + 1
   ph.sum = ph.sum + us
   if us > ph.max then ph.max = us end
   if #ph.s < CAP then ph.s[#ph.s + 1] = us end
end

-- Depth of wrapped parent calls; the AI wrap times only when > 0.
local _depth = 0
-- Per-eval fast_call index for the pred/filter split.
local _fcIdx = 0

local function _pct(sorted, q)
   if #sorted == 0 then return 0 end
   local i = math.floor(#sorted * q + 0.5)
   if i < 1 then i = 1 end
   if i > #sorted then i = #sorted end
   return sorted[i]
end

local function _report()
   local ovh = 2 * _cal.clock_us + _cal.add_us   -- per instrumented call
   for name, ph in pairs(P) do
      local c = {}
      for i = 1, #ph.s do c[i] = ph.s[i] end
      table.sort(c)
      local corr = ph.sum - ph.n * ovh
      if corr < 0 then corr = 0 end
      log:always('V165PROF phase=%s n=%d sum_ms=%.1f corr_ms=%.1f p50=%d p95=%d p99=%d max=%d cap=%s',
         name, ph.n, ph.sum / 1000, corr / 1000,
         _pct(c, 0.50), _pct(c, 0.95), _pct(c, 0.99), ph.max,
         #ph.s >= CAP and 'FULL' or tostring(#ph.s))
   end
   local helpers = P.pred.sum + P.filter.sum + P.prio.sum + P.reach.sum + P.rate.sum
   log:always('V165PROF derived drain_ms=%.1f eval_other_ms=%.1f parent_ms=%.1f eval_ms=%.1f helpers_ms=%.1f ovh_us_per_call=%.2f',
      (P.parent.sum - P.eval.sum) / 1000,
      (P.eval.sum - helpers) / 1000,
      P.parent.sum / 1000, P.eval.sum / 1000, helpers / 1000, ovh)
   log:always('V165PROF wouldhits filter=%d/%d (%.1f%%) reach=%d/%d (%.1f%%)',
      _wh.f_would, _wh.f_calls,
      _wh.f_calls > 0 and (100 * _wh.f_would / _wh.f_calls) or 0,
      _wh.r_would, _wh.r_calls,
      _wh.r_calls > 0 and (100 * _wh.r_would / _wh.r_calls) or 0)
end

local function _calibrate()
   -- Clock cost: measure N paired reads; add cost: time N _add calls
   -- into a scratch phase. Both reported in the V165CAL line and used
   -- for corrected sums.
   local N = 200000
   local t0 = _clock()
   local x
   for _ = 1, N do x = _clock() end
   local t1 = _clock()
   _cal.clock_us = (t1 - t0) / N
   local scratch = _phase()
   local t2 = _clock()
   for i = 1, N do _add(scratch, i % 100) end
   local t3 = _clock()
   _cal.add_us = (t3 - t2) / N
   log:always('V165CAL clock_us_per_read=%.4f add_us_per_call=%.4f wrapper_ovh_us=%.4f (N=%d)',
      _cal.clock_us, _cal.add_us, 2 * _cal.clock_us + _cal.add_us, N)
end

local function _wrap_timed(obj, name, ph)
   local old = obj[name]
   obj[name] = function(...)
      local t0 = _clock()
      local rets = { old(...) }
      _add(ph, _clock() - t0)
      return unpack(rets)
   end
   return old
end

local function _install()
   assert(_clock, 'ingen mikrosekundsklocka (sub_profiler)')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v165p') == nil, 'already profiled')
   for _, m in ipairs({ '_get_next_restockable_item', '_eval_item_for_restocking',
                        '_is_storage_higher_priority_for_item', '_are_reachable',
                        '_rate_storage_for_item' }) do
      assert(type(RD[m]) == 'function', m .. ' saknas')
   end
   assert(type(stonehearth.ai.fast_call_filter_fn) == 'function', 'fast_call_filter_fn saknas')
   RD._sperf_v165p = true

   _calibrate()

   -- Parent: total span + the timing window for the AI wrap + the
   -- read-only would-hit key spaces (fresh per parent call).
   local old_parent = RD._get_next_restockable_item
   RD._get_next_restockable_item = function(self, ...)
      local t0 = _clock()
      _depth = _depth + 1
      _seenF = {}
      _seenR = {}
      local rets = { pcall(old_parent, self, ...) }
      _depth = _depth - 1
      _seenF = nil
      _seenR = nil
      _add(P.parent, _clock() - t0)
      if not rets[1] then error(rets[2], 0) end
      return unpack(rets, 2)
   end

   -- Eval: span + reset of the pred/filter classification index.
   local old_eval = RD._eval_item_for_restocking
   RD._eval_item_for_restocking = function(self, ...)
      local t0 = _clock()
      _fcIdx = 0
      local rets = { pcall(old_eval, self, ...) }
      _add(P.eval, _clock() - t0)
      if not rets[1] then error(rets[2], 0) end
      return unpack(rets, 2)
   end

   _wrap_timed(RD, '_is_storage_higher_priority_for_item', P.prio)
   _wrap_timed(RD, '_rate_storage_for_item', P.rate)

   -- Reach: timed + read-only would-hit counting on (item,storage).
   local old_reach = RD._are_reachable
   RD._are_reachable = function(self, item, storage, ...)
      local t0 = _clock()
      if _seenR ~= nil then
         local ok, key = pcall(function()
            return item:get_id() .. ':' .. storage:get_id()
         end)
         if ok and key then
            _wh.r_calls = _wh.r_calls + 1
            if _seenR[key] then
               _wh.r_would = _wh.r_would + 1
            else
               _seenR[key] = true
            end
         end
      end
      local rets = { old_reach(self, item, storage, ...) }
      _add(P.reach, _clock() - t0)
      return unpack(rets)
   end

   -- Global AI wrap, active ONLY inside a wrapped parent call.
   local AI = stonehearth.ai
   local old_fc = AI.fast_call_filter_fn
   AI.fast_call_filter_fn = function(ai_self, fn, ...)
      if _depth == 0 then
         return old_fc(ai_self, fn, ...)
      end
      _fcIdx = _fcIdx + 1
      local ph = (_fcIdx == 1) and P.pred or P.filter
      -- Read-only would-hit counting on (fn,item): keys recorded, stock
      -- ALWAYS runs -- no takeover. First vararg is the item.
      if _seenF ~= nil then
         local item = ...
         local ok, id = pcall(function(it) return it:get_id() end, item)
         if ok and id ~= nil then
            _wh.f_calls = _wh.f_calls + 1
            local m = _seenF[fn]
            if m == nil then
               m = {}
               _seenF[fn] = m
            end
            if m[id] then
               _wh.f_would = _wh.f_would + 1
            else
               m[id] = true
            end
         end
      end
      local t0 = _clock()
      local rets = { old_fc(ai_self, fn, ...) }
      _add(ph, _clock() - t0)
      return unpack(rets)
   end

   -- Owned 60 s report chain; profile mode only.
   local function rearm()
      radiant.set_realtime_timer('aoc v165 profile report', 60000, function()
         -- V301-EXEMPT: report failure only skips one report window.
         pcall(_report)
         rearm()
      end)
   end
   rearm()
end

function V165P.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v165_profile', false) ~= true then
      log:always('PATCH v165_profile SKIPPED (gate off; profiler)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v165_profile %s%s',
      ok and 'INSTALLED (nested restock phase profile, 60 s reports)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V165P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 46ec073d
