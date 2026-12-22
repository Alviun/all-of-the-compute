--[[
   V-801: the first merchant restock of every session freezes the simulation for about a second. ACE's stock_shop
   converts every shop-buyable catalog uri (about 2 700 on Ottoman) through radiant.resources.convert_to_canonical_path
   (ace_shop.lua:127-130 -> _item_matches_inventory_spec). The native converter resolves ACE paths with boost
   weakly_canonical/canonical, which probes the filesystem (GetFileAttributesW), and keeps each result for the rest of
   the session, so only the session's first restock pays: a 1 107 ms tick, 870 ms of it inside the converter (Ottoman,
   batch 56); later restocks spend 0-14 ms there.

   Fix (default on, kill switch mods.aoc.v801_fix=false; SP only, MPGate.latched() -> nothing): once the world is
   ready, the same uris (stonehearth.catalog:get_shop_specific_buyable_items() with sell_cost > 0, the set and filter
   stock_shop walks) are converted ahead of time on a realtime interval, at most BUDGET_US of work per step. The
   results are discarded. The conversion is a pure lookup, so shop contents, RNG and saved state are unchanged; only
   the native cache is already warm when the first merchant arrives. A conversion that throws is counted and skipped.
]]

local MPGate = require 'lib.mp_gate'

local V801 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v801'))

V801.START_DELAY_MS = 15000   -- after world-ready, so the warm-up never overlaps the load burst
V801.STEP_MS = 50
V801.BUDGET_US = 3000

local _c = { candidates = 0, warmed = 0, failed = 0, steps = 0, busy_us = 0, max_step_us = 0, done = 0 }
V801.counters = _c

local _installed = false
local _armed = false
local _timer = nil

local _clock_us = nil   -- V-1391: bound at the first read, not looked up through radiant's require per step
local function now_us()
   _clock_us = _clock_us or require('lib.clock_us')
   return _clock_us.now_us()   -- V-1197: whole across the clock's wrap
end

-- The uris ACE's stock_shop converts for every shop entry, in a stable order.
function V801.candidates()
   local out = {}
   local items = stonehearth.catalog:get_shop_specific_buyable_items()
   for uri in pairs(items) do
      local d = type(uri) == 'string' and stonehearth.catalog:get_catalog_data(uri) or nil
      if d and type(d.sell_cost) == 'number' and d.sell_cost > 0 then
         out[#out + 1] = uri
      end
   end
   table.sort(out)
   return out
end

-- One budgeted step over list from state.i; true when the list is exhausted.
function V801.step(list, state)
   local t0 = now_us()
   local deadline = t0 + V801.BUDGET_US
   local conv = radiant.resources.convert_to_canonical_path
   local n = #list
   while state.i < n do
      state.i = state.i + 1
      if pcall(conv, list[state.i]) then
         _c.warmed = _c.warmed + 1
      else
         _c.failed = _c.failed + 1
      end
      if now_us() >= deadline then
         break
      end
   end
   local dt = now_us() - t0
   _c.steps = _c.steps + 1
   _c.busy_us = _c.busy_us + dt
   if dt > _c.max_step_us then
      _c.max_step_us = dt
   end
   return state.i >= n
end

local function _finish(ok, err)
   if _timer then
      _timer:destroy()
      _timer = nil
   end
   if not ok then
      _c.done = -1
      log:always('V801 warm-up stopped err=%s', tostring(err))
      return
   end
   _c.done = 1
   log:always('V801 DELIVERED #1 warmed %d of %d shop item paths ahead of the first merchant restock (%d failed, %.0f ms of work over %d steps, longest step %.1f ms)',
      _c.warmed, _c.candidates, _c.failed, _c.busy_us / 1000, _c.steps, _c.max_step_us / 1000)
end

function V801.begin()
   if _armed then
      return
   end
   _armed = true
   if MPGate.latched() then
      return
   end
   radiant.set_realtime_timer('aoc v801 warm start', V801.START_DELAY_MS, function()
      if MPGate.latched() then
         return
      end
      local ok, list = pcall(V801.candidates)
      if not ok or type(list) ~= 'table' then
         _finish(false, list)
         return
      end
      _c.candidates = #list
      local state = { i = 0 }
      _timer = radiant.set_realtime_interval('aoc v801 warm', V801.STEP_MS, function()
         if _c.done ~= 0 then
            return
         end
         local okc, finished = pcall(V801.step, list, state)
         if not okc then
            _finish(false, finished)
         elseif finished then
            _finish(true)
         end
      end)
   end)
end

function V801.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v801_fix', true) == false then
      log:always('PATCH v801_fix SKIPPED (kill switch mods.aoc.v801_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v801_fix SKIPPED (ACE absent)')
      return
   end
   local ok, err = pcall(function()
      assert(type(radiant.resources.convert_to_canonical_path) == 'function', 'convert_to_canonical_path missing')
      -- whichever ready event this session fires first starts the single warm-up
      radiant.events.listen_once(radiant, 'radiant:game_loaded', V801.begin)
      radiant.events.listen_once(radiant, 'radiant:new_game', V801.begin)
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', V801.begin)
   end)
   log:always('PATCH v801_fix %s%s',
      ok and 'INSTALLED (shop item paths converted ahead of the first merchant restock, at most 3 ms per 50 ms step; results discarded)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v801', _c) end)
   end
end

return V801
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1f0216b0
