--[[
   V-208/V-072 symmetric netto probe (gate v208_nettoprobe, default
   OFF; G-428 order). Measures the COMPLETE dispatch-path cost per
   mode with the same clock in the same frozen workload:

     - body_*: accumulated wall time inside the member callback BODIES
       (StockpileComponent._add_item/_remove_item), armed in BOTH
       modes. In stock mode this is the per-zone trace fan-out cost
       (every zone runs its body for every event); in hub mode it is
       the hit-only body cost the hub delegates to.
     - hub_*: accumulated wall time of the hub's whole _on_added/
       _on_removed bodies (loop + bounds + pcall + owner/index +
       delegated bodies), reported by v208_dispatch itself when the
       probe is armed.

   Comparison: hub total (A) vs body total (B) over identical windows.
   The FINAL line is deliberately NOT an XCOUNTERS family (judged
   manually, outside the v087 window gate).
]]

local VNP = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v208np'))
local _installed = false

local _c = { body_add_us = 0, body_add_calls = 0,
             body_rm_us = 0, body_rm_calls = 0, err = 0 }
VNP.counters = _c
local _clock = nil

local function _install()
   local ok, clk = pcall(function()
      return require('lib.sub_profiler').pick_clock(2000, 0.0001)
   end)
   assert(ok and type(clk) == 'function', 'ingen hograpplost klocka')
   _clock = clk
   -- G-432: calibrate the exact wrapper+clock overhead per timed
   -- invocation (two clock reads + arithmetic), so the asymmetric
   -- invocation counts (8 bodies/event in stock vs 1 hub pair/event)
   -- can be bias-subtracted in the report.
   local N = 200000
   local acc = 0
   local c0 = clk()
   for _ = 1, N do
      local t0 = clk()
      acc = acc + (clk() - t0)
   end
   local wall = clk() - c0
   _c.cal_pair_ns = math.floor((wall / N) * 1e9)
   log:always('V208NETTO CAL pair_ns=%d inner_ns=%d n=%d',
      _c.cal_pair_ns, math.floor((acc / N) * 1e9), N)

   local SC = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SC) == 'table', 'StockpileComponent saknas')
   assert(rawget(SC, '_sperf_v208np') == nil, 'already probed')
   local oldAdd = SC._add_item
   local oldRm = SC._remove_item
   -- Composition preflight: the live top is either pure stock
   -- (stockpile_component.lua:269-285 / :305-320) or our own
   -- v410_wins counter wrap (its +1 overhead is identical in both
   -- pair halves and cancels). Any other owner -> fail closed.
   local function lockTop(fn, name, lo, hi)
      local d = debug.getinfo(fn, 'S')
      -- The probe measures the COMPOSED body: any top owned by our own
      -- patch family is the real shipped cost and is accepted (their
      -- constant wraps are identical in both pair halves). Only 3P
      -- owners or a drifted stock body fail closed.
      if d.short_src:find('aoc/patches/', 1, true) then
         return
      end
      assert(d.short_src:find('stockpile_component', 1, true)
         and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' driftad/3P: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   end
   lockTop(oldAdd, '_add_item', 269, 285)
   lockTop(oldRm, '_remove_item', 305, 320)

   SC._sperf_v208np = true
   SC._add_item = function(self, entity)
      local t0 = _clock()
      local r = oldAdd(self, entity)
      _c.body_add_us = _c.body_add_us + (_clock() - t0) * 1000000
      _c.body_add_calls = _c.body_add_calls + 1
      return r
   end
   SC._remove_item = function(self, id)
      local t0 = _clock()
      local r = oldRm(self, id)
      _c.body_rm_us = _c.body_rm_us + (_clock() - t0) * 1000000
      _c.body_rm_calls = _c.body_rm_calls + 1
      return r
   end

   -- Hand the same clock to the hub so hub_* uses identical time base.
   pcall(function()
      local V208 = require 'patches.v208_dispatch'
      if V208._arm_netto then V208._arm_netto(_clock) end
   end)

   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v208 nettoprobe', 5000, function()
      if done then return end
      local sp = rawget(_G, 'aoc')
      if sp and sp.benchmark_done == true then
         done = true
         local hub = { add_us = -1, rm_us = -1 }
         pcall(function()
            local V208 = require 'patches.v208_dispatch'
            if V208._netto then hub = V208._netto end
         end)
         log:always('V208NETTO FINAL body_add_us=%d body_add_calls=%d body_rm_us=%d body_rm_calls=%d hub_add_us=%d hub_rm_us=%d err=%d',
            math.floor(_c.body_add_us), _c.body_add_calls,
            math.floor(_c.body_rm_us), _c.body_rm_calls,
            math.floor(hub.add_us or -1), math.floor(hub.rm_us or -1), _c.err)
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

function VNP.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v208_nettoprobe', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v208_nettoprobe %s%s',
      ok and 'INSTALLED (symmetrisk kropps-/hubbtid, G-428)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return VNP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 53c496fd
