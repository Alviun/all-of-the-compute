--[[
   Read-only building undo-history census.

   It measures persistent operation stacks across editable, active, and completed
   buildings without changing save state or undo behavior.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v500'))

local V500 = {}

local _installed = false
local _c = {
   z35_buildings = 0,
   z35_ops_total = 0,
   z35_ops_max = 0,
   z35_err = 0,
   -- TradeService teardown fix.
   z36_trades_destroyed = 0,  -- trade controllers destroyed successfully
   z36_err = 0,
   -- Titanstorm anchor grace cleanup.
   z37_anchors_scheduled = 0, -- wave anchors assigned a grace timer
   z37_anchors_destroyed = 0, -- anchors destroyed after the grace period
   z37_err = 0,
}

-- V-100 byte proxy: Lua-side size walk of an op-stack entry. This is
-- an ESTIMATE of retained Lua state (keys + values, userdata flat),
-- not the server_state.bin share -- that residual needs offline save
-- analysis and stays booked in Verified.
local function _approx_bytes(v, depth, seen)
   depth = depth or 0
   if depth > 8 then return 0 end
   local t = type(v)
   if t == 'string' then return #v + 24 end
   if t == 'number' then return 16 end
   if t == 'boolean' or t == 'nil' then return 8 end
   if t == 'function' then return 32 end
   if t == 'userdata' then return 40 end
   if t == 'table' then
      if seen[v] then return 8 end
      seen[v] = true
      local s = 40
      for k, val in pairs(v) do
         s = s + _approx_bytes(k, depth + 1, seen) + _approx_bytes(val, depth + 1, seen)
      end
      return s
   end
   return 8
end

local function _census()
   local svc = rawget(_G, 'stonehearth') and stonehearth.building
   if not svc or not svc._sv or not svc._sv.buildings then
      log:always('Z35 V-100-CENSUS SKIPPED (building service unavailable)')
      return
   end
   local n, total, worst = 0, 0, 0
   -- Per building_status buckets (building.lua:75,762,782,842,867,900,912,919).
   local by = {}
   local function bucket(name)
      local b = by[name]
      if not b then
         b = { buildings = 0, ops = 0, max = 0, bytes = 0 }
         by[name] = b
      end
      return b
   end
   local status_names = {}
   pcall(function()
      for name, val in pairs(stonehearth.constants.building.building_status) do
         status_names[val] = name
      end
   end)
   -- _sv.buildings is a native number_map; :each() is its valid iterator.
   for id, b in svc._sv.buildings:each() do
      if b and b:is_valid() then
         local bc = b:get_component('stonehearth:build2:building')
         local ops = bc and bc._sv and bc._sv._op_stack
         if type(ops) == 'table' then
            n = n + 1
            local k = #ops
            total = total + k
            if k > worst then worst = k end
            local sname = status_names[bc._sv.building_status] or 'UNSET'
            local bu = bucket(sname)
            bu.buildings = bu.buildings + 1
            bu.ops = bu.ops + k
            if k > bu.max then bu.max = k end
            local okB, bytes = pcall(function()
               return _approx_bytes(ops, 0, {})
            end)
            if okB then bu.bytes = bu.bytes + bytes end
         end
      end
   end
   _c.z35_buildings = n
   _c.z35_ops_total = total
   _c.z35_ops_max = worst
   log:always('Z35 V-100-CENSUS: buildings=%d op_stack_total=%d max_per_building=%d', n, total, worst)
   local parts = {}
   for name, bu in pairs(by) do
      parts[#parts + 1] = string.format('%s[n=%d ops=%d max=%d ~%dKiB]',
         name, bu.buildings, bu.ops, bu.max, math.floor(bu.bytes / 1024))
   end
   table.sort(parts)
   log:always('V100CENSUS status: %s (bytes ar Lua-proxy, ej server_state.bin-andel)',
      #parts > 0 and table.concat(parts, ' ') or 'inga op-stackar')
end

function V500.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   if require('lib.telemetry_gate').enabled() then
      local ok = pcall(function()
         -- Run after post_activate work; the census must not block the load frame.
         radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
            radiant.set_realtime_timer('sperf z35 census', 10000, function()
               local ok2 = pcall(_census)
               if not ok2 then _c.z35_err = _c.z35_err + 1 end
            end)
         end)
      end)
      log:always('PATCH z35_building_opstack_census %s', ok and 'INSTALLED' or 'SKIPPED')
   else
      log:always('PATCH z35_building_opstack_census SKIPPED (quiet mode)')
   end

   -- Drain nested open trades before stock destroy reaches its incorrect inner
   -- iterator. The original then handles active and closed trades unchanged.
   local ok36 = pcall(function()
      local TradeService = radiant.mods.require('stonehearth.services.server.trade.trade_service')
      assert(type(TradeService) == 'table', 'TradeService class is missing')
      local dname = nil
      if type(TradeService.__user_destroy) == 'function' then
         dname = '__user_destroy'
      elseif type(TradeService.destroy) == 'function' then
         dname = 'destroy'
      end
      assert(dname, 'TradeService: destroy and __user_destroy are both missing')
      assert(rawget(TradeService, '_sperf_z36') == nil, 'already patched')
      TradeService._sperf_z36 = true
      local old_destroy = TradeService[dname]
      TradeService[dname] = function(self, ...)
         local okI = pcall(function()
            local open = self._sv and self._sv.open_trades
            if type(open) == 'table' then
               for player_id, trades in pairs(open) do
                  if type(trades) == 'table' then
                     for trade_id, trade in pairs(trades) do
                        local okT = pcall(function() trade:destroy() end)
                        if okT then
                           _c.z36_trades_destroyed = _c.z36_trades_destroyed + 1
                        else
                           _c.z36_err = _c.z36_err + 1
                        end
                     end
                  end
                  open[player_id] = nil
               end
            end
         end)
         if not okI then _c.z36_err = _c.z36_err + 1 end
         return old_destroy(self, ...)
      end
   end)
   log:always('PATCH z36_trade_teardown_fix %s', ok36 and 'INSTALLED' or 'SKIPPED')

   -- Titanstorm camera anchors are transient but otherwise outlive their wave.
   -- Keep them through the alert zoom window, then destroy them.
   local ok37 = pcall(function()
      local Wave = radiant.mods.require('stonehearth.data.weather.titanstorm.titanstorm_wave')
      assert(type(Wave) == 'table', 'TitanstormWave class is missing')
      local dname = nil
      if type(Wave.__user_destroy) == 'function' then
         dname = '__user_destroy'
      elseif type(Wave.destroy) == 'function' then
         dname = 'destroy'
      end
      assert(dname, 'TitanstormWave: destroy and __user_destroy are both missing')
      assert(rawget(Wave, '_sperf_z37') == nil, 'already patched')
      Wave._sperf_z37 = true
      local old_destroy = Wave[dname]
      Wave[dname] = function(self, ...)
         local anchor = self._sv and self._sv.origin_anchor
         local ret = old_destroy(self, ...)
         local okA = pcall(function()
            if anchor and anchor:is_valid() then
               _c.z37_anchors_scheduled = _c.z37_anchors_scheduled + 1
               stonehearth.calendar:set_timer('sperf z37 anchor grace', '6h+10m', function()
                  local ok2 = pcall(function()
                     if anchor:is_valid() then
                        radiant.entities.destroy_entity(anchor)
                        _c.z37_anchors_destroyed = _c.z37_anchors_destroyed + 1
                     end
                  end)
                  if not ok2 then _c.z37_err = _c.z37_err + 1 end
               end)
            end
         end)
         if not okA then _c.z37_err = _c.z37_err + 1 end
         return ret
      end
   end)
   log:always('PATCH z37_titanstorm_anchor_grace %s', ok37 and 'INSTALLED' or 'SKIPPED')

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v500', _c)
   end)
end

return V500
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ebbef69b
