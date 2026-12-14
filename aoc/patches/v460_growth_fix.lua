--[[
   V-460 (vanilla only): a finished plant must not rearm its growth timer.

   Stock GrowingComponent:_grow (growing_component.lua:149-184) calls
   stop_growing() when the last stage is reached but then unconditionally runs
   mark_changed() and _set_growth_timer(); the stock setter (:138-146) has no
   finished guard, so every later fire increments growth_attempts, dirties the
   save and rearms another persistent timer without any stage left to reach.
   ACE's setter already carries `if not self:is_finished()`
   (ace_growing_component.lua:168), and AOC's V-155 replica is bodyguarded to
   that ACE body, so the residual exists only in AOC's supported no-ACE mode.

   Form: a wrapper on the exact stock setter. Finished -> destroy/nil an owned
   timer (legacy residue; the one state change is persisted) and return.
   Nonfinished -> delegate verbatim, so timing, checker, stages, events, model,
   RNG and modifiers are untouched.

   Restore (G-797): stock _start (:130-136) calls the setter ONLY when no
   growth_timer exists, so a finished plant restored from an older save with
   its persistent timer intact keeps that timer and its next fire still runs
   _grow once (attempts+1, dirty save) before the setter guard retires it. A
   prelude on the exact stock _start retires such a timer BEFORE ordinary
   start (the one state change is persisted); a throwing destroy keeps the
   field as the owner and lets stock run. Nonfinished restore and
   _apply_current_stage are untouched.
   Installs only when ACE is absent and both live bodies are the unmodified
   stock ones; any other shape is a loud SKIP that leaves stock behavior in place.
   Gate: mods.aoc.v460_fix (default OFF until the cell has passed live).
]]

local V460 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v460'))
local _installed = false

local STOCK_SRC = 'stonehearth/components/growing/growing_component'
local STOCK_LINE = 138   -- linedefined of the stock _set_growth_timer
local START_SPAN = { 130, 136 }   -- stock _start

V460.counters = {
   v460_finished_skips = 0,     -- setter calls refused because the plant is finished
   v460_residue_destroyed = 0,  -- timers a finished plant still owned (legacy saves)
   v460_delegated = 0,          -- nonfinished calls passed to the stock body
   v460_legacy_retired = 0,     -- restore: finished plant's persisted timer retired before stock _start
   v460_legacy_retire_failed = 0, -- restore: destroy threw; field kept as the owner
}

local function _live_is_stock(GC, name, line, last)
   local fn = rawget(GC, name)
   if type(fn) ~= 'function' then
      return false, name .. ' is missing or inherited'
   end
   local info = debug.getinfo(fn, 'S')
   -- Separator-agnostic: the live engine reports '/', an offline host may not.
   local src = ((info and info.short_src) or '?'):gsub('\\', '/')
   if not src:find(STOCK_SRC, 1, true) then
      return false, 'live body is not the stock one (' .. tostring(src) .. ')'
   end
   if info.linedefined ~= line or (last ~= nil and info.lastlinedefined ~= last) then
      return false, name .. ': stock body moved (lines ' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined) .. ', expected ' .. line .. '-' .. tostring(last or '?') .. ')'
   end
   return true
end

function V460.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since 2026-09-05 (Alviun): fix 7/7, control 7/7, loads 1/1 and
   -- the legacy control save under FIX (batch45: crops=2 finished=2 timer_nil=2
   -- seam_rearmed=0, ids 200731/200858) are green. Vanilla-only by design;
   -- SP-only via lib.mp_gate. Kill switch mods.aoc.v460_fix=false.
   if radiant.util.get_config('v460_fix', true) ~= true then
      log:always('PATCH v460_growth_fix SKIPPED (kill switch mods.aoc.v460_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') ~= nil then
      log:always('PATCH v460_growth_fix SKIPPED (ACE present: its setter already carries the finished guard)')
      return
   end
   local MPG = require 'lib.mp_gate'
   local ok, err = pcall(function()
      local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
      assert(type(GC) == 'table', 'GrowingComponent class is missing')
      assert(type(GC.is_finished) == 'function', 'is_finished is missing')
      assert(rawget(GC, '_aoc_v460') == nil, 'already patched')
      local stock_ok, why = _live_is_stock(GC, '_set_growth_timer', STOCK_LINE, nil)
      if not stock_ok then error(why) end
      local start_ok, why2 = _live_is_stock(GC, '_start', START_SPAN[1], START_SPAN[2])
      if not start_ok then error(why2) end

      local stock = GC._set_growth_timer
      local stock_start = GC._start
      GC._aoc_v460 = true

      -- Restore prelude: retire a finished plant's persisted timer before stock
      -- _start decides (it only sets a timer when none exists).
      GC._start = function(self)
         if MPG.latched() then return stock_start(self) end   -- SP-only
         if self:is_finished() and self._sv.growth_timer then
            local t = self._sv.growth_timer
            if pcall(function() t:destroy() end) then
               -- Identity-clear only after the confirmed release; the one state change is persisted.
               if self._sv.growth_timer == t then self._sv.growth_timer = nil end
               self.__saved_variables:mark_changed()
               V460.counters.v460_legacy_retired = V460.counters.v460_legacy_retired + 1
               -- One bounded receipt per VM at the first real delivery.
               if V460.counters.v460_legacy_retired == 1 then log:always('V460 DELIVERED #1 finished plant loaded with a persisted growth timer: timer retired before stock start') end
            else
               -- The field stays the owner; stock runs on and the setter guard gets the next chance.
               V460.counters.v460_legacy_retire_failed = V460.counters.v460_legacy_retire_failed + 1
            end
         end
         return stock_start(self)
      end
      GC._set_growth_timer = function(self)
         if MPG.latched() then return stock(self) end   -- SP-only
         if self:is_finished() then
            V460.counters.v460_finished_skips = V460.counters.v460_finished_skips + 1
            -- One bounded receipt per VM at the first real delivery: stock would
            -- have re-armed a growth timer on a finished plant.
            if V460.counters.v460_finished_skips == 1 then log:always('V460 DELIVERED #1 finished plant kept without a re-armed growth timer') end
            if self._sv.growth_timer then
               -- Legacy residue: a finished plant saved with a live timer.
               self._sv.growth_timer:destroy()
               self._sv.growth_timer = nil
               self.__saved_variables:mark_changed()
               V460.counters.v460_residue_destroyed = V460.counters.v460_residue_destroyed + 1
            end
            return
         end
         V460.counters.v460_delegated = V460.counters.v460_delegated + 1
         return stock(self)
      end
   end)
   if ok then
      log:always('PATCH v460_growth_fix INSTALLED (vanilla finished-guard on stock _set_growth_timer; legacy timer retired in _start)')
   else
      log:always('PATCH v460_growth_fix SKIPPED err=%s', tostring(err))
   end
end

function V460.report()
   local c = V460.counters
   log:always('V460 counters finished_skips=%d residue_destroyed=%d delegated=%d legacy_retired=%d legacy_retire_failed=%d',
      c.v460_finished_skips, c.v460_residue_destroyed, c.v460_delegated, c.v460_legacy_retired, c.v460_legacy_retire_failed)
end

return V460
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ef4673a0
