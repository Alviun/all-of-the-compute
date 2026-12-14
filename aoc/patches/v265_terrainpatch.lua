
local V265 = {}

local _installed = false
local _c = { activates = 0, restore_rearms = 0, fresh_suppressed = 0 }
V265.counters = _c

local function _get_class()
   local TP = radiant.mods.require('stonehearth.components.terrain_patch.terrain_patch_component')
   assert(type(TP) == 'table', 'TerrainPatchComponent saknas')
   return TP
end

local function _install(TP)
   local d = debug.getinfo(TP.activate, 'S')
   assert(d.short_src:find('ace_terrain_patch_component', 1, true)
      and d.linedefined == 19 and d.lastlinedefined == 32,
      'activate moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(TP._ace_old_activate) == 'function', '_ace_old_activate saknas')
   V265._stock_activate = TP.activate

   TP.activate = function(self)
      _c.activates = _c.activates + 1
      local was_restored = self._sv._current_index ~= nil

      self:_ace_old_activate()

      if was_restored and self._sv._current_index then
         _c.restore_rearms = _c.restore_rearms + 1
         self:_start_placement()
      elseif not was_restored and self._sv._current_index then
         _c.fresh_suppressed = _c.fresh_suppressed + 1
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v265 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V265COUNTERS %s activates=%d restore_rearms=%d fresh_suppressed=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.activates, _c.restore_rearms, _c.fresh_suppressed)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local TP = _get_class()
   local stock = V265._stock_activate
   if not stock then
      return
   end

   local function mk_tp(pre_index, in_world)
      local starts = { n = 0 }
      local f = setmetatable({ _sv = { _current_index = pre_index } }, { __index = TP })
      f._ace_old_activate = function(self)
         if not self._sv._current_index then
            if in_world then
               self:_start_placement()
            end
         end
      end
      f._start_placement = function(self)
         starts.n = starts.n + 1
         if self._sv._current_index == nil then
            self._sv._current_index = 0
         end
      end
      return f, starts
   end

   local fP, sP = mk_tp(nil, true)
   fP:activate()
   local fS, sS = mk_tp(nil, true)
   fS.activate = stock
   fS:activate()
   k.fresh_single = (sP.n == 1 and sS.n == 2) and 1 or 0

   local ok2 = true
   for _, idx in ipairs({ 0, 5 }) do
      local rP, rsP = mk_tp(idx, true)
      rP:activate()
      local rS, rsS = mk_tp(idx, true)
      rS.activate = stock
      rS:activate()
      if rsP.n ~= 1 or rsS.n ~= 1 then
         ok2 = false
      end
   end
   k.restore_rearm = ok2 and 1 or 0

   local dP, dsP = mk_tp(nil, false)
   dP:activate()
   local dS, dsS = mk_tp(nil, false)
   dS.activate = stock
   dS:activate()
   dP:_start_placement()   -- Simulated deferred start.
   k.deferred = (dsP.n == 1 and dsS.n == 0) and 1 or 0

   local cD, csD = mk_tp(nil, true)
   cD.activate = function(self)
      self:_ace_old_activate()
      if self._sv._current_index then
         self:_start_placement()
      end
   end
   cD:activate()
   k.control_seen = (csD.n ~= 1) and 1 or 0
end

function V265.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v265'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v265_fix SKIPPED (ACE absent)')
      return
   end
   local TP_ok, TP = pcall(_get_class)
   if not TP_ok then
      log:always('PATCH v265_fix SKIPPED err=%s', tostring(TP))
      return
   end

   if radiant.util.get_config('v265_fix', true) == true then
      local ok, err = pcall(_install, TP)
      log:always('PATCH v265_fix %s%s',
         ok and 'INSTALLED (terrain patch single start)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v265_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v265_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v265_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v265_nonce', 'none'))
      radiant.set_realtime_timer('v265 cell start', 25000, function()
         local k = { fresh_single = -1, restore_rearm = -1, deferred = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V265CELL korfel: %s', tostring(errc))
         end
         log:always('V265CELL RESULT nonce=%s schema=2 fresh_single=%d restore_rearm=%d deferred=%d control_seen=%d err=%d',
            nonce, k.fresh_single, k.restore_rearm, k.deferred, k.control_seen, k.err)
      end)
   end
end

return V265
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37a717e8
